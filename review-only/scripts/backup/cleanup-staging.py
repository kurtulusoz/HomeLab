#!/usr/bin/python3 -I

# REVIEW ONLY: execution intentionally blocked.
raise SystemExit("Review-only source: do not execute")
# HomeLab Staging Cleanup Manager V1.0

import os
import sys
import json
import socket
import runpy
import shutil
import argparse

from pathlib import Path

os.umask(0o077)

DIR = Path("/usr/local/libexec/homelab-backup")

executor = runpy.run_path(
    str(DIR / "execute-source-cleanup.py")
)

BASE = executor["BASE"]
STAGING = executor["STAGING"]
ROOTS = executor["ROOTS"]

require = executor["require"]
safe_path = executor["safe_path"]

KEEP = {
    "databases": 3,
    "ssl": 2,
    "system": 2
}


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
        "weekly": {"ssl", "system"},
        "all": set(KEEP)
    }[args.scope]

    counts = {
        "PROTECTED": 0,
        "LEGACY_OR_INCOMPLETE": 0,
        "NO_SNAPSHOT": 0,
        "VERIFIED": 0,
        "REMOVED": 0,
        "ERROR": 0
    }

    snapshots = executor["snapshots"]()

    print("=== STAGING CLEANUP MANAGER ===")
    print("Mode:", args.mode)
    print("Scope:", args.scope)

    for kind in sorted(allowed):

        root = ROOTS[kind]

        safe_path(root, directory=True)

        directories = []

        for path in root.iterdir():

            if not executor["valid_id"](
                kind, path.name
            ):
                continue

            safe_path(path, directory=True)

            directories.append(path)

        directories.sort(
            key=lambda path: path.name,
            reverse=True
        )

        protected = {
            path.name
            for path in directories[:KEEP[kind]]
        }

        for path in directories:

            print("\nARCHIVE:", kind, path.name)

            if path.name in protected:

                counts["PROTECTED"] += 1
                print("  PROTECTED")
                continue

            checksum = path / "SHA256SUMS"
            manifest = path / "backup-manifest.txt"

            if (
                not checksum.is_file()
                or not manifest.is_file()
                or checksum.is_symlink()
                or manifest.is_symlink()
            ):

                counts["LEGACY_OR_INCOMPLETE"] += 1
                print("  LEGACY_OR_INCOMPLETE")
                continue

            try:

                safe_path(checksum)
                safe_path(manifest)

                require(
                    not os.path.ismount(path),
                    "Archive mountpoint detected"
                )

                device = path.stat().st_dev

                require(
                    device == STAGING.stat().st_dev,
                    "Unexpected filesystem"
                )

                item = {
                    "type": kind,
                    "archive": path.name,
                    "checksum": executor[
                        "sha256_file"
                    ](checksum)
                }

                snapshot = executor[
                    "select_snapshot"
                ](
                    item,
                    path,
                    snapshots,
                    {}
                )

                if snapshot is None:

                    counts["NO_SNAPSHOT"] += 1
                    print("  NO_SNAPSHOT")
                    continue

                checksums = executor[
                    "validate_local"
                ](item, path)

                for child in path.rglob("*"):

                    require(
                        child.stat().st_dev == device
                        and not os.path.ismount(child),
                        "Unexpected nested filesystem"
                    )

                executor["verify_snapshot"](
                    snapshot,
                    path,
                    checksums
                )

                print("  SNAPSHOT:", snapshot)

                if args.mode == "apply":

                    current = {
                        entry["id"]
                        for entry in executor[
                            "snapshots"
                        ]()
                    }

                    require(
                        snapshot in current,
                        "Snapshot no longer exists"
                    )

                    shutil.rmtree(path)

                    require(
                        not path.exists(),
                        "Cleanup incomplete"
                    )

                    counts["REMOVED"] += 1
                    print("  REMOVED")

                else:

                    counts["VERIFIED"] += 1
                    print("  VERIFIED")

            except Exception as exc:

                counts["ERROR"] += 1
                print("  ERROR:", str(exc))

    print("\n=== STAGING CLEANUP SUMMARY ===")

    for key, count in counts.items():
        print(key + ":", count)

    require(
        counts["ERROR"] == 0,
        "Staging cleanup verification failed"
    )

    print("STAGING CLEANUP: SUCCESS")


if __name__ == "__main__":

    try:
        main()

    except Exception as exc:

        print(
            "STAGING CLEANUP ERROR: " + str(exc),
            file=sys.stderr
        )

        sys.exit(1)
