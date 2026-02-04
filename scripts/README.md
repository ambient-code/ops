# Namespace Cleanup Script - vteam-uat

Namespace-level cleanup script for removing cruft from the Kubernetes cluster.

## Why Namespace-Level Cleanup?

Deleting entire namespaces is safer and more efficient than deleting individual resources:

- **Atomic operation**: All related resources deleted together (no orphaned PVCs)
- **No dependency issues**: Kubernetes handles cascading deletion automatically
- **Handles global objects**: Cleans up ClusterRoleBindings and PersistentVolumes
- **Simpler logic**: One decision per namespace instead of hundreds of individual resources
- **Clearer ownership**: Namespaces have clear owners/purposes vs scattered resources

## Quick Start

```bash
# List namespaces that could be cleaned up
./cleanup-namespaces.sh --list-candidates

# List only test namespaces older than 60 days
./cleanup-namespaces.sh --list-candidates --category "test-*" --older-than 60

# Delete a specific namespace (dry-run first)
./cleanup-namespaces.sh --delete-namespace asdfasdfasdf

# Actually delete the namespace
DRY_RUN=false ./cleanup-namespaces.sh --delete-namespace asdfasdfasdf
```

## Safety Features

- **Dry-run by default**: Set `DRY_RUN=false` to execute
- **Protected namespaces**: Never deletes system/production namespaces
- **Age-based filtering**: `--older-than X` (default: 30 days)
- **Global object cleanup**: Finds and deletes associated ClusterRoleBindings and PVs
- **Activity checks**: Shows recent events and running workloads
- **Resource summary**: Shows exactly what will be deleted before confirmation
- **Namespace backup**: Exports manifests before deletion
- **Cluster verification**: Checks you're connected to vteam-uat
- **Comprehensive logging**: All actions logged to timestamped file

## Protected Namespaces

The following namespaces are NEVER deleted:

- `default`, `kube-*`, `openshift-*`
- `ambient-code` (production workloads)
- `langfuse` (production database)

## Command-Line Options

### Flags

- `--list-candidates` - List namespaces that are candidates for deletion
- `--delete-namespace NS` - Delete specific namespace with all resources
- `--older-than DAYS` - Only consider namespaces older than X days (default: 30)
- `--category PATTERN` - Filter by namespace pattern (e.g., `test-*`, `demo-*`)
- `--help` - Show help message

### Environment Variables

- `DRY_RUN=true|false` - Default: true (dry-run mode)

## Examples

### Listing Candidates

```bash
# List all cleanup candidates
./cleanup-namespaces.sh --list-candidates

# List test namespaces older than 45 days
./cleanup-namespaces.sh --list-candidates --category "test-*" --older-than 45

# List demo namespaces older than 90 days (very conservative)
./cleanup-namespaces.sh --list-candidates --category "demo-*" --older-than 90
```

### Deleting Namespaces

```bash
# Delete a specific abandoned namespace (dry-run first)
./cleanup-namespaces.sh --delete-namespace asdfasdfasdf
# Review the output, then execute:
DRY_RUN=false ./cleanup-namespaces.sh --delete-namespace asdfasdfasdf

# Delete old test project
DRY_RUN=false ./cleanup-namespaces.sh --delete-namespace old-test-project
```

## What Gets Deleted

When you delete a namespace, the script:

1. **Finds and deletes global objects**:
   - ClusterRoleBindings referencing ServiceAccounts in the namespace
   - PersistentVolumes bound to PVCs in the namespace

2. **Backs up namespace manifest** to `./namespace-backups-YYYYMMDD/`

3. **Deletes the namespace** (cascades to all resources inside):
   - AgenticSessions
   - Pods
   - PersistentVolumeClaims
   - Services
   - ConfigMaps, Secrets
   - All other namespaced resources

## Typical Workflow

### 1. List Candidates

See what's available for cleanup:

```bash
./cleanup-namespaces.sh --list-candidates --older-than 60
```

### 2. Review the Output

Look for:

- Old test/demo namespaces
- Namespaces with no running workloads
- Namespaces with only failed/completed sessions

### 3. Delete Individual Namespaces

One at a time:

```bash
# Dry-run first
./cleanup-namespaces.sh --delete-namespace asdfasdfasdf

# Review output, then execute
DRY_RUN=false ./cleanup-namespaces.sh --delete-namespace asdfasdfasdf
```

