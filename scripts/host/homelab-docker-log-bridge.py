#!/usr/bin/env python3

import datetime
import json
import logging
import os
import re
import signal
import subprocess
import threading
import time

from pathlib import Path
from logging.handlers import RotatingFileHandler

BASE = Path("/mnt/homelab/kubernetes/logging")
ROOT = BASE / "docker-logs"
STATE = BASE / "docker-bridge/state"

STOP = threading.Event()
WORKERS = {}

MAX_BYTES = 10 * 1024 * 1024
BACKUP_COUNT = 3
SCAN_INTERVAL = 15
MAX_LINE = 65536

logging.basicConfig(
    level=logging.INFO,
    format="%(asctime)s %(levelname)s %(message)s"
)

TIMESTAMP = re.compile(
    r"^(\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}"
    r"(?:\.\d{1,9})?Z)\s(.*)$"
)


def shutdown(*args):
    STOP.set()


signal.signal(signal.SIGTERM, shutdown)
signal.signal(signal.SIGINT, shutdown)


def timestamp_key(value):
    base, _, fraction = value.rstrip("Z").partition(".")
    return base + "." + fraction.ljust(9, "0")


def list_containers():
    output = subprocess.check_output(
        [
            "docker", "ps", "--no-trunc",
            "--format", "{{.ID}}\t{{.Names}}"
        ],
        text=True,
        timeout=15
    )

    result = {}

    for line in output.splitlines():
        cid, name = line.split("\t", 1)

        if not re.fullmatch(r"[a-f0-9]{64}", cid):
            continue

        if not re.fullmatch(r"[a-zA-Z0-9_.-]+", name):
            continue

        result[cid] = name

    return result


def initial_cursor():
    return (
        datetime.datetime.now(datetime.timezone.utc)
        - datetime.timedelta(minutes=10)
    ).strftime("%Y-%m-%dT%H:%M:%S.%fZ")


