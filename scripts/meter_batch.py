# /// script
# requires-python = ">=3.13"
# dependencies = ["openai>=2.14,<3", "pillow>=12"]
# ///
"""Delhi batch protocol from c309b66, isolated from the Delhi archive."""

import base64
import hashlib
import json
import shutil
import time
from io import BytesIO
from pathlib import Path

MINI = "gpt-5.4-mini-2026-03-17"
FULL = "gpt-5.4-2026-03-05"
SOL = "gpt-6.2-sol"
ASTRA = "gpt-6.3-astra"
TERMINAL = {"completed", "failed", "expired", "cancelled"}  # codespell:ignore
# USD per million Batch tokens, before any cache discounts.
RATES = {MINI: (0.375, 2.25), FULL: (1.25, 7.50), SOL: (1.0, 5.0), ASTRA: (4.0, 20.0)}
OUT = Path("data/annotations/hcmc/batches")
LIMIT = 0.25
MAX_INPUT = 2048
MAX_OUTPUT = 64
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


def output_cap(model):
    return {SOL: 1024, ASTRA: 512}.get(model, MAX_OUTPUT)


def price(model, n_in, n_out):
    a, b = RATES[model]
    return (a * n_in + b * n_out) / 1_000_000


def usage_cost(model, usage):
    cost = price(model, usage["input_tokens"], usage["output_tokens"])
    if model in (SOL, ASTRA):
        details = usage["input_tokens_details"]
        writes = details["cache_write_tokens_details"]
        # Reads and writes are included in input_tokens at the base rate above.
        cost += (
            RATES[model][0]
            * (
                0.25 * writes["ttl_30m_tokens"]
                + 1.5 * writes["ttl_12h_tokens"]
                - 0.95 * details["cached_tokens"]
            )
            / 1_000_000
        )
    return cost


def request(model, key, jpeg):
    image = "data:image/jpeg;base64," + base64.b64encode(jpeg).decode()
    content = [
        {"type": "input_text", "text": PROMPT},
        {"type": "input_image", "image_url": image, "detail": "high"},
    ]
    body = {
        "model": model,
        "store": False,
        "reasoning": {"effort": "low" if model in (SOL, ASTRA) else "none"},
        "max_output_tokens": output_cap(model),
        "input": [{"role": "user", "content": content}],
        "text": {"format": FORMAT},
    }
    return {"method": "POST", "url": ENDPOINT, "custom_id": key, "body": body}


def decode(lines, expected, model, *, review=False):
    results = {}
    for line in lines:
        obj = json.loads(line)
        key = obj["custom_id"]
        if key not in expected or key in results or obj.get("error"):
            raise ValueError(f"Unexpected, duplicate or failed request {key}")
        response = obj["response"]
        body = response["body"]
        if (
            response["status_code"] != 200
            or body["status"] != "completed"
            or body["model"] != model
        ):
            raise ValueError(f"Incomplete or wrong model: {key}")
        (text,) = [
            part["text"]
            for item in body["output"]
            if item["type"] == "message"
            for part in item["content"]
            if part["type"] == "output_text"
        ]
        number = json.loads(text)["tenths"]
        if number is not None and (
            type(number) is not int or (not review and not 300 <= number <= 1300)
        ):
            raise ValueError(f"Invalid display value: {key}")
        usage = body["usage"]
        n_in, n_out = usage["input_tokens"], usage["output_tokens"]
        if not 0 < n_in <= MAX_INPUT or not 0 < n_out <= output_cap(model):
            raise ValueError(f"Token allowance exceeded: {key}")
        results[key] = None if number is None else number / 10
    if results.keys() != expected:
        raise ValueError("Missing responses")
    return results


def save(path, data):
    tmp = path.with_suffix(".tmp")
    tmp.write_bytes(data)
    tmp.replace(path)


def committed_cost():
    """Charge pending jobs in full until downloaded usage replaces the reserve."""
    total = 0
    for ticket in OUT.glob("*/job.json"):
        usage = ticket.with_name("usage.json")
        if usage.exists() and (
            ticket.with_name("results.jsonl").exists()
            or (
                ticket.with_name("output.jsonl").exists()
                and ticket.with_name("errors.jsonl").exists()
            )
        ):
            total += json.loads(usage.read_text())["estimated_usd"]
        else:
            total += json.loads(ticket.read_text())["reserve"]
    return total


def collect(client, folder, payload, reserve, *, submit_only=False, limit=LIMIT):
    folder.mkdir(exist_ok=True)
    ticket = folder / "job.json"
    digest = hashlib.sha256(payload).hexdigest()
    if not ticket.exists():
        if shutil.disk_usage(OUT).free < 1_000_000_000:
            raise RuntimeError("Less than 1 GB free")
        if committed_cost() + reserve > limit:
            raise RuntimeError("Grant ceiling exceeded")
        upload = client.files.create(
            file=("meter.jsonl", BytesIO(payload)), purpose="batch"
        )
        state = {"sha256": digest, "file": upload.id, "reserve": reserve}
        # An interrupted POST can still be billed. Never resubmit an uncertain job.
        with ticket.open("x") as f:
            json.dump(state, f)
        batch = client.batches.create(
            input_file_id=upload.id,
            endpoint=ENDPOINT,
            completion_window="24h",
            metadata={"run": folder.name, "digest": digest},
        )
        state["id"] = batch.id
        save(ticket, json.dumps(state).encode())
    state = json.loads(ticket.read_text())
    if state["sha256"] != digest or "id" not in state:
        raise RuntimeError(
            f"Check payload and provider job for {ticket} before continuing"
        )
    if submit_only:
        return state["id"]
    return download(client, folder, state["id"])


def download(client, folder, batch_id):
    raw = folder / "results.jsonl"
    if not raw.exists():
        previous = None
        while True:
            job = client.batches.retrieve(batch_id)
            if job.status != previous:
                print(folder.name, batch_id, job.status, flush=True)
                previous = job.status
            if job.status in TERMINAL:
                break
            time.sleep(60)
        save(folder / "status.json", job.model_dump_json().encode())
        for file_id, name in [
            (job.output_file_id, "output"),
            (job.error_file_id, "errors"),
        ]:
            if file_id:
                save(folder / f"{name}.jsonl", client.files.content(file_id).content)
        if job.status != "completed" or job.error_file_id or not job.output_file_id:
            raise RuntimeError(f"Inspect partial results in {folder}")
        (folder / "output.jsonl").replace(raw)
    return raw.read_bytes().splitlines()
