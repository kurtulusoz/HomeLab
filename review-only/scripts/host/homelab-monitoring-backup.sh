#!/usr/bin/env bash
# REVIEW ONLY: deployment is intentionally blocked.
printf "%s\n" "Review-only source: do not execute" >&2
exit 78

set -Eeuo pipefail
umask 077

source /etc/homelab-backup/backup.conf
export KUBECONFIG

START=$(date +%s)
TIMESTAMP=$(date -u +%Y%m%dT%H%M%SZ)
NAME="monitoring-auto-${TIMESTAMP}.tar.gz.gpg"

WORK=""
SNAPSHOT_PATH=""
PRIMARY_TEMP=""
SECONDARY_TEMP=""
PF_PID=""
BACKUP_SIZE=0
SECONDARY_OK=0
ENCRYPTION_OK=0

log() {
    printf '[%s] %s\n' "$(date -Iseconds)" "$*"
}

fail() {
    log "ERROR: $*"
    exit 1
}

[[ "$EUID" -eq 0 ]] || fail "Root required"

exec 9>/run/homelab-monitoring-backup.lock
flock -n 9 || fail "Another backup is running"

install -d -m 755 "$METRICS_DIR"

write_metrics() {
    local rc="$1"
    local status=0
    local now duration temp

    now=$(date +%s)
    duration=$((now - START))

    [[ "$rc" -eq 0 ]] && status=1

    temp=$(mktemp "$METRICS_DIR/.monitoring-backup.XXXXXX") ||
        return 1

    cat > "$temp" <<METRICS
homelab_monitoring_backup_last_attempt_timestamp_seconds $START
homelab_monitoring_backup_last_status $status
homelab_monitoring_backup_duration_seconds $duration
homelab_monitoring_backup_size_bytes $BACKUP_SIZE
homelab_monitoring_backup_secondary_sync_status $SECONDARY_OK
homelab_monitoring_backup_encryption_status $ENCRYPTION_OK
METRICS

    chmod 644 "$temp"
    mv -fT "$temp" \
        "$METRICS_DIR/homelab_monitoring_backup.prom"

    if [[ "$status" -eq 1 ]]; then
        temp=$(mktemp "$METRICS_DIR/.monitoring-success.XXXXXX")

        printf 'homelab_monitoring_backup_last_success_timestamp_seconds %s\n' \
            "$now" > "$temp"

        chmod 644 "$temp"

        mv -fT "$temp" \
            "$METRICS_DIR/homelab_monitoring_backup_success.prom"
    fi
}

stop_forward() {
    if [[ -n "$PF_PID" ]]; then
        kill "$PF_PID" 2>/dev/null || true
        wait "$PF_PID" 2>/dev/null || true
        PF_PID=""
    fi
}

cleanup() {
    local rc=$?

    trap - EXIT
    set +e

    stop_forward

    [[ -z "$WORK" ]] ||
        rm -rf -- "$WORK"

    [[ -z "$PRIMARY_TEMP" ]] ||
        rm -f -- "$PRIMARY_TEMP"

    [[ -z "$SECONDARY_TEMP" ]] ||
        rm -f -- "$SECONDARY_TEMP"

    if [[ "$rc" -ne 0 ]]; then
        log "BACKUP FAILED (exit=$rc)"

        if [[ -n "$SNAPSHOT_PATH" ]]; then
            log "Snapshot retained: $SNAPSHOT_PATH"
        fi
    fi

    write_metrics "$rc" ||
        log "WARNING: Metrics publication failed"

    exit "$rc"
}

trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

check_mount() {
    local target="$1"
    local expected="$2"
    local actual

    mountpoint -q "$target" ||
        fail "Mount missing: $target"

    actual=$(findmnt -n -o UUID -T "$target")

    [[ "${actual,,}" == "${expected,,}" ]] ||
        fail "Unexpected filesystem UUID: $target"
}

resolve_pvc() {
    local pvc="$1"
    local pv

    pv=$(kubectl -n "$NAMESPACE" get pvc "$pvc" \
        -o jsonpath='{.spec.volumeName}')

    [[ -n "$pv" ]] || return 1

    kubectl get pv "$pv" -o json |
        python3 -c '
import json
import sys

s = json.load(sys.stdin)["spec"]

p = (
    s.get("hostPath", {}).get("path")
    or s.get("local", {}).get("path")
)

if not p:
    sys.exit("Physical PV path missing")

print(p)
'
}

