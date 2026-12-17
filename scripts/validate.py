"""Reconstruct the Delhi readings and model comparisons from archived batches."""

import json
from collections import Counter
from itertools import combinations
from math import comb
from statistics import mean, median

import pyarrow as pa
import pyarrow.parquet as pq
from review import queue, reread, sample

from soundscape.meter import (
    ASTRA,
    BATCHES,
    DERIVED,
    FULL,
    MINI,
    OUT,
    SOL,
    SOURCE,
    batch,
    inventory,
    pilot,
    production,
    write,
)


def transcriptions(index, baseline, costs, jobs):
    values = baseline.copy()
    for folder, _, results, cost in production(index, baseline):
        if results is None or values.keys() & results.keys():
            raise ValueError(f"Missing or repeated responses in {folder}")
        values.update(results)
        jobs.update(dict.fromkeys(results, cost["batch_id"]))
        costs.append(cost)
    if values.keys() != index.keys() or len({c["batch_id"] for c in costs}) != len(
        costs
    ):
        raise ValueError("Incomplete coverage or reused batch")
    geo = json.loads(SOURCE.with_name(SOURCE.stem + "_geocoded.json").read_text())[
        "readings"
    ]
    rows = []
    for (key, (frame, digest)), location in zip(index.items(), geo, strict=True):
        metadata = (
            "frame_path",
            "video_id",
            "frame_number",
            "timestamp_seconds",
            "gps",
        )
        if any(frame[k] != location[k] for k in metadata):
            raise ValueError(f"Wrong location metadata for {key}")
        number = values[key]
        status = (
            "display_unreadable"
            if number is None
            else ("ok" if 30 <= number <= 130 else "out_of_range")
        )
        rows.append(
            {
                **{k: frame[k] for k in metadata if k != "gps"},
                **(frame["gps"] or {}),
                **(location["metadata"] or {}),
                "decibel": number if status == "ok" else None,
                "raw_db": number,
                "status": status,
                "sha256": digest,
                "batch_id": jobs[key],
                "model": ASTRA,
            }
        )
    return rows


def paired(rows, ref):
    def close(r, model):
        return r[model] is not None and abs(r[model] - r[ref]) <= 1

    for model in (MINI, FULL, SOL, ASTRA):
        errors = [abs(r[model] - r[ref]) for r in rows if r[model] is not None]
        yield dict(
            model=model,
            n=len(rows),
            exact=errors.count(0),
            within_1=sum(d <= 1 for d in errors),
            over_5=sum(d > 5 for d in errors),
            missing=len(rows) - len(errors),
            gain_vs_sol=sum(close(r, model) and not close(r, SOL) for r in rows),
            loss_vs_sol=sum(not close(r, model) and close(r, SOL) for r in rows),
        )


def subsamples(n, wins, losses, size):
    """Exact distribution of head-to-head counts in subsets of observed frames."""
    ties = n - wins - losses
    counts = {"astra_ahead": 0, "tied": 0, "sol_ahead": 0}
    for a in range(min(wins, size) + 1):
        for b in range(min(losses, size - a) + 1):
            key = "astra_ahead" if a > b else "sol_ahead" if b > a else "tied"
            counts[key] += comb(wins, a) * comb(losses, b) * comb(ties, size - a - b)
    total = comb(n, size)
    if sum(counts.values()) != total or not total:
        raise ValueError("Invalid subset counts")
    return dict(size=size, **{k: v / total for k, v in counts.items()})


def compare_models(panel):
    rows = [r for r in panel if r["astra_pilot"]]
    if len(rows) != 345:
        raise ValueError("Unexpected Astra comparison sample")
    stats = []
    for name, ref, sub in [
        ("original", "review_db", [r for r in rows if r["review_db"] is not None]),
        ("repeat", "second_db", [r for r in rows if r["second_db"]]),
        (
            "repeat_after_16",
            "second_db",
            [r for r in rows if r["second_db"] and int(r["position"]) > 16],
        ),
    ]:
        stats.extend(dict(sample=name, **entry) for entry in paired(sub, ref))
    write(DERIVED / "astra_scores.csv", stats)
    comparison = next(
        s for s in stats if s["sample"] == "original" and s["model"] == ASTRA
    )
    write(
        DERIVED / "astra_subsamples.csv",
        [
            subsamples(
                comparison["n"],
                comparison["gain_vs_sol"],
                comparison["loss_vs_sol"],
                size,
            )
            for size in (25, 50, 100, 150, 200)
            if size <= comparison["n"]
        ],
    )


def votes(draws):
    numbers = sorted(v for v in draws if v is not None)
    majority = next((v for v in numbers if numbers.count(v) >= 2), None)
    # Use integer tenths to handle ties and the inclusive 1 dB cutoff.
    pairs = [(round((b - a) * 10), (a + b) / 2) for a, b in combinations(numbers, 2)]
    gap = min((d for d, _ in pairs), default=11)
    consensus = None
    if gap <= 10:
        consensus = round(mean(m for d, m in pairs if d == gap), 2)
    return {
        "majority": majority,
        "median": median(numbers) if len(numbers) == 3 else None,
        "consensus": consensus,
    }


