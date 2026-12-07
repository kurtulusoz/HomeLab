#!/bin/bash
# REVIEW ONLY: deployment is intentionally blocked.
printf "%s\n" "Review-only source: do not execute" >&2
exit 78

# HomeLab Database Pull V1.1

set -euo pipefail
umask 077

export LC_ALL=C

[[ "$(hostname -s)" == "homelab-node" ]]
[[ "$(id -u)" == "0" ]]

BASE="/mnt/homelab/backups/contabo"
STAGING="$BASE/staging"
DEST="$STAGING/databases"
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


echo "=== DATABASE PULL STARTED ==="
date -Is

echo "=== ENCRYPTED STAGING VERIFICATION ==="

mountpoint -q "$STAGING"

SOURCE=$(findmnt -n -o SOURCE --mountpoint "$STAGING")

[[ "$(realpath "$SOURCE")" == \
   "$(realpath /dev/mapper/contabo_staging)" ]]

[[ "$(blkid -s UUID -o value "$SOURCE")" == \
   "00000000-0000-4000-8000-000000000001" ]]

[[ -n "${RESTIC_REPOSITORY:-}" ]]
[[ -n "${RESTIC_PASSWORD_FILE:-}" ]]

[[ "$RESTIC_REPOSITORY" == "$BASE/repository" ]]

install -d -m 700 "$DEST"

SSH_CMD="ssh -p 4022 \
-i $KEY_DIR/database.key \
-o IdentitiesOnly=yes \
-o BatchMode=yes \
-o StrictHostKeyChecking=yes \
-o UserKnownHostsFile=$KEY_DIR/known_hosts \
-o GlobalKnownHostsFile=/dev/null \
-o ConnectTimeout=15 \
-o ServerAliveInterval=30 \
-o ServerAliveCountMax=3"

echo "=== DISCOVERING REMOTE DATABASE BACKUPS ==="

LISTING=$(timeout 90s rsync \
    --list-only \
    --timeout=60 \
    -e "$SSH_CMD" \
    "$REMOTE:.")

LATEST=$(printf '%s\n' "$LISTING" |
    awk '$1 ~ /^d/ {print $NF}' |
    grep -E '^[0-9]{8}T[0-9]{6}Z$' |
    sort |
    tail -n 1)

[[ "$LATEST" =~ ^[0-9]{8}T[0-9]{6}Z$ ]]

echo "Latest remote backup: $LATEST"

BACKUP_EPOCH=$(date -u -d \
    "${LATEST:0:4}-${LATEST:4:2}-${LATEST:6:2} ${LATEST:9:2}:${LATEST:11:2}:${LATEST:13:2}" \
    +%s)

AGE=$(( $(date +%s) - BACKUP_EPOCH ))

echo "Remote backup age: $AGE seconds"

source_timestamp_allowed "$BACKUP_EPOCH" || {
    echo "ERROR: Backup timestamp is outside the allowed range."
    echo "Rejected source backup: $LATEST"
    exit 75
}

echo "SOURCE FRESHNESS: OK"


echo "=== EXISTING SNAPSHOT CHECK ==="

FINAL="$DEST/$LATEST"

EXISTING=$(restic snapshots \
    --host contabo \
    --tag "daily,databases,source-$LATEST" \
    --json)

