#!/bin/bash
# cleanup-namespaces.sh
# Namespace-level cleanup for vteam-uat Kubernetes cluster
#
# This script provides safe, namespace-level cleanup with global object handling.
# See README-CLEANUP.md for full documentation.

set -euo pipefail  # Exit on error, undefined vars, pipe failures

# === CONFIGURATION ===
DRY_RUN="${DRY_RUN:-true}"
LOG_FILE="cleanup-$(date +%Y%m%d-%H%M%S).log"
BACKUP_DIR="./namespace-backups-$(date +%Y%m%d)"
EXPECTED_SERVER="https://api.vteam-uat.0ksl.p3.openshiftapps.com:443"
OLDER_THAN_DAYS="${OLDER_THAN_DAYS:-30}"  # Default: 30 days

# Protected namespaces (never delete these)
PROTECTED_NAMESPACES=(
    "default"
    "kube-system"
    "kube-public"
    "kube-node-lease"
    "openshift"
    "openshift-*"
    "ambient-code"
    "langfuse"
)

# === LOGGING ===
log() {
    echo "[$(date '+%Y-%m-%d %H:%M:%S')] $*" | tee -a "$LOG_FILE"
}

# === SAFEGUARDS ===
verify_cluster() {
    local current_server
    current_server=$(oc whoami --show-server)
    if [[ "$current_server" != "$EXPECTED_SERVER" ]]; then
        log "ERROR: Connected to wrong cluster: $current_server"
        log "Expected: $EXPECTED_SERVER"
        exit 1
    fi
    log "✓ Verified cluster: $current_server"
}

confirm_action() {
    local prompt="$1"
    if [[ "$DRY_RUN" == "true" ]]; then
        log "DRY-RUN: Skipping confirmation for: $prompt"
        return 0
    fi
    read -p "$prompt [y/N]: " -n 1 -r
    echo
    [[ $REPLY =~ ^[Yy]$ ]]
}

# Calculate age in days from creation timestamp
calculate_age_days() {
    local creation_timestamp="$1"
    local created_epoch
    local now_epoch
    local age_seconds
    local age_days

    # Parse ISO 8601 timestamp (works on macOS and Linux)
    created_epoch=$(date -j -f "%Y-%m-%dT%H:%M:%SZ" "${creation_timestamp}" +%s 2>/dev/null || \
                    date -d "${creation_timestamp}" +%s 2>/dev/null || echo 0)
    now_epoch=$(date +%s)
    age_seconds=$((now_epoch - created_epoch))
    age_days=$((age_seconds / 86400))

    echo "$age_days"
}

# Check if resource is older than threshold
is_older_than_threshold() {
    local creation_timestamp="$1"
    local age_days

    # If no age filter set, allow all
    [[ "$OLDER_THAN_DAYS" -eq 0 ]] && return 0

    age_days=$(calculate_age_days "$creation_timestamp")

    if [[ "$age_days" -ge "$OLDER_THAN_DAYS" ]]; then
        return 0  # Older than threshold, include
    else
        log "  Skipping (only ${age_days}d old, threshold: ${OLDER_THAN_DAYS}d)"
        return 1  # Younger than threshold, skip
    fi
}

# === NAMESPACE ANALYSIS FUNCTIONS ===
get_namespace_age_days() {
    local namespace="$1"
    local created
    created=$(oc get namespace "$namespace" -o jsonpath='{.metadata.creationTimestamp}' 2>/dev/null || echo "")
    if [[ -z "$created" ]]; then
        echo "0"
        return
    fi
    calculate_age_days "$created"
}

is_protected_namespace() {
    local namespace="$1"
    for protected in "${PROTECTED_NAMESPACES[@]}"; do
        # Handle wildcard patterns
        if [[ "$namespace" == $protected ]]; then
            return 0  # Is protected
        fi
    done
    return 1  # Not protected
}