class Worker(threading.Thread):

    def __init__(self, cid, name):
        super().__init__(daemon=True)

        self.cid = cid
        self.name = name
        self.stop_event = threading.Event()
        self.process = None
        self.cursor_file = STATE / (cid + ".json")

        self.cursor = initial_cursor()
        self.cursor_count = 0

    def load_cursor(self):

        if not self.cursor_file.exists():
            return

        try:
            obj = json.loads(
                self.cursor_file.read_text()
            )

            assert obj["container_id"] == self.cid

            timestamp = obj["timestamp"]

            assert TIMESTAMP.match(timestamp + " test")

            self.cursor = timestamp
            self.cursor_count = int(obj["count"])

            assert self.cursor_count >= 0

        except Exception:
            logging.exception(
                "Invalid cursor for %s", self.name
            )
            raise

    def save_cursor(self):

        tmp = self.cursor_file.with_suffix(".tmp")

        obj = {
            "container_id": self.cid,
            "container": self.name,
            "timestamp": self.cursor,
            "count": self.cursor_count,
            "updated_at": time.time()
        }

        with tmp.open("w") as f:
            json.dump(obj, f)
            f.flush()
            os.fsync(f.fileno())

        os.replace(tmp, self.cursor_file)

    def stop(self):

        self.stop_event.set()

        if self.process and self.process.poll() is None:
            self.process.terminate()

    def run(self):

        logger = logging.getLogger(
            "container." + self.cid
        )

        logger.setLevel(logging.INFO)
        logger.propagate = False

        handler = None

        try:

            self.load_cursor()
            self.save_cursor()

            handler = RotatingFileHandler(
                ROOT / (self.name + ".log"),
                maxBytes=MAX_BYTES,
                backupCount=BACKUP_COUNT,
                encoding="utf-8"
            )

            handler.setFormatter(
                logging.Formatter("%(message)s")
            )

            logger.addHandler(handler)

            while not STOP.is_set() and \
                    not self.stop_event.is_set():

                resume_key = timestamp_key(self.cursor)
                remaining = self.cursor_count

                # Include the cursor timestamp in replay.
                # Subtract one nanosecond to avoid a
                # boundary ambiguity in Docker's since filter.
                base, fraction = resume_key.split(".")
                dt = datetime.datetime.strptime(
                    base, "%Y-%m-%dT%H:%M:%S"
                )

                ns = int(fraction)

                if ns == 0:
                    dt -= datetime.timedelta(seconds=1)
                    ns = 999999999
                else:
                    ns -= 1

                since = (
                    dt.strftime("%Y-%m-%dT%H:%M:%S")
                    + f".{ns:09d}Z"
                )

                logging.info(
                    "Following container: %s cursor=%s",
                    self.name, self.cursor
                )

                self.process = subprocess.Popen(
                    [
                        "docker", "logs",
                        "--follow",
                        "--timestamps",
                        "--since", since,
                        self.cid
                    ],
                    stdout=subprocess.PIPE,
                    stderr=subprocess.STDOUT,
                    text=True,
                    errors="replace",
                    bufsize=1
                )

                for line in self.process.stdout:

                    if STOP.is_set() or \
                            self.stop_event.is_set():
                        break

                    match = TIMESTAMP.match(
                        line.rstrip("\r\n")
                    )

                    if not match:
                        continue

                    timestamp, message = match.groups()
                    key = timestamp_key(timestamp)

                    if key < resume_key:
                        continue

                    if key == resume_key and remaining:
                        remaining -= 1
                        continue

                    record = {
                        "timestamp": timestamp,
                        "container": self.name,
                        "message": message[:MAX_LINE]
                    }

                    # Persist log before advancing cursor.
                    handler.acquire()

                    try:
                        payload = json.dumps(
                            record, ensure_ascii=False
                        )

                        entry = logging.LogRecord(
                            self.name, logging.INFO,
                            "", 0, payload, (), None
                        )

                        if handler.shouldRollover(entry):
                            handler.doRollover()

                        handler.stream.write(payload + "\n")
                        handler.stream.flush()
                        os.fsync(handler.stream.fileno())

                    finally:
                        handler.release()

                    if key == timestamp_key(self.cursor):
                        self.cursor_count += 1
                    else:
                        self.cursor = timestamp
                        self.cursor_count = 1

                    self.save_cursor()

                if self.process.poll() is None:
                    self.process.terminate()

                try:
                    rc = self.process.wait(timeout=5)
                except subprocess.TimeoutExpired:
                    self.process.kill()
                    rc = self.process.wait()

                if not STOP.is_set() and \
                        not self.stop_event.is_set():

                    logging.warning(
                        "Docker log stream closed: %s rc=%s",
                        self.name, rc
                    )

                self.stop_event.wait(5)

        except Exception:

            logging.exception(
                "Container worker failed: %s",
                self.name
            )

        finally:

            if self.process and \
                    self.process.poll() is None:

                self.process.terminate()

                try:
                    self.process.wait(timeout=5)
                except subprocess.TimeoutExpired:
                    self.process.kill()
                    self.process.wait()

            if handler:
                logger.removeHandler(handler)
                handler.close()


def main():

    if not ROOT.is_dir() or not STATE.is_dir():
        raise RuntimeError(
            "Log or cursor directory missing"
        )

    try:

        while not STOP.is_set():

            try:

                containers = list_containers()

                for cid, worker in list(WORKERS.items()):

                    if (
                        cid not in containers
                        or not worker.is_alive()
                        or worker.name != containers[cid]
                    ):

                        worker.stop()
                        worker.join(timeout=5)

                        if not worker.is_alive():
                            WORKERS.pop(cid)

                for cid, name in containers.items():

                    if cid in WORKERS:
                        continue

                    if any(
                        w.name == name
                        for w in WORKERS.values()
                    ):
                        continue

                    worker = Worker(cid, name)

                    WORKERS[cid] = worker
                    worker.start()

            except Exception:

                logging.exception(
                    "Container discovery failed"
                )

            STOP.wait(SCAN_INTERVAL)

    finally:

        for worker in WORKERS.values():
            worker.stop()

        for worker in WORKERS.values():
            worker.join(timeout=10)


if __name__ == "__main__":
    main()
