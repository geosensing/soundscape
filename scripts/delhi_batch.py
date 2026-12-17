# /// script
# requires-python = ">=3.13"
# dependencies = ["openai>=2.14,<3", "pillow>=12"]
# ///
"""Compare two meter readers and recode Delhi in resumable OpenAI batches."""

import argparse
import base64
import csv
import fcntl
import hashlib
import json
import shutil
import time
from io import BytesIO
from itertools import batched
from pathlib import Path

from delhi_recovery import OUT, inputs
from PIL import Image

MINI = "gpt-5.4-mini-2026-03-17"
FULL = "gpt-5.4-2026-03-05"
SOL = "gpt-6.2-sol"
ASTRA = "gpt-6.3-astra"
TERMINAL = {"completed", "failed", "expired", "cancelled"}  # codespell:ignore
# USD per million Batch tokens, before any cache discounts.
RATES = {MINI: (0.375, 2.25), FULL: (1.25, 7.50), SOL: (1.0, 5.0), ASTRA: (4.0, 20.0)}
LIMIT = 40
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


def reservation(model, stage, count):
    if model == ASTRA and stage == "review":
        # All ten 1280x720 images used 1186 inputs under the same prompt.
        # Include the 30-minute cache write premium on every input token.
        return count * price(model, 1280 * 1.25, 128)
    amount = count * price(model, MAX_INPUT, output_cap(model))
    if model in (SOL, ASTRA):
        amount += count * MAX_INPUT * RATES[model][0] * 0.25 / 1_000_000
    return amount


def run_group(client, model, stage, frames, indices):
    data = bytearray()
    keys = {}
    for i in indices:
        path = Path(frames[i]["frame_path"])
        jpeg = path.read_bytes()
        key = f"{path.stem}-{hashlib.sha256(jpeg).hexdigest()[:16]}"
        keys[key] = i
        obj = request(model, key, jpeg)
        if model == ASTRA and stage == "review":
            obj["body"]["max_output_tokens"] = 128
        data.extend(json.dumps(obj).encode() + b"\n")
    if len(keys) != len(indices) or len(data) > 190_000_000:
        raise ValueError("Duplicate frames or oversized shard")
    reserve = reservation(model, stage, len(keys))
    folder = OUT / f"{model}-{stage}"
    print(folder, len(keys), "reserve USD", round(reserve, 4), flush=True)
    if client is None:
        return {}
    lines = collect(client, folder, bytes(data), reserve)
    values = decode(lines, keys.keys(), model, review=stage in ("smoke", "review"))
    usage = [json.loads(line)["response"]["body"]["usage"] for line in lines]
    cost = sum(usage_cost(model, u) for u in usage)
    summary = {
        "estimated_usd": cost,
        "n": len(keys),
        "unreadable": list(values.values()).count(None),
    }
    save(folder / "usage.json", json.dumps(summary).encode())
    print(summary, flush=True)
    if model == ASTRA and stage == "smoke" and cost > 0.10:
        raise ValueError("Astra pilot projects over $5 for 500 frames")
    if stage.isdigit() and summary["unreadable"] > 0.15 * len(keys):
        raise ValueError("Too many unreadable displays")
    return {keys[k]: v for k, v in values.items()}


def score(pred, gold):
    errors = [
        None if pred[i] is None else abs(pred[i] - float(r["final_decibel"]))
        for i, r in gold.items()
        if r["was_corrected"] == "true" and r["final_status"] == "ok"
    ]
    good = sum(e is not None and e <= 1 for e in errors)
    severe = sum(e is not None and e > 5 for e in errors)
    return good, severe, len(errors)


def evaluate(client, frames, gold, pilot, rest):
    predictions = {}
    scores = {}
    for model in (MINI, FULL):
        pred = run_group(client, model, "smoke", frames, pilot)
        # Ten frames test the response contract. Only the full review can
        # justify paying more for every remaining frame.
        pred.update(run_group(client, model, "review", frames, rest))
        if client is None:
            continue
        predictions[model] = pred
        good, severe, n = scores[model] = score(pred, gold)
        valid = all(v is None or 30 <= v <= 130 for v in pred.values())
        if valid and n and good >= 0.95 * n and severe <= 0.01 * n:
            return model, predictions, scores
    return None, predictions, scores


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--submit", action="store_true")
    mode = parser.add_mutually_exclusive_group()
    mode.add_argument("--production", action="store_true")
    mode.add_argument("--sol-review", action="store_true")
    mode.add_argument("--astra-pilot", action="store_true")
    mode.add_argument("--astra-review", action="store_true")
    args = parser.parse_args()
    OUT.mkdir(parents=True, exist_ok=True)
    with (OUT / "run.lock").open("a") as lock:
        try:
            fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError:
            raise SystemExit("Another Delhi run is active in this directory.") from None
        run(args)