get_namespace_resources() {
    local namespace="$1"
    log "  Analyzing resources in namespace: $namespace"

    # Get all resources in namespace
    local agenticsessions
    local pvcs
    local pods
    local running_pods
    local failed_sessions
    local completed_sessions
    local running_sessions

    agenticsessions=$(oc get agenticsessions -n "$namespace" --no-headers 2>/dev/null | wc -l | tr -d ' ')
    pvcs=$(oc get pvc -n "$namespace" --no-headers 2>/dev/null | wc -l | tr -d ' ')
    pods=$(oc get pods -n "$namespace" --no-headers 2>/dev/null | wc -l | tr -d ' ')
    running_pods=$(oc get pods -n "$namespace" --field-selector=status.phase=Running --no-headers 2>/dev/null | wc -l | tr -d ' ')

    # Session status breakdown
    failed_sessions=$(oc get agenticsessions -n "$namespace" -o json 2>/dev/null | jq '[.items[] | select(.status.phase=="Failed")] | length' 2>/dev/null || echo 0)
    completed_sessions=$(oc get agenticsessions -n "$namespace" -o json 2>/dev/null | jq '[.items[] | select(.status.phase=="Completed")] | length' 2>/dev/null || echo 0)
    running_sessions=$(oc get agenticsessions -n "$namespace" -o json 2>/dev/null | jq '[.items[] | select(.status.phase=="Running")] | length' 2>/dev/null || echo 0)

    echo "$agenticsessions|$pvcs|$pods|$running_pods|$failed_sessions|$completed_sessions|$running_sessions"
}

find_global_objects() {
    local namespace="$1"
    log "  Finding global objects associated with namespace: $namespace"

    local crb_count=0
    local pv_count=0

    # Find ClusterRoleBindings referencing ServiceAccounts in this namespace
    local crb_list
    crb_list=$(oc get clusterrolebindings -o json 2>/dev/null | jq -r --arg ns "$namespace" '.items[] | select(.subjects[]? | select(.kind=="ServiceAccount" and .namespace==$ns)) | .metadata.name' 2>/dev/null || echo "")
    if [[ -n "$crb_list" ]]; then
        while IFS= read -r crb; do
            [[ -z "$crb" ]] && continue
            ((crb_count++))
            log "    Found ClusterRoleBinding: $crb"
        done <<< "$crb_list"
    fi

    # Find PersistentVolumes bound to PVCs in this namespace
    local pv_list
    pv_list=$(oc get pv -o json 2>/dev/null | jq -r --arg ns "$namespace" '.items[] | select(.spec.claimRef.namespace==$ns) | .metadata.name' 2>/dev/null || echo "")
    if [[ -n "$pv_list" ]]; then
        while IFS= read -r pv; do
            [[ -z "$pv" ]] && continue
            ((pv_count++))
            log "    Found PersistentVolume: $pv"
        done <<< "$pv_list"
    fi

    # Return counts
    echo "${crb_count}|${pv_count}"
}

check_recent_activity() {
    local namespace="$1"
    log "  Checking for recent activity in namespace: $namespace"

    # Check for recent events (last 5 events)
    local recent_events
    recent_events=$(oc get events -n "$namespace" --sort-by='.lastTimestamp' 2>/dev/null | tail -5)

    if [[ -n "$recent_events" ]]; then
        log "    Recent events found:"
        echo "$recent_events" | while IFS= read -r line; do
            [[ -z "$line" ]] && continue
            log "      $line"
        done
        return 0  # Has recent activity
    fi

    return 1  # No recent activity
}

