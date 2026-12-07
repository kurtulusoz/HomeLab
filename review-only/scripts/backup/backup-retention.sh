#!/bin/bash
# REVIEW ONLY: deployment is intentionally blocked.
printf "%s\n" "Review-only source: do not execute" >&2
exit 78

# HomeLab Backup Retention Manager V1.0

set -euo pipefail
umask 077

export LC_ALL=C
export TZ=Europe/Istanbul

DIR="/usr/local/libexec/homelab-backup"
BASE="/mnt/homelab/backups/contabo"

MODE="${1:-dry-run}"

[[ "$(hostname -s)" == "homelab-node" ]]
[[ "$(id -u)" == "0" ]]

case "$MODE" in
    dry-run)
        OPTIONS=(--dry-run)
        ;;
    apply)
        OPTIONS=()
        ;;
    *)
        echo "Usage: $0 dry-run|apply"
        exit 64
        ;;
esac

mountpoint -q "$BASE/staging"

[[ "${RESTIC_REPOSITORY:-}" == "$BASE/repository" ]]

START=$(date +%s)

WORK=$(mktemp -d /run/homelab-retention.XXXXXX)

trap 'rm -rf -- "$WORK"' EXIT

echo "=== RETENTION MANAGER STARTED ==="
echo "Mode: $MODE"
date -Is

restic snapshots --json > "$WORK/before.json"

echo "=== GENERATING RETENTION PLANS ==="

plan() {

    local NAME="$1"
    local HOST="$2"
    local TAGS="$3"

    shift 3

    echo "=== RETENTION PLAN: $NAME ==="

    /usr/bin/restic forget \
        --host "$HOST" \
        --tag "$TAGS" \
        --group-by host \
        "$@" \
        --dry-run \
        --json \
        < /dev/null > "$WORK/$NAME.json"
}

plan databases contabo daily,databases \
    --keep-daily 14 \
    --keep-weekly 8 \
    --keep-monthly 12

plan projects contabo weekly,project-files \
    --keep-weekly 8 \
    --keep-monthly 12

plan ssl contabo weekly,configuration,ssl \
    --keep-weekly 8 \
    --keep-monthly 12

plan system contabo weekly,configuration,system \
    --keep-weekly 8 \
    --keep-monthly 12

plan registry homelab backup-infrastructure,image-registry \
    --keep-last 10

plan infrastructure homelab backup-infrastructure,scripts-config \
    --keep-last 10

echo "=== VALIDATING RETENTION PLANS ==="

python3 - "$WORK" <<'PY'
import json
import re
import sys

from pathlib import Path

work = Path(sys.argv[1])

inventory = json.loads(
    (work / "before.json").read_text()
)

inventory = {
    item["id"]: item for item in inventory
}

policies = {
    "databases": ("contabo", {"daily", "databases"}),
    "projects": ("contabo", {"weekly", "project-files"}),
    "ssl": ("contabo", {"weekly", "configuration", "ssl"}),
    "system": ("contabo", {"weekly", "configuration", "system"}),
    "registry": ("homelab", {"backup-infrastructure", "image-registry"}),
    "infrastructure": ("homelab", {"backup-infrastructure", "scripts-config"}),
}

remove_ids = set()
keep_ids = set()

for name, (host, tags) in policies.items():

    raw = (work / f"{name}.json").read_text().strip()

    if not raw:
        raise SystemExit(f"ERROR: Empty retention plan: {name}")

    groups = json.loads(raw)

    if not isinstance(groups, list):
        raise SystemExit(f"ERROR: Invalid retention plan: {name}")

    expected = {
        sid for sid, item in inventory.items()
        if item["hostname"] == host
        and tags.issubset(set(item.get("tags") or []))
    }

    seen = set()
    kept = set()
    removed = set()

    for group in groups:

        for action in ("keep", "remove"):

            for item in group.get(action) or []:

                sid = item["id"]

                if not re.fullmatch(r"[0-9a-f]{64}", sid):
                    raise SystemExit("ERROR: Invalid snapshot ID")

                if sid not in expected:
                    raise SystemExit(
                        f"ERROR: Unexpected snapshot: {sid}"
                    )

                if sid in seen:
                    raise SystemExit(
                        f"ERROR: Duplicate snapshot: {sid}"
                    )

                seen.add(sid)

                if action == "remove":

                    actual_tags = set(
                        inventory[sid].get("tags") or []
                    )

                    if actual_tags.intersection(
                        {"archive", "recovery-keys"}
                    ):
                        raise SystemExit(
                            f"ERROR: Protected snapshot: {sid}"
                        )

                    removed.add(sid)

                else:
                    kept.add(sid)

    if seen != expected:
        raise SystemExit(
            f"ERROR: Incomplete retention plan: {name}"
        )

    if expected and not kept:
        raise SystemExit(
            f"ERROR: No retained snapshots: {name}"
        )

    print(
        f"{name}: keep={len(kept)}, "
        f"remove={len(removed)}"
    )

    keep_ids.update(kept)
    remove_ids.update(removed)

if keep_ids.intersection(remove_ids):
    raise SystemExit("ERROR: Conflicting retention policies")

print("\n=== APPROVED REMOVAL CANDIDATES ===")

for sid in sorted(remove_ids):
    item = inventory[sid]
    print(sid[:8], item["time"], item.get("tags"))

(work / "remove-ids.txt").write_text(
    "".join(sid + "\n" for sid in sorted(remove_ids))
)

print(f"Total snapshots: {len(inventory)}")
print(f"Removal candidates: {len(remove_ids)}")
print("RETENTION PLAN VALIDATION: OK")
PY

mapfile -t REMOVE_IDS < "$WORK/remove-ids.txt"

if [[ "$MODE" == "apply" ]]; then

    if (( ${#REMOVE_IDS[@]} > 0 )); then

        echo "=== APPLYING VALIDATED RETENTION PLAN ==="

        restic forget "${REMOVE_IDS[@]}" < /dev/null

    else
        echo "No snapshots require removal."
    fi

else
    echo "DRY-RUN: No snapshots removed."
fi

echo "=== FINAL SNAPSHOT VERIFICATION ==="

restic snapshots --json > "$WORK/after.json"

python3 - "$WORK" "$MODE" <<'PY'
import json
import sys
from pathlib import Path

work = Path(sys.argv[1])
mode = sys.argv[2]

before = {
    x["id"] for x in json.loads(
        (work / "before.json").read_text()
    )
}

after = {
    x["id"] for x in json.loads(
        (work / "after.json").read_text()
    )
}

removed = set(
    (work / "remove-ids.txt").read_text().splitlines()
)

expected = before if mode == "dry-run" else before - removed

if after != expected:
    raise SystemExit("ERROR: Unexpected snapshot inventory change")

print(f"Snapshots before: {len(before)}")
print(f"Snapshots after: {len(after)}")
print("SNAPSHOT INVENTORY: VERIFIED")
PY

echo "Duration: $(($(date +%s) - START)) seconds"
echo "=== RETENTION MANAGER: SUCCESS ==="
