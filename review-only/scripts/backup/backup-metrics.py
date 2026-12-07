#!/usr/bin/python3

# REVIEW ONLY: execution intentionally blocked.
raise SystemExit("Review-only source: do not execute")
# HomeLab Backup Metrics Manager V1.1

import os
import sys
import json
import time
import fcntl
import tempfile

from pathlib import Path

METRICS = Path("/var/lib/node_exporter/textfile_collector")
STATE = Path("/var/lib/homelab-backup/metrics")

JOBS = {
    "daily",
    "weekly",
    "retention",
    "cleanup_daily",
    "cleanup_weekly",
    "integrity_standard",
    "integrity_full",
    "test"
}

def atomic_write(path, content, mode):
    fd, temp = tempfile.mkstemp(
        prefix=".metrics-",
        dir=path.parent
    )

    try:
        with os.fdopen(fd, "w") as f:
            f.write(content)
            f.flush()
            os.fsync(f.fileno())

        os.chmod(temp, mode)
        os.replace(temp, path)

    finally:
        if os.path.exists(temp):
            os.unlink(temp)

def main():

    if os.geteuid() != 0:
        raise SystemExit("ERROR: Root required")

    if len(sys.argv) != 4:
        raise SystemExit(
            "Usage: backup-metrics.py JOB EXIT_CODE DURATION"
        )

    job = sys.argv[1]
    code = int(sys.argv[2])
    duration = int(sys.argv[3])

    if job not in JOBS:
        raise SystemExit("ERROR: Invalid job")

    if not 0 <= code <= 255 or duration < 0:
        raise SystemExit("ERROR: Invalid metric values")

    STATE.mkdir(mode=0o700, parents=True, exist_ok=True)

    if not METRICS.is_dir():
        raise SystemExit("ERROR: Metrics directory missing")

    state_file = STATE / f"{job}.json"
    metric_file = METRICS / f"homelab_backup_{job}.prom"

    with open(STATE / f"{job}.lock", "a") as lock:

        fcntl.flock(lock, fcntl.LOCK_EX)

        previous = {}

        if state_file.exists():
            previous = json.loads(state_file.read_text())

        now = int(time.time())
        success = int(code == 0)

        last_success = (
            now if success
            else previous.get("last_success", 0)
        )

        state = {
            "job": job,
            "success": success,
            "exit_code": code,
            "duration": duration,
            "last_run": now,
            "last_success": last_success
        }

        labels = f'{{task="{job}"}}'

        metrics = [
            ("homelab_backup_success", success),
            ("homelab_backup_exit_code", code),
            ("homelab_backup_duration_seconds", duration),
            ("homelab_backup_last_run_timestamp_seconds", now),
            (
                "homelab_backup_last_success_timestamp_seconds",
                last_success
            )
        ]

        output = "".join(
            f"{name}{labels} {value}\n"
            for name, value in metrics
        )

        atomic_write(
            state_file,
            json.dumps(state, indent=2) + "\n",
            0o600
        )

        atomic_write(metric_file, output, 0o644)

        print(f"Job: {job}")
        print(f"Success: {success}")
        print(f"Exit code: {code}")
        print(f"Duration: {duration}")
        print(f"Last success: {last_success}")
        print(f"Metric file: {metric_file}")
        print("BACKUP METRICS UPDATE: SUCCESS")

if __name__ == "__main__":
    main()