# === CLEANUP FUNCTIONS ===
list_namespace_candidates() {
    log "=== Listing Namespace Cleanup Candidates ==="
    log "Age threshold: ${OLDER_THAN_DAYS} days"

    local all_namespaces
    all_namespaces=$(oc get namespaces -o json | jq -r '.items[].metadata.name')

    local candidates=()
    local total=0

    while IFS= read -r namespace; do
        [[ -z "$namespace" ]] && continue
        ((total++))

        # Skip protected namespaces
        if is_protected_namespace "$namespace"; then
            log "Skipping protected namespace: $namespace"
            continue
        fi

        # Check age
        local age_days
        age_days=$(get_namespace_age_days "$namespace")
        if [[ "$age_days" -lt "$OLDER_THAN_DAYS" ]]; then
            log "Skipping recent namespace: $namespace (age: ${age_days}d, threshold: ${OLDER_THAN_DAYS}d)"
            continue
        fi

        # Get resource counts
        local resources
        resources=$(get_namespace_resources "$namespace")
        IFS='|' read -r sessions pvcs pods running_pods failed completed running <<< "$resources"

        # Get global objects
        local global
        global=$(find_global_objects "$namespace")
        IFS='|' read -r crbs pvs <<< "$global"

        # Check for running workloads
        if [[ "$running_pods" -gt 0 ]] || [[ "$running" -gt 0 ]]; then
            log "⚠️  Namespace $namespace has active workloads (${running_pods} running pods, ${running} running sessions) - age: ${age_days}d"
            log "    Resources: ${sessions} sessions (${failed} failed, ${completed} completed), ${pvcs} PVCs, ${crbs} ClusterRoleBindings, ${pvs} PVs"
            continue
        fi

        # Add to candidates
        log "✓  Candidate: $namespace (age: ${age_days}d)"
        log "    Resources: ${sessions} sessions (${failed} failed, ${completed} completed), ${pvcs} PVCs, ${pods} pods"
        log "    Global objects: ${crbs} ClusterRoleBindings, ${pvs} PersistentVolumes"

        candidates+=("$namespace|$age_days|$sessions|$pvcs|$pods|$failed|$completed|$crbs|$pvs")
    done <<< "$all_namespaces"

    log ""
    log "=== Summary ==="
    log "Total namespaces: $total"
    log "Cleanup candidates: ${#candidates[@]}"

    if [[ ${#candidates[@]} -gt 0 ]]; then
        log ""
        log "Candidates for deletion:"
        for candidate in "${candidates[@]}"; do
            IFS='|' read -r ns age sessions pvcs pods failed completed crbs pvs <<< "$candidate"
            log "  - $ns (${age}d old): ${sessions} sessions, ${pvcs} PVCs, ${pods} pods, ${crbs} CRBs, ${pvs} PVs"
        done
    fi
}

delete_namespace_with_globals() {
    local namespace="$1"

    log "=== Deleting Namespace: $namespace ==="

    # Safety check
    if is_protected_namespace "$namespace"; then
        log "ERROR: Cannot delete protected namespace: $namespace"
        return 1
    fi

    # Check namespace exists
    if ! oc get namespace "$namespace" >/dev/null 2>&1; then
        log "ERROR: Namespace does not exist: $namespace"
        return 1
    fi

    # Get age
    local age_days
    age_days=$(get_namespace_age_days "$namespace")
    log "Namespace age: ${age_days} days"

    # Get resources
    local resources
    resources=$(get_namespace_resources "$namespace")
    IFS='|' read -r sessions pvcs pods running_pods failed completed running <<< "$resources"

    log "Resources to be deleted:"
    log "  - ${sessions} AgenticSessions (${failed} failed, ${completed} completed, ${running} running)"
    log "  - ${pvcs} PVCs"
    log "  - ${pods} Pods (${running_pods} running)"

    # Get global objects
    local global
    global=$(find_global_objects "$namespace")
    IFS='|' read -r crb_count pv_count <<< "$global"

    if [[ "$crb_count" -gt 0 ]] || [[ "$pv_count" -gt 0 ]]; then
        log "Global objects to be deleted:"
        [[ "$crb_count" -gt 0 ]] && log "  - ${crb_count} ClusterRoleBindings"
        [[ "$pv_count" -gt 0 ]] && log "  - ${pv_count} PersistentVolumes"
    fi

    # Final confirmation
    if ! confirm_action "Delete namespace '$namespace' and all associated resources?"; then
        log "Skipped deletion of namespace: $namespace"
        return 0
    fi

    # Backup namespace manifest
    if [[ "$DRY_RUN" == "false" ]]; then
        mkdir -p "$BACKUP_DIR"
        local backup_file="$BACKUP_DIR/${namespace}-$(date +%Y%m%d-%H%M%S).yaml"
        log "Backing up namespace manifest to: $backup_file"
        oc get all,pvc,agenticsessions -n "$namespace" -o yaml > "$backup_file" 2>&1 | tee -a "$LOG_FILE" || true
    fi

    # Delete global objects first
    if [[ "$crb_count" -gt 0 ]]; then
        log "Deleting ClusterRoleBindings..."
        local crb_list
        crb_list=$(oc get clusterrolebindings -o json 2>/dev/null | jq -r --arg ns "$namespace" '.items[] | select(.subjects[]? | select(.kind=="ServiceAccount" and .namespace==$ns)) | .metadata.name')
        while IFS= read -r crb; do
            [[ -z "$crb" ]] && continue
            if [[ "$DRY_RUN" == "true" ]]; then
                log "  DRY-RUN: Would delete ClusterRoleBinding: $crb"
            else
                log "  Deleting ClusterRoleBinding: $crb"
                oc delete clusterrolebinding "$crb" 2>&1 | tee -a "$LOG_FILE" || true
            fi
        done <<< "$crb_list"
    fi

    if [[ "$pv_count" -gt 0 ]]; then
        log "Deleting PersistentVolumes..."
        local pv_list
        pv_list=$(oc get pv -o json 2>/dev/null | jq -r --arg ns "$namespace" '.items[] | select(.spec.claimRef.namespace==$ns) | .metadata.name')
        while IFS= read -r pv; do
            [[ -z "$pv" ]] && continue
            if [[ "$DRY_RUN" == "true" ]]; then
                log "  DRY-RUN: Would delete PersistentVolume: $pv"
            else
                log "  Deleting PersistentVolume: $pv"
                oc delete pv "$pv" 2>&1 | tee -a "$LOG_FILE" || true
            fi
        done <<< "$pv_list"
    fi

    # Delete namespace (cascades to all namespaced resources)
    if [[ "$DRY_RUN" == "true" ]]; then
        log "DRY-RUN: Would delete namespace: $namespace"
        log "  This would cascade-delete: ${sessions} sessions, ${pvcs} PVCs, ${pods} pods"
    else
        log "Deleting namespace: $namespace"
        log "  This will cascade-delete all resources in the namespace..."
        if oc delete namespace "$namespace" 2>&1 | tee -a "$LOG_FILE"; then
            log "✓ Successfully deleted namespace: $namespace"
        else
            log "ERROR: Failed to delete namespace: $namespace"
            return 1
        fi
    fi

    log "✓ Cleanup complete for namespace: $namespace"
}

# === MAIN ===
main() {
    log "Starting namespace cleanup script"
    log "DRY_RUN: $DRY_RUN"

    verify_cluster

    # Parse arguments
    local list_candidates=false
    local delete_namespace=""
    local category_pattern=""

    while [[ $# -gt 0 ]]; do
        case $1 in
            --list-candidates)
                list_candidates=true
                shift
                ;;
            --delete-namespace)
                delete_namespace="$2"
                shift 2
                ;;
            --older-than)
                OLDER_THAN_DAYS="$2"
                log "Age filter: Only considering namespaces older than ${OLDER_THAN_DAYS} days"
                shift 2
                ;;
            --category)
                category_pattern="$2"
                log "Category filter: $category_pattern"
                shift 2
                ;;
            --help)
                echo "Usage: $0 [OPTIONS]"
                echo ""
                echo "Namespace-level cleanup for Kubernetes cluster"
                echo ""
                echo "Options:"
                echo "  --list-candidates           List namespaces that are candidates for deletion"
                echo "  --delete-namespace NS       Delete specific namespace with all resources"
                echo "  --older-than DAYS           Only consider namespaces older than X days (default: 30)"
                echo "  --category PATTERN          Filter by namespace pattern (e.g., 'test-*', 'demo-*')"
                echo "  --help                      Show this help message"
                echo ""
                echo "Environment variables:"
                echo "  DRY_RUN=true|false          (default: true) - Dry-run mode"
                echo ""
                echo "Protected namespaces (never deleted):"
                echo "  - default, kube-*, openshift-*, ambient-code, langfuse"
                echo ""
                echo "Examples:"
                echo "  # List all namespaces that could be cleaned up"
                echo "  $0 --list-candidates"
                echo ""
                echo "  # List test namespaces older than 60 days"
                echo "  $0 --list-candidates --category 'test-*' --older-than 60"
                echo ""
                echo "  # Delete a specific namespace (dry-run)"
                echo "  $0 --delete-namespace asdfasdfasdf"
                echo ""
                echo "  # Actually delete a namespace and all global objects"
                echo "  DRY_RUN=false $0 --delete-namespace old-test-project"
                exit 0
                ;;
            *)
                log "ERROR: Unknown option: $1"
                echo "Use --help for usage information"
                exit 1
                ;;
        esac
    done

    # Execute requested operation
    if [[ "$list_candidates" == "true" ]]; then
        list_namespace_candidates
    elif [[ -n "$delete_namespace" ]]; then
        delete_namespace_with_globals "$delete_namespace"
    else
        log "ERROR: No operation specified. Use --list-candidates or --delete-namespace"
        echo "Use --help for usage information"
        exit 1
    fi

    log "=== Cleanup Complete ==="
    log "Log file: $LOG_FILE"

    # Final verification
    log "Current cluster state:"
    log "- Total namespaces: $(oc get namespaces --no-headers 2>/dev/null | wc -l | tr -d ' ')"
    log "- Pending PVCs: $(oc get pvc -A -o json 2>/dev/null | jq '[.items[] | select(.status.phase=="Pending")] | length' 2>/dev/null || echo 0)"
    log "- Failed sessions: $(oc get agenticsessions -A -o json 2>/dev/null | jq '[.items[] | select(.status.phase=="Failed")] | length' 2>/dev/null || echo 0)"
    log "- Completed sessions: $(oc get agenticsessions -A -o json 2>/dev/null | jq '[.items[] | select(.status.phase=="Completed")] | length' 2>/dev/null || echo 0)"
    log "- Total sessions: $(oc get agenticsessions -A --no-headers 2>/dev/null | wc -l | tr -d ' ')"
}

main "$@"
