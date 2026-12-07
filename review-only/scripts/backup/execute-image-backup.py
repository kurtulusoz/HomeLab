#!/usr/bin/python3 -I

# REVIEW ONLY: execution intentionally blocked.
raise SystemExit("Review-only source: do not execute")

# HomeLab Image Backup Executor V1.2

import argparse
import hashlib
import json
import os
import re
import shlex
import shutil
import socket
import subprocess
import sys
import tempfile
import time

from pathlib import Path
from datetime import datetime, timezone

os.umask(0o077)

BASE = Path("/mnt/homelab/backups/contabo")
STAGING = BASE / "staging"
ARCHIVES = STAGING / "custom-images"
REGISTRY = BASE / "config/image-backup-registry.json"

KEY_DIR = Path("/etc/homelab/keys/contabo-ssh")
PLANNER = "/usr/local/libexec/homelab-backup/plan-image-backup.py"

REGISTRY_BACKUP = (
    "/usr/local/libexec/"
    "homelab-backup/backup-image-registry.sh"
)

REMOTE = "homelab-backup@203.0.113.10"

MIN_FREE_BYTES = 10 * 1024**3

SSH_ARGS = [
    "ssh",
    "-T",
    "-p", "4022",
    "-o", "IdentitiesOnly=yes",
    "-o", "BatchMode=yes",
    "-o", "StrictHostKeyChecking=yes",
    "-o", f"UserKnownHostsFile={KEY_DIR / 'known_hosts'}",
    "-o", "GlobalKnownHostsFile=/dev/null",
    "-o", "ConnectTimeout=15",
    "-o", "ServerAliveInterval=30",
    "-o", "ServerAliveCountMax=3"
]

def log(message):
    print(message, flush=True)

def require(condition, message):
    if not condition:
        raise RuntimeError(message)

def now():
    return datetime.now(timezone.utc).isoformat()

def run(args, timeout=120):
    subprocess.run(
        args,
        check=True,
        timeout=timeout,
        stdin=subprocess.DEVNULL
    )

def output(args, timeout=120):
    return subprocess.check_output(
        args,
        text=True,
        timeout=timeout,
        stdin=subprocess.DEVNULL
    )

def sha256_file(path):
    digest = hashlib.sha256()

    with path.open("rb") as f:
        for chunk in iter(
            lambda: f.read(4 * 1024 * 1024), b""
        ):
            digest.update(chunk)

    return digest.hexdigest()

def save_json(path, data):
    fd, name = tempfile.mkstemp(
        prefix=".registry-",
        dir=path.parent
    )

    temporary = Path(name)

    try:
        with os.fdopen(fd, "w") as f:
            json.dump(data, f, indent=2, sort_keys=True)
            f.write("\n")
            f.flush()
            os.fsync(f.fileno())

        temporary.chmod(0o600)
        os.replace(temporary, path)

        directory_fd = os.open(
            path.parent, os.O_RDONLY | os.O_DIRECTORY
        )

        try:
            os.fsync(directory_fd)
        finally:
            os.close(directory_fd)

    finally:
        temporary.unlink(missing_ok=True)

def remote_export(image_id):
    run(
        SSH_ARGS
        + [
            "-n",
            "-i", str(KEY_DIR / "image-control.key"),
            REMOTE,
            "export", image_id
        ],
        timeout=4500
    )

def transfer(digest, destination):
    rsync_ssh = shlex.join(
        SSH_ARGS
        + ["-i", str(KEY_DIR / "image-read.key")]
    )

    run(
        [
            "rsync",
            "-rtp",
            "--chmod=D700,F600",
            "--partial",
            "--bwlimit=5000",
            "--timeout=120",
            "-e", rsync_ssh,
            f"{REMOTE}:{digest}/",
            str(destination) + "/"
        ],
        timeout=7200
    )

