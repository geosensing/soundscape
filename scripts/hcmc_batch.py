"""Plan HCMC offline. Only --submit-pilot can send ten frames."""

import argparse
import csv
import fcntl
import hashlib
import json
from io import StringIO
from itertools import batched
from pathlib import Path

from meter_batch import (
    ASTRA,
    MAX_INPUT,
    OUT,
    collect,
    decode,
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


def export(lines, index, keys):
    values = decode(lines, set(keys), ASTRA, review=True)
    cost = 0.0
    rows = StringIO()
    writer = csv.writer(rows)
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
    job = json.loads((PILOT / "job.json").read_text())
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
    save(PILOT / "usage.json", json.dumps(summary).encode())
    save(OUT.parent / "readings.csv", rows.getvalue().encode())
    print(summary)


def run(submit):
    index = inventory()
    ordered = list(index)
    pilot = [ordered[i * (len(index) - 1) // 9] for i in range(10)]
    groups = [pilot, *batched((k for k in index if k not in pilot), 600)]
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
    if not submit:
        return
    from openai import OpenAI

    client = OpenAI(base_url="https://api.openai.com/v1", max_retries=0)
    reserve = len(pilot) * price(ASTRA, MAX_INPUT * 2.5, 128)
    lines = collect(client, PILOT, prepare(index, pilot), reserve)
    export(lines, index, pilot)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--submit-pilot", action="store_true")
    args = parser.parse_args()
    OUT.mkdir(parents=True, exist_ok=True)
    with (OUT / "lock").open("a") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        run(args.submit_pilot)