start_forward() {
    local pod="$1"
    local port="$2"
    local remote_port="$3"
    local log_file="$WORK/port-forward.log"

    stop_forward

    kubectl -n "$NAMESPACE" port-forward \
        --address 127.0.0.1 \
        "pod/$pod" "$port:$remote_port" \
        > "$log_file" 2>&1 &

    PF_PID=$!

    for i in $(seq 1 45); do

        kill -0 "$PF_PID" 2>/dev/null ||
            fail "Port-forward terminated"

        if grep -q "Forwarding from 127.0.0.1:$port" \
            "$log_file" &&
            curl -fsS --max-time 5 \
            "http://127.0.0.1:$port/-/ready" \
            >/dev/null 2>&1
        then
            return 0
        fi

        sleep 1
    done

    fail "Port-forward readiness timeout"
}

export_resource() {
    kubectl -n "$NAMESPACE" get "$1" "$2" -o json |
        python3 -c '
import json
import sys

obj = json.load(sys.stdin)

obj["metadata"] = {
    k: v for k, v in obj["metadata"].items()
    if k in ["name", "namespace", "labels", "annotations"]
}

obj["metadata"].get("annotations", {}).pop(
    "kubectl.kubernetes.io/last-applied-configuration",
    None
)

obj.pop("status", None)

print(json.dumps(obj, indent=2))
'
}

log "=== PREFLIGHT CHECK ==="

[[ "$(hostname -s)" == "$EXPECTED_HOST" ]] ||
    fail "Unexpected hostname"

[[ -r "$KUBECONFIG" ]] ||
    fail "Kubeconfig inaccessible"

for tool in kubectl helm curl gpg python3 tar \
    sha256sum findmnt flock timeout
do
    command -v "$tool" >/dev/null ||
        fail "Missing command: $tool"
done

check_mount "$PRIMARY_MOUNT" "$PRIMARY_UUID"
check_mount "$SECONDARY_MOUNT" "$SECONDARY_UUID"

kubectl --request-timeout=15s get nodes >/dev/null

[[ "$(findmnt -n -o FSTYPE -T /run)" == "tmpfs" ]] ||
    fail "/run is not tmpfs"

gpg --homedir "$GPG_HOME" --batch \
    --list-keys "$GPG_RECIPIENT" >/dev/null

SECRET_KEYS=$(
    gpg --homedir "$GPG_HOME" \
        --batch --with-colons --list-secret-keys
)

if grep -q '^sec:' <<< "$SECRET_KEYS"; then
    fail "Private key detected in server keyring"
fi

WORK=$(mktemp -d /run/homelab-monitoring.XXXXXX)

mkdir -p "$WORK/payload/"{configuration,grafana,alertmanager,secrets}

P="$WORK/payload"

mkdir -p "$PRIMARY_BACKUP" "$SECONDARY_BACKUP"

[[ "$(realpath "$PRIMARY_BACKUP")" == "$PRIMARY_BACKUP" ]]
[[ "$(realpath "$SECONDARY_BACKUP")" == "$SECONDARY_BACKUP" ]]

PRIMARY_TEMP="$PRIMARY_BACKUP/.${NAME}.partial"
SECONDARY_TEMP="$SECONDARY_BACKUP/.${NAME}.partial"

[[ ! -e "$PRIMARY_TEMP" && ! -L "$PRIMARY_TEMP" ]]
[[ ! -e "$SECONDARY_TEMP" && ! -L "$SECONDARY_TEMP" ]]
[[ ! -e "$PRIMARY_BACKUP/$NAME" ]]
[[ ! -e "$SECONDARY_BACKUP/$NAME" ]]

PROM_PATH="$(resolve_pvc "$PROMETHEUS_PVC")/prometheus-db"
GRAFANA_PATH="$(resolve_pvc "$GRAFANA_PVC")"
ALERT_PATH="$(resolve_pvc "$ALERTMANAGER_PVC")/alertmanager-db"

for path in "$PROM_PATH" "$GRAFANA_PATH" "$ALERT_PATH"; do

    [[ -d "$path" ]] ||
        fail "Data path missing: $path"

    [[ "$(realpath "$path")" == "$PRIMARY_MOUNT/"* ]] ||
        fail "Unexpected PVC location"

    [[ "$(findmnt -n -o UUID -T "$path")" == "$PRIMARY_UUID" ]] ||
        fail "Unexpected PVC filesystem"

done

