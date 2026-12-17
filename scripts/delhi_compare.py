"""Compare Astra and Sol on identical frames and both rounds of human review."""

import argparse
import csv
from math import comb
from pathlib import Path

from delhi_batch import ASTRA, FULL, MINI, OUT, SOL
from delhi_reread import match


def load(path):
    with path.open(encoding="utf-8-sig") as f:
        return list(csv.DictReader(f))


def paired(rows, ref):
    def close(r, model):
        return bool(r[model]) and abs(float(r[model]) - float(r[ref])) <= 1

    for model in (MINI, FULL, SOL, ASTRA):
        errors = [abs(float(r[model]) - float(r[ref])) for r in rows if r[model]]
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


def write(name, rows):
    with (OUT / name).open("w", newline="") as f:
        w = csv.DictWriter(f, fieldnames=list(rows[0]))
        w.writeheader()
        w.writerows(rows)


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


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("export", type=Path)
    args = parser.parse_args()
    order = load(OUT / "review_order.csv")
    second = {r["frame_path"]: r for r in match(order, load(args.export))}
    astra = load(OUT / "astra.csv")
    predictions = {r["frame_path"]: r[ASTRA] for r in astra}
    if len(predictions) != len(astra) or not predictions.keys() <= {
        r["frame_path"] for r in order
    }:
        raise ValueError("Unexpected Astra sample")
    rows = []
    for r in order:
        path = r["frame_path"]
        if path in predictions:
            fresh = second.get(path, {})
            rows.append(
                {
                    **r,
                    ASTRA: predictions[path],
                    "second_db": fresh.get("second_db", ""),
                    "second_status": fresh.get("second_status", ""),
                }
            )
    write("astra_comparison.csv", rows)
    stats = []
    for name, ref, sub in [
        ("original", "review_db", [r for r in rows if r["explicit_review"] == "true"]),
        ("repeat", "second_db", [r for r in rows if r["second_db"]]),
        (
            "repeat_after_16",
            "second_db",
            [r for r in rows if r["second_db"] and int(r["position"]) > 16],
        ),
    ]:
        stats.extend(dict(sample=name, **entry) for entry in paired(sub, ref))
    write("astra_scores.csv", stats)
    comparison = next(
        s for s in stats if s["sample"] == "original" and s["model"] == ASTRA
    )
    write(
        "astra_subsamples.csv",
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


if __name__ == "__main__":
    main()
