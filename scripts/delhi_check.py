# /// script
# requires-python = ">=3.13"
# dependencies = ["pyarrow"]
# ///
"""Verify each response against its JPEG, then attach existing road metadata."""

import csv
import hashlib
import json
from collections import Counter
from pathlib import Path

import pyarrow as pa
import pyarrow.parquet as pq
from delhi_recovery import OUT, SOURCE, review_path


def raw_responses():
    results = {}
    costs = []
    for ticket in sorted(OUT.glob("*/job.json")):
        path = ticket.with_name("results.jsonl")
        if not path.exists():
            path = ticket.with_name("output.jsonl")
        if not path.parent.name.startswith(
            ("astra-full-", "astra-retry-", "gpt-6.3-astra-")
        ):
            continue
        job = json.loads(path.with_name("job.json").read_text())
        status = json.loads(path.with_name("status.json").read_text())
        counts = status["request_counts"]
        if (
            status["id"] != job["id"]
            or status["status"] != "completed"
            or counts["completed"] + counts["failed"] != counts["total"]
        ):
            raise ValueError(path)
        total = 0
        lines = path.read_bytes().splitlines()
        if len(lines) != counts["completed"]:
            raise ValueError(path)
        for line in lines:
            obj = json.loads(line)
            key = obj["custom_id"]
            body = obj["response"]["body"]
            if (
                key in results
                or body["model"] != "gpt-6.3-astra"
                or body["status"] != "completed"
            ):
                raise ValueError(key)
            texts = [
                part["text"]
                for item in body["output"]
                for part in item.get("content", [])
                if part["type"] == "output_text"
            ]
            (text,) = texts
            digits = json.loads(text)["tenths"]
            results[key] = (digits, job["id"], path.parent.name)
            u = body["usage"]
            d = u["input_tokens_details"]
            w = d["cache_write_tokens_details"]
            uncached = u["input_tokens"] - d["cached_tokens"] - d["cache_write_tokens"]
            total += (
                4 * uncached
                + 0.2 * d["cached_tokens"]
                + 5 * w["ttl_30m_tokens"]
                + 10 * w["ttl_12h_tokens"]
                + 20 * u["output_tokens"]
            )
        cost = total / 1e6
        if (
            abs(
                cost
                - json.loads(path.with_name("usage.json").read_text())["estimated_usd"]
            )
            > 1e-6
        ):
            raise ValueError(f"Cost mismatch {path}")
        costs.append(
            dict(
                job=job["id"],
                folder=path.parent.name,
                frames=len(lines),
                failed=counts["failed"],
                estimated_usd=round(cost, 8),
            )
        )
    return results, costs


def verified_rows():
    raw, costs = raw_responses()
    geofile = SOURCE.with_name(SOURCE.stem + "_geocoded.json")
    geo = json.loads(geofile.read_text())["readings"]
    final = json.loads((OUT / "astra_all.json").read_text())["readings"]
    with (OUT / "astra_all.csv").open() as f:
        flat = list(csv.DictReader(f))
    if not len(final) == len(geo) == len(flat) == len(raw) == 12728:
        raise ValueError("Expected exactly one response for each of 12,728 frames")
    rows = []
    for frame, record, line in zip(geo, final, flat, strict=True):
        path = Path(frame["frame_path"])
        digest = hashlib.sha256(path.read_bytes()).hexdigest()
        key = f"{path.stem}-{digest[:16]}"
        digits, job, folder = raw.pop(key)
        number = digits / 10 if digits is not None else None
        status = (
            "display_unreadable"
            if digits is None
            else ("ok" if 300 <= digits <= 1300 else "out_of_range")
        )
        value = number if status == "ok" else None
        metadata = (
            "frame_path",
            "video_id",
            "frame_number",
            "timestamp_seconds",
            "gps",
        )
        if (
            any(frame[k] != record[k] for k in metadata)
            or line["frame_path"] != str(path)
            or line["custom_id"] != key
            or record["custom_id"] != key
            or line["job"] != folder
            or record["job"] != folder
            or number != record["raw_db"]
            or (float(line["raw_db"]) if line["raw_db"] else None) != number
            or record["reading"]["status"] != status
            or line["status"] != status
            or record["reading"]["decibel"] != value
            or (float(line["decibel"]) if line["decibel"] else None) != value
        ):
            raise ValueError(f"Wrong assignment: {key}")
        rows.append(
            {
                **{k: frame[k] for k in metadata if k != "gps"},
                **(frame["gps"] or {}),
                **(frame["metadata"] or {}),
                "decibel": value,
                "raw_db": number,
                "status": status,
                "sha256": digest,
                "batch_id": job,
                "model": "gpt-6.3-astra",
            }
        )
    return rows, costs


def compare_reviews(rows):
    readings = {r["frame_path"]: r for r in rows}
    with (OUT / "reread-77a0247ac308/export.csv").open() as f:
        second = {
            review_path(r["frame_path"]): r["second_db"] for r in csv.DictReader(f)
        }
    comparison = []
    with (OUT / "review_order.csv").open() as f:
        for r in csv.DictReader(f):
            if r["explicit_review"] != "true":
                continue
            path = r["frame_path"]
            row = readings[path]
            db = row["decibel"]
            error = None if db is None else round(abs(db - float(r["review_db"])), 1)
            comparison.append(
                dict(
                    frame_path=path,
                    position=r["position"],
                    review_db=r["review_db"],
                    second_db=second.get(path),
                    decibel=db,
                    status=row["status"],
                    abs_error=error,
                )
            )
    if len(comparison) != 468 or len({r["frame_path"] for r in comparison}) != 468:
        raise ValueError("Unexpected first review sample")
    comparison.sort(
        key=lambda r: -1 if r["abs_error"] is None else r["abs_error"], reverse=True
    )
    with (OUT / "astra_review.csv").open("w", newline="") as f:
        writer = csv.DictWriter(f, fieldnames=list(comparison[0]))
        writer.writeheader()
        writer.writerows(comparison)


def main():
    rows, costs = verified_rows()
    table = pa.Table.from_pylist(rows)
    path = OUT / "astra_all.parquet"
    tmp = path.with_suffix(".parquet.tmp")
    pq.write_table(table, tmp)
    if not pq.read_table(tmp).equals(table):
        raise ValueError("Parquet round trip failed")
    tmp.replace(path)
    with (OUT / "astra_costs.csv").open("w", newline="") as f:
        writer = csv.DictWriter(f, fieldnames=list(costs[0]))
        writer.writeheader()
        writer.writerows(costs)
    compare_reviews(rows)
    print(Counter(r["status"] for r in rows))
    print(len(costs), "batches, Astra USD", sum(r["estimated_usd"] for r in costs))


if __name__ == "__main__":
    main()
