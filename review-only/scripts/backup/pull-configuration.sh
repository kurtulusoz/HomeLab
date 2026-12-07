#!/bin/bash
# REVIEW ONLY: deployment is intentionally blocked.
printf "%s\n" "Review-only source: do not execute" >&2
exit 78

# HomeLab Configuration Pull V1.0

set -euo pipefail
umask 077

export LC_ALL=C

[[ "$(hostname -s)" == "homelab-node" ]]
[[ "$(id -u)" == "0" ]]
[[ "$#" == "1" ]]

TYPE="$1"

case "$TYPE" in
    ssl)
        REQUIRED_FILES=(
            ssl-certificates.tar.gz
            ssl-paths.txt
            ssl-archive-contents.txt
        )
        ;;
    system)
        REQUIRED_FILES=(
            system-configuration.tar.gz
            system-inventory.tar.gz
            system-paths.txt
            system-archive-contents.txt
        )
        ;;
    *)
        echo "ERROR: Unsupported backup type: $TYPE"
        exit 1
        ;;
esac

BASE="/mnt/homelab/backups/contabo"
STAGING="$BASE/staging"
DEST="$STAGING/configuration/$TYPE"
KEY_DIR="/etc/homelab/keys/contabo-ssh"

REMOTE="homelab-backup@203.0.113.10"

MAX_AGE_SECONDS=86400
START_EPOCH=$(date +%s)

# Scheduled backup freshness window.
MIN_SOURCE_EPOCH="${BACKUP_MIN_SOURCE_EPOCH:-0}"
MAX_SOURCE_EPOCH="${BACKUP_MAX_SOURCE_EPOCH:-0}"

if [[ ! "$MIN_SOURCE_EPOCH" =~ ^(0|[1-9][0-9]{0,11})$ ]] ||
   [[ ! "$MAX_SOURCE_EPOCH" =~ ^(0|[1-9][0-9]{0,11})$ ]]; then
    echo "ERROR: Invalid source freshness parameters."
    exit 64
fi

if (( MIN_SOURCE_EPOCH != 0 || MAX_SOURCE_EPOCH != 0 )); then

    if (( MIN_SOURCE_EPOCH <= 0 ||
          MAX_SOURCE_EPOCH < MIN_SOURCE_EPOCH )); then
        echo "ERROR: Invalid source freshness window."
        exit 64
    fi

    echo "=== SCHEDULED BACKUP FRESHNESS WINDOW ==="

    date -u -d "@$MIN_SOURCE_EPOCH" '+Minimum: %FT%TZ'
    date -u -d "@$MAX_SOURCE_EPOCH" '+Maximum: %FT%TZ'

else
    echo "Backup freshness mode: MANUAL"
fi

source_timestamp_allowed() {

    local epoch="$1"
    local age=$(( $(date +%s) - epoch ))

    if (( age < -300 )); then
        return 1
    fi

    if (( MIN_SOURCE_EPOCH > 0 )); then
        (( epoch >= MIN_SOURCE_EPOCH &&
           epoch <= MAX_SOURCE_EPOCH ))
    else
        (( age <= MAX_AGE_SECONDS ))
    fi
}


echo "=== CONFIGURATION PULL STARTED: $TYPE ==="

mountpoint -q "$STAGING"

SOURCE=$(findmnt -n -o SOURCE --mountpoint "$STAGING")

[[ "$(realpath "$SOURCE")" == \
   "$(realpath /dev/mapper/contabo_staging)" ]]

[[ "$(blkid -s UUID -o value "$SOURCE")" == \
   "00000000-0000-4000-8000-000000000001" ]]

[[ "${RESTIC_REPOSITORY:-}" == "$BASE/repository" ]]

[[ "${RESTIC_PASSWORD_FILE:-}" == \
   "/etc/homelab/keys/contabo-restic.password" ]]

install -d -m 700 "$DEST"

SSH_CMD="ssh -p 4022 \
-i $KEY_DIR/configuration.key \
-o IdentitiesOnly=yes \
-o BatchMode=yes \
-o StrictHostKeyChecking=yes \
-o UserKnownHostsFile=$KEY_DIR/known_hosts \
-o GlobalKnownHostsFile=/dev/null \
-o ConnectTimeout=15 \
-o ServerAliveInterval=30 \
-o ServerAliveCountMax=3"

echo "=== REMOTE CONFIGURATION DISCOVERY ==="

LISTING=$(timeout 90s rsync \
    --list-only \
    --timeout=60 \
    -e "$SSH_CMD" \
    "$REMOTE:.")

CANDIDATES=$(printf '%s\n' "$LISTING" |
    awk '$1 ~ /^d/ {print $NF}' |
    grep -E '^[0-9]{8}T[0-9]{6}Z$' |
    sort -r)

WORK=$(mktemp -d "$DEST/.partial.XXXXXX")

trap 'rm -rf -- "$WORK"' EXIT

LATEST=""

while IFS= read -r STAMP
do
    [[ "$STAMP" =~ ^[0-9]{8}T[0-9]{6}Z$ ]]

    BACKUP_EPOCH=$(date -u -d \
        "${STAMP:0:4}-${STAMP:4:2}-${STAMP:6:2} ${STAMP:9:2}:${STAMP:11:2}:${STAMP:13:2}" \
        +%s)

    AGE=$(( $(date +%s) - BACKUP_EPOCH ))

    if ! source_timestamp_allowed "$BACKUP_EPOCH"; then
        echo "Skipping source outside freshness window: $STAMP"
        continue
    fi

    echo "Checking manifest: $STAMP"

    timeout 90s rsync \
        -tp \
        --chmod=F600 \
        --timeout=60 \
        -e "$SSH_CMD" \
        "$REMOTE:$STAMP/backup-manifest.txt" \
        "$WORK/backup-manifest.txt"

    grep -Fxq 'hostname=vps-node.example' \
        "$WORK/backup-manifest.txt"

    grep -Fxq "timestamp_utc=$STAMP" \
        "$WORK/backup-manifest.txt"

    if grep -Fxq "backup_type=$TYPE" \
        "$WORK/backup-manifest.txt"; then

        LATEST="$STAMP"
        break
    fi

