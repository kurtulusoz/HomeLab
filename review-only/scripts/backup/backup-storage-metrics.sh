#!/bin/bash
# REVIEW ONLY: deployment is intentionally blocked.
printf "%s\n" "Review-only source: do not execute" >&2
exit 78
# HomeLab Backup Storage Metrics V1.0

set -euo pipefail
umask 077

export LC_ALL=C

BASE="/mnt/homelab/backups/contabo"
METRICS="/var/lib/node_exporter/textfile_collector"

[[ "$(hostname -s)" == "homelab-node" ]]
[[ "$(id -u)" == "0" ]]

mountpoint -q /mnt/homelab
mountpoint -q "$BASE/staging"

[[ "${RESTIC_REPOSITORY:-}" == "$BASE/repository" ]]

echo "=== COLLECTING BACKUP STORAGE METRICS ==="

SNAPSHOTS=$(
    /usr/bin/restic snapshots --json < /dev/null |
        python3 -c '
import json,sys
data = json.load(sys.stdin)
assert isinstance(data, list)
print(len(data))
'
)

REPOSITORY_SIZE=$(
    du -s -B1 "$BASE/repository" | awk '{print $1}'
)

read -r STAGING_SIZE STAGING_USED STAGING_AVAILABLE < <(
    df -B1 --output=size,used,avail "$BASE/staging" |
        tail -n 1
)

read -r DISK_SIZE DISK_USED DISK_AVAILABLE < <(
    df -B1 --output=size,used,avail /mnt/homelab |
        tail -n 1
)

for VALUE in \
    "$SNAPSHOTS" \
    "$REPOSITORY_SIZE" \
    "$STAGING_SIZE" \
    "$STAGING_USED" \
    "$STAGING_AVAILABLE" \
    "$DISK_SIZE" \
    "$DISK_USED" \
    "$DISK_AVAILABLE"
do
    [[ "$VALUE" =~ ^[0-9]+$ ]]
done

TEMP=$(mktemp "$METRICS/.storage.XXXXXX")

trap 'rm -f -- "$TEMP"' EXIT

cat > "$TEMP" <<METRIC
homelab_backup_snapshot_count $SNAPSHOTS
homelab_backup_repository_size_bytes $REPOSITORY_SIZE
homelab_backup_staging_size_bytes $STAGING_SIZE
homelab_backup_staging_used_bytes $STAGING_USED
homelab_backup_staging_available_bytes $STAGING_AVAILABLE
homelab_backup_disk_size_bytes $DISK_SIZE
homelab_backup_disk_used_bytes $DISK_USED
homelab_backup_disk_available_bytes $DISK_AVAILABLE
homelab_backup_storage_last_collection_timestamp_seconds $(date +%s)
METRIC

chmod 644 "$TEMP"

mv -T "$TEMP" "$METRICS/homelab_backup_storage.prom"

cat "$METRICS/homelab_backup_storage.prom"

echo "=== BACKUP STORAGE METRICS: SUCCESS ==="