### 4. Verify Cluster State

After cleanup:

```bash
# Check CPU freed
oc top nodes

# Verify namespace deleted
oc get namespaces

# Check remaining sessions
oc get agenticsessions -A | wc -l
```

## Recommended Cleanup Strategy

Start conservative, expand as needed:

1. **Week 1**: Delete namespaces >90 days old (very safe)
2. **Week 2**: Delete namespaces >60 days old (conservative)
3. **Week 3**: Delete namespaces >45 days old (moderate)
4. **Week 4**: Delete namespaces >30 days old (aggressive)

### Focus on Patterns

- `asdfasdf*` - Clearly test projects
- `test-*` - Explicit test namespaces
- `demo-*` - Demo projects
- `trying-out`, `hacking-*` - Exploratory projects

## Output Format

### List Candidates Output

```
[2026-02-03 10:15:00] ✓ Candidate: asdfasdfasdf (age: 112d)
[2026-02-03 10:15:00]     Resources: 8 sessions (0 failed, 8 completed), 1 PVCs, 0 pods
[2026-02-03 10:15:00]     Global objects: 0 ClusterRoleBindings, 1 PersistentVolumes

=== Summary ===
Total namespaces: 146
Cleanup candidates: 45

Candidates for deletion:
  - asdfasdfasdf (112d old): 8 sessions, 1 PVCs, 0 pods, 0 CRBs, 1 PVs
  - bob-test-volvo-demo (99d old): 1 sessions, 0 PVCs, 0 pods, 0 CRBs, 0 PVs
  - dana-test-project (99d old): 2 sessions, 0 PVCs, 0 pods, 0 CRBs, 0 PVs
  ...
```

### Delete Namespace Output

```
[2026-02-03 10:20:00] === Deleting Namespace: asdfasdfasdf ===
[2026-02-03 10:20:00] Namespace age: 112 days
[2026-02-03 10:20:00] Resources to be deleted:
[2026-02-03 10:20:00]   - 8 AgenticSessions (0 failed, 8 completed, 0 running)
[2026-02-03 10:20:00]   - 1 PVCs
[2026-02-03 10:20:00]   - 0 Pods (0 running)
[2026-02-03 10:20:00] Global objects to be deleted:
[2026-02-03 10:20:00]   - 1 PersistentVolumes
[2026-02-03 10:20:00] Delete namespace 'asdfasdfasdf' and all associated resources? [y/N]: y
[2026-02-03 10:20:05] Backing up namespace manifest to: ./namespace-backups-20260203/asdfasdfasdf-20260203-102005.yaml
[2026-02-03 10:20:06] Deleting PersistentVolumes...
[2026-02-03 10:20:06]   Deleting PersistentVolume: pv-12345
[2026-02-03 10:20:07] Deleting namespace: asdfasdfasdf
[2026-02-03 10:20:10] ✓ Successfully deleted namespace: asdfasdfasdf
[2026-02-03 10:20:10] ✓ Cleanup complete for namespace: asdfasdfasdf
```

## Expected Results

Based on the current cluster state (444 sessions across 146+ namespaces):

### Before Cleanup

```bash
oc top nodes                    # 97-98% CPU utilization
oc get namespaces | wc -l       # ~146 namespaces
oc get agenticsessions -A | wc -l  # ~444 sessions
oc get pvc -A | grep Pending | wc -l  # ~103 pending PVCs
```

### After Cleanup (Tier 1 + Tier 2)

```bash
oc top nodes                    # 60-80% CPU utilization
oc get namespaces | wc -l       # ~50-70 namespaces
oc get agenticsessions -A | wc -l  # ~150-200 sessions
oc get pvc -A | grep Pending | wc -l  # 0 pending PVCs
```

### Resource Recovery

- **Storage**: 515+ GB (103 orphaned PVCs + namespace PVCs)
- **CPU**: 700-1000m (10-15% capacity restoration)
- **Namespaces**: 146 → 50-70 (remove 70-90 abandoned projects)
- **Sessions**: 444 → 150-200

## Verification Commands

### Pre-Cleanup Verification

```bash
# Verify cluster context
oc whoami --show-server

# Check current state
oc top nodes
oc get namespaces | wc -l
oc get agenticsessions -A | wc -l
oc get pvc -A | grep Pending | wc -l
```

### Post-Cleanup Verification

