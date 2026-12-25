"""Plan HCMC offline. Submit only with an explicit pilot or full-run option."""

import argparse
import csv
import fcntl
import hashlib
import json
import time
from collections import deque
from io import StringIO
from pathlib import Path

from meter_batch import (
    ASTRA,
    MAX_INPUT,
    OUT,
    TERMINAL,
    collect,
    committed_cost,
    decode,
    download,
    price,
    request,
    save,
    usage_cost,
)
from PIL import Image

ROOT = Path("data/frames_720p/hcmc")
PILOT = OUT / "pilot"


def inventory():
    with Path("data/archives/hcmc/frames_with_gps.csv").open() as stream:
        names = [r["frame_filename"] for r in csv.DictReader(stream)]
    if len(names) != 14203 or set(names) != {p.name for p in ROOT.glob("*.jpg")}:
        raise ValueError("Missing or unexpected images")
    if len(set(names)) != len(names):
        raise ValueError("Duplicate frames")
    index = {}
    for name in names:
        path = ROOT / name
        with Image.open(path) as im:
            if im.size != (1280, 720) or im.format != "JPEG":
                raise ValueError(path)
            im.verify()
        digest = hashlib.sha256(path.read_bytes()).hexdigest()
        index[path.stem + "-" + digest[:16]] = (path, digest)
    return index