def validate_archive(directory, image_id):
    digest = image_id.removeprefix("sha256:")

    archive_name = digest + ".tar.gz"
    metadata_name = digest + ".metadata.json"

    expected_files = {
        archive_name,
        metadata_name,
        "backup-manifest.txt",
        "SHA256SUMS"
    }

    require(
        {p.name for p in directory.iterdir()} == expected_files,
        "Unexpected archive directory contents"
    )

    for p in directory.iterdir():
        require(
            p.is_file() and not p.is_symlink(),
            f"Invalid archive file: {p.name}"
        )

    manifest = {}

    for line in (
        directory / "backup-manifest.txt"
    ).read_text().splitlines():

        key, value = line.split("=", 1)

        require(
            key not in manifest,
            "Duplicate manifest field"
        )

        manifest[key] = value

    require(
        manifest.get("backup_version") == "1.0",
        "Unsupported archive version"
    )

    require(
        manifest.get("backup_type") == "custom-image",
        "Invalid backup type"
    )

    require(
        manifest.get("hostname") == "vps-node.example",
        "Invalid source hostname"
    )

    require(
        manifest.get("image_id") == image_id,
        "Manifest image ID mismatch"
    )

    checksums = {}

    for line in (
        directory / "SHA256SUMS"
    ).read_text().splitlines():

        match = re.fullmatch(
            r"([a-f0-9]{64}) [ *](.+)",
            line
        )

        require(match is not None, "Invalid checksum line")

        checksum, filename = match.groups()

        require(
            filename in expected_files - {"SHA256SUMS"},
            "Unexpected checksum filename"
        )

        require(
            filename not in checksums,
            "Duplicate checksum filename"
        )

        checksums[filename] = checksum

    require(
        set(checksums) == expected_files - {"SHA256SUMS"},
        "Incomplete checksum coverage"
    )

    for filename, checksum in checksums.items():

        require(
            sha256_file(directory / filename) == checksum,
            f"Checksum mismatch: {filename}"
        )

        log(f"CHECKSUM OK: {filename}")

    archive = directory / archive_name

    require(
        archive.stat().st_size > 0,
        "Empty image archive"
    )

    require(
        int(manifest["archive_size_bytes"])
        == archive.stat().st_size,
        "Archive size mismatch"
    )

    metadata = json.loads(
        (directory / metadata_name).read_text()
    )

    require(
        isinstance(metadata, list) and len(metadata) == 1,
        "Invalid image metadata"
    )

    metadata = metadata[0]

    require(
        metadata.get("Id") == image_id,
        "Metadata image ID mismatch"
    )

    run(["gzip", "-t", str(archive)], timeout=1800)

    subprocess.run(
        ["tar", "-tzf", str(archive)],
        stdout=subprocess.DEVNULL,
        stdin=subprocess.DEVNULL,
        check=True,
        timeout=1800
    )

    log("GZIP AND TAR: OK")

    checksums["SHA256SUMS"] = sha256_file(
        directory / "SHA256SUMS"
    )

    return metadata, checksums

def restic_backup(directory, digest):
    raw = output(
        [
            "restic", "backup",
            "--host", "contabo",
            "--tag", "archive",
            "--tag", "custom-images",
            "--tag", "image-" + digest,
            "--json",
            str(directory)
        ],
        timeout=7200
    )

    summaries = []

    for line in raw.splitlines():
        item = json.loads(line)

        if item.get("message_type") == "summary":
            summaries.append(item)

    require(
        len(summaries) == 1,
        "Invalid Restic backup summary"
    )

    snapshot = summaries[0].get("snapshot_id", "")

    require(
        re.fullmatch(r"[a-f0-9]{8,64}", snapshot),
        "Invalid snapshot ID"
    )

    snapshots = json.loads(
        output([
            "restic", "snapshots",
            snapshot, "--json"
        ])
    )

    require(
        len(snapshots) == 1,
        "Snapshot resolution failed"
    )

    snapshot = snapshots[0]

    require(
        snapshot["hostname"] == "contabo",
        "Invalid snapshot hostname"
    )

    require(
        snapshot["paths"] == [str(directory)],
        "Invalid snapshot path"
    )

    require(
        {
            "archive",
            "custom-images",
            "image-" + digest
        }.issubset(set(snapshot.get("tags") or [])),
        "Invalid snapshot tags"
    )

    return snapshot["id"]