EXISTING_ID=$(printf '%s\n' "$EXISTING" |
    python3 -c '
import json
import sys

snapshots = json.load(sys.stdin)
source = sys.argv[1]
path = sys.argv[2]

matches = [
    item for item in snapshots
    if item.get("hostname") == "contabo"
    and {"daily", "databases", "source-" + source}.issubset(
        set(item.get("tags") or [])
    )
    and item.get("paths") == [path]
]

if matches:
    latest = max(matches, key=lambda item: item["time"])
    print(latest["id"])
' "$LATEST" "$FINAL")

if [[ -n "$EXISTING_ID" ]]; then

    [[ "$EXISTING_ID" =~ ^[a-f0-9]{64}$ ]]

    restic snapshots "$EXISTING_ID"

    echo "=== DATABASE BACKUP ALREADY EXISTS ==="
    echo "Source backup: $LATEST"
    echo "Restic snapshot: $EXISTING_ID"
    echo "Backup result: ALREADY_BACKED_UP"

    exit 0
fi

echo "No matching snapshot found."

WORK=$(mktemp -d "$DEST/.partial-${LATEST}.XXXXXX")

trap 'rm -rf -- "$WORK"' EXIT

echo "=== DOWNLOADING DATABASE BACKUP ==="

timeout 1800s rsync \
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

test -s "$WORK/backup-manifest.txt"
test -s "$WORK/SHA256SUMS"

grep -Fxq 'backup_type=databases' \
    "$WORK/backup-manifest.txt"

grep -Fxq 'hostname=vps-node.example' \
    "$WORK/backup-manifest.txt"

grep -Fxq "timestamp_utc=$LATEST" \
    "$WORK/backup-manifest.txt"

grep -Fxq 'backup_version=2.2' \
    "$WORK/backup-manifest.txt"

cat "$WORK/backup-manifest.txt"

echo "=== CHECKSUM VERIFICATION ==="

(
    cd "$WORK"
    sha256sum --strict -c SHA256SUMS
)

echo "=== DATABASE COVERAGE VALIDATION ==="

python3 - "$WORK" <<'PY'
import sys
import json
from pathlib import Path

root = Path(sys.argv[1])

items = json.loads(
    (root / "database-discovery.json").read_text()
)

counts = {"mariadb": 0, "postgresql": 0}

for engine in counts:
    listing = root / f"{engine}-containers.list"

    names = listing.read_text().splitlines()

    if not names:
        sys.exit(f"ERROR: Empty {engine} container list")

    for name in names:
        directory = root / name

        if not directory.is_dir():
            sys.exit(f"ERROR: Missing backup directory: {name}")

        matches = [
            item for item in items
            if item["container"] == name
            and item["engine"] == engine
            and item["status"] == "running"
            and item["support"] == "SUPPORTED"
        ]

        if len(matches) != 1:
            sys.exit(f"ERROR: Discovery mismatch: {name}")

        if engine == "mariadb":
            required = [
                "database.sql.gz",
                "users.sql.gz",
                "user-databases.list"
            ]

        else:
            databases = (
                directory / "databases.list"
            ).read_text().splitlines()

            if not databases:
                sys.exit("ERROR: Empty PostgreSQL database list")

            required = [
                "globals.sql.gz",
                "databases.list",
                *[f"{db}.dump" for db in databases]
            ]

        for filename in required:
            file = directory / filename

            if not file.is_file() or file.stat().st_size == 0:
                sys.exit(f"ERROR: Missing backup file: {file}")

        counts[engine] += 1

        print(f"VERIFIED: {engine} - {name}")

print("MariaDB containers:", counts["mariadb"])
print("PostgreSQL containers:", counts["postgresql"])
print("DATABASE COVERAGE: OK")
PY

echo "=== GZIP INTEGRITY CHECK ==="

find "$WORK" -type f -name '*.gz' -print0 |
    xargs -0 -r gzip -t

echo "GZIP: OK"

FINAL="$DEST/$LATEST"

if [[ -e "$FINAL" || -L "$FINAL" ]]; then

    echo "=== EXISTING LOCAL BACKUP VERIFICATION ==="

    [[ -d "$FINAL" && ! -L "$FINAL" ]]

    if ! diff -qr "$WORK" "$FINAL"; then
        echo "ERROR: Existing local backup differs from source."
        exit 1
    fi

    (
        cd "$FINAL"
        sha256sum --strict -c SHA256SUMS
    )

    echo "Existing local backup: VERIFIED"

    rm -rf -- "$WORK"

else

    mv -T "$WORK" "$FINAL"

fi

trap - EXIT

echo "=== CREATING RESTIC SNAPSHOT ==="

RESTIC_LOG="$FINAL.restic-result.json"

restic backup \
    --host contabo \
    --tag daily \
    --tag databases \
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
    sys.exit("ERROR: Restic snapshot ID not found")

print(snapshot)
PY
)

[[ "$SNAPSHOT" =~ ^[a-f0-9]{8,64}$ ]]

echo "=== SNAPSHOT VERIFICATION ==="

restic snapshots "$SNAPSHOT"

echo "=== DATABASE BACKUP COMPLETED ==="
echo "Backup result: CREATED"

echo "Source backup: $LATEST"
echo "Restic snapshot: $SNAPSHOT"
echo "Duration: $(($(date +%s) - START_EPOCH)) seconds"

du -sh "$FINAL"

date -Is
