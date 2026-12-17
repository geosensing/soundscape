"""Plan, submit or retrieve only the outstanding Delhi Astra batches."""

import argparse
import base64
import fcntl
import hashlib
import json
import shutil
import time
from io import BytesIO
from pathlib import Path

from soundscape.meter import (
    ASTRA,
    BATCHES,
    OUT,
    batch,
    downloaded,
    inventory,
    pilot,
    price,
    production,
    save,
)

BUDGET = 99.0
TERMINAL = {"completed", "failed", "expired", "cancelled"}  # codespell:ignore
ENDPOINT = "/v1/responses"
PROMPT = (
    "Transcribe the large LCD sound level in dB, including the decimal digit. "
    "Return tenths of a decibel as an integer (65.4 becomes 654). "
    "Use null if missing, obscured, ambiguous or unreadable. Never guess."
)
FORMAT = {
    "type": "json_schema",
    "name": "meter",
    "strict": True,
    "schema": {
        "type": "object",
        "properties": {"tenths": {"type": ["integer", "null"]}},
        "required": ["tenths"],
        "additionalProperties": False,
    },
}


def request(key, jpeg):
    image = "data:image/jpeg;base64," + base64.b64encode(jpeg).decode()
    content = [
        {"type": "input_text", "text": PROMPT},
        {"type": "input_image", "image_url": image, "detail": "high"},
    ]
    body = {
        "model": ASTRA,
        "store": False,
        "reasoning": {"effort": "low"},
        "max_output_tokens": 128,
        "input": [{"role": "user", "content": content}],
        "text": {"format": FORMAT},
    }
    return {"method": "POST", "url": ENDPOINT, "custom_id": key, "body": body}


def prepare(index, keys):
    payload = bytearray()
    for key in keys:
        jpeg = Path(index[key][0]["frame_path"]).read_bytes()
        if not key.endswith("-" + hashlib.sha256(jpeg).hexdigest()[:16]):
            raise ValueError("Image changed after inventory")
        obj = request(key, jpeg)
        payload.extend(json.dumps(obj).encode() + b"\n")
    if len(payload) > 190_000_000:
        raise ValueError("Oversized batch")
    return bytes(payload)


def committed_cost():
    """Charge pending jobs in full until downloaded usage replaces the reserve."""
    total = 0
    for ticket in BATCHES.glob("*/*/job.json"):
        usage = ticket.with_name("usage.json")
        if usage.exists() and downloaded(ticket.parent):
            total += json.loads(usage.read_text())["estimated_usd"]
        else:
            total += json.loads(ticket.read_text())["reserve"]
    return total


def submit(client, folder, payload, reserve):
    if shutil.disk_usage(OUT).free < 1_000_000_000:
        raise RuntimeError("Less than 1 GB free")
    if committed_cost() + reserve > BUDGET:
        raise RuntimeError("Grant ceiling exceeded")
    folder.mkdir()
    ticket = folder / "job.json"
    digest = hashlib.sha256(payload).hexdigest()
    upload = client.files.create(
        file=("meter.jsonl", BytesIO(payload)), purpose="batch"
    )
    state = {"sha256": digest, "file": upload.id, "reserve": reserve}
    # Record intent before the billable POST. A timeout requires manual reconciliation.
    with ticket.open("x") as f:
        json.dump(state, f)
    job = client.batches.create(
        input_file_id=upload.id,
        endpoint=ENDPOINT,
        completion_window="24h",
        metadata={"run": folder.name, "digest": digest},
    )
    save(ticket, json.dumps(dict(state, id=job.id)).encode())
    print(folder.name, job.id)


def collect(client, folder, state, keys):
    while True:
        job = client.batches.retrieve(state["id"])
        if job.status in TERMINAL:
            break
        time.sleep(30)
    save(folder / "status.json", job.model_dump_json().encode())
    for file_id, name in [
        (job.output_file_id, "output"),
        (job.error_file_id, "errors"),
    ]:
        if file_id:
            save(folder / f"{name}.jsonl", client.files.content(file_id).content)
    if job.status != "completed" or not job.output_file_id:
        raise RuntimeError(f"Inspect partial results in {folder}")
    if not job.error_file_id:
        (folder / "output.jsonl").replace(folder / "results.jsonl")
    values, failed, cost = batch(folder, ASTRA)
    if (
        set(keys) != set(values).union(failed)
        or cost["estimated_usd"] > state["reserve"]
    ):
        raise ValueError(f"Inspect IDs or cost in {folder}")
    summary = dict(
        estimated_usd=cost["estimated_usd"],
        n=len(values),
        unreadable=list(values.values()).count(None),
    )
    save(folder / "usage.json", json.dumps(summary).encode())


def run(mode):
    index = inventory()
    baseline, _, _ = pilot(ASTRA)
    todo = []
    pending = []
    for folder, keys, results, cost in production(index, baseline):
        ticket = folder / "job.json"
        if results is not None:
            if cost["estimated_usd"] > json.loads(ticket.read_text())["reserve"]:
                raise ValueError(f"Over budget: {folder}")
            continue
        if ticket.exists():
            state = json.loads(ticket.read_text())
            if (
                "id" not in state
                or state["sha256"] != hashlib.sha256(prepare(index, keys)).hexdigest()
            ):
                raise RuntimeError(f"Reconcile the existing job in {folder}")
            pending.append((folder, state, keys))
        else:
            if folder.exists() or (OUT / "readings.parquet").exists():
                raise RuntimeError(
                    f"Missing job ticket for {folder}. Restore the archive."
                )
            # Include the 30 minute cache write premium on every input token.
            todo.append((folder, keys, len(keys) * price(ASTRA, 1280 * 1.25, 128)))
    print(
        "Pending jobs:",
        len(pending),
        "New frames:",
        sum(len(k) for _, k, _ in todo),
        "USD reserve:",
        round(sum(c for _, _, c in todo), 4),
    )
    if mode == "plan" or (mode == "collect" and not pending):
        return
    if mode == "submit" and not todo:
        return
    from openai import OpenAI

    client = OpenAI(base_url="https://api.openai.com/v1", max_retries=0)
    if mode == "collect":
        for folder, state, keys in pending:
            collect(client.with_options(max_retries=4), folder, state, keys)
        return
    for folder, keys, reserve in todo[: max(0, 10 - len(pending))]:
        submit(client, folder, prepare(index, keys), reserve)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument(
        "mode", choices=["plan", "submit", "collect"], default="plan", nargs="?"
    )
    args = parser.parse_args()
    with (BATCHES / "run.lock").open("a") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        run(args.mode)
