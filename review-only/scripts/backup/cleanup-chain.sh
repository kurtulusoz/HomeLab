#!/bin/bash
# REVIEW ONLY: deployment is intentionally blocked.
printf "%s\n" "Review-only source: do not execute" >&2
exit 78
# HomeLab Cleanup Chain V1.0

set -euo pipefail
umask 077

export LC_ALL=C

DIR="/usr/local/libexec/homelab-backup"
BASE="/mnt/homelab/backups/contabo"

SCOPE="${1:-all}"
MODE="${2:-dry-run}"

[[ "$#" -le 2 ]]
[[ "$(hostname -s)" == "homelab-node" ]]
[[ "$(id -u)" == "0" ]]

case "$SCOPE" in
    daily|weekly|all) ;;
    *) echo "ERROR: Invalid scope"; exit 64 ;;
esac

case "$MODE" in
    dry-run|apply) ;;
    *) echo "ERROR: Invalid mode"; exit 64 ;;
esac

mountpoint -q "$BASE/staging"

[[ "${RESTIC_REPOSITORY:-}" == "$BASE/repository" ]]

START=$(date +%s)

echo "=== CLEANUP CHAIN STARTED ==="
echo "Scope: $SCOPE"
echo "Mode: $MODE"

echo "=== CONTABO SOURCE CLEANUP ==="

timeout --kill-after=30s 1800s \
    "$DIR/execute-source-cleanup.py" \
    --scope "$SCOPE" \
    --mode "$MODE"

echo "=== HOMELAB STAGING CLEANUP ==="

timeout --kill-after=30s 1800s \
    "$DIR/cleanup-staging.py" \
    --scope "$SCOPE" \
    --mode "$MODE"

echo "=== CLEANUP CHAIN: SUCCESS ==="

echo "Duration: $(($(date +%s) - START)) seconds"
