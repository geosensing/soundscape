"""Reconstruct seed 42 and build a local, blinded second reading of Delhi frames."""

import csv
import json
import random
from pathlib import Path

from delhi_batch import FULL, MINI, OUT, SOL
from delhi_recovery import inputs


def priority(row):
    if row["explicit_review"] != "true":
        return 3
    ref = float(row["review_db"])
    a, b = [float(row[m]) if row[m] else None for m in (MINI, FULL)]
    if any(v is not None and abs(v - ref) > 5 for v in (a, b)):
        return 0 if a == b else 1
    if any(v is None or abs(v - ref) > 1 for v in (a, b)):
        return 2
    return 4


def queue(rows):
    rng = random.Random(20261216)
    groups = [[] for _ in range(5)]
    for row in rows:
        groups[priority(row)].append(row)
    for group in groups:
        rng.shuffle(group)
    result = []
    for group, n in zip(groups[:4], (4, 10, 6, 0)):
        block = group + [groups[4].pop() for _ in range(n)]
        rng.shuffle(block)
        result.extend(block)
    return result + groups[4]


def main():
    frames, labels = inputs()
    random.Random(42).shuffle(frames)
    paths = [r["frame_path"] for r in frames[:500]]
    with (OUT / "comparison.csv").open() as f:
        rows = list(csv.DictReader(f))
    if paths != [r["frame_path"] for r in rows] or paths != [
        r["frame_path"] for r in labels.values()
    ]:
        raise ValueError("Frame draw or ordering changed")
    if any(
        r["review_db"] != v["final_decibel"]
        or r["explicit_review"] != v["was_corrected"]
        for r, v in zip(rows, labels.values())
    ):
        raise ValueError("Review values changed")
    if (OUT / "sol.csv").exists():
        with (OUT / "sol.csv").open() as f:
            sol = list(csv.DictReader(f))
        if [r["frame_path"] for r in sol] != paths:
            raise ValueError("Wrong Sol sample")
        for row, other in zip(rows, sol):
            row[SOL] = other[SOL]
    ordered = queue(rows)
    with (OUT / "review_order.csv").open("w", newline="") as f:
        w = csv.DictWriter(f, fieldnames=["position", *ordered[0]])
        w.writeheader()
        for i, row in enumerate(ordered, 1):
            w.writerow(dict(position=i, **row))
    template = Path(__file__).with_name("delhi_review.html").read_text()
    (OUT / "review.html").write_text(template.replace("__ROWS__", json.dumps(ordered)))
    print("First image", ordered[0]["frame_path"])


if __name__ == "__main__":
    main()