def groups_by_size(index, keys):
    group = []
    size = 0
    for key in keys:
        path, _ = index[key]
        obj = request(ASTRA, key, b"")
        obj["body"]["max_output_tokens"] = 128
        encoded = 4 * ((path.stat().st_size + 2) // 3)
        length = len(json.dumps(obj).encode()) + 1 + encoded
        if group and (len(group) == 600 or size + length > 190_000_000):
            yield group
            group = []
            size = 0
        group.append(key)
        size += length
    if group:
        yield group


def prepare(index, keys):
    payload = bytearray()
    for key in keys:
        path, digest = index[key]
        jpeg = path.read_bytes()
        if hashlib.sha256(jpeg).hexdigest() != digest:
            raise ValueError(path)
        obj = request(ASTRA, key, jpeg)
        obj["body"]["max_output_tokens"] = 128
        payload.extend(json.dumps(obj).encode() + b"\n")
    if len(payload) > 190_000_000:
        raise ValueError("Oversized batch")
    return bytes(payload)


def export(lines, index, keys, folder, rows):
    values = decode(lines, set(keys), ASTRA, review=True)
    cost = 0.0
    writer = csv.writer(rows)
    if not rows.tell():
        writer.writerow(
            [
                "frame_filename",
                "sha256",
                "custom_id",
                "model",
                "batch_id",
                "status",
                "raw_db",
                "db",
            ]
        )
    job = json.loads((folder / "job.json").read_text())
    for line in lines:
        obj = json.loads(line)
        key = obj["custom_id"]
        usage = obj["response"]["body"]["usage"]
        cost += usage_cost(ASTRA, usage)
        path, digest = index[key]
        value = values[key]
        status = (
            "unreadable"
            if value is None
            else "ok" if 30 <= value <= 130 else "out_of_range"
        )
        writer.writerow(
            [
                path.name,
                digest,
                key,
                ASTRA,
                job["id"],
                status,
                value,
                value if status == "ok" else None,
            ]
        )
    summary = dict(
        estimated_usd=cost, n=len(values), unreadable=list(values.values()).count(None)
    )
    save(folder / "usage.json", json.dumps(summary).encode())
    output = OUT.parent / "readings.csv"
    if not output.exists() or rows.getvalue().count("\n") >= output.read_text().count(
        "\n"
    ):
        save(output, rows.getvalue().encode())
    print(folder.name, summary, "committed USD", committed_cost(), flush=True)
    if cost > len(keys) * 0.007 or summary["unreadable"] > 0.35 * len(keys):
        raise ValueError(f"Inspect cost or unreadable rate in {folder}")


def capacity(completed):
    if completed == 0:
        return 1
    return 3 if completed < 5 else 8


def record_progress(saved, counts):
    # Count each job once, even as results move from the queue to disk.
    sample = dict(
        time=time.time(),
        completed=saved + sum(c.completed for c in counts),
        failed=sum(c.failed for c in counts),
        active=len(counts),
    )
    with (OUT.parent / "throughput.jsonl").open("a") as stream:
        print(json.dumps(sample), file=stream)


def production(client, index, groups, rows, limit):
    # Retry only idempotent status and result reads, never uploads or job creation.
    reader = client.with_options(max_retries=5, timeout=60.0)
    waiting = deque()
    pending = {}
    completed = 0
    for i, keys in enumerate(groups):
        folder = OUT / f"astra-full-{i:03d}"
        if (folder / "job.json").exists():
            pending[folder] = keys
        else:
            waiting.append((folder, keys))

    # Reconcile every saved ticket before creating another billable job.
    for folder, keys in pending.items():
        state = json.loads((folder / "job.json").read_text())
        if (
            not state.get("id")
            or state["sha256"] != hashlib.sha256(prepare(index, keys)).hexdigest()
        ):
            raise RuntimeError(f"Check ticket before continuing: {folder}")

    saved = len(rows.getvalue().splitlines()) - 1
    previous = {}
    while pending or waiting:
        counts = []
        for folder, keys in list(pending.items()):
            ticket = json.loads((folder / "job.json").read_text())["id"]
            if not (folder / "results.jsonl").exists():
                job = reader.batches.retrieve(ticket)
                status = (
                    job.status,
                    job.request_counts.completed if job.request_counts else None,
                )
                if previous.get(ticket) != status:
                    print(folder.name, ticket, *status, flush=True)
                    previous[ticket] = status
                if job.status not in TERMINAL:
                    if job.request_counts is not None:
                        counts.append(job.request_counts)
                    continue
            lines = download(reader, folder, ticket)
            export(lines, index, keys, folder, rows)
            del pending[folder]
            completed += 1
            saved += len(keys)

        if len(counts) == len(pending):
            record_progress(saved, counts)
        slots = capacity(completed)
        if waiting and len(pending) < slots:
            folder, keys = waiting[0]
            reserve = len(keys) * price(ASTRA, 1280 * 2.5, 128)
            if committed_cost() + reserve <= limit:
                ticket = collect(
                    client,
                    folder,
                    prepare(index, keys),
                    reserve,
                    submit_only=True,
                    limit=limit,
                )
                pending[folder] = keys
                waiting.popleft()
                print(
                    folder.name,
                    ticket,
                    len(keys),
                    "active",
                    len(pending),
                    "limit",
                    slots,
                    flush=True,
                )
                continue
            if not pending:
                raise RuntimeError("Insufficient remaining budget for next group")
        if pending:
            time.sleep(60)


def run(submit, limit=None):
    index = inventory()
    ordered = list(index)
    pilot = [ordered[i * (len(index) - 1) // 9] for i in range(10)]
    groups = [pilot, *groups_by_size(index, (k for k in index if k not in pilot))]
    plan = []
    for group in groups:
        payload = prepare(index, group)
        plan.append(
            dict(
                keys=group,
                bytes=len(payload),
                sha256=hashlib.sha256(payload).hexdigest(),
            )
        )
    path = OUT.parent / "plan.json"
    data = json.dumps(plan, indent=2).encode()
    if path.exists() and path.read_bytes() != data:
        raise ValueError("Existing plan differs. Check previous jobs.")
    save(path, data)
    print(len(index), len(plan), max(p["bytes"] for p in plan))
    if not submit and limit is None:
        return
    from openai import OpenAI

    client = OpenAI(base_url="https://api.openai.com/v1", max_retries=0)
    reserve = len(pilot) * price(ASTRA, MAX_INPUT * 2.5, 128)
    results = PILOT / "results.jsonl"
    if limit is not None and not results.exists():
        raise ValueError("Complete and review the pilot first")
    if limit is None and any(OUT.glob("astra-full-*/job.json")):
        raise ValueError("Resume with the full run option to preserve results")
    if results.exists() and limit is not None:
        if json.loads((PILOT / "job.json").read_text())["sha256"] != plan[0]["sha256"]:
            raise ValueError("Pilot images changed")
        lines = results.read_bytes().splitlines()
    else:
        lines = collect(client, PILOT, prepare(index, pilot), reserve)
    rows = StringIO()
    export(lines, index, pilot, PILOT, rows)
    if limit is not None:
        production(client, index, groups[1:], rows, limit)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    mode = parser.add_mutually_exclusive_group()
    mode.add_argument("--submit-pilot", action="store_true")
    mode.add_argument(
        "--submit-full-usd", type=int, choices=range(1, 101), metavar="LIMIT"
    )
    args = parser.parse_args()
    OUT.mkdir(parents=True, exist_ok=True)
    with (OUT / "lock").open("a") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        run(args.submit_pilot, args.submit_full_usd)
