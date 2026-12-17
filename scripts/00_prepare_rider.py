"""Resolve duplicate submissions once, before any Delhi stop matching."""

import hashlib
import json
from datetime import datetime
from pathlib import Path

RIDER = Path("data/rider")
RAW = Path("data/derived/rider/readings.json")


def main():
    export = json.loads(RAW.read_text())
    records = export["readings"]
    ids = {r["id"] for r in records}
    if not all(ids) or len(ids) != len(records) or len(ids) != export["reading_count"]:
        raise ValueError("Missing or repeated rider IDs")

    # Identical photos establish repeated evidence even when the GPS drifts.
    # A missing photo provides no evidence that two records are the same.
    photos = {}
    excluded = []
    for r in sorted(
        records, key=lambda x: (datetime.fromisoformat(x["timestamp_utc"]), x["id"])
    ):
        lo, hi = (r["reading"][k] for k in ("min_db", "max_db"))
        if lo is None or hi is None:
            excluded.append(dict(id=r["id"], reason="missing"))
            continue
        if lo > hi:
            excluded.append(dict(id=r["id"], reason="inverted"))
            continue
        if not r["frame_path"]:
            continue
        path = Path(r["frame_path"])
        with path.open("rb") as image:
            digest = hashlib.file_digest(image, "sha256").hexdigest()
        if digest not in photos:
            photos[digest] = r
            continue
        first = photos[digest]
        if first["reading"] != r["reading"] or any(
            first["metadata"][key] != r["metadata"][key]
            for key in ("day", "itinerary", "note_raw", "road_type")
        ):
            raise ValueError(f"Conflicting records for {digest}: review before merging")
        excluded.append(
            dict(id=r["id"], reason="duplicate", retained_id=first["id"], sha256=digest)
        )

    dropped = {item["id"] for item in excluded}
    kept = [r for r in records if r["id"] not in dropped]
    if len(kept) != 459 or len(records) != 465:
        raise ValueError("Review changes to the Delhi submission inventory")
    export.update(readings=kept, reading_count=len(kept), exclusions=excluded)
    target = RIDER / "readings.json"
    tmp = target.with_suffix(".tmp")
    tmp.write_text(json.dumps(export, indent=2) + "\n")
    tmp.replace(target)
    print(f"Kept {len(kept)} of {len(records)} submissions")


if __name__ == "__main__":
    main()