DATA_BYTES=$(du -sb "$PROM_PATH" | awk '{print $1}')
REQUIRED_BYTES=$((DATA_BYTES * 3 + 1073741824))

for disk in "$PRIMARY_MOUNT" "$SECONDARY_MOUNT"; do

    FREE_BYTES=$(df -B1 --output=avail "$disk" | tail -1)

    (( FREE_BYTES >= REQUIRED_BYTES )) ||
        fail "Insufficient space: $disk"

done

log "Preflight: OK"

log "=== HELM CONFIGURATION BACKUP ==="

helm get values "$HELM_RELEASE" -n "$NAMESPACE" \
    -o yaml > "$P/configuration/helm-values.yaml"

helm get values "$HELM_RELEASE" -n "$NAMESPACE" \
    --all -o yaml > "$P/configuration/helm-computed-values.yaml"

helm get manifest "$HELM_RELEASE" -n "$NAMESPACE" \
    > "$P/configuration/helm-manifest.yaml"

helm list -n "$NAMESPACE" -o json \
    > "$P/configuration/helm-release.json"

helm history "$HELM_RELEASE" -n "$NAMESPACE" -o json \
    > "$P/configuration/helm-history.json"

kubectl -n "$NAMESPACE" get \
    prometheus,alertmanager,prometheusrules,servicemonitors,podmonitors,scrapeconfigs,alertmanagerconfigs \
    -o yaml > "$P/configuration/monitoring-resources.yaml"

# HOMEPAGE CONFIGURATION BACKUP
kubectl -n management get configmap homepage-config     -o yaml > "$P/configuration/homepage-config.yaml"

# NAS DIRECTORY ACL BACKUP
getfacl -p /media/example-user     > "$P/configuration/nas-directory-acl.txt"


export_resource configmap prometheus-api-proxy \
    > "$P/configuration/prometheus-api-proxy.json"

kubectl -n "$NAMESPACE" get configmaps \
    -l grafana_dashboard=1 -o json \
    > "$P/configuration/dashboard-configmaps.json"

kubectl -n "$NAMESPACE" get pvc -o yaml \
    > "$P/configuration/pvc.yaml"

log "Configuration backup: OK"


log "=== LOGGING CONFIGURATION BACKUP ==="

L="$P/logging"

mkdir -p "$L"/{helm,kubernetes,host}

for release in loki alloy; do

    helm get values "$release" -n logging -o yaml \
        > "$L/helm/$release-values.yaml"

    helm get manifest "$release" -n logging \
        > "$L/helm/$release-manifest.yaml"

done

helm list -n logging -o json \
    > "$L/helm/releases.json"

kubectl --request-timeout=30s -n logging get \
    configmap,networkpolicy,servicemonitor \
    -o yaml > "$L/kubernetes/logging-resources.yaml"

kubectl --request-timeout=30s -n monitoring get \
    configmap homelab-loki-datasource \
    -o yaml > "$L/kubernetes/loki-datasource.yaml"

log "=== HOST AND COMPOSE CONFIGURATION BACKUP ==="

for file in \
    /usr/local/sbin/docker-health-metrics.py \
    /etc/systemd/system/docker-health-metrics.service \
    /etc/systemd/system/docker-health-metrics.timer \
    /usr/local/sbin/homelab-docker-log-bridge.py \
    /usr/local/sbin/homelab-logging-metrics.sh \
    /usr/local/sbin/homelab-docker-rotate-service.sh \
    /usr/local/sbin/homelab-monitoring-backup.sh \
    /etc/systemd/system/homelab-docker-log-bridge.service \
    /etc/systemd/system/homelab-logging-metrics.service \
    /etc/systemd/system/homelab-logging-metrics.timer \
    /etc/systemd/system/homelab-monitoring-backup.service \
    /etc/systemd/system/homelab-monitoring-backup.timer \
    /etc/systemd/journald.conf.d/90-homelab-retention.conf \
    /etc/homelab-backup/backup.conf \
    /mnt/homelab/kubernetes/logging/monitoring/loki-storage-path.conf
do
    [[ -f "$file" ]] || fail "Missing configuration: $file"
    cp -a --parents "$file" "$L/host/"
done

for project in \
    /opt/homelab/docker/nas-mediasrv \
    /mnt/homelab/docker/cadvisor \
    /mnt/homelab/docker/uptime-kuma \
    /mnt/homelab/docker/adguardhome
