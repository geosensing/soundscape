# /// script
# requires-python = ">=3.13"
# dependencies = ["pyarrow", "pyproj", "requests"]
# ///
"""Deduplicate Delhi noise submissions before matching air measurements."""

import csv
import hashlib
import json
import subprocess
import sys
from datetime import datetime
from pathlib import Path
from tempfile import TemporaryDirectory

import pyarrow as pa
import pyarrow.parquet as pq
from pyproj import Geod

RIDER = Path("data/rider")
FIELD = RIDER / "export-2026-05-24"
ROUTE_TOOL = Path("../missing-women-rider-route-tool")
EXPORT = ROUTE_TOOL / "exports/export-2026-05-24-174933"
AIR = Path("../streetaqi")
PHOTOS = AIR / "data/rider/export-2026-05-24"
GEOD = Geod(ellps="WGS84")


def deduplicate(export):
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
    return export


def air_readings():
    rows = pq.read_table(AIR / "src/streetaqi/data/delhi_readings.parquet").to_pylist()
    with (EXPORT / "pollution_logs.csv").open() as f:
        raw = list(csv.DictReader(f))
    lookup = {r["id"]: r for r in raw}
    if (
        len(raw) != 98
        or len(lookup) != 98
        or len(rows) != 98
        or {r["id"] for r in rows} != lookup.keys()
    ):
        raise ValueError("Unexpected air inventory")
    for r in rows:
        old = lookup[r["id"]]
        path = r["image_local_path"]
        if (
            r["pm25"] != float(old["pm25"])
            or r["co2"] != float(old["co"])
            or r["captured_at"] != datetime.fromisoformat(old["captured_at"])
            or path != old["local_image_path"]
            or (PHOTOS / path).read_bytes() != (EXPORT / path).read_bytes()
        ):
            raise ValueError(r["id"])
        # This image shows a laptop screen and keyboard.
        r["exclude_laptop_photo"] = (
            path == "images/pollution/day-01/001_itinerary-11-part-1.jpg"
        )
    return rows


def noise_readings(export):
    with (FIELD / "noise_logs.csv").open() as f:
        rows = list(csv.DictReader(f))
    keep = {r["id"] for r in export["readings"]}
    excluded = {r["id"] for r in export["exclusions"]}
    ids = {r["id"] for r in rows}
    if len(ids) != len(rows) or keep & excluded or keep | excluded != ids:
        raise ValueError("Field log IDs disagree with the rider export")

    noise = {}
    for row in rows:
        if row["id"] in keep:
            for key in ("day", "itinerary_id", "part"):
                row[key] = int(row[key])
            for key in ("latitude", "longitude", "min_db", "max_db"):
                row[key] = float(row[key])
            noise[row["id"]] = row
    return noise


def link(rows, noise):
    matched = set()
    for r in rows:
        matches = []
        for s in noise.values():
            if any(r[k] != s[k] for k in ("day", "itinerary_id", "part")):
                continue
            dt = (
                r["captured_at"] - datetime.fromisoformat(s["captured_at"])
            ).total_seconds()
            distance = GEOD.inv(
                r["longitude"], r["latitude"], s["longitude"], s["latitude"]
            )[2]
            if abs(dt) <= 120 and distance <= 50:
                matches.append((s["id"], dt, distance))
        r["noise_candidates"] = len(matches)
        if len(matches) == 1 and not r["exclude_laptop_photo"]:
            key, dt, distance = matches[0]
            if key in matched:
                raise ValueError(f"Noise record reused: {key}")
            matched.add(key)
        else:
            key = dt = distance = None
        r.update(noise_id=key, air_minus_noise_seconds=dt, distance_m=distance)

    # Retain both sides of the join, including stops with no air reading.
    combined = rows + [{"noise_id": key} for key in noise if key not in matched]
    for record in combined:
        stop = noise.get(record["noise_id"])
        for key in (
            "min_db",
            "max_db",
            "day",
            "itinerary_id",
            "part",
            "captured_at",
            "latitude",
            "longitude",
            "local_image_path",
        ):
            record["noise_" + key] = stop[key] if stop else None
    return pa.Table.from_pylist(combined)


def main():
    with TemporaryDirectory(dir=RIDER) as folder:
        tmp = Path(folder)
        subprocess.run(
            [
                sys.executable,
                ROUTE_TOOL / "export.py",
                "--type",
                "sound",
                "--manifest",
                FIELD / "manifest.json",
                "--location-cache",
                RIDER / "location_cache.json",
                "--no-geocode",
                "--output",
                tmp,
            ],
            check=True,
        )
        readings = tmp / "readings.json"
        export = deduplicate(json.loads(readings.read_text()))
        noise = noise_readings(export)
        air = air_readings()
        stops = link(air, noise)

        # Stage both files on the destination filesystem before replacing either.
        readings.write_text(json.dumps(export, indent=2) + "\n")
        path = tmp / "rider_stops.parquet"
        pq.write_table(stops, path)
        if not pq.read_table(path).equals(stops):
            raise ValueError("Rider stops changed during Parquet export")
        readings.replace(RIDER / readings.name)
        path.replace(RIDER / path.name)

    pairs = len(air) + len(noise) - len(stops)
    print(f"{len(air)} air readings, {len(noise)} noise readings, {pairs} pairs")


if __name__ == "__main__":
    main()
