"""Compare a partial blind repeat with prior entries without replacing either."""

import argparse
import csv
import hashlib
from pathlib import Path

from delhi_batch import FULL, MINI, OUT, SOL
from delhi_recovery import review_path
from delhi_review import priority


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


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("export", type=Path)
    raw = parser.parse_args().export.read_bytes()
    with (OUT / "review_order.csv").open() as f:
        order = list(csv.DictReader(f))
    rows = match(order, csv.DictReader(raw.decode("utf-8-sig").splitlines()))
    folder = OUT / ("reread-" + hashlib.sha256(raw).hexdigest()[:12])
    folder.mkdir(exist_ok=True)
    (folder / "export.csv").write_bytes(raw)
    summary = [s for n in (0, 5, 10, 16) for s in compare(rows, n)]
    for name, records in [("paired", rows), ("agreement", summary)]:
        with (folder / (name + ".csv")).open("w", newline="") as f:
            writer = csv.DictWriter(f, fieldnames=list(records[0]))
            writer.writeheader()
            writer.writerows(records)
    print(folder)


if __name__ == "__main__":
    main()