do
    [[ -f "$project/docker-compose.yml" ]] ||
        fail "Missing Compose project: $project"

    for filename in \
        docker-compose.yml \
        docker-compose.override.yml \
        compose.override.yaml \
        compose.override.yml \
        docker-compose.override.yaml \
        .env
    do
        if [[ -f "$project/$filename" ]]; then
            cp -a --parents "$project/$filename" "$L/host/"
        fi
    done
done


log "=== UPTIME KUMA SQLITE BACKUP ==="

python3 - "$L/host" <<'KUMA_PY'
import sqlite3
import shutil
import sys
from pathlib import Path

source = Path("/mnt/homelab/docker/uptime-kuma")
target = Path(sys.argv[1]) / source.relative_to("/")

target.mkdir(parents=True, exist_ok=True)

data_target = target / "data"

data_target.mkdir(parents=True, exist_ok=True)

source_db = source / "data/kuma.db"
target_db = data_target / "kuma.db"

assert source_db.is_file()
assert not target_db.exists()

with sqlite3.connect(
    f"file:{source_db}?mode=ro",
    uri=True,
    timeout=30
) as src:

    with sqlite3.connect(target_db) as dst:

        src.backup(dst, pages=256, sleep=0.25)

        result = dst.execute(
            "PRAGMA integrity_check"
        ).fetchall()

        assert result == [("ok",)], result

        monitors = dst.execute(
            "SELECT COUNT(*) FROM monitor"
        ).fetchone()[0]

        pages = dst.execute(
            "SELECT COUNT(*) FROM status_page"
        ).fetchone()[0]

        print("SQLite backup: OK")
        print("SQLite integrity: OK")
        print("Monitor records:", monitors)
        print("Status pages:", pages)

    dst.close()

src.close()

# Create a standalone backup database.
with sqlite3.connect(target_db) as conn:
    conn.execute("PRAGMA journal_mode=DELETE")

conn.close()

# Copy remaining application data, excluding live SQLite files.
for item in (source / "data").iterdir():

    if item.name in {
        "kuma.db",
        "kuma.db-wal",
        "kuma.db-shm",
        "kuma.db-journal"
    }:
        continue

    destination = data_target / item.name

    if item.is_dir():
        shutil.copytree(
            item, destination,
            dirs_exist_ok=True
        )
    else:
        shutil.copy2(item, destination)

if (source / "certs").is_dir():
    shutil.copytree(
        source / "certs",
        target / "certs",
        dirs_exist_ok=True
    )

print("Uptime Kuma application data: OK")
print("Backup database bytes:", target_db.stat().st_size)
KUMA_PY

log "Uptime Kuma backup: OK"


gpg --homedir "$GPG_HOME" --batch --armor \
    --export "$GPG_RECIPIENT" \
    > "$L/host/backup-public-key.asc"

[[ -s "$L/host/backup-public-key.asc" ]]

log "Logging and host configuration backup: OK"

log "=== KUBERNETES SECRETS BACKUP ==="

for secret in \
    grafana-admin \
    alertmanager-monitoring-kube-prometheus-alertmanager \
    monitoring-kube-prometheus-admission \
    uptime-kuma-prometheus-auth
do

    export_resource secret "$secret" \
        > "$P/secrets/$secret.json"

    log "Secret exported: $secret"

done

log "=== PROMETHEUS TSDB SNAPSHOT ==="

[[ -d "$PROM_PATH/wal" ]] ||
    fail "Prometheus WAL missing"

start_forward \
    "$PROMETHEUS_POD" \
    "$PROMETHEUS_PORT" 9090

curl -fsS --max-time 1800 -X POST \
    "http://127.0.0.1:$PROMETHEUS_PORT/api/v1/admin/tsdb/snapshot?skip_head=false" \
    > "$P/snapshot-response.json"

SNAPSHOT=$(python3 - "$P/snapshot-response.json" <<'PY'
import json
import re
import sys

with open(sys.argv[1]) as f:
    obj = json.load(f)

if obj.get("status") != "success":
    sys.exit("Snapshot API failed")

name = obj["data"]["name"]

if not re.fullmatch(
    r"[0-9]{8}T[0-9]{6}Z-[a-fA-F0-9]+", name
):
    sys.exit("Invalid snapshot name")

print(name)
PY
)

stop_forward

SNAPSHOT_PATH="$PROM_PATH/snapshots/$SNAPSHOT"

[[ -d "$SNAPSHOT_PATH" ]]
[[ ! -L "$SNAPSHOT_PATH" ]]
[[ "$(realpath "$SNAPSHOT_PATH")" == "$SNAPSHOT_PATH" ]]