done <<< "$CANDIDATES"

[[ -n "$LATEST" ]] || {
    echo "ERROR: No recent $TYPE backup found."
    exit 1
}

echo "Selected backup: $LATEST"

FINAL="$DEST/$LATEST"

echo "=== EXISTING SNAPSHOT CHECK ==="

EXISTING=$(restic snapshots \
    --host contabo \
    --tag "weekly,configuration,$TYPE,source-$LATEST" \
    --json)

EXISTING_ID=$(printf '%s\n' "$EXISTING" |
    python3 -c '
import json
import sys

items = json.load(sys.stdin)

path, kind, stamp = sys.argv[1:]

tags = {
    "weekly",
    "configuration",
    kind,
    "source-" + stamp
}

matches = [
    item for item in items
    if item.get("hostname") == "contabo"
    and item.get("paths") == [path]
    and tags.issubset(set(item.get("tags") or []))
]

if matches:
    print(max(matches, key=lambda x: x["time"])["id"])
' "$FINAL" "$TYPE" "$LATEST")

if [[ -n "$EXISTING_ID" ]]; then
    [[ "$EXISTING_ID" =~ ^[a-f0-9]{64}$ ]]

    restic snapshots "$EXISTING_ID"

    echo "Backup result: ALREADY_BACKED_UP"
    echo "Restic snapshot: $EXISTING_ID"

    exit 0
fi

echo "=== DOWNLOADING CONFIGURATION BACKUP ==="

timeout 600s rsync \
    -rtp \
    --chmod=D700,F600 \
    --partial \
    --bwlimit=5000 \
    --timeout=120 \
    --stats \
    -e "$SSH_CMD" \
    "$REMOTE:$LATEST/" \
    "$WORK/"

echo "=== MANIFEST VALIDATION ==="

grep -Fxq "backup_type=$TYPE" \
    "$WORK/backup-manifest.txt"

grep -Fxq "timestamp_utc=$LATEST" \
    "$WORK/backup-manifest.txt"

grep -Fxq 'hostname=vps-node.example' \
    "$WORK/backup-manifest.txt"

grep -Fxq 'backup_version=1.0' \
    "$WORK/backup-manifest.txt"

cat "$WORK/backup-manifest.txt"

echo "=== REQUIRED FILE VALIDATION ==="

for FILE in \
    "${REQUIRED_FILES[@]}" \
    backup-manifest.txt \
    SHA256SUMS
do
    [[ -f "$WORK/$FILE" && ! -L "$WORK/$FILE" ]]
    test -s "$WORK/$FILE"

    echo "PRESENT: $FILE"
done

echo "=== CHECKSUM VERIFICATION ==="

python3 - "$WORK" "${REQUIRED_FILES[@]}" <<'PY'
import re
import sys
from pathlib import Path

root = Path(sys.argv[1])
expected = set(sys.argv[2:]) | {"backup-manifest.txt"}

entries = []

for line in (root / "SHA256SUMS").read_text().splitlines():
    match = re.fullmatch(r"[a-f0-9]{64} [ *]([A-Za-z0-9_.-]+)", line)
    if not match:
        sys.exit("ERROR: Invalid checksum entry")
    entries.append(match.group(1))

if len(entries) != len(expected) or set(entries) != expected:
    sys.exit("ERROR: Checksum coverage mismatch")

if set(p.name for p in root.iterdir()) != expected | {"SHA256SUMS"}:
    sys.exit("ERROR: Unexpected backup files")

print("CHECKSUM COVERAGE: OK")
PY

(
    cd "$WORK"
    sha256sum --strict -c SHA256SUMS
)

echo "=== ARCHIVE INTEGRITY VERIFICATION ==="

for FILE in "$WORK"/*.tar.gz
do
    gzip -t "$FILE"
    tar -tzf "$FILE" > /dev/null

    echo "ARCHIVE OK: $(basename "$FILE")"
done

if [[ -e "$FINAL" || -L "$FINAL" ]]; then

    [[ -d "$FINAL" && ! -L "$FINAL" ]]

    echo "=== EXISTING LOCAL BACKUP VERIFICATION ==="

    diff -qr "$WORK" "$FINAL"

    rm -rf -- "$WORK"

else

    mv -T "$WORK" "$FINAL"

fi

trap - EXIT

echo "=== CREATING RESTIC SNAPSHOT ==="

RESTIC_LOG="$FINAL.restic-result.json"

restic backup \
    --host contabo \
    --tag weekly \
    --tag configuration \
    --tag "$TYPE" \
    --tag "source-$LATEST" \
    --json \
    "$FINAL" | tee "$RESTIC_LOG"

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

echo "=== CONFIGURATION BACKUP COMPLETED ==="

echo "Backup type: $TYPE"
echo "Backup result: CREATED"
echo "Source backup: $LATEST"
echo "Restic snapshot: $SNAPSHOT"
echo "Duration: $(($(date +%s) - START_EPOCH)) seconds"

du -sh "$FINAL"

date -Is
