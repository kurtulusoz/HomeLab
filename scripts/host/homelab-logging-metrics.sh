#!/bin/bash

set -euo pipefail
umask 022

SERVICE=homelab-docker-log-bridge.service
COLLECTOR=/var/lib/node_exporter/textfile_collector
BASE=/mnt/homelab/kubernetes/logging

mountpoint -q /mnt/homelab

LOKI_PATH=$(cat "$BASE/monitoring/loki-storage-path.conf")

[[ -d "$LOKI_PATH" ]]
[[ -d "$BASE/docker-logs" ]]

UP=0

if timeout 5s systemctl is-active --quiet "$SERVICE"; then
    UP=1
fi

property() {
    local value

    value=$(timeout 5s systemctl show "$SERVICE" \
        -p "$1" --value)

    if [[ "$value" =~ ^[0-9]+$ ]] &&
       [[ "$value" != "18446744073709551615" ]]; then
        printf '%s\n' "$value"
    else
        printf 'NaN\n'
    fi
}

RESTARTS=$(property NRestarts)
MEMORY=$(property MemoryCurrent)
TASKS=$(property TasksCurrent)

BRIDGE_SIZE=$(timeout 30s du -sB1 \
    "$BASE/docker-logs" | cut -f1)

LOKI_SIZE=$(timeout 30s du -sB1 \
    "$LOKI_PATH" | cut -f1)

TMP=$(mktemp "$COLLECTOR/.logging-metrics.XXXXXX")
trap 'rm -f "$TMP"' EXIT

cat > "$TMP" <<METRICS
# HELP homelab_docker_log_bridge_up Docker bridge service state.
# TYPE homelab_docker_log_bridge_up gauge
homelab_docker_log_bridge_up $UP

# TYPE homelab_docker_log_bridge_restarts gauge
homelab_docker_log_bridge_restarts $RESTARTS

# TYPE homelab_docker_log_bridge_memory_bytes gauge
homelab_docker_log_bridge_memory_bytes $MEMORY

# TYPE homelab_docker_log_bridge_tasks gauge
homelab_docker_log_bridge_tasks $TASKS

# TYPE homelab_docker_log_bridge_storage_bytes gauge
homelab_docker_log_bridge_storage_bytes $BRIDGE_SIZE

# TYPE homelab_loki_storage_bytes gauge
homelab_loki_storage_bytes $LOKI_SIZE

# TYPE homelab_logging_metrics_timestamp_seconds gauge
homelab_logging_metrics_timestamp_seconds $(date +%s)
METRICS

chmod 644 "$TMP"

mv -f "$TMP" "$COLLECTOR/homelab_logging.prom"

trap - EXIT
