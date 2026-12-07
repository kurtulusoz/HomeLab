#!/usr/bin/env bash
# REVIEW ONLY: deployment is intentionally blocked.
printf "%s\n" "Review-only source: do not execute" >&2
exit 78
set -euo pipefail
umask 077

export SYSTEMD_PAGER=cat
export PAGER=cat

BASE=/mnt/homelab/kubernetes/logging
SERVICE="${1:-}"

case "$SERVICE" in
    jellyfin)
        NAME=jellyfin_media
        ;;
    duplicati)
        NAME=duplicati_backup
        ;;
    *)
        echo "Usage: $0 {jellyfin|duplicati}"
        exit 1
        ;;
esac

cd /opt/homelab/docker/nas-mediasrv

echo "=== PREFLIGHT CHECK: $NAME ==="

mountpoint -q /mnt/homelab
mountpoint -q /mnt/nas

[[ "$(findmnt -n -o UUID -T /mnt/homelab)" \
    == "00000000-0000-4000-8000-000000000003" ]]

[[ "$(findmnt -n -o UUID -T /mnt/nas)" \
    == "0000000000000000" ]]

docker compose config --quiet

docker compose config --format json |
python3 -c '
import json, sys

svc = json.load(sys.stdin)["services"][sys.argv[1]]
cfg = svc["logging"]

assert cfg["driver"] == "json-file"
assert cfg["options"]["max-size"] == "20m"
assert cfg["options"]["max-file"] == "5"

print("Compose logging configuration: OK")
' "$SERVICE"

OLD_ID=$(docker inspect --format '{{.Id}}' "$NAME")
OLD_IMAGE=$(docker inspect --format '{{.Image}}' "$NAME")
IMAGE_REF=$(docker inspect --format '{{.Config.Image}}' "$NAME")

LOCAL_IMAGE=$(docker image inspect \
    --format '{{.Id}}' "$IMAGE_REF")

[[ "$OLD_IMAGE" == "$LOCAL_IMAGE" ]]

echo "Local image verified: OK"

echo
echo "=== CREATING SERVICE BACKUP ==="

BACKUP="$BASE/rotation/backups/$SERVICE-$(date +%Y%m%d_%H%M%S)"

install -d -m 700 "$BACKUP"

docker inspect --format '{{json .Mounts}}' "$NAME" \
    > "$BACKUP/mounts-before.json"

python3 - "$BACKUP/mounts-before.json" <<'PY'
import json, sys
from pathlib import Path

for mount in json.load(open(sys.argv[1])):
    if mount["Type"] == "bind":
        assert Path(mount["Source"]).exists()
    print(mount["Destination"], ": OK")
PY

docker inspect \
    --format '{{.Name}} {{.Id}} {{.State.StartedAt}}' \
    $(docker ps -q) |
    grep -v "^/$NAME " |
    sort > "$BACKUP/other-containers-before.txt"

echo
echo "=== ARCHIVING EXISTING CONTAINER LOGS ==="

docker logs --timestamps "$NAME" 2>&1 |
    gzip -1 > "$BACKUP/container-final.log.gz"

gzip -t "$BACKUP/container-final.log.gz"

(
    cd "$BACKUP"

    sha256sum \
        mounts-before.json \
        other-containers-before.txt \
        container-final.log.gz > SHA256SUMS

    sha256sum -c SHA256SUMS
)

echo
echo "=== RECREATING $NAME ==="

docker compose up -d \
    --no-deps \
    --no-build \
    --pull never \
    --force-recreate \
    --wait \
    --wait-timeout 120 \
    "$SERVICE"

echo
echo "=== VERIFYING CONTAINER ID AND IMAGE ==="

NEW_ID=$(docker inspect --format '{{.Id}}' "$NAME")
NEW_IMAGE=$(docker inspect --format '{{.Image}}' "$NAME")

[[ "$NEW_ID" != "$OLD_ID" ]]
[[ "$NEW_IMAGE" == "$OLD_IMAGE" ]]

echo "Old ID: $OLD_ID"
echo "New ID: $NEW_ID"
echo "Image unchanged: OK"

echo
echo "=== VERIFYING PERSISTENT MOUNTS ==="

docker inspect --format '{{json .Mounts}}' "$NAME" \
    > "$BACKUP/mounts-after.json"

python3 - "$BACKUP" <<'PY'
import json
import sys
from pathlib import Path

root = Path(sys.argv[1])

def load(name):
    return {
        m["Destination"]: {
            "source": m["Source"],
            "type": m["Type"],
            "name": m.get("Name"),
            "rw": m["RW"]
        }
        for m in json.loads(
            (root / name).read_text()
        )
    }

before = load("mounts-before.json")
after = load("mounts-after.json")

for dest, cfg in sorted(before.items()):
    status = "PRESERVED" if after.get(dest) == cfg else "CHANGED"
    print(f"{dest}: {status}")

assert before == after, "Mount configuration mismatch"

print(f"Preserved mounts: {len(before)}/{len(before)}")
PY

echo
echo "=== VERIFYING LOG ROTATION ==="

docker inspect --format '{{json .HostConfig.LogConfig}}' "$NAME" |
python3 -c '
import json, sys

cfg = json.load(sys.stdin)

assert cfg["Type"] == "json-file"
assert cfg["Config"]["max-size"] == "20m"
assert cfg["Config"]["max-file"] == "5"

print(json.dumps(cfg, indent=2))
print("Log rotation: OK")
'

echo
echo "=== VERIFYING OTHER CONTAINERS ==="

docker inspect \
    --format '{{.Name}} {{.Id}} {{.State.StartedAt}}' \
    $(docker ps -q) |
    grep -v "^/$NAME " |
    sort > "$BACKUP/other-containers-after.txt"

diff -u \
    "$BACKUP/other-containers-before.txt" \
    "$BACKUP/other-containers-after.txt"

echo "Other containers unchanged: OK"

echo
echo "=== WAITING FOR BRIDGE DISCOVERY ==="

CURSOR="$BASE/docker-bridge/state/$NEW_ID.json"

FOUND=0

for i in $(seq 1 30); do
    if [[ -s "$CURSOR" ]]; then
        FOUND=1
        break
    fi
    sleep 2
done

[[ "$FOUND" -eq 1 ]]

python3 -m json.tool "$CURSOR"

echo
echo "=== APPLICATION HTTP CHECK ==="

case "$SERVICE" in
    jellyfin)
        URL=http://127.0.0.1:8096/
        ;;
    duplicati)
        URL=http://127.0.0.1:8200/
        ;;
esac

CODE=000
READY=0

for i in $(seq 1 30); do

    CODE=$(curl -s -o /dev/null \
        --max-time 5 \
        -w '%{http_code}' "$URL") || CODE=000

    case "$CODE" in
        2*|3*)
            READY=1
            break
            ;;
    esac

    sleep 2
done

echo "HTTP status: $CODE"

[[ "$READY" -eq 1 ]] || {
    echo "ERROR: Application HTTP check failed"
    exit 1
}

echo
echo "=== DOCKER BRIDGE HEALTH ==="

timeout -k 2s 5s systemctl \
    --no-pager is-active \
    homelab-docker-log-bridge.service </dev/null

echo
echo "=== CONTAINER STATUS ==="

docker ps --filter "name=^/${NAME}$" \
    --format 'table {{.Names}}\t{{.Status}}'

echo
echo "Backup directory: $BACKUP"

echo
echo "=== ${SERVICE^^} LOG ROTATION: SUCCESS ==="
