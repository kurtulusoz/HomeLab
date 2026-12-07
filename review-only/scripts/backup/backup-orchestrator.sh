#!/bin/bash
# REVIEW ONLY: deployment is intentionally blocked.
printf "%s\n" "Review-only source: do not execute" >&2
exit 78

# HomeLab Backup Orchestrator V1.3

set -euo pipefail
umask 077

export LC_ALL=C
export TZ=Europe/Istanbul
export PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin

DIR="/usr/local/libexec/homelab-backup"

MODE="${1:-}"

MAX_ATTEMPTS=5
RETRY_DELAY=120

CLEANUP_MODE=apply

START_EPOCH=$(date +%s)

[[ "$(hostname -s)" == "homelab-node" ]]
[[ "$(id -u)" == "0" ]]

case "$MODE" in
    daily|weekly)
        ;;
    *)
        echo "Usage: $0 daily|weekly"
        exit 64
        ;;
esac

log() {
    printf '[%s] %s\n' "$(date -Is)" "$*"
}

finish() {

    RC=$?

    if (( RC == 0 )); then
        log "BACKUP RESULT: SUCCESS"
    else
        log "BACKUP RESULT: FAILED (exit=$RC)"
    fi

    log "Backup mode: $MODE"
    log "Duration: $(($(date +%s) - START_EPOCH)) seconds"
}

trap finish EXIT

retry() {

    local attempt
    local rc=0

    for ((attempt=1; attempt<=MAX_ATTEMPTS; attempt++))
    do

        log "Attempt $attempt/$MAX_ATTEMPTS: $*"

        if "$@"; then
            log "COMMAND: SUCCESS"
            return 0
        else
            rc=$?
        fi

        log "COMMAND: FAILED (exit=$rc)"

        if (( attempt < MAX_ATTEMPTS )); then
            log "Retry in $RETRY_DELAY seconds"
            sleep "$RETRY_DELAY"
        fi

    done

    return "$rc"
}

run_cleanup() {

    local scope="$1"
    local start
    local duration
    local rc=0

    start=$(date +%s)

    log "Cleanup scope: $scope"
    log "Cleanup mode: $CLEANUP_MODE"

    if "$DIR/staging-manager.sh" \
        "$DIR/cleanup-chain.sh" \
        "$scope" "$CLEANUP_MODE"
    then
        rc=0
    else
        rc=$?
    fi

    duration=$(($(date +%s) - start))

    if [[ "$CLEANUP_MODE" == "apply" ]]; then

        if ! "$DIR/backup-metrics.py" \
            "cleanup_$scope" "$rc" "$duration"
        then
            log "WARNING: Cleanup metric publication failed"
        fi

    else

        log "Dry-run: production metric not updated"

    fi

    log "Cleanup exit code: $rc"
    log "Cleanup duration: $duration seconds"

    return "$rc"
}

echo "=== BACKUP ORCHESTRATOR STARTED ==="

log "Mode: $MODE"

TODAY=$(date +%F)
NOW=$(date +%s)

case "$MODE" in

    daily)

        MIN_EPOCH=$(date -d "$TODAY 03:00:00" +%s)

        if (( NOW < MIN_EPOCH )); then

            DAY=$(date -d "$TODAY yesterday" +%F)

            MIN_EPOCH=$(date -d "$DAY 03:00:00" +%s)

        fi

        MAX_EPOCH=$((MIN_EPOCH + 86400 - 1))

        ;;

    weekly)

        DOW=$(date +%u)

        DAYS_SINCE_SUNDAY=$((DOW % 7))

        DAY=$(date \
            -d "$TODAY $DAYS_SINCE_SUNDAY days ago" \
            +%F)

        MIN_EPOCH=$(date -d "$DAY 03:30:00" +%s)

        if (( NOW < MIN_EPOCH )); then

            DAY=$(date -d "$DAY 7 days ago" +%F)

            MIN_EPOCH=$(date -d "$DAY 03:30:00" +%s)

        fi

        MAX_EPOCH=$((MIN_EPOCH + 604800 - 1))

        ;;

esac

export BACKUP_MIN_SOURCE_EPOCH="$MIN_EPOCH"
export BACKUP_MAX_SOURCE_EPOCH="$MAX_EPOCH"

echo "=== SOURCE FRESHNESS WINDOW ==="

date -d "@$MIN_EPOCH" '+Minimum: %F %T %Z'
date -d "@$MAX_EPOCH" '+Maximum: %F %T %Z'

echo "=== ORCHESTRATION LOCK ==="

exec 8>/run/lock/homelab-backup-orchestrator.lock

flock -n 8 || {
    log "ERROR: Another orchestration is running."
    exit 75
}

case "$MODE" in

    daily)

        echo "=== DAILY DATABASE BACKUP ==="

        retry "$DIR/staging-manager.sh" \
            "$DIR/pull-databases.sh"

        echo "=== DAILY ARCHIVE CLEANUP ==="

        if ! run_cleanup daily; then
            log "WARNING: Daily cleanup failed"
            log "Database backup remains successful"
        fi

        ;;

    weekly)

        echo "=== WEEKLY CONFIGURATION BACKUP ==="

        retry "$DIR/staging-manager.sh" \
            "$DIR/pull-configuration.sh" ssl

        retry "$DIR/staging-manager.sh" \
            "$DIR/pull-configuration.sh" system

        echo "=== WEEKLY PROJECT BACKUP ==="

        "$DIR/staging-manager.sh" \
            "$DIR/pull-projects.sh"

        echo "=== WEEKLY CUSTOM IMAGE BACKUP ==="

        "$DIR/staging-manager.sh" \
            "$DIR/execute-image-backup.py"

        echo "=== WEEKLY ARCHIVE CLEANUP ==="

        if run_cleanup weekly; then

            if [[ "$CLEANUP_MODE" == "apply" ]]; then

                echo "=== WEEKLY BACKUP RETENTION ==="

                "$DIR/staging-manager.sh" \
                    "$DIR/backup-retention.sh" apply

            else

                log "Retention deferred during cleanup dry-run"

            fi

        else

            log "WARNING: Weekly cleanup failed"
            log "Retention skipped for safety"

        fi

        ;;

esac

echo "=== BACKUP ORCHESTRATOR COMPLETED ==="
