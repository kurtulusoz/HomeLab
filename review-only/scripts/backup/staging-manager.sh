#!/bin/bash
# REVIEW ONLY: deployment is intentionally blocked.
printf "%s\n" "Review-only source: do not execute" >&2
exit 78

# HomeLab staging manager V1.1

set -euo pipefail
umask 077

BASE="/mnt/homelab/backups/contabo"
STAGING="$BASE/staging"
LUKS_FILE="$BASE/staging.luks"
MAPPING="contabo_staging"
DEVICE="/dev/mapper/$MAPPING"

LUKS_KEY="/etc/homelab/keys/contabo-staging.key"

EXPECTED_LUKS_UUID="00000000-0000-4000-8000-000000000002"
EXPECTED_FS_UUID="00000000-0000-4000-8000-000000000001"

OPENED_BY_US=0
MOUNTED_BY_US=0

export RESTIC_REPOSITORY="$BASE/repository"
export RESTIC_PASSWORD_FILE="/etc/homelab/keys/contabo-restic.password"

cleanup() {
    local RC=$?

    trap - EXIT
    set +e

    if [[ "$MOUNTED_BY_US" == "1" ]]; then
        echo "=== UNMOUNTING STAGING ==="

        if ! umount "$STAGING"; then
            echo "ERROR: Staging unmount failed."
            echo "LUKS mapping will remain open."
            exit 1
        fi
    fi

    if [[ "$OPENED_BY_US" == "1" ]]; then
        echo "=== CLOSING LUKS MAPPING ==="

        if ! cryptsetup close "$MAPPING"; then
            echo "ERROR: LUKS close failed."
            exit 1
        fi
    fi

    echo "=== STAGING MANAGER FINISHED ==="
    echo "Exit status: $RC"

    exit "$RC"
}

[[ "$(hostname -s)" == "homelab-node" ]]
[[ "$(id -u)" == "0" ]]
[[ "$#" -gt 0 ]]

exec 9>/run/lock/homelab-contabo-backup.lock

flock -n 9 || {
    echo "ERROR: Another Contabo backup is running."
    exit 1
}

trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

echo "=== STORAGE PREFLIGHT ==="

mountpoint -q /mnt/homelab

[[ -f "$LUKS_FILE" && ! -L "$LUKS_FILE" ]]
[[ -d "$STAGING" && ! -L "$STAGING" ]]
[[ -d "$RESTIC_REPOSITORY" ]]

for KEY in "$LUKS_KEY" "$RESTIC_PASSWORD_FILE"
do
    [[ -f "$KEY" && ! -L "$KEY" ]]
    [[ "$(stat -c '%u:%a' "$KEY")" == "0:400" ]]
done

[[ "$(cryptsetup luksUUID "$LUKS_FILE")" \
    == "$EXPECTED_LUKS_UUID" ]]

echo "LUKS UUID: OK"

if [[ -e "$DEVICE" ]]; then
    echo "LUKS mapping already exists."
else
    if mountpoint -q "$STAGING"; then
        echo "ERROR: Unexpected staging mount."
        exit 1
    fi

    echo "=== OPENING LUKS MAPPING ==="

    cryptsetup open \
        --type luks \
        --batch-mode \
        --key-file "$LUKS_KEY" \
        "$LUKS_FILE" "$MAPPING"

    OPENED_BY_US=1
fi

BACKING_DEVICE=$(cryptsetup status "$MAPPING" |
    awk '$1 == "device:" {print $2}')

[[ -b "$BACKING_DEVICE" ]]

[[ "$(cryptsetup luksUUID "$BACKING_DEVICE")" \
    == "$EXPECTED_LUKS_UUID" ]]

[[ "$(blkid -s UUID -o value "$DEVICE")" \
    == "$EXPECTED_FS_UUID" ]]

[[ "$(blkid -s TYPE -o value "$DEVICE")" == "ext4" ]]

echo "Filesystem identity: OK"

if mountpoint -q "$STAGING"; then
    echo "Staging already mounted."
else
    [[ -z "$(find "$STAGING" \
        -mindepth 1 -maxdepth 1 -print -quit)" ]] || {
        echo "ERROR: Unmounted staging directory is not empty."
        exit 1
    }

    echo "=== MOUNTING ENCRYPTED STAGING ==="

    mount -t ext4 \
        -o nodev,nosuid,noexec \
        "$DEVICE" "$STAGING"

    MOUNTED_BY_US=1
fi

SOURCE=$(findmnt -n -o SOURCE \
    --mountpoint "$STAGING")

[[ "$(realpath "$SOURCE")" == "$(realpath "$DEVICE")" ]]

OPTIONS=$(findmnt -n -o OPTIONS \
    --mountpoint "$STAGING")

for OPTION in rw nodev nosuid noexec
do
    [[ ",$OPTIONS," == *",$OPTION,"* ]] || {
        echo "ERROR: Required mount option missing: $OPTION"
        exit 1
    }
done

[[ "$(stat -c '%u:%a' "$STAGING")" == "0:700" ]]

echo "=== ENCRYPTED STAGING READY ==="

echo "Opened by manager: $OPENED_BY_US"
echo "Mounted by manager: $MOUNTED_BY_US"

echo "=== EXECUTING BACKUP COMMAND ==="

"$@"
