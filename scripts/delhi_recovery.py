"""Diagnose displaced readings. Never rewrite the original observations."""

import csv
import json
from collections import Counter
from pathlib import Path

SOURCE = Path(
    "data/annotations/readings/delhi_full_12728_3-flash-preview_20260523_190001.json"
)
REVIEW = Path("data/annotations/human/ground_truth_2026-06-12.csv")
OUT = Path("data/annotations/models")


def review_path(path):
    # Human exports identify the original 720p JPEG by filename.
    return str(Path("data/frames_720p") / Path(path).name)


def inputs():
    rows = json.loads(SOURCE.read_text())["readings"]
    paths = {r["frame_path"]: i for i, r in enumerate(rows)}
    with REVIEW.open() as f:
        labels = list(csv.DictReader(f))
    for label in labels:
        label["frame_path"] = review_path(label["frame_path"])
    gold = {paths[r["frame_path"]]: r for r in labels}
    if (
        len(paths) != len(rows)
        or len(rows) != 12728
        or len(gold) != len(labels)
        or len(gold) != 500
    ):
        raise ValueError("Unexpected frame or review inventory")
    for i, label in gold.items():
        saved = rows[i]["reading"]["decibel"]
        if (float(label["ocr_decibel"]) if label["ocr_decibel"] else None) != saved:
            raise ValueError(f"Wrong input version at {i}")
    return rows, gold


def candidates(values, anchors):
    # The last 28-frame batch may precede a full batch in the saved file.
    starts = [j for j in range(len(values) - 99) if j % 100 in (0, 28)]
    proposals = {}
    for k in range(0, len(values) - 99, 100):
        local = [(i - k, v) for i, v in anchors.items() if k <= i < k + 100]
        scores = sorted(
            ((sum(values[j + t] == v for t, v in local), j) for j in starts),
            reverse=True,
        )
        best, j = scores[0]
        if best >= 2 and best > scores[1][0]:
            proposals[k] = (j, best, scores[1][0])
    used = Counter(i for j, _, _ in proposals.values() for i in range(j, j + 100))
    return {
        k: (j, hits, second)
        for k, (j, hits, second) in proposals.items()
        if hits >= 3
        and hits - second >= 2
        and all(used[i] == 1 for i in range(j, j + 100))
    }


def main():
    rows, gold = inputs()
    values = [r["reading"]["decibel"] for r in rows]
    # An untouched form field copies the original model result into final_decibel.
    anchors = {
        i: float(r["final_decibel"])
        for i, r in gold.items()
        if r["was_corrected"] == "true" and r["final_status"] == "ok"
    }
    matches = candidates(values, anchors)
    sample = SOURCE.with_name("delhi_sample_192_3-flash-preview_20260523_184347.json")
    held = {
        Path(r["frame_path"]).name: r["reading"]["decibel"]
        for r in json.loads(sample.read_text())["readings"]
    }
    OUT.mkdir(parents=True, exist_ok=True)
    checks = []
    with (OUT / "candidates.csv").open("w", newline="") as f:
        writer = csv.writer(f)
        writer.writerow(
            [
                "frame_path",
                "row",
                "saved_db",
                "source_row",
                "candidate_db",
                "anchor_hits",
                "runner_up",
                "sample_db",
            ]
        )
        for i, row in enumerate(rows):
            name = row["frame_path"]
            ref = held.get(Path(name).name) if i not in gold else None
            if i - i % 100 not in matches:
                writer.writerow([name, i, values[i], None, None, None, None, ref])
                continue
            j, hits, second = matches[i - i % 100]
            source = j + i % 100
            writer.writerow(
                [name, i, values[i], source, values[source], hits, second, ref]
            )
            if source != i and ref is not None:
                checks.append((values[i] == ref, values[source] == ref))
    print(
        "Candidate blocks:",
        len(matches),
        "moved:",
        sum(k != j for k, (j, _, _) in matches.items()),
    )
    print(
        "Held-out moved frames:",
        len(checks),
        "exact before/after:",
        list(map(sum, zip(*checks))),
    )


if __name__ == "__main__":
    main()
