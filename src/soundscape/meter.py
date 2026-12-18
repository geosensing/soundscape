"""Read the Delhi meter archive by image identity, independent of response order."""

import csv
import hashlib
import json
from itertools import batched
from pathlib import Path

from PIL import Image

OUT = Path("data/annotations")
BATCHES = OUT / "batches"
DERIVED = Path("data/derived")
GEMINI = BATCHES / "gemini"
SOURCE = GEMINI / "delhi_full_12728_3-flash-preview_20260523_190001.json"
IMAGES = Path("data/frames_720p")
REVIEW = OUT / "human/first_review.csv"
SECOND = OUT / "human/second_review.csv"

MINI = "gpt-5.4-mini-2026-03-17"
FULL = "gpt-5.4-2026-03-05"
SOL = "gpt-6.2-sol"
ASTRA = "gpt-6.3-astra"
# USD per million Batch tokens, before any cache discounts.
RATES = {MINI: (0.375, 2.25), FULL: (1.25, 7.50), SOL: (1.0, 5.0), ASTRA: (4.0, 20.0)}

GROUP = {MINI: "gpt54", FULL: "gpt54", SOL: "sol", ASTRA: "astra"}


def load(path):
    with path.open(encoding="utf-8-sig") as f:
        return list(csv.DictReader(f))


def write(path, rows):
    path.parent.mkdir(parents=True, exist_ok=True)
    tmp = path.with_suffix(path.suffix + ".tmp")
    with tmp.open("w", newline="") as f:
        writer = csv.DictWriter(f, fieldnames=list(rows[0]))
        writer.writeheader()
        writer.writerows(rows)
    tmp.replace(path)


def save(path, data):
    tmp = path.with_suffix(path.suffix + ".tmp")
    tmp.write_bytes(data)
    tmp.replace(path)


def review_path(path):
    # Human exports identify the original 720p JPEG by filename.
    return str(IMAGES / Path(path).name)


def inventory():
    """Key each verified JPEG by the exact identifier used for inference."""
    frames = json.loads(SOURCE.read_text())["readings"]
    index = {}
    for row in frames:
        path = Path(row["frame_path"])
        expected = IMAGES / f"{row['video_id']}_{row['frame_number']:06d}.jpg"
        if path != expected or path.is_symlink():
            raise ValueError(path)
        with Image.open(path) as im:
            if im.size != (1280, 720) or im.format != "JPEG":
                raise ValueError(path)
            im.verify()
        digest = hashlib.sha256(path.read_bytes()).hexdigest()
        index[f"{path.stem}-{digest[:16]}"] = (row, digest)
    if len(index) != len(frames) or len(index) != 12728:
        raise ValueError("Unexpected frame inventory")
    return index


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


def batch(folder, model):
    """Reconcile a saved job with its responses, rejected requests and token ledger."""
    job = json.loads((folder / "job.json").read_text())
    status = json.loads((folder / "status.json").read_text())
    counts = status["request_counts"]
    if status["id"] != job["id"] or status["status"] != "completed":
        raise ValueError(f"Wrong or incomplete job in {folder}")
    errors = folder / "errors.jsonl"
    rejected = (
        [json.loads(line)["custom_id"] for line in errors.read_bytes().splitlines()]
        if errors.exists()
        else []
    )
    path = folder / ("output.jsonl" if rejected else "results.jsonl")
    results = {}
    total = 0
    for line in path.read_bytes().splitlines():
        obj = json.loads(line)
        key = obj["custom_id"]
        if key in results or obj.get("error") or obj["response"]["status_code"] != 200:
            raise ValueError(f"Duplicate or failed response {key}")
        body = obj["response"]["body"]
        if body["status"] != "completed" or body["model"] != model:
            raise ValueError(f"Incomplete or wrong model for {key}")
        (text,) = [
            part["text"]
            for item in body["output"]
            if item["type"] == "message"
            for part in item["content"]
            if part["type"] == "output_text"
        ]
        number = json.loads(text)["tenths"]
        if number is not None and type(number) is not int:
            raise ValueError(f"Invalid display value for {key}")
        results[key] = None if number is None else number / 10
        usage = body["usage"]
        if not 0 < usage["input_tokens"] <= 2048 or not 0 < usage["output_tokens"] <= {
            SOL: 1024,
            ASTRA: 512,
        }.get(model, 64):
            raise ValueError(f"Token allowance exceeded for {key}")
        total += usage_cost(model, usage)
    if (
        len(results) != counts["completed"]
        or len(rejected) != counts["failed"]
        or len(set(results).union(rejected)) != counts["total"]
        or len(results) + len(rejected) != counts["total"]
    ):
        raise ValueError(f"Request counts disagree for {folder}")
    ledger = folder / "usage.json"
    if ledger.exists():
        recorded = json.loads(ledger.read_text())["estimated_usd"]
        if abs(total - recorded) > 1e-6:
            raise ValueError(f"Cost mismatch in {folder}")
    cost = dict(
        batch_id=job["id"],
        model=model,
        folder=str(folder.relative_to(BATCHES)),
        frames=len(results),
        failed=len(rejected),
        estimated_usd=round(total, 8),
    )
    return results, rejected, cost


def pilot(model):
    values = {}
    costs = []
    jobs = {}
    for stage in ("smoke", "review"):
        group, failed, cost = batch(BATCHES / GROUP[model] / f"{model}-{stage}", model)
        if failed or values.keys() & group.keys():
            raise ValueError(f"Overlapping or failed {model} pilot")
        values.update(group)
        costs.append(cost)
        jobs.update(dict.fromkeys(group, cost["batch_id"]))
    if len(values) != (345 if model == ASTRA else 500):
        raise ValueError(f"Incomplete {model} pilot")
    return values, costs, jobs


def production(index, pilot_values):
    """Restore original group boundaries, keeping failed requests for one retry."""
    if not pilot_values.keys() <= index.keys():
        raise ValueError("Pilot JPEGs differ from the production inventory")
    remaining = (key for key in index if key not in pilot_values)
    rejected = []
    complete = True
    for i, keys in enumerate(batched(remaining, 600)):
        folder = BATCHES / "astra" / f"astra-full-{i:03d}"
        if not downloaded(folder):
            complete = False
            yield folder, keys, None, None
            continue
        values, failed, cost = batch(folder, ASTRA)
        if set(keys) != set(values).union(failed):
            raise ValueError(f"Wrong frame IDs in {folder}")
        rejected.extend(failed)
        yield folder, keys, values, cost
    if complete and rejected:
        folder = BATCHES / "astra/astra-retry-001"
        if not downloaded(folder):
            yield folder, rejected, None, None
            return
        values, failed, cost = batch(folder, ASTRA)
        if failed or set(values) != set(rejected):
            raise ValueError("Retry did not resolve the rejected requests")
        yield folder, rejected, values, cost


def downloaded(folder):
    return (folder / "results.jsonl").exists() or (
        (folder / "output.jsonl").exists() and (folder / "errors.jsonl").exists()
    )
