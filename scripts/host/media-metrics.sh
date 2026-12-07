#!/bin/bash
set -euo pipefail

DIR="/var/lib/node_exporter/textfile_collector"
OUTPUT="$DIR/homelab_media.prom"

TEMP=$(mktemp "$DIR/.media.XXXXXX")
trap 'rm -f -- "$TEMP"' EXIT

HEALTHY=0

HEALTH=$(curl -fsS --max-time 5 \
    http://127.0.0.1:8096/health 2>/dev/null || true)

if [[ "$HEALTH" == "Healthy" ]]; then
    HEALTHY=1
fi

{
    echo '# HELP homelab_jellyfin_up Jellyfin health status'
    echo '# TYPE homelab_jellyfin_up gauge'
    echo "homelab_jellyfin_up $HEALTHY"

    GPU="/sys/class/drm/card0/device/gpu_busy_percent"

    if [[ -r "$GPU" ]]; then
        VALUE=$(cat "$GPU")

        if [[ "$VALUE" =~ ^[0-9]+$ ]]; then
            echo '# HELP homelab_gpu_busy_percent GPU reported utilization'
            echo '# TYPE homelab_gpu_busy_percent gauge'
            echo "homelab_gpu_busy_percent $VALUE"
        fi
    fi

    if PROCESSES=$(docker top jellyfin_media -eo pid,comm 2>/dev/null); then
        COUNT=$(awk '$2 == "ffmpeg" {n++} END {print n+0}' <<< "$PROCESSES")

        echo '# HELP homelab_jellyfin_ffmpeg_processes Active FFmpeg processes'
        echo '# TYPE homelab_jellyfin_ffmpeg_processes gauge'
        echo "homelab_jellyfin_ffmpeg_processes $COUNT"
    fi

    echo '# TYPE homelab_media_metrics_timestamp_seconds gauge'
    echo "homelab_media_metrics_timestamp_seconds $(date +%s)"

} > "$TEMP"

chmod 644 "$TEMP"
mv -f "$TEMP" "$OUTPUT"
