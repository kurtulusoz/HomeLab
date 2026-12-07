#!/usr/bin/python3 -I

# REVIEW ONLY: execution intentionally blocked.
raise SystemExit("Review-only source: do not execute")
# HomeLab Source Cleanup Executor V1.0

import os
import sys
import re
import json
import stat
import socket
import hashlib
import subprocess
import argparse

from pathlib import Path
from datetime import datetime

BASE = Path("/mnt/homelab/backups/contabo")
STAGING = BASE / "staging"

KEYDIR = Path("/etc/homelab/keys/contabo-ssh")

ROOTS = {
    "databases": STAGING / "databases",
    "ssl": STAGING / "configuration/ssl",
    "system": STAGING / "configuration/system",
    "custom-image": STAGING / "custom-images"
}

TAGS = {
    "databases": {"daily", "databases"},
    "ssl": {"weekly", "configuration", "ssl"},
    "system": {"weekly", "configuration", "system"},
    "custom-image": {"archive", "custom-images"}
}

SSH = [
    "/usr/bin/ssh",
    "-n", "-T",
    "-p", "4022",
    "-i", str(KEYDIR / "cleanup-control.key"),
    "-o", "IdentitiesOnly=yes",
    "-o", "BatchMode=yes",
    "-o", "StrictHostKeyChecking=yes",
    "-o", "UserKnownHostsFile=" +
          str(KEYDIR / "known_hosts"),
    "-o", "GlobalKnownHostsFile=/dev/null",
    "-o", "ConnectTimeout=15",
    "-o", "ServerAliveInterval=30",
    "-o", "ServerAliveCountMax=3",
    "homelab-backup@203.0.113.10"
]


def require(condition, message):
    if not condition:
        raise RuntimeError(message)


def log(*args):
    print(*args, flush=True)


def output(args, timeout=300):

    return subprocess.check_output(
        args,
        stdin=subprocess.DEVNULL,
        timeout=timeout
    )


def remote(command, timeout=3600):

    return json.loads(
        output(SSH + [command], timeout)
    )


def sha256_file(path):

    digest = hashlib.sha256()

    with path.open("rb") as f:
        for chunk in iter(
            lambda: f.read(1024 * 1024), b""
        ):
            digest.update(chunk)

    return digest.hexdigest()


def valid_id(kind, name):

    if kind == "custom-image":
        return bool(re.fullmatch(
            r"[a-f0-9]{64}", name
        ))

    if not re.fullmatch(
        r"[0-9]{8}T[0-9]{6}Z", name
    ):
        return False

    try:
        datetime.strptime(name, "%Y%m%dT%H%M%SZ")
        return True

    except ValueError:
        return False


def safe_path(path, directory=False):

    info = path.lstat()

    require(
        path.resolve() == path,
        "Unsafe path: " + str(path)
    )

    require(
        info.st_uid == 0
        and not info.st_mode & 0o022,
        "Unsafe ownership or permissions"
    )

    if directory:

        require(
            stat.S_ISDIR(info.st_mode),
            "Expected directory"
        )

    else:

        require(
            stat.S_ISREG(info.st_mode)
            and info.st_nlink == 1,
            "Expected regular file"
        )


def inventory():

    data = remote("inventory", timeout=300)

    require(
        data.get("inventory_version") == 1
        and data.get("hostname") == "vps-node.example",
        "Invalid remote inventory"
    )

    archives = data["archives"]

    require(
        isinstance(archives, list),
        "Invalid archive inventory"
    )

    seen = set()

    for item in archives:

        kind = item["type"]
        name = item["archive"]

        require(kind in ROOTS, "Unknown archive type")

        require(
            valid_id(kind, name),
            "Invalid archive ID"
        )

        require(
            re.fullmatch(
                r"[a-f0-9]{64}", item["checksum"]
            ),
            "Invalid remote checksum"
        )

        require(
            type(item["protected"]) is bool,
            "Invalid protection status"
        )

        require(
            (kind, name) not in seen,
            "Duplicate archive"
        )

        seen.add((kind, name))

    return archives


def snapshots():

    return json.loads(
        output(["restic", "snapshots", "--json"])
    )