def verify_snapshot(snapshot, directory, checksums):

    for filename, expected in checksums.items():

        digest = hashlib.sha256()

        process = subprocess.Popen(
            [
                "restic", "dump",
                snapshot,
                str(directory / filename)
            ],
            stdout=subprocess.PIPE,
            stdin=subprocess.DEVNULL
        )

        try:
            for chunk in iter(
                lambda: process.stdout.read(
                    4 * 1024 * 1024
                ), b""
            ):
                digest.update(chunk)

            require(
                process.wait(timeout=60) == 0,
                "Restic dump failed"
            )

        finally:
            process.stdout.close()

            if process.poll() is None:
                process.kill()
                process.wait()

        require(
            digest.hexdigest() == expected,
            f"Restic content mismatch: {filename}"
        )

        log(f"RESTIC VERIFIED: {filename}")

def recover_existing_snapshot(directory, digest, checksums):

    snapshots = json.loads(
        output([
            "restic", "snapshots",
            "--host", "contabo",
            "--tag",
            "archive,custom-images,image-" + digest,
            "--json"
        ])
    )

    candidates = [
        item for item in snapshots
        if item["hostname"] == "contabo"
        and item["paths"] == [str(directory)]
        and {
            "archive",
            "custom-images",
            "image-" + digest
        }.issubset(set(item.get("tags") or []))
    ]

    if not candidates:
        log("No previous image snapshot found")
        return None

    candidates.sort(
        key=lambda item: item["time"],
        reverse=True
    )

    for item in candidates:

        snapshot = item["id"]

        require(
            re.fullmatch(r"[a-f0-9]{64}", snapshot),
            "Invalid recovery snapshot ID"
        )

        log("=== EXISTING SNAPSHOT RECOVERY ===")
        log(f"Candidate snapshot: {snapshot}")

        try:
            verify_snapshot(
                snapshot,
                directory,
                checksums
            )

        except Exception as exc:
            log(
                "WARNING: Existing snapshot verification failed: "
                + str(exc)
            )
            continue

        log("EXISTING SNAPSHOT: VERIFIED")
        log("Snapshot result: REUSED")

        return snapshot

    raise RuntimeError(
        "Previous snapshots exist but none passed verification. "
        "Manual investigation required."
    )


def backup_image(item, registry):

    image_id = item["image_id"]

    require(
        re.fullmatch(r"sha256:[a-f0-9]{64}", image_id),
        "Invalid image ID"
    )

    digest = image_id.removeprefix("sha256:")

    size = int(item["size_bytes"])

    require(size > 0, "Invalid image size")

    required = MIN_FREE_BYTES + size * 3

    require(
        shutil.disk_usage(STAGING).free >= required,
        "Insufficient encrypted staging space"
    )

    start = time.monotonic()

    log("")
    log("=== IMAGE BACKUP STARTED ===")
    log(f"Image ID: {image_id}")
    log("References: " + (
        ", ".join(item["references"]) or "UNTAGGED"
    ))

    remote_export(image_id)

    final = ARCHIVES / digest

    require(
        not final.is_symlink(),
        "Invalid final archive path"
    )

    if final.exists():

        require(final.is_dir(), "Invalid final directory")

        log("Reusing existing local archive")

        metadata, checksums = validate_archive(
            final, image_id
        )

    else:

        with tempfile.TemporaryDirectory(
            prefix=".partial-" + digest + "-",
            dir=ARCHIVES
        ) as temporary:

            temporary = Path(temporary)

            transfer(digest, temporary)

            metadata, checksums = validate_archive(
                temporary, image_id
            )

            require(
                not final.exists(),
                "Archive destination already exists"
            )

            os.rename(temporary, final)

    log("=== EXISTING RESTIC SNAPSHOT CHECK ===")

    snapshot = recover_existing_snapshot(
        final,
        digest,
        checksums
    )

    if snapshot is None:

        log("=== RESTIC IMAGE BACKUP ===")

        snapshot = restic_backup(final, digest)

        log(f"Snapshot: {snapshot}")

        log("=== RESTIC CONTENT VERIFICATION ===")

        verify_snapshot(snapshot, final, checksums)

        log("Snapshot result: CREATED")

    else:

        log(f"Recovered snapshot: {snapshot}")

    archive = final / (digest + ".tar.gz")

    registry["images"][image_id] = {
        "image_id": image_id,
        "references": sorted(item["references"]),
        "repo_digests": sorted(
            metadata.get("RepoDigests") or []
        ),
        "archive_sha256": checksums[archive.name],
        "archive_bytes": archive.stat().st_size,
        "snapshot_id": snapshot,
        "archive_path": str(archive),
        "metadata_path": str(
            final / (digest + ".metadata.json")
        ),
        "verified_at": now(),
        "verification": "restic-content-sha256"
    }

    registry["updated_at"] = now()

    save_json(REGISTRY, registry)

    log("REGISTRY UPDATE: SUCCESS")
    log(f"Registered images: {len(registry['images'])}")
    log(f"Duration: {int(time.monotonic() - start)} seconds")
    log("=== IMAGE BACKUP SUCCESS ===")

