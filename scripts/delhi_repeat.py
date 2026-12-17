"""Use the stored Sol response plus exactly two fresh draws per frame."""

import argparse
import fcntl
import hashlib
import json
from pathlib import Path

from delhi_batch import OUT, SOL, collect, decode, request, save, usage_cost
from delhi_compare import load, write

FOLDER = OUT / "sol-repeat"
DRAWS = ("draw2", "draw3")


def sample():
    order = load(OUT / "comparison.csv")
    matched = {r["frame_path"]: r for r in load(OUT / "astra_comparison.csv")}
    rows = [
        matched[r["frame_path"]]
        for r in order
        if r["explicit_review"] == "true" and r["frame_path"] in matched
    ][:100]
    if len({r["frame_path"] for r in rows}) != 100:
        raise ValueError("Expected 100 different images")
    return rows


def prepare(rows):
    original = {}
    for stage in ("smoke", "review"):
        for line in (
            (OUT / f"{SOL}-{stage}" / "results.jsonl").read_bytes().splitlines()
        ):
            key = json.loads(line)["custom_id"]
            if key in original:
                raise ValueError("Duplicate baseline")
            original[key] = line
    first = decode(original.values(), original.keys(), SOL, review=True)
    payload = bytearray()
    keys = {}
    for row in rows:
        path = Path(row["frame_path"])
        jpeg = path.read_bytes()
        key = f"{path.stem}-{hashlib.sha256(jpeg).hexdigest()[:16]}"
        if first[key] != (float(row[SOL]) if row[SOL] else None):
            raise ValueError(f"First reading mismatch for {key}")
        for draw in DRAWS:
            uid = f"{draw}-{key}"
            obj = request(SOL, uid, jpeg)
            # Prior 500 responses used at most 58 tokens including reasoning.
            obj["body"]["max_output_tokens"] = 96
            payload.extend(json.dumps(obj).encode() + b"\n")
            keys[uid] = (row, draw)
    if len(keys) != 200 or len(payload) > 190_000_000:
        raise ValueError("Unexpected request count or file size")
    return bytes(payload), keys


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--submit", action="store_true")
    args = parser.parse_args()
    rows = sample()
    payload, keys = prepare(rows)
    # The same image dimensions and prompt used 1197 input tokens per request.
    reserve = len(keys) * (1280 * 1.25 + 96 * 5) / 1_000_000
    print(
        len(rows),
        "saved readings,",
        len(keys),
        "new requests,",
        len(payload),
        "bytes, USD reserve",
        reserve,
    )
    if not args.submit:
        return
    from openai import OpenAI

    with (OUT / "run.lock").open("a") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        client = OpenAI(max_retries=0, base_url="https://api.openai.com/v1")
        lines = collect(client, FOLDER, payload, reserve)
        usage = [json.loads(line)["response"]["body"]["usage"] for line in lines]
        cost = sum(usage_cost(SOL, u) for u in usage)
        save(
            FOLDER / "usage.json",
            json.dumps({"n": len(lines), "estimated_usd": cost}).encode(),
        )
        values = decode(lines, keys.keys(), SOL, review=True)
        for uid, v in values.items():
            row, draw = keys[uid]
            row[draw] = v
        write("sol_draws.csv", rows)
        print("Estimated USD", cost)


if __name__ == "__main__":
    main()