log "Snapshot created: $SNAPSHOT"

python3 - "$SNAPSHOT_PATH" <<'PY'
import json
import sys
from pathlib import Path

root = Path(sys.argv[1])
blocks = list(root.glob("*/meta.json"))

if not blocks:
    sys.exit("No TSDB blocks found")

samples = 0

for block in blocks:
    meta = json.loads(block.read_text())
    samples += meta.get("stats", {}).get("numSamples", 0)

print("TSDB blocks:", len(blocks))
print("TSDB samples:", samples)
PY

log "=== GRAFANA SQLITE BACKUP ==="

[[ -s "$GRAFANA_PATH/grafana.db" ]] ||
    fail "Grafana database missing"

timeout 300 python3 - \
    "$GRAFANA_PATH/grafana.db" \
    "$P/grafana/grafana.db" <<'PY'
import sqlite3
import sys
from pathlib import Path

source = Path(sys.argv[1]).resolve()

src = sqlite3.connect(
    source.as_uri() + "?mode=ro",
    uri=True,
    timeout=30
)

dst = sqlite3.connect(sys.argv[2])

try:
    src.backup(dst, pages=256, sleep=0.25)

    if dst.execute(
        "PRAGMA integrity_check"
    ).fetchall() != [("ok",)]:
        raise RuntimeError("SQLite integrity check failed")

    tables = {
        r[0] for r in dst.execute(
            "SELECT name FROM sqlite_master WHERE type='table'"
        )
    }

    required = {"resource", "data_source", "user", "org"}

    if not required.issubset(tables):
        raise RuntimeError("Grafana tables missing")

    print("SQLite backup: OK")
    print("SQLite integrity: OK")
    print("Tables:", len(tables))

finally:
    dst.close()
    src.close()
PY

stat -c 'Database owner: %u:%g%nDatabase mode: %a' \
    "$GRAFANA_PATH/grafana.db" \
    > "$P/grafana/database-metadata.txt"

if [[ -d "$GRAFANA_PATH/plugins" ]]; then

    tar -C "$GRAFANA_PATH" \
        -czf "$P/grafana/plugins.tar.gz" plugins

    gzip -t "$P/grafana/plugins.tar.gz"

fi

log "Grafana backup: OK"

log "=== ALERTMANAGER BACKUP ==="

start_forward \
    "$ALERTMANAGER_POD" \
    "$ALERTMANAGER_PORT" 9093

for endpoint in status silences alerts receivers; do

    curl -fsS --max-time 30 \
        "http://127.0.0.1:$ALERTMANAGER_PORT/api/v2/$endpoint" \
        > "$P/alertmanager/$endpoint.json"

    python3 -m json.tool \
        "$P/alertmanager/$endpoint.json" >/dev/null

done

stop_forward

tar -C "$ALERT_PATH" \
    -czf "$P/alertmanager/data.tar.gz" .

gzip -t "$P/alertmanager/data.tar.gz"

log "Alertmanager backup: OK"

log "=== BACKUP METADATA ==="

cat > "$P/recovery-info.txt" <<INFO
Backup UTC: $TIMESTAMP
Host: $(hostname)
Namespace: $NAMESPACE
Prometheus snapshot: $SNAPSHOT
Prometheus snapshot directory in archive: $SNAPSHOT
Grafana backup method: SQLite Online Backup API
Alertmanager backup method: persisted files and API export
GPG recipient: $GPG_RECIPIENT
Retention days: $RETENTION_DAYS
INFO

(
    cd "$P"

    find . -type f ! -name SHA256SUMS -print0 |
        sort -z |
        xargs -0 sha256sum > SHA256SUMS

    sha256sum -c SHA256SUMS
)

log "=== PUBLIC KEY ENCRYPTION ==="

# The TSDB snapshot is streamed directly into the
# encrypted archive, avoiding a large plaintext copy.

tar -czf - \
    -C "$P" . \
    -C "$PROM_PATH/snapshots" "$SNAPSHOT" |
gpg --homedir "$GPG_HOME" \
    --batch \
    --yes \
    --no-tty \
    --trust-model always \
    --recipient "$GPG_RECIPIENT" \
    --cipher-algo AES256 \
    --compress-algo none \
    --encrypt \
    --output "$PRIMARY_TEMP"

[[ -s "$PRIMARY_TEMP" ]] ||
    fail "Encrypted archive missing"

ENCRYPTION_OK=1

log "Encryption: OK"

