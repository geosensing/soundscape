# /// script
# requires-python = ">=3.13"
# dependencies = ["openai>=2.14,<3", "pillow>=12"]
# ///
"""Complete the Delhi GoPro sample with Astra. No other images are eligible."""

import argparse
import fcntl
import hashlib
import json
import time
from itertools import batched
from pathlib import Path

from delhi_batch import (
    ASTRA,
    OUT,
    TERMINAL,
    collect,
    committed_cost,
    decode,
    download,
    inputs,
    request,
    reservation,
    save,
    usage_cost,
)
from delhi_compare import write
from PIL import Image

BUDGET = 99.0
SIZE = 600
WINDOW = 10


def inventory():
    frames, _ = inputs()
    index = {}
    for row in frames:
        path = Path(row["frame_path"])
        expected = (
            Path("output/frames_720p")
            / f"{row['video_id']}_{row['frame_number']:06d}.jpg"
        )
        if path != expected or path.is_symlink():
            raise ValueError(path)
        with Image.open(path) as im:
            if im.size != (1280, 720) or im.format != "JPEG":
                raise ValueError(path)
            im.verify()
        key = path.stem + "-" + hashlib.sha256(path.read_bytes()).hexdigest()[:16]
        index[key] = row
    if len(index) != 12728:
        raise ValueError("Unexpected frame inventory")
    return index


def unpack(folder, lines, expected, *, collecting=False):
    values = decode(lines, set(expected), ASTRA, review=True)
    usage = [json.loads(line)["response"]["body"]["usage"] for line in lines]
    cost = sum(usage_cost(ASTRA, u) for u in usage)
    missing = sum(v is None for v in values.values())
    summary = dict(estimated_usd=cost, n=len(values), unreadable=missing)
    if folder.name.startswith(("astra-full-", "astra-retry-")):
        save(folder / "usage.json", json.dumps(summary).encode())
        print(folder.name, summary, flush=True)
        if cost > reservation(ASTRA, "review", len(values)) or (
            not collecting and missing > len(values) * 0.35
        ):
            raise ValueError(f"Inspect cost or unreadable rate in {folder}")
    return values


def prepare(index, keys):
    payload = bytearray()
    for key in keys:
        jpeg = Path(index[key]["frame_path"]).read_bytes()
        if not key.endswith("-" + hashlib.sha256(jpeg).hexdigest()[:16]):
            raise ValueError("Image changed after inventory")
        obj = request(ASTRA, key, jpeg)
        obj["body"]["max_output_tokens"] = 128
        payload.extend(json.dumps(obj).encode() + b"\n")
    if len(payload) > 190_000_000:
        raise ValueError("Oversized batch")
    return bytes(payload)


def export(index, values, origin):
    records = []
    rows = []
    for key, frame in index.items():
        if key not in values:
            continue
        v = values[key]
        status = (
            "display_unreadable"
            if v is None
            else ("ok" if 30 <= v <= 130 else "out_of_range")
        )
        reading = dict(
            decibel=v if status == "ok" else None, status=status, confidence=None
        )
        records.append(
            {
                **frame,
                "reading": reading,
                "raw_db": v,
                "custom_id": key,
                "job": origin[key],
            }
        )
        rows.append(
            dict(
                frame_path=frame["frame_path"],
                video_id=frame["video_id"],
                frame_number=frame["frame_number"],
                timestamp_seconds=frame["timestamp_seconds"],
                **(frame.get("gps") or {}),
                raw_db=v,
                **reading,
                job=origin[key],
                custom_id=key,
            )
        )
    name = "astra_all" if len(records) == len(index) else "astra_progress"
    save(
        OUT / (name + ".json"),
        json.dumps(
            dict(model=ASTRA, reading_count=len(records), readings=records)
        ).encode(),
    )
    write(name + ".csv", rows)
    print(
        "Saved",
        len(rows),
        "of",
        len(index),
        "committed USD",
        round(committed_cost(), 4),
        flush=True,
    )