def run(args):
    frames, gold = inputs()
    sizes = []
    for row in frames:
        path = Path(row["frame_path"])
        if (
            path
            != Path("data/frames_720p")
            / f"{row['video_id']}_{row['frame_number']:06d}.jpg"
        ):
            raise ValueError(path)
        with Image.open(path) as im:
            if im.size != (1280, 720) or im.format != "JPEG":
                raise ValueError(path)
            im.verify()
        sizes.append(path.stat().st_size)
    # Include the largest inputs and both old failure modes in the smoke test.
    by_size = sorted(gold, key=sizes.__getitem__)
    pilot = list(
        dict.fromkeys(
            [
                next(i for i in gold if gold[i]["ocr_status"] == s)
                for s in ("meter_not_found", "display_unreadable")
            ]
            + [by_size[-1], by_size[0]]
            + by_size[::70]
        )
    )[:10]
    rest = [i for i in gold if i not in pilot]
    production = [i for i in range(len(frames)) if i not in gold]
    from openai import OpenAI

    client = (
        OpenAI(max_retries=0, base_url="https://api.openai.com/v1")
        if args.submit
        else None
    )
    if args.astra_pilot:
        run_group(client, ASTRA, "smoke", frames, pilot)
        return
    if args.sol_review or args.astra_review:
        model, filename = (
            (ASTRA, "astra.csv") if args.astra_review else (SOL, "sol.csv")
        )
        if model == ASTRA:
            pilot_dir = OUT / f"{ASTRA}-smoke"
            if not (pilot_dir / "results.jsonl").exists():
                raise ValueError("Complete the pilot before the Astra review")
            used = json.loads((pilot_dir / "usage.json").read_text())["estimated_usd"]
            rest = rest[:335]
            if used + reservation(model, "review", len(rest)) > 3.12:
                raise ValueError("Astra review would exceed $3.12")
        pred = run_group(client, model, "smoke", frames, pilot)
        if client and sum(v is not None and 30 <= v <= 130 for v in pred.values()) < 5:
            raise ValueError("Inspect validation pilot")
        pred.update(run_group(client, model, "review", frames, rest))
        if client:
            with (OUT / filename).open("w", newline="") as f:
                writer = csv.writer(f)
                writer.writerow(["frame_path", model])
                for i in gold:
                    if i in pred:
                        writer.writerow([frames[i]["frame_path"], pred[i]])
            print(
                model,
                "within 1, over 5, total:",
                score(pred, {i: gold[i] for i in pred}),
            )
        return
    winner, predictions, scores = evaluate(client, frames, gold, pilot, rest)
    if client is None:
        for num, group in enumerate(batched(production, 500)):
            run_group(None, FULL, str(num * 500), frames, group)
        for model in (MINI, FULL):
            reserve = len(frames) * price(model, MAX_INPUT, MAX_OUTPUT)
            if model == FULL:
                reserve += len(gold) * price(MINI, MAX_INPUT, MAX_OUTPUT)
            print(model, "total reserve USD", round(reserve, 2))
        return
    with (OUT / "comparison.csv").open("w", newline="") as f:
        writer = csv.writer(f)
        writer.writerow(["frame_path", "explicit_review", "review_db", MINI, FULL])
        for i, label in gold.items():
            writer.writerow(
                [
                    frames[i]["frame_path"],
                    label["was_corrected"],
                    label["final_decibel"],
                    predictions.get(MINI, {}).get(i),
                    predictions.get(FULL, {}).get(i),
                ]
            )
    save(OUT / "scores.json", json.dumps(scores).encode())
    if winner is None:
        raise ValueError("Neither model passed review")
    print("within 1 dB, over 5 dB, reviewed:", scores, "selected:", winner)
    if not args.production:
        return
    pred = predictions[winner]
    for num, group in enumerate(batched(production, 500)):
        pred.update(run_group(client, winner, str(num * 500), frames, group))
    readings = [
        {
            **row,
            "reading": {
                "decibel": pred[i],
                "status": "ok" if pred[i] is not None else "display_unreadable",
                "confidence": None,
            },
        }
        for i, row in enumerate(frames)
    ]
    save(
        OUT / "openai.json",
        json.dumps(
            {"model": winner, "reading_count": len(readings), "readings": readings}
        ).encode(),
    )


if __name__ == "__main__":
    main()