log "=== PRIMARY BACKUP VERIFICATION ==="

check_mount "$PRIMARY_MOUNT" "$PRIMARY_UUID"

BACKUP_SIZE=$(stat -c %s "$PRIMARY_TEMP")
HASH=$(sha256sum "$PRIMARY_TEMP" | awk '{print $1}')

sync -f "$PRIMARY_TEMP"

mv -T "$PRIMARY_TEMP" "$PRIMARY_BACKUP/$NAME"
PRIMARY_TEMP=""

printf '%s  %s\n' "$HASH" "$NAME" \
    > "$PRIMARY_BACKUP/$NAME.sha256"

(
    cd "$PRIMARY_BACKUP"
    sha256sum -c "$NAME.sha256"
)

sync -f "$PRIMARY_BACKUP"

log "=== SECONDARY BACKUP TRANSFER ==="

check_mount "$SECONDARY_MOUNT" "$SECONDARY_UUID"

cp -- "$PRIMARY_BACKUP/$NAME" "$SECONDARY_TEMP"

sync -f "$SECONDARY_TEMP"

COPY_HASH=$(sha256sum "$SECONDARY_TEMP" | awk '{print $1}')

[[ "$HASH" == "$COPY_HASH" ]] ||
    fail "Secondary checksum mismatch"

mv -T "$SECONDARY_TEMP" "$SECONDARY_BACKUP/$NAME"
SECONDARY_TEMP=""

printf '%s  %s\n' "$HASH" "$NAME" \
    > "$SECONDARY_BACKUP/$NAME.sha256"

(
    cd "$SECONDARY_BACKUP"
    sha256sum -c "$NAME.sha256"
)

sync -f "$SECONDARY_BACKUP"

SECONDARY_OK=1

log "Secondary disk: VERIFIED"

log "=== SNAPSHOT CLEANUP ==="

[[ "$SNAPSHOT_PATH" == "$PROM_PATH/snapshots/$SNAPSHOT" ]]
[[ "$(realpath "$SNAPSHOT_PATH")" == "$SNAPSHOT_PATH" ]]
[[ ! -L "$SNAPSHOT_PATH" ]]

rm -rf --one-file-system -- "$SNAPSHOT_PATH"

[[ ! -e "$SNAPSHOT_PATH" ]]

SNAPSHOT_PATH=""

log "Snapshot cleanup: OK"

log "=== RETENTION POLICY ==="

# Retention remains disabled until external decryption
# of the first automatic backup has been confirmed.

if [[ -f /etc/homelab-backup/restore-verified ]]; then

    check_mount "$PRIMARY_MOUNT" "$PRIMARY_UUID"
    check_mount "$SECONDARY_MOUNT" "$SECONDARY_UUID"

    python3 - "$PRIMARY_BACKUP" "$SECONDARY_BACKUP" \
        "$RETENTION_DAYS" "$NAME" <<'PY'
import re
import sys
from pathlib import Path
from datetime import datetime, timezone, timedelta

primary = Path(sys.argv[1])
secondary = Path(sys.argv[2])
days = int(sys.argv[3])
current = sys.argv[4]

cutoff = datetime.now(timezone.utc) - timedelta(days=days)

pattern = re.compile(
    r"monitoring-auto-(\d{8}T\d{6}Z)\.tar\.gz\.gpg"
)

for archive in primary.iterdir():

    match = pattern.fullmatch(archive.name)

    if not match or archive.name == current:
        continue

    timestamp = datetime.strptime(
        match.group(1), "%Y%m%dT%H%M%SZ"
    ).replace(tzinfo=timezone.utc)

    if timestamp >= cutoff:
        continue

    files = [
        archive,
        primary / (archive.name + ".sha256"),
        secondary / archive.name,
        secondary / (archive.name + ".sha256")
    ]

    if not all(p.is_file() and not p.is_symlink() for p in files):
        print("Retention skipped (incomplete pair):", archive.name)
        continue

    for path in files:
        path.unlink()

    print("Expired automatic backup removed:", archive.name)
PY

else
    log "Retention disabled: external restore verification pending"
fi

log "=== FINAL BACKUP STATUS ==="

log "Primary: $PRIMARY_BACKUP/$NAME"
log "Secondary: $SECONDARY_BACKUP/$NAME"
log "Archive bytes: $BACKUP_SIZE"
log "Duration: $(($(date +%s) - START)) seconds"

log "=== AUTOMATIC MONITORING BACKUP: SUCCESS ==="