```bash
# Node CPU should drop from 97-98% to 60-80%
oc top nodes

# Session count should reduce from 444 to ~150-200
oc get agenticsessions -A | wc -l

# No Pending PVCs remaining
oc get pvc -A | grep Pending | wc -l

# No FailedScheduling events
oc get events -A --sort-by='.lastTimestamp' | grep -i "Insufficient cpu" | tail -20

# All remaining PVCs should be Bound
oc get pvc -A -o json | jq '.items[] | select(.status.phase!="Bound") | "\(.metadata.namespace)/\(.metadata.name): \(.status.phase)"'
```

## Troubleshooting

### Script Fails to Connect

```bash
# Verify cluster login
oc whoami --show-server

# Should show: https://api.vteam-uat.0ksl.p3.openshiftapps.com:443
```

### Namespace Still Exists After Deletion

Namespaces can take time to fully delete. Check:

```bash
# Check namespace status
oc get namespace asdfasdfasdf

# If stuck in "Terminating", check for finalizers
oc get namespace asdfasdfasdf -o json | jq '.metadata.finalizers'

# Force remove finalizers (DANGEROUS - only if stuck)
oc patch namespace asdfasdfasdf -p '{"metadata":{"finalizers":[]}}' --type=merge
```

### PersistentVolumes Not Deleted

PVs may have `persistentVolumeReclaimPolicy: Retain`:

```bash
# Check PV reclaim policy
oc get pv pv-12345 -o jsonpath='{.spec.persistentVolumeReclaimPolicy}'

# Manually delete retained PVs
oc delete pv pv-12345
```

### Backup Directory Full

```bash
# Clean old backups (keep last 7 days)
find ./namespace-backups-* -type f -mtime +7 -delete
```

## Log Files

All operations are logged to timestamped files:

```bash
# View latest log
tail -f cleanup-*.log

# Search logs for errors
grep ERROR cleanup-*.log

# Find all cleanup logs
ls -lth cleanup-*.log
```

## Risk Mitigation

### Before ANY Deletion

1. ✅ Verify cluster context: `oc whoami --show-server`
2. ✅ Review namespace details: `./cleanup-namespaces.sh --delete-namespace asdfasdfasdf` (dry-run)
3. ✅ Check for running workloads
4. ✅ Verify age and ownership
5. ✅ Coordinate with namespace owners if needed

### Rollback Plan

- **Deleted namespaces**: Can be restored from backup YAML in `./namespace-backups-*/`
- **Deleted PVs**: Cannot be recovered (data is gone)
- **Deleted sessions**: Cannot be recovered (transcripts should be exported first if needed)

### Recovery from Backup

```bash
# List available backups
ls -lh namespace-backups-*/

# Restore namespace from backup
oc apply -f namespace-backups-20260203/asdfasdfasdf-20260203-102005.yaml
```

## Best Practices

1. **Always dry-run first**: Review output before executing
2. **Start small**: Delete 1-2 namespaces, verify success, then continue
3. **Check backups**: Verify backup files created before deletion
4. **Monitor cluster**: Watch CPU and storage metrics after cleanup
5. **Coordinate with teams**: Notify namespace owners before deleting (if possible)
6. **Incremental approach**: Start with >90d threshold, gradually reduce
7. **Keep logs**: Archive cleanup logs for audit trail

## Success Criteria

Cleanup is successful when:

- ✅ CPU request utilization: <80% on both nodes
- ✅ New sessions can provision without errors
- ✅ No Pending PVCs remain
- ✅ Pod scheduling errors eliminated
- ✅ Storage capacity available for new workloads
- ✅ Namespace count reduced to manageable level (~50-70)

## Next Steps

After successful cleanup:

1. **Implement auto-cleanup policies** (see main plan document)
2. **Set up resource quotas** to prevent recurrence
3. **Schedule monthly hygiene runs**
4. **Configure monitoring and alerting**
5. **Document namespace lifecycle management process**

## Support

For questions or issues:

- Check log files: `cleanup-*.log`
- Review backup manifests: `namespace-backups-*/`
- Contact: Jeremy Eder (@jeremyeder)

---

**Version**: 1.0.0
**Last Updated**: 2026-02-03
**Author**: Jeremy Eder
**Cluster**: vteam-uat (https://api.vteam-uat.0ksl.p3.openshiftapps.com:443)
