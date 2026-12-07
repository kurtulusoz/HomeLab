#!/usr/bin/python3 -I

# REVIEW ONLY: execution intentionally blocked.
raise SystemExit("Review-only source: do not execute")
# HomeLab Source Cleanup Planner V1.1

import os
import sys
import re
import json
import socket
import hashlib
import subprocess

from pathlib import Path
from datetime import datetime

BASE = Path("/mnt/homelab/backups/contabo")
STAGING = BASE / "staging"

POLICIES = {
    "databases": 3,
    "ssl": 2,
    "system": 2,
    "custom-image": 0
}


def require(condition, message):
    if not condition:
        raise RuntimeError(message)


def sha256_file(path):

    digest = hashlib.sha256()

    with path.open("rb") as f:
        for chunk in iter(
            lambda: f.read(1024 * 1024), b""
        ):
            digest.update(chunk)

    return digest.hexdigest()


def read_manifest(path):

    result = {}

    for line in path.read_text().splitlines():

        key, sep, value = line.partition("=")

        require(
            sep and key not in result,
            "Invalid manifest"
        )

        result[key] = value

    return result


def valid_stamp(value):

    if not re.fullmatch(
        r"[0-9]{8}T[0-9]{6}Z", value
    ):
        return False

    try:
        datetime.strptime(value, "%Y%m%dT%H%M%SZ")
        return True

    except ValueError:
        return False


def load_snapshots():

    result = subprocess.check_output(
        ["restic", "snapshots", "--json"],
        stdin=subprocess.DEVNULL,
        timeout=300
    )

    return json.loads(result)


def inventory():

    result = []

    categories = {
        "databases": {"databases"},
        "configuration/ssl": {"ssl"},
        "configuration/system": {"system"},
        "custom-images": {"custom-image"}
    }

    for category, allowed in categories.items():

        root = STAGING / category

        if not root.exists():
            continue

        require(
            root.is_dir() and not root.is_symlink(),
            "Invalid archive root"
        )

        for directory in sorted(root.iterdir()):

            if directory.name.startswith("."):
                continue

            if directory.is_symlink():
                continue

            if not directory.is_dir():
                continue

            if category == "custom-images":

                if not re.fullmatch(
                    r"[a-f0-9]{64}", directory.name
                ):
                    continue

            elif not valid_stamp(directory.name):
                continue

            manifest = directory / "backup-manifest.txt"
            checksum = directory / "SHA256SUMS"

            if (
                not manifest.is_file()
                or not checksum.is_file()
                or manifest.is_symlink()
                or checksum.is_symlink()
            ):

                print(
                    "SKIP incomplete archive:",
                    directory,
                    file=sys.stderr
                )

                continue

            info = read_manifest(manifest)

            kind = info.get("backup_type")

            require(
                kind in allowed,
                "Unexpected archive type: " + str(directory)
            )

            require(
                info.get("hostname") == "vps-node.example",
                "Unexpected source hostname"
            )

            if kind == "custom-image":

                require(
                    info.get("image_id")
                    == "sha256:" + directory.name,
                    "Image identity mismatch"
                )

            else:

                require(
                    info.get("timestamp_utc")
                    == directory.name,
                    "Timestamp mismatch"
                )

            result.append({
                "type": kind,
                "archive": directory.name,
                "path": str(directory),
                "checksum": sha256_file(checksum)
            })

    return result


def main():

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
        "Unexpected Restic repository"
    )

    snapshots = load_snapshots()

    archives = inventory()

    registry = json.loads(
        (
            BASE /
            "config/image-backup-registry.json"
        ).read_text()
    )["images"]

    protected = set()

    for kind, keep in POLICIES.items():

        items = sorted(
            [
                item["archive"]
                for item in archives
                if item["type"] == kind
            ],
            reverse=True
        )

        protected.update(
            (kind, name)
            for name in items[:keep]
        )

    print("=== CLEANUP CANDIDATE PLAN ===")

    counts = {
        "PROTECTED": 0,
        "NO_SNAPSHOT": 0,
        "REGISTRY_MISMATCH": 0,
        "CANDIDATE": 0
    }

    for item in archives:

        kind = item["type"]

        name = item["archive"]

        matches = [
            snapshot for snapshot in snapshots
            if snapshot.get("hostname") == "contabo"
            and snapshot.get("paths") == [item["path"]]
        ]

        status = "NO_SNAPSHOT"
        selected = None

        if (kind, name) in protected:

            status = "PROTECTED"

        elif matches:

            matches.sort(
                key=lambda s: s.get("time", ""),
                reverse=True
            )

            if kind == "custom-image":

                entry = registry.get(
                    "sha256:" + name, {}
                )

                registered = entry.get(
                    "snapshot_id", ""
                )

                matches = [
                    snapshot for snapshot in matches
                    if registered
                    and snapshot["id"].startswith(
                        registered
                    )
                ]

                if not matches:

                    status = "REGISTRY_MISMATCH"

            if matches:

                selected = matches[0]

                status = "CANDIDATE"

        counts[status] += 1

        print(
            status,
            kind,
            name,
            "snapshot=" + (
                selected["id"][:12]
                if selected else "-"
            )
        )

        if selected:

            print(
                "  tags:",
                ",".join(selected.get("tags") or [])
            )

            print(
                "  SHA256SUMS:",
                item["checksum"]
            )

    print("\n=== CLEANUP PLAN SUMMARY ===")

    print("Archives:", len(archives))
    print("Restic snapshots:", len(snapshots))

    for status, count in counts.items():
        print(status + ":", count)

    print("Deleted archives: 0")

    print("CLEANUP CANDIDATE PLAN: COMPLETE")


if __name__ == "__main__":

    try:
        main()

    except Exception as exc:

        print(
            "PLANNER ERROR: " + str(exc),
            file=sys.stderr
        )

        sys.exit(1)
