#!/bin/bash
# REVIEW ONLY: deployment is intentionally blocked.
printf "%s\n" "Review-only source: do not execute" >&2
exit 78

# HomeLab Image Registry Backup V1.0

set -euo pipefail
umask 077

BASE="/mnt/homelab/backups/contabo"
REGISTRY="$BASE/config/image-backup-registry.json"

[[ "$(hostname -s)" == "homelab-node" ]]
[[ "$(id -u)" == "0" ]]

mountpoint -q "$BASE/staging"

[[ "${RESTIC_REPOSITORY:-}" == "$BASE/repository" ]]

[[ -f "$REGISTRY" && ! -L "$REGISTRY" ]]

[[ "$(stat -c '%u:%a' "$REGISTRY")" == "0:600" ]]

echo "=== IMAGE REGISTRY BACKUP STARTED ==="

START_EPOCH=$(date +%s)

echo "=== REGISTRY STRUCTURE VALIDATION ==="

python3 - "$REGISTRY" <<'PY'
import json
import sys
import re

with open(sys.argv[1]) as f:
    registry = json.load(f)

assert registry["registry_version"] == 1
assert registry["source_host"] == "vps-node.example"
assert registry["restic_host"] == "contabo"

images = registry["images"]

assert isinstance(images, dict)
assert len(images) > 0

for image_id, item in images.items():

    assert re.fullmatch(
        r"sha256:[a-f0-9]{64}", image_id
    )

    assert item["image_id"] == image_id

    assert re.fullmatch(
        r"[a-f0-9]{64}", item["snapshot_id"]
    )

    assert re.fullmatch(
        r"[a-f0-9]{64}", item["archive_sha256"]
    )

print("Registered images:", len(images))
print("REGISTRY STRUCTURE: OK")
PY

CHECKSUM=$(sha256sum "$REGISTRY" | awk '{print $1}')

[[ "$CHECKSUM" =~ ^[a-f0-9]{64}$ ]]

TAG="sha256-$CHECKSUM"

echo "Registry SHA256: $CHECKSUM"

echo "=== EXISTING REGISTRY SNAPSHOT CHECK ==="

EXISTING=$(restic snapshots \
    --host homelab \
    --tag "backup-infrastructure,image-registry,$TAG" \
    --json |
    python3 -c '
import json
import sys

items = json.load(sys.stdin)
path = sys.argv[1]
tag = sys.argv[2]

valid = [
    item for item in items
    if item["hostname"] == "homelab"
    and item["paths"] == [path]
    and {
        "backup-infrastructure",
        "image-registry",
        tag
    }.issubset(set(item.get("tags") or []))
]

if valid:
    valid.sort(key=lambda x: x["time"])
    print(valid[-1]["id"])
' "$REGISTRY" "$TAG")

if [[ -n "$EXISTING" ]]; then

    echo "Existing snapshot: $EXISTING"

    restic dump "$EXISTING" "$REGISTRY" |
        cmp - "$REGISTRY"

    echo "REGISTRY CONTENT: IDENTICAL"
    echo "Backup result: ALREADY_BACKED_UP"

    exit 0
fi

echo "=== CREATING REGISTRY SNAPSHOT ==="

SNAPSHOT=$(restic backup \
    --host homelab \
    --tag backup-infrastructure \
    --tag image-registry \
    --tag "$TAG" \
    --json \
    "$REGISTRY" |
    python3 -c '
import json
import sys

summaries = []

for line in sys.stdin:
    item = json.loads(line)

    if item.get("message_type") == "summary":
        summaries.append(item)

assert len(summaries) == 1

print(summaries[0]["snapshot_id"])
')

[[ "$SNAPSHOT" =~ ^[a-f0-9]{8,64}$ ]]

echo "Snapshot: $SNAPSHOT"

echo "=== SNAPSHOT METADATA VERIFICATION ==="

restic snapshots "$SNAPSHOT" --json |
    python3 -c '
import json
import sys

items = json.load(sys.stdin)

assert len(items) == 1

item = items[0]

assert item["hostname"] == "homelab"
assert item["paths"] == [sys.argv[1]]

assert {
    "backup-infrastructure",
    "image-registry",
    sys.argv[2]
}.issubset(set(item.get("tags") or []))

print("Full snapshot ID:", item["id"])
print("SNAPSHOT METADATA: OK")
' "$REGISTRY" "$TAG"

echo "=== RESTIC REGISTRY CONTENT VERIFICATION ==="

restic dump "$SNAPSHOT" "$REGISTRY" |
    cmp - "$REGISTRY"

echo "REGISTRY CONTENT: IDENTICAL"

echo "=== REGISTRY BACKUP COMPLETED ==="

echo "Backup result: CREATED"
echo "Snapshot: $SNAPSHOT"
echo "Duration: $(($(date +%s) - START_EPOCH)) seconds"

date -Is
