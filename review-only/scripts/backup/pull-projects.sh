#!/bin/bash
# REVIEW ONLY: deployment is intentionally blocked.
printf "%s\n" "Review-only source: do not execute" >&2
exit 78

# HomeLab Project Files Pull V1.0

set -euo pipefail
umask 077

export LC_ALL=C

[[ "$(hostname -s)" == "homelab-node" ]]
[[ "$(id -u)" == "0" ]]

BASE="/mnt/homelab/backups/contabo"
STAGING="$BASE/staging"
DEST="$STAGING/files"
KEY_DIR="/etc/homelab/keys/contabo-ssh"
EXCLUDES="$BASE/config/rsync-excludes.txt"

REMOTE="homelab-backup@203.0.113.10"

MAX_DELETE=500
MIN_FILES=300000
MIN_FREE_KIB=10485760
MAX_TRANSFER_SECONDS=21600

START_EPOCH=$(date +%s)
STAMP=$(date -u +%Y%m%dT%H%M%SZ)

echo "=== PROJECT FILES BACKUP STARTED ==="

date -Is

echo "=== STORAGE PREFLIGHT ==="

mountpoint -q /mnt/homelab
mountpoint -q "$STAGING"

SOURCE=$(findmnt -n -o SOURCE --mountpoint "$STAGING")

[[ "$(realpath "$SOURCE")" == \
   "$(realpath /dev/mapper/contabo_staging)" ]]

[[ "$(blkid -s UUID -o value "$SOURCE")" == \
   "00000000-0000-4000-8000-000000000001" ]]

[[ -d "$DEST" && ! -L "$DEST" ]]
[[ -f "$EXCLUDES" && ! -L "$EXCLUDES" ]]

[[ "${RESTIC_REPOSITORY:-}" == "$BASE/repository" ]]

[[ "${RESTIC_PASSWORD_FILE:-}" == \
   "/etc/homelab/keys/contabo-restic.password" ]]

FREE_KIB=$(df -Pk "$STAGING" | awk 'NR == 2 {print $4}')

[[ "$FREE_KIB" =~ ^[0-9]+$ ]]

(( FREE_KIB >= MIN_FREE_KIB )) || {
    echo "ERROR: Insufficient staging space."
    exit 1
}

echo "Available staging space: $FREE_KIB KiB"

echo "=== RESTIC REPOSITORY PREFLIGHT ==="

restic snapshots \
    --host contabo \
    --tag project-files \
    --compact

SSH_CMD="ssh -p 4022 \
-i $KEY_DIR/project.key \
-o IdentitiesOnly=yes \
-o BatchMode=yes \
-o StrictHostKeyChecking=yes \
-o UserKnownHostsFile=$KEY_DIR/known_hosts \
-o GlobalKnownHostsFile=/dev/null \
-o ConnectTimeout=15 \
-o ServerAliveInterval=30 \
-o ServerAliveCountMax=3"

DRY_LOG="$BASE/logs/project-dry-run-$STAMP.log"
SYNC_LOG="$BASE/logs/project-sync-$STAMP.log"
RESTIC_LOG="$BASE/logs/project-restic-$STAMP.json"

RSYNC_ARGS=(
    -aH
    --numeric-ids
    --delete-delay
    --delete-excluded
    --itemize-changes
    --stats
    --timeout=120
    --bwlimit=5000
    "--exclude-from=$EXCLUDES"
    -e "$SSH_CMD"
)

echo "=== AUTOMATIC RSYNC DRY-RUN ==="

timeout 1800s rsync \
    "${RSYNC_ARGS[@]}" \
    --dry-run \
    "$REMOTE:." \
    "$DEST/" \
    > "$DRY_LOG" 2>&1 || {
        RC=$?
        tail -n 60 "$DRY_LOG"
        exit "$RC"
    }

echo "=== DRY-RUN SAFETY VALIDATION ==="

python3 - "$DRY_LOG" "$MAX_DELETE" "$MIN_FILES" "$FREE_KIB" "$MIN_FREE_KIB" <<'PY'
import re
import sys
from pathlib import Path

text = Path(sys.argv[1]).read_text(
    errors="replace"
)

max_delete = int(sys.argv[2])
min_files = int(sys.argv[3])
free_kib = int(sys.argv[4])
reserve_kib = int(sys.argv[5])

def metric(name):
    match = re.search(
        r"^" + re.escape(name) + r":\s*([\d,]+)",
        text,
        re.MULTILINE
    )

    if not match:
        sys.exit("ERROR: Missing rsync metric: " + name)

    return int(match.group(1).replace(",", ""))

files = metric("Number of files")
deletions = metric("Number of deleted files")
transfers = metric("Number of regular files transferred")
transfer_bytes = metric("Total transferred file size")

print("Source entries:", files)
print("Planned deletions:", deletions)
print("Files to transfer:", transfers)
print("Transfer bytes:", transfer_bytes)

if files < min_files:
    sys.exit("ERROR: Unexpectedly small source inventory")

if deletions > max_delete:
    sys.exit("ERROR: Maximum deletion limit exceeded")

if transfer_bytes > (free_kib - reserve_kib) * 1024:
    sys.exit("ERROR: Insufficient transfer capacity")

print("DRY-RUN SAFETY CHECK: OK")
PY

echo "=== PLANNED DELETIONS ==="

awk '/^\*deleting/ && ++n <= 50' "$DRY_LOG"

echo "=== INCREMENTAL PROJECT SYNCHRONIZATION ==="

timeout "$MAX_TRANSFER_SECONDS" rsync \
    "${RSYNC_ARGS[@]}" \
    --max-delete="$MAX_DELETE" \
    --partial \
    "$REMOTE:." \
    "$DEST/" \
    > "$SYNC_LOG" 2>&1 || {
        RC=$?

        echo "ERROR: Rsync failed with status $RC"

        echo "=== RSYNC ERROR DETAILS ==="

        grep -Ei 'rsync:|rsync error|rsync warning|permission denied|failed|vanished|operation not permitted|read error|write error|no such file|input/output error' \
            "$SYNC_LOG" || true

        echo "=== RSYNC FINAL STATISTICS ==="

        tail -n 60 "$SYNC_LOG"

        exit "$RC"
    }

echo "=== RSYNC STATISTICS ==="

tail -n 25 "$SYNC_LOG"

echo "=== POST-SYNC STORAGE VERIFICATION ==="

mountpoint -q "$STAGING"

df -h "$STAGING"

echo "=== CREATING RESTIC SNAPSHOT ==="

restic backup \
    --host contabo \
    --tag weekly \
    --tag project-files \
    --json \
    "$DEST" | tee "$RESTIC_LOG"

SNAPSHOT=$(python3 - "$RESTIC_LOG" <<'PY'
import json
import sys

snapshot = ""

with open(sys.argv[1]) as f:
    for line in f:
        item = json.loads(line)

        if item.get("message_type") == "summary":
            snapshot = item.get("snapshot_id", "")

if not snapshot:
    sys.exit("ERROR: Snapshot ID not found")

print(snapshot)
PY
)

[[ "$SNAPSHOT" =~ ^[a-f0-9]{8,64}$ ]]

echo "=== SNAPSHOT VERIFICATION ==="

restic snapshots "$SNAPSHOT"

echo "=== PROJECT FILES BACKUP COMPLETED ==="

echo "Backup result: CREATED"
echo "Restic snapshot: $SNAPSHOT"
echo "Duration: $(($(date +%s) - START_EPOCH)) seconds"

echo "Dry-run log: $DRY_LOG"
echo "Rsync log: $SYNC_LOG"
echo "Restic log: $RESTIC_LOG"

date -Is