def select_snapshot(item, path, all_snapshots, registry):

    kind = item["type"]
    name = item["archive"]

    required_tags = set(TAGS[kind])

    if kind == "custom-image":
        required_tags.add("image-" + name)

    matches = [
        snapshot for snapshot in all_snapshots
        if snapshot.get("hostname") == "contabo"
        and snapshot.get("paths") == [str(path)]
        and required_tags.issubset(
            set(snapshot.get("tags") or [])
        )
    ]

    if kind == "custom-image":

        registered = registry.get(
            "sha256:" + name, {}
        ).get("snapshot_id", "")

        matches = [
            snapshot for snapshot in matches
            if registered
            and snapshot["id"].startswith(registered)
        ]

    if not matches:
        return None

    matches.sort(
        key=lambda item: item.get("time", ""),
        reverse=True
    )

    return matches[0]["id"]


def validate_local(item, path):

    safe_path(path, directory=True)

    checksum_file = path / "SHA256SUMS"

    safe_path(checksum_file)

    require(
        0 < checksum_file.stat().st_size
        <= 4 * 1024 * 1024,
        "Invalid checksum file size"
    )

    require(
        sha256_file(checksum_file)
        == item["checksum"],
        "Local and remote checksums differ"
    )

    checksums = {}

    for line in checksum_file.read_text().splitlines():

        match = re.fullmatch(
            r"([a-f0-9]{64}) [ *](.+)", line
        )

        require(match is not None, "Invalid checksum line")

        digest, name = match.groups()

        name = name.removeprefix("./")

        require(
            all(
                part not in {"", ".", ".."}
                and re.fullmatch(
                    r"[A-Za-z0-9_.-]+", part
                )
                for part in name.split("/")
            ),
            "Unsafe checksum filename"
        )

        require(
            name not in checksums
            and name != "SHA256SUMS",
            "Duplicate or invalid checksum entry"
        )

        checksums[name] = digest

    require(
        "backup-manifest.txt" in checksums,
        "Backup manifest missing from checksums"
    )

    actual = set()

    for directory, dirs, files in os.walk(
        path, followlinks=False
    ):

        for name in dirs:

            child = Path(directory) / name

            safe_path(child, directory=True)

            require(
                not os.path.ismount(child),
                "Unexpected mountpoint"
            )

        for name in files:

            child = Path(directory) / name

            safe_path(child)

            actual.add(
                child.relative_to(path).as_posix()
            )

    require(
        actual == set(checksums) | {"SHA256SUMS"},
        "Local archive inventory mismatch"
    )

    for name, expected in checksums.items():

        require(
            sha256_file(path / name) == expected,
            "Local checksum mismatch: " + name
        )

    manifest = {}

    for line in (
        path / "backup-manifest.txt"
    ).read_text().splitlines():

        key, sep, value = line.partition("=")

        require(
            sep and key not in manifest,
            "Invalid backup manifest"
        )

        manifest[key] = value

    require(
        manifest.get("hostname") == "vps-node.example"
        and manifest.get("backup_type") == item["type"],
        "Manifest identity mismatch"
    )

    if item["type"] == "custom-image":

        require(
            manifest.get("image_id")
            == "sha256:" + item["archive"],
            "Image identity mismatch"
        )

    else:

        require(
            manifest.get("timestamp_utc")
            == item["archive"],
            "Archive timestamp mismatch"
        )

    checksums["SHA256SUMS"] = item["checksum"]

    return checksums


def verify_snapshot(snapshot, path, checksums):

    require(
        re.fullmatch(r"[a-f0-9]{64}", snapshot),
        "Invalid snapshot ID"
    )

    for name, expected in sorted(checksums.items()):

        filename = str(path / name)

        process = subprocess.Popen(
            ["restic", "dump", snapshot, filename],
            stdin=subprocess.DEVNULL,
            stdout=subprocess.PIPE
        )

        digest = hashlib.sha256()

        try:

            with process.stdout as stream:

                for chunk in iter(
                    lambda: stream.read(1024 * 1024),
                    b""
                ):
                    digest.update(chunk)

            require(
                process.wait() == 0,
                "Restic dump failed"
            )

        finally:

            if process.poll() is None:
                process.kill()
                process.wait()

        require(
            digest.hexdigest() == expected,
            "Restic checksum mismatch: " + filename
        )

    log("  RESTIC VERIFIED FILES:", len(checksums))