def run(submit, collecting=False):
    index = inventory()
    values = {}
    origin = {}
    for stage in ("smoke", "review"):
        folder = OUT / f"{ASTRA}-{stage}"
        lines = (folder / "results.jsonl").read_bytes().splitlines()
        keys = [json.loads(line)["custom_id"] for line in lines]
        if not set(keys) <= index.keys() or set(keys) & values.keys():
            raise ValueError("Unmatched or duplicate validation image")
        values.update(unpack(folder, lines, keys))
        origin.update(dict.fromkeys(keys, folder.name))
    if len(values) != 345:
        raise ValueError("Expected 345 stored Astra responses")
    groups = list(batched((k for k in index if k not in values), SIZE))
    print(
        "Reused",
        len(values),
        "new",
        len(index) - len(values),
        "groups",
        len(groups),
        flush=True,
    )
    if not submit and not collecting:
        sizes = [len(prepare(index, g)) for g in groups]
        print("Total bytes", sum(sizes), "largest batch", max(sizes))
        return
    from openai import OpenAI

    client = OpenAI(base_url="https://api.openai.com/v1", max_retries=0)
    reader = client.with_options(max_retries=4)
    pending = []
    rejected = []
    for i, keys in enumerate(groups):
        folder = OUT / f"astra-full-{i:03d}"
        if collecting:
            state = json.loads((folder / "job.json").read_text())
            if state["sha256"] != hashlib.sha256(prepare(index, keys)).hexdigest():
                raise ValueError(f"Payload changed for {folder}")
            if (folder / "errors.jsonl").exists():
                errors = (folder / "errors.jsonl").read_bytes().splitlines()
                failed = [json.loads(line)["custom_id"] for line in errors]
                if not set(failed) <= set(keys) or len(set(failed)) != len(failed):
                    raise ValueError(folder)
                rejected.extend(failed)
                keys = [key for key in keys if key not in failed]
                lines = (folder / "output.jsonl").read_bytes().splitlines()
                values.update(unpack(folder, lines, keys, collecting=True))
                origin.update(dict.fromkeys(keys, folder.name))
                continue
            job = (folder, state["id"], keys)
            if (folder / "results.jsonl").exists():
                finish(reader, job, values, origin, collecting=True)
            else:
                pending.append(job)
            continue
        reserve = reservation(ASTRA, "review", len(keys))
        if not (folder / "job.json").exists() and committed_cost() + reserve > BUDGET:
            while pending and committed_cost() + reserve > BUDGET:
                finish(reader, next_ready(reader, pending), values, origin)
        payload = prepare(index, keys)
        job = collect(client, folder, payload, reserve, submit_only=True, limit=BUDGET)
        print(folder.name, job, len(keys), flush=True)
        del payload
        pending.append((folder, job, keys))
        if len(pending) >= WINDOW or (folder / "results.jsonl").exists():
            finish(reader, next_ready(reader, pending), values, origin)
            export(index, values, origin)
    while pending:
        export(index, values, origin)
        finish(
            reader, next_ready(reader, pending), values, origin, collecting=collecting
        )
    if rejected:
        export(index, values, origin)
        folder = OUT / "astra-retry-001"
        state = json.loads((folder / "job.json").read_text())
        if state["sha256"] != hashlib.sha256(prepare(index, rejected)).hexdigest():
            raise ValueError("Retry does not match rejected requests")
        finish(reader, (folder, state["id"], rejected), values, origin, collecting=True)
    if values.keys() != index.keys():
        raise ValueError("Incomplete Astra coverage")
    export(index, values, origin)


def next_ready(reader, pending):
    # A few slow responses in the oldest batch must not block later uploads.
    while pending:
        for i, (folder, batch_id, _) in enumerate(pending):
            if (folder / "results.jsonl").exists():
                return pending.pop(i)
            status = reader.batches.retrieve(batch_id).status
            if status in TERMINAL:
                return pending.pop(i)
        time.sleep(30)
    raise ValueError("No outstanding jobs")


def finish(reader, job, values, origin, *, collecting=False):
    folder, batch_id, keys = job
    if set(keys) & values.keys():
        raise ValueError("Frame repeated across batches")
    values.update(
        unpack(folder, download(reader, folder, batch_id), keys, collecting=collecting)
    )
    origin.update(dict.fromkeys(keys, folder.name))


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    mode = parser.add_mutually_exclusive_group()
    mode.add_argument("--collect", action="store_true")
    mode.add_argument("--submit", action="store_true")
    args = parser.parse_args()
    with (OUT / "run.lock").open("a") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        run(args.submit, args.collect)