def metrics(rows, name, ref):
    def error(r, k):
        return None if r[k] is None else round(abs(r[k] - float(r[ref])), 2)

    def hit(e):
        return e is not None and e <= 1

    pairs = [(error(r, "first"), error(r, name)) for r in rows]
    matched = [(a, b) for a, b in pairs if a is not None and b is not None]
    numeric = [b for _, b in pairs if b is not None]

    def mse(values):
        return round(mean(v * v for v in values), 4) if values else None

    return dict(
        reference=ref,
        method=name,
        n=len(rows),
        returned=len(numeric),
        within_1=sum(hit(e) for e in numeric),
        over_5=sum(e > 5 for e in numeric),
        gained=sum(hit(b) and not hit(a) for a, b in pairs),
        lost=sum(hit(a) and not hit(b) for a, b in pairs),
        mse=mse(numeric),
        shared=len(matched),
        first_shared_mse=mse([a for a, b in matched]),
        shared_mse=mse([b for a, b in matched]),
    )


def validation(index, readings, baseline, costs):
    first, pilot_costs = sample(index)
    costs.extend(pilot_costs)
    order = queue(first)
    second = reread(order)
    draws, failed, cost = batch(BATCHES / "sol/sol-repeat", SOL)
    costs.append(cost)
    keys = {frame["frame_path"]: key for key, (frame, _) in index.items()}
    positions = {r["frame_path"]: r["position"] for r in order}
    by_path = {r["frame_path"]: r for r in readings}
    panel = []
    repeated = []
    for draw_order, r in enumerate(first, 1):
        path = r["frame_path"]
        key = keys[path]
        fresh = second.get(path, {})
        ref = float(r["review_db"]) if r["explicit_review"] == "true" else None
        row = dict(
            frame_path=path,
            draw_order=draw_order,
            position=positions[path],
            review_db=ref,
            second_db=float(fresh["second_db"]) if fresh.get("second_db") else None,
            second_status=fresh.get("second_status"),
            astra_pilot=key in baseline,
            **{
                model: float(r[model]) if r[model] else None
                for model in (MINI, FULL, SOL)
            },
            **{ASTRA: by_path[path]["decibel"]},
            astra_status=by_path[path]["status"],
        )
        # Select on assignment, never on whether the model returned a value.
        repeat = row["astra_pilot"] and ref is not None and len(repeated) < 100
        row.update(sol_repeated=repeat, sol_draw2=None, sol_draw3=None)
        if repeat:
            numbers = [row[SOL], draws.pop("draw2-" + key), draws.pop("draw3-" + key)]
            row.update(sol_draw2=numbers[1], sol_draw3=numbers[2])
            repeated.append(
                dict(
                    review_db=ref,
                    second_db=row["second_db"],
                    first=numbers[0],
                    second=numbers[1],
                    third=numbers[2],
                    **votes(numbers),
                    astra=row[ASTRA],
                )
            )
        panel.append(row)
    if (
        draws
        or failed
        or len(repeated) != 100
        or sum(r["review_db"] is not None for r in panel) != 468
    ):
        raise ValueError("Unexpected review or repeated Sol inventory")
    stats = [
        metrics([r for r in repeated if r[ref]], name, ref)
        for ref in ("review_db", "second_db")
        for name in (
            "first",
            "second",
            "third",
            "majority",
            "median",
            "consensus",
            "astra",
        )
    ]
    write(DERIVED / "sol_vote_scores.csv", stats)
    compare_models(panel)
    return panel


def parquet(name, rows):
    table = pa.Table.from_pylist(rows)
    path = OUT / name
    tmp = path.with_suffix(".parquet.tmp")
    pq.write_table(table, tmp)
    if not pq.read_table(tmp).equals(table):
        raise ValueError("Parquet round trip failed")
    tmp.replace(path)


def main():
    index = inventory()
    baseline, costs, jobs = pilot(ASTRA)
    readings = transcriptions(index, baseline, costs, jobs)
    panel = validation(index, readings, baseline, costs)
    folders = {str(p.parent.relative_to(BATCHES)) for p in BATCHES.glob("*/*/job.json")}
    if folders != {c["folder"] for c in costs} or len(
        {c["batch_id"] for c in costs}
    ) != len(costs):
        raise ValueError("Missing or duplicate batch in ledger")
    parquet("readings.parquet", readings)
    parquet("validation.parquet", panel)
    write(OUT / "costs.csv", sorted(costs, key=lambda c: c["folder"]))
    print(Counter(r["status"] for r in readings))
    print(
        len(costs),
        "batches, estimated USD",
        round(sum(c["estimated_usd"] for c in costs), 6),
    )


if __name__ == "__main__":
    main()
