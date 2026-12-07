#!/usr/bin/python3 -I

# REVIEW ONLY: execution intentionally blocked.
raise SystemExit("Review-only source: do not execute")

# HomeLab Image Backup Planner V1.0

import json
import os
import re
import socket
import subprocess
import sys

from pathlib import Path

os.umask(0o077)

BASE = Path("/mnt/homelab/backups/contabo")
KEY_DIR = Path("/etc/homelab/keys/contabo-ssh")
REGISTRY = BASE / "config/image-backup-registry.json"

REMOTE = "homelab-backup@203.0.113.10"

if socket.gethostname().split(".")[0] != "homelab-node":
    sys.exit("ERROR: Unexpected hostname")

if os.geteuid() != 0:
    sys.exit("ERROR: Root required")

subprocess.run(
    ["mountpoint", "-q", str(BASE / "staging")],
    check=True
)

if os.environ.get("RESTIC_REPOSITORY") != str(BASE / "repository"):
    sys.exit("ERROR: Unexpected Restic repository")

# Only explicitly recognized public repositories are excluded.
PUBLIC_REPOSITORIES = {
    "adminer",
    "certbot/certbot",
    "dpage/pgadmin4",
    "golang",
    "mariadb",
    "mysql",
    "mcuadros/ofelia",
    "memcached",
    "nginx",
    "postgres",
    "rabbitmq",
    "redis",
    "ghcr.io/mailcow/acme",
    "ghcr.io/mailcow/clamd",
    "ghcr.io/mailcow/dockerapi",
    "ghcr.io/mailcow/dovecot",
    "ghcr.io/mailcow/netfilter",
    "ghcr.io/mailcow/nginx",
    "ghcr.io/mailcow/olefy",
    "ghcr.io/mailcow/phpfpm",
    "ghcr.io/mailcow/postfix-tlspol",
    "ghcr.io/mailcow/postfix",
    "ghcr.io/mailcow/rspamd",
    "ghcr.io/mailcow/sogo",
    "ghcr.io/mailcow/unbound",
    "ghcr.io/mailcow/watchdog",
}

def repository(reference):
    name = reference.split("@", 1)[0]

    if ":" in name.rsplit("/", 1)[-1]:
        name = name.rsplit(":", 1)[0]

    if name.startswith("docker.io/"):
        name = name[len("docker.io/"):]

    if name.startswith("library/"):
        name = name[len("library/"):]

    return name

def control(*args):
    return subprocess.check_output(
        [
            "ssh",
            "-n",
            "-T",
            "-p", "4022",
            "-i", str(KEY_DIR / "image-control.key"),
            "-o", "IdentitiesOnly=yes",
            "-o", "BatchMode=yes",
            "-o", "StrictHostKeyChecking=yes",
            "-o", f"UserKnownHostsFile={KEY_DIR / 'known_hosts'}",
            "-o", "GlobalKnownHostsFile=/dev/null",
            "-o", "ConnectTimeout=15",
            "-o", "ServerAliveInterval=30",
            "-o", "ServerAliveCountMax=3",
            REMOTE,
            *args
        ],
        text=True,
        timeout=120
    )

registry = json.loads(REGISTRY.read_text())

if registry["registry_version"] != 1:
    sys.exit("ERROR: Unsupported registry version")

if registry["source_host"] != "vps-node.example":
    sys.exit("ERROR: Invalid registry source")

inventory = json.loads(control("inventory"))

if inventory["hostname"] != "vps-node.example":
    sys.exit("ERROR: Unexpected remote host")

if inventory["inventory_version"] != 1:
    sys.exit("ERROR: Unsupported inventory version")

snapshots = json.loads(
    subprocess.check_output(
        [
            "restic",
            "snapshots",
            "--host", "contabo",
            "--tag", "archive,custom-images",
            "--json"
        ],
        text=True,
        timeout=120
    )
)

snapshot_index = {
    item["id"]: item
    for item in snapshots
}

known_images = registry["images"]

result = {
    "plan_version": 1,
    "hostname": inventory["hostname"],
    "already_backed_up": [],
    "export_required": [],
    "public_images": [],
    "missing_images": [],
    "metadata_updates": []
}

available_ids = set()
container_refs = {}

for container in inventory["containers"]:
    container_refs.setdefault(
        container["image_id"], []
    ).append(container)

for image in inventory["images"]:

    image_id = image["image_id"]

    if not re.fullmatch(r"sha256:[a-f0-9]{64}", image_id):
        sys.exit("ERROR: Invalid image ID in inventory")

    available_ids.add(image_id)

    references = sorted(set(image["references"]))

    references = [
        ref for ref in references
        if ref != "<none>:<none>"
    ]

    usage = container_refs.get(image_id, [])

    classification_refs = references + [
        c["image_reference"] for c in usage
        if c.get("image_reference")
    ]

    entry = {
        "image_id": image_id,
        "references": references,
        "size_bytes": image["size_bytes"],
        "containers": usage
    }

    if (
        classification_refs
        and all(
            repository(ref) in PUBLIC_REPOSITORIES
            for ref in classification_refs
        )
        and image_id not in known_images
    ):
        result["public_images"].append(entry)
        continue

    previous = known_images.get(image_id)

    snapshot = None

    if previous:
        snapshot = snapshot_index.get(
            previous.get("snapshot_id")
        )

    valid = (
        previous is not None
        and previous.get("image_id") == image_id
        and snapshot is not None
        and any(
            previous.get("archive_path", "").startswith(
                path.rstrip("/") + "/"
            )
            for path in snapshot.get("paths", [])
        )
    )

    if valid:

        entry["snapshot_id"] = previous["snapshot_id"]

        result["already_backed_up"].append(entry)

        if references != sorted(previous.get("references", [])):
            result["metadata_updates"].append(entry)

    else:

        entry["reason"] = (
            "SNAPSHOT_MISSING_OR_INVALID"
            if previous else
            "NEW_IMAGE_ID"
        )

        result["export_required"].append(entry)

for container in inventory["containers"]:

    if container["image_id"] not in available_ids:

        result["missing_images"].append({
            "container": container["name"],
            "status": container["status"],
            "image_id": container["image_id"],
            "image_reference": container["image_reference"]
        })

for value in result.values():
    if isinstance(value, list):
        value.sort(key=lambda item: item["image_id"])

result["summary"] = {
    "inventory_images": len(inventory["images"]),
    "inventory_containers": len(inventory["containers"]),
    "already_backed_up": len(result["already_backed_up"]),
    "export_required": len(result["export_required"]),
    "public_images": len(result["public_images"]),
    "missing_images": len(result["missing_images"]),
    "metadata_updates": len(result["metadata_updates"]),
    "export_image_bytes": sum(
        item["size_bytes"]
        for item in result["export_required"]
    )
}

print(json.dumps(result, indent=2))
