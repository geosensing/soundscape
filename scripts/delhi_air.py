# /// script
# requires-python = ">=3.13"
# dependencies = ["pyarrow", "pyproj"]
# ///
"""Preserve Delhi rider air measurements and link unambiguous noise stops."""

import csv
import json
from datetime import datetime
from pathlib import Path

import pyarrow as pa
import pyarrow.parquet as pq
from pyproj import Geod

OUT = Path("data/rider")
AIR = Path("../streetaqi")
PHOTOS = AIR / "data/rider/export-2026-05-24"
EXPORT = Path("../missing-women-rider-route-tool/exports/export-2026-05-24-174933")
GEOD = Geod(ellps="WGS84")


def source():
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


def link(rows, noise):
    for r in rows:
        matches = []
        for s in noise:
            if any(r[k] != int(s[k]) for k in ("day", "itinerary_id", "part")):
                continue
            dt = (
                r["captured_at"] - datetime.fromisoformat(s["captured_at"])
            ).total_seconds()
            distance = GEOD.inv(
                r["longitude"],
                r["latitude"],
                float(s["longitude"]),
                float(s["latitude"]),
            )[2]
            if abs(dt) <= 120 and distance <= 50:
                matches.append((s, dt, distance))
        r["noise_candidates"] = len(matches)
        if len(matches) == 1 and not r["exclude_laptop_photo"]:
            s, dt, distance = matches[0]
            r.update(
                noise_id=s["id"],
                air_minus_noise_seconds=dt,
                distance_m=distance,
                noise_min_db=float(s["min_db"]) if s["min_db"] else None,
                noise_max_db=float(s["max_db"]) if s["max_db"] else None,
            )
        else:
            r.update(
                noise_id=None,
                air_minus_noise_seconds=None,
                distance_m=None,
                noise_min_db=None,
                noise_max_db=None,
            )
    ids = [r["noise_id"] for r in rows if r["noise_id"]]
    if len(set(ids)) != len(ids):
        raise ValueError("Noise record reused")


def write(rows, name):
    path = OUT / name
    table = pa.Table.from_pylist(rows)
    pq.write_table(table, path.with_suffix(".tmp"))
    path.with_suffix(".tmp").replace(path.with_suffix(".parquet"))
    with path.with_suffix(".csv").open("w", newline="") as f:
        writer = csv.DictWriter(f, fieldnames=list(rows[0]))
        writer.writeheader()
        writer.writerows(rows)


def main():
    rows = source()
    with Path("data/rider/export-2026-05-24/noise_logs.csv").open() as f:
        noise = list(csv.DictReader(f))
    rider = json.loads((OUT / "readings.json").read_text())
    keep = {r["id"] for r in rider["readings"]}
    excluded = {r["id"] for r in rider["exclusions"]}
    if keep & excluded or keep | excluded != {r["id"] for r in noise}:
        raise ValueError("Field log IDs disagree with the rider export")
    noise = [r for r in noise if r["id"] in keep]
    link(rows, noise)
    OUT.mkdir(parents=True, exist_ok=True)
    write(rows, "air_noise")
    matched = {r["noise_id"] for r in rows if r["noise_id"]}
    combined = rows.copy()
    for s in noise:
        if s["id"] not in matched:
            extra = dict.fromkeys(rows[0])
            extra.update(
                noise_id=s["id"],
                noise_min_db=float(s["min_db"]) if s["min_db"] else None,
                noise_max_db=float(s["max_db"]) if s["max_db"] else None,
            )
            combined.append(extra)
    lookup = {s["id"]: s for s in noise}
    if len(lookup) != len(noise) or len(combined) != len(rows) + len(noise) - len(
        matched
    ):
        raise ValueError("Unexpected linked count")
    for record in combined:
        stop = lookup.get(record["noise_id"])
        for k in [
            "day",
            "itinerary_id",
            "part",
            "captured_at",
            "latitude",
            "longitude",
            "local_image_path",
        ]:
            record["noise_" + k] = stop[k] if stop else None
    write(combined, "rider_stops")
    print(
        len(rows), "air readings,", len(noise), "noise readings,", len(matched), "pairs"
    )


if __name__ == "__main__":
    main()
