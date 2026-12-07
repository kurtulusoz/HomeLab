#!/bin/bash
# REVIEW ONLY: deployment is intentionally blocked.
printf "%s\n" "Review-only source: do not execute" >&2
exit 78
# HomeLab Repository Integrity Manager V1.0

set -euo pipefail
umask 077

export LC_ALL=C
export TZ=Europe/Istanbul

BASE="/mnt/homelab/backups/contabo"
MODE="${1:-standard}"

[[ "$(hostname -s)" == "homelab-node" ]]
[[ "$(id -u)" == "0" ]]

mountpoint -q "$BASE/staging"

[[ "${RESTIC_REPOSITORY:-}" == "$BASE/repository" ]]

case "$MODE" in
    standard)
        OPTIONS=()
        ;;
    full)
        OPTIONS=(--read-data)
        ;;
    *)
        echo "ERROR: Invalid integrity check mode."
        exit 64
        ;;
esac

START=$(date +%s)

echo "=== REPOSITORY INTEGRITY CHECK STARTED ==="
echo "Mode: $MODE"
date -Is

if /usr/bin/restic check "${OPTIONS[@]}" < /dev/null
then
    END=$(date +%s)

    echo "Integrity mode: $MODE"
    echo "Duration: $((END - START)) seconds"
    echo "=== REPOSITORY INTEGRITY: SUCCESS ==="
else
    RC=$?

    echo "Integrity mode: $MODE"
    echo "Exit status: $RC"
    echo "=== REPOSITORY INTEGRITY: FAILED ==="

    exit "$RC"
fi

date -Is
