# Host monitoring automation

The four host scripts and seven matching systemd units in the main tree are exported implementations. Review paths and privileges before installing; these instructions are for a fresh Linux/systemd host, not an upgrade of a running server. They assume Docker, Python 3, node_exporter textfile collector at `/var/lib/node_exporter/textfile_collector`, and a mounted `/mnt/homelab` disk. The Docker socket grants powerful host access; keep these services restricted to trusted administrators. Do not expose collected logs or metrics publicly.

## Docker health metrics

Install `scripts/host/docker-health-metrics.py` at `/usr/local/sbin/docker-health-metrics.py`. Create the textfile directory if missing and configure node_exporter with `--collector.textfile.directory=/var/lib/node_exporter/textfile_collector`. Review the two `systemd/docker-health-metrics.*` units, copy to `/etc/systemd/system/`, run `sudo systemctl daemon-reload`, then `sudo systemctl start docker-health-metrics.service`. Check the resulting `docker_health.prom` and Prometheus metrics before enabling the timer with `sudo systemctl enable --now docker-health-metrics.timer`. This is a read-only Docker inventory collector, not an automatic repair tool.

## Docker log bridge and logging metrics

The bridge uses `/mnt/homelab/kubernetes/logging/docker-logs` and `/mnt/homelab/kubernetes/logging/docker-bridge/state`. Confirm the mount and create both directories with restricted permissions. The matching Alloy configuration must read the same log path. Review `homelab-docker-log-bridge.service` and install the Python script at `/usr/local/sbin/homelab-docker-log-bridge.py`. Start only after reviewing disk usage and log access. The bridge rotates logs and maintains per-container cursors; it does not guarantee exactly-once delivery.

The logging metrics script requires a local file `/mnt/homelab/kubernetes/logging/monitoring/loki-storage-path.conf` containing the actual Loki storage directory. Verify that path and collector permissions, install the shell script at `/usr/local/sbin/homelab-logging-metrics.sh`, and review the two matching units. Test the service before enabling its timer. Check `homelab_logging.prom`. Never publish raw logs or cursor files.

## Backup and media metrics

Media metrics: install `scripts/host/media-metrics.sh` at `/usr/local/libexec/homelab-monitoring/media-metrics.sh` after creating the textfile directory and checking permissions. Copy the two matching units, daemon-reload, start the service and check `homelab_media.prom` before enabling the timer. Adjust GPU and Jellyfin paths if needed. Backup and rotation sources are disabled; see `review-only/README.md`. No production scripts were executed.