def main():

    parser = argparse.ArgumentParser()

    parser.add_argument(
        "--only",
        help="Back up one exact SHA256 image ID"
    )

    args = parser.parse_args()

    require(
        socket.gethostname().split(".")[0] == "homelab-node",
        "Unexpected hostname"
    )

    require(os.geteuid() == 0, "Root required")

    run(["mountpoint", "-q", str(STAGING)])

    require(
        os.environ.get("RESTIC_REPOSITORY")
        == str(BASE / "repository"),
        "Unexpected Restic repository"
    )

    require(
        not REGISTRY.is_symlink(),
        "Registry must not be a symlink"
    )

    require(
        not ARCHIVES.is_symlink(),
        "Archive directory must not be a symlink"
    )

    require(
        REGISTRY.stat().st_uid == 0
        and REGISTRY.stat().st_mode & 0o777 == 0o600,
        "Invalid registry permissions"
    )

    ARCHIVES.mkdir(mode=0o700, exist_ok=True)

    log("=== GENERATING FRESH IMAGE BACKUP PLAN ===")

    plan = json.loads(output([PLANNER], timeout=300))

    registry = json.loads(REGISTRY.read_text())

    candidates = plan["export_required"]

    log(f"Already backed up: {len(plan['already_backed_up'])}")
    log(f"Export required: {len(candidates)}")
    log(f"Public images: {len(plan['public_images'])}")

    for item in plan["missing_images"]:
        log(
            "WARNING: Missing image: "
            + item["container"] + " | " + item["image_id"]
        )

        require(
            item["status"] not in {"running", "restarting"},
            "Active container image is missing"
        )

    metadata_updates = plan["metadata_updates"]

    if args.only:
        metadata_updates = [
            item for item in metadata_updates
            if item["image_id"] == args.only
        ]

    if metadata_updates:

        log("=== IMAGE METADATA UPDATES ===")

        for item in metadata_updates:

            image_id = item["image_id"]

            previous = registry["images"][image_id]

            previous["references"] = sorted(
                item["references"]
            )

            previous["metadata_updated_at"] = now()

            log(
                "METADATA UPDATED: " + image_id
                + " | "
                + (
                    ", ".join(previous["references"])
                    or "UNTAGGED"
                )
            )

        registry["updated_at"] = now()

        save_json(REGISTRY, registry)

        log("METADATA REGISTRY UPDATE: SUCCESS")

    if args.only:

        require(
            re.fullmatch(r"sha256:[a-f0-9]{64}", args.only),
            "Invalid requested image ID"
        )

        if any(
            x["image_id"] == args.only
            for x in plan["already_backed_up"]
        ):
            log("ALREADY_BACKED_UP")

            log("=== REGISTRY BACKUP ===")

            run([REGISTRY_BACKUP], timeout=600)

            return

        candidates = [
            x for x in candidates
            if x["image_id"] == args.only
        ]

        require(
            len(candidates) == 1,
            "Requested image not found in backup plan"
        )

    candidates.sort(key=lambda x: x["size_bytes"])

    completed = 0

    for item in candidates:
        backup_image(item, registry)
        completed += 1

    log("")
    log("=== AUTOMATIC REGISTRY BACKUP ===")

    run([REGISTRY_BACKUP], timeout=600)

    log("REGISTRY BACKUP: SUCCESS")

    log("")
    log("=== IMAGE BACKUP EXECUTOR SUMMARY ===")
    log(f"Selected images: {len(candidates)}")
    log(f"Completed images: {completed}")
    log(f"Registered images: {len(registry['images'])}")
    log("=== IMAGE BACKUP EXECUTOR: SUCCESS ===")

if __name__ == "__main__":
    try:
        main()
    except Exception as exc:
        log(f"ERROR: {exc}")
        sys.exit(1)
