#!/bin/bash
# REVIEW ONLY: deployment is intentionally blocked.
printf "%s\n" "Review-only source: do not execute" >&2
exit 78
# HomeLab Systemd Backup Metrics Adapter V1.0

set -euo pipefail
umask 077

export LC_ALL=C

DIR="/usr/local/libexec/homelab-backup"
STATE="/run/homelab-backup-metrics"

ACTION="${1:-}"
TASK="${2:-}"

case "$TASK" in
    daily|weekly|integrity_standard|integrity_full|test)
        ;;
    *)
        echo "ERROR: Invalid metrics task"
        exit 64
        ;;
esac

install -d -m 0700 "$STATE"

START_FILE="$STATE/$TASK.start"

case "$ACTION" in
    start)
        date +%s > "$START_FILE"
        ;;

    finish)
        NOW=$(date +%s)
        DURATION=0

        if [[ -f "$START_FILE" ]]; then
            START=$(cat "$START_FILE")

            if [[ "$START" =~ ^[0-9]+$ ]] &&
               (( NOW >= START )); then
                DURATION=$((NOW - START))
            fi
        fi

        RESULT="${SERVICE_RESULT:-unknown}"

        if [[ "$RESULT" == "success" ]]; then
            CODE=0

        elif [[ "${EXIT_CODE:-}" == "exited" ]] &&
             [[ "${EXIT_STATUS:-}" =~ ^[0-9]+$ ]] &&
             (( EXIT_STATUS > 0 && EXIT_STATUS <= 255 )); then
            CODE="$EXIT_STATUS"

        elif [[ "$RESULT" == "timeout" ]]; then
            CODE=124

        else
            CODE=1
        fi

        echo "Task: $TASK"
        echo "Service result: $RESULT"
        echo "Exit code: $CODE"
        echo "Duration: $DURATION seconds"

        "$DIR/backup-metrics.py" \
            "$TASK" "$CODE" "$DURATION"

        rm -f -- "$START_FILE"

        ;;

    *)
        echo "ERROR: Invalid action"
        exit 64
        ;;
esac
