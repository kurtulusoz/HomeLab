#!/usr/bin/env python3

import json
import os
import subprocess
import sys
import tempfile
import time
from pathlib import Path

directory = Path(sys.argv[1])
server = sys.argv[2]

def docker(*args):
    return subprocess.check_output(
        ["docker", *args],
        text=True,
        timeout=20
    )

def escape(value):
    return str(value).replace(
        "\\", "\\\\"
    ).replace(
        "\n", "\\n"
    ).replace('"', '\\"')

def labels(**values):
    return ",".join(
        f'{key}="{escape(value)}"'
        for key, value in values.items()
    )

ids = docker("ps", "-aq").split()

containers = (
    json.loads(docker("inspect", *ids))
    if ids else []
)

lines = [
    "# HELP docker_container_info Docker container inventory.",
    "# TYPE docker_container_info gauge",
    "# HELP docker_container_running Container running status.",
    "# TYPE docker_container_running gauge",
    "# HELP docker_container_health_status Docker healthcheck status.",
    "# TYPE docker_container_health_status gauge",
    "# HELP docker_container_restart_count Docker container restart count.",
    "# TYPE docker_container_restart_count gauge",
    "# HELP docker_container_exit_code Docker container exit code.",
    "# TYPE docker_container_exit_code gauge",
    "# HELP docker_health_metrics_timestamp_seconds Last successful collection.",
    "# TYPE docker_health_metrics_timestamp_seconds gauge"
]

health_codes = {
    "unhealthy": 0,
    "healthy": 1,
    "starting": 2,
    "not-configured": 3
}

for container in containers:

    config = container["Config"]
    state = container["State"]
    metadata = config.get("Labels") or {}

    name = container["Name"].lstrip("/")
    project = metadata.get(
        "com.docker.compose.project", "standalone"
    )
    service = metadata.get(
        "com.docker.compose.service", name
    )

    health = (
        state.get("Health") or {}
    ).get("Status", "not-configured")

    status = state["Status"]
    running = int(state.get("Running", False))

    base = {
        "server": server,
        "project": project,
        "service": service,
        "container": name
    }

    identity = labels(**base)
    inventory = labels(
        **base,
        status=status,
        health=health
    )

    lines.extend([
        f"docker_container_info{{{inventory}}} 1",
        f"docker_container_running{{{identity}}} {running}",
        f"docker_container_health_status{{{identity}}} "
        f"{health_codes.get(health, 3)}",
        f"docker_container_restart_count{{{identity}}} "
        f"{container.get('RestartCount', 0)}",
        f"docker_container_exit_code{{{identity}}} "
        f"{state.get('ExitCode', 0)}"
    ])

lines.append(
    f'docker_health_metrics_timestamp_seconds'
    f'{{server="{server}"}} {int(time.time())}'
)

target = directory / "docker_health.prom"

fd, temporary = tempfile.mkstemp(
    prefix=".docker_health.",
    dir=directory
)

try:
    with os.fdopen(fd, "w") as output:
        output.write("\n".join(lines) + "\n")

    os.chmod(temporary, 0o644)
    os.replace(temporary, target)
finally:
    if os.path.exists(temporary):
        os.unlink(temporary)

print(f"Server: {server}")
print(f"Containers: {len(containers)}")
print(f"Metrics: {target}")
