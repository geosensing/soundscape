"""Rebuild the original blind queue or import a human second reading."""

import argparse
import hashlib
import json
import random
from pathlib import Path

from soundscape.meter import (
    DERIVED,
    FULL,
    MINI,
    OUT,
    REVIEW,
    SECOND,
    SOL,
    inventory,
    load,
    pilot,
    review_path,
    save,
    write,
)


def sample(index):
    keys = list(index)
    random.Random(42).shuffle(keys)
    keys = keys[:500]
    pilots = {model: pilot(model) for model in (MINI, FULL, SOL)}
    predictions = {m: values for m, (values, _, _) in pilots.items()}
    costs = [cost for _, group, _ in pilots.values() for cost in group]
    if any(set(keys) != p.keys() for p in predictions.values()):
        raise ValueError("Pilot images differ from the original draw")
    rows = []
    for key, label in zip(keys, load(REVIEW), strict=True):
        frame = index[key][0]
        path = review_path(label["frame_path"])
        previous = float(label["ocr_decibel"]) if label["ocr_decibel"] else None
        if path != frame["frame_path"] or previous != frame["reading"]["decibel"]:
            raise ValueError(f"Wrong review order or OCR version at {path}")
        rows.append(
            dict(
                frame_path=path,
                explicit_review=label["was_corrected"],
                review_db=label["final_decibel"],
                **{
                    m: str(p[key]) if p[key] is not None else ""
                    for m, p in predictions.items()
                },
            )
        )
    return rows, costs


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
    return [dict(position=i, **row) for i, row in enumerate(result + groups[4], 1)]


def match(order, answers):
    known = {r["frame_path"] for r in order}
    by_path = {}
    for a in answers:
        path = review_path(a["frame_path"])
        if path not in known or path in by_path:
            raise ValueError(f"Unknown or duplicate image {path}")
        if a["second_status"] == "ok":
            value = float(a["second_db"])
            if not 30 <= value <= 130 or round(value, 1) != value:
                raise ValueError(f"Invalid reading for {path}")
        elif a["second_status"] != "unreadable" or a["second_db"] != "":
            raise ValueError(f"Inconsistent answer for {path}")
        by_path[path] = a
    if not by_path:
        raise ValueError("No answers in export")
    result = []
    for r in order:
        if r["frame_path"] not in by_path:
            continue
        a = by_path[r["frame_path"]]
        old = r["review_db"] if r["explicit_review"] == "true" else ""
        result.append(
            dict(
                position=r["position"],
                frame_path=r["frame_path"],
                group=[
                    "shared_large",
                    "other_large",
                    "other_miss",
                    "no_entry",
                    "control",
                ][priority(r)],
                second_status=a["second_status"],
                second_db=a["second_db"],
                first_db=old,
                **{k: r[k] for k in (MINI, FULL, SOL)},
            )
        )
    return result


def compare(rows, skip):
    part = [r for r in rows if int(r["position"]) > skip]
    numeric = [r for r in part if r["second_db"]]
    for k in ("first_db", MINI, FULL, SOL):
        diffs = [
            round(abs(float(r[k]) - float(r["second_db"])), 1) for r in numeric if r[k]
        ]
        yield dict(
            skip_first=skip,
            source=k,
            reviewed=len(part),
            readable=len(numeric),
            missing=len(numeric) - len(diffs),
            exact=diffs.count(0),
            within_1=sum(d <= 1 for d in diffs),
            over_5=sum(d > 5 for d in diffs),
        )


def reread(order, path=SECOND):
    rows = match(order, load(path))
    if path == SECOND:
        target = DERIVED / "review_agreement.csv"
    else:
        raw = path.read_bytes()
        stem = "review-" + hashlib.sha256(raw).hexdigest()[:12]
        archive = OUT / "human" / (stem + ".csv")
        if not archive.exists():
            save(archive, raw)
        elif archive.read_bytes() != raw:
            raise ValueError(f"Conflicting export in {archive}")
        target = DERIVED / (stem + "-agreement.csv")
    write(target, [s for n in (0, 5, 10, 16) for s in compare(rows, n)])
    return {r["frame_path"]: r for r in rows}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("export", nargs="?", type=Path)
    args = parser.parse_args()
    first, _ = sample(inventory())
    order = queue(first)
    if args.export:
        answers = reread(order, args.export)
        print("Imported", len(answers), "second readings")
        return
    DERIVED.mkdir(parents=True, exist_ok=True)
    template = Path(__file__).with_name("review.html").read_text()
    save(
        DERIVED / "review.html",
        template.replace("__ROWS__", json.dumps(order)).encode(),
    )
    print(DERIVED / "review.html")


if __name__ == "__main__":
    main()