def cleanup(item, mode):

    command = "cleanup {} {} {} {}".format(
        item["type"],
        item["archive"],
        item["checksum"],
        mode
    )

    result = remote(command)

    require(
        result.get("type") == item["type"]
        and result.get("archive") == item["archive"],
        "Invalid remote cleanup response"
    )

    return result


def main():

    parser = argparse.ArgumentParser()

    parser.add_argument(
        "--mode",
        choices=["dry-run", "apply"],
        default="dry-run"
    )

    parser.add_argument(
        "--scope",
        choices=["daily", "weekly", "all"],
        default="all"
    )

    args = parser.parse_args()

    require(os.geteuid() == 0, "Root required")

    require(
        socket.gethostname().split(".")[0]
        == "homelab-node",
        "Unexpected hostname"
    )

    require(
        os.path.ismount(STAGING),
        "Encrypted staging not mounted"
    )

    require(
        os.environ.get("RESTIC_REPOSITORY")
        == str(BASE / "repository"),
        "Unexpected repository"
    )

    allowed = {
        "daily": {"databases"},
        "weekly": {"ssl", "system", "custom-image"},
        "all": set(ROOTS)
    }[args.scope]

    archives = inventory()
    all_snapshots = snapshots()

    registry = json.loads(
        (
            BASE / "config/image-backup-registry.json"
        ).read_text()
    )["images"]

    counts = {
        "PROTECTED": 0,
        "OUT_OF_SCOPE": 0,
        "NO_LOCAL_ARCHIVE": 0,
        "NO_SNAPSHOT": 0,
        "VERIFIED": 0,
        "REMOVED": 0,
        "ALREADY_ABSENT": 0,
        "ERROR": 0
    }

    log("=== SOURCE CLEANUP EXECUTOR ===")
    log("Mode:", args.mode)
    log("Scope:", args.scope)
    log("Remote archives:", len(archives))

    for item in archives:

        kind = item["type"]
        name = item["archive"]

        log("")
        log("ARCHIVE:", kind, name)

        if kind not in allowed:

            counts["OUT_OF_SCOPE"] += 1
            log("  OUT_OF_SCOPE")
            continue

        if item["protected"]:

            counts["PROTECTED"] += 1
            log("  PROTECTED")
            continue

        try:

            path = ROOTS[kind] / name

            if not path.is_dir():

                counts["NO_LOCAL_ARCHIVE"] += 1
                log("  NO_LOCAL_ARCHIVE")
                continue

            snapshot = select_snapshot(
                item, path, all_snapshots, registry
            )

            if snapshot is None:

                counts["NO_SNAPSHOT"] += 1
                log("  NO_SNAPSHOT")
                continue

            log("  SNAPSHOT:", snapshot)

            checksums = validate_local(item, path)

            verify_snapshot(
                snapshot, path, checksums
            )

            result = cleanup(item, "dry-run")

            status = result["status"]

            require(
                status in {
                    "VERIFIED",
                    "PROTECTED",
                    "ALREADY_ABSENT"
                },
                "Unexpected dry-run result"
            )

            if status == "VERIFIED" and args.mode == "apply":

                current = {
                    entry["id"]
                    for entry in snapshots()
                }

                require(
                    snapshot in current,
                    "Snapshot no longer exists"
                )

                result = cleanup(item, "apply")

                status = result["status"]

                require(
                    status in {
                        "REMOVED",
                        "PROTECTED",
                        "ALREADY_ABSENT"
                    },
                    "Unexpected apply result"
                )

            counts[status] += 1

            log("  RESULT:", status)

        except Exception as exc:

            counts["ERROR"] += 1

            log("  ERROR:", str(exc))

    log("")
    log("=== CLEANUP EXECUTION SUMMARY ===")

    for key, count in counts.items():
        log(key + ":", count)

    require(
        counts["ERROR"] == 0,
        "One or more archives failed verification"
    )

    log("SOURCE CLEANUP EXECUTOR: SUCCESS")


if __name__ == "__main__":

    try:
        main()

    except Exception as exc:

        print(
            "CLEANUP ERROR: " + str(exc),
            file=sys.stderr
        )

        sys.exit(1)
