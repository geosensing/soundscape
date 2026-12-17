# /// script
# requires-python = ">=3.11"
# dependencies = ["numpy","pandas","pyarrow"]
# ///
"""Estimate clip times, match rider stops, then check StreetScope independently."""

import glob
import json
from pathlib import Path

import numpy as np
import pandas as pd

ROOT = Path("data/annotations/models")
OUT = Path("data/derived")
ROAD_GROUP = dict.fromkeys(["trunk", "primary", "secondary"], "major") | {
    "residential": "local"
}


def prepare_riders():
    source = json.loads(Path("data/rider/readings.json").read_text())
    if source["source"] != "rider_form":
        raise ValueError("Expected rider form readings")
    rider = (
        pd.json_normalize(source["readings"])[
            [
                "id",
                "timestamp",
                "gps.latitude",
                "gps.longitude",
                "reading.min_db",
                "reading.max_db",
                "metadata.day",
                "metadata.itinerary",
                "metadata.is_traffic_stop",
                "metadata.is_traffic_jam",
                "metadata.road_type",
            ]
        ]
        .rename(columns=lambda name: name.split(".")[-1])
        .rename(columns={"id": "stop_id"})
    )
    air = pd.read_csv("data/rider/rider_stops.csv")
    linked = air.dropna(subset=["noise_id"]).copy()
    pairs = rider.merge(
        linked,
        left_on="stop_id",
        right_on="noise_id",
        suffixes=("", "_air"),
        validate="1:1",
    )
    if (
        len(pairs) != len(rider)
        or len(pairs) != len(linked)
        or not all(
            np.allclose(pairs["noise_" + k], pairs[k], equal_nan=True)
            for k in ["min_db", "max_db", "latitude", "longitude"]
        )
    ):
        raise ValueError("Rider exports disagree")
    if not rider.min_db.le(rider.max_db).all():
        raise ValueError("Invalid rider reading survived preparation")
    rider["peak"] = rider.max_db.ge(85)
    rider["group"] = rider.road_type.map(ROAD_GROUP)
    rider["traffic"] = rider.is_traffic_stop | rider.is_traffic_jam
    rider.to_parquet(OUT / "riders.parquet", index=False)
    return linked, rider.set_index("stop_id").road_type


def match(x, a, roads):
    fmt = "%Y:%m:%d %H:%M:%S"
    z = pd.DataFrame(
        [
            dict(json.loads(Path(f).read_text()), video_id=Path(f).stem[:-5])
            for f in sorted(glob.glob("data/exif/*_exif.json"))
        ]
    ).set_index("video_id")
    z["Duration"] = z.TrackDuration
    z["ts"] = pd.to_datetime(z.CreateDate, format=fmt)
    z["day"] = z.ts.dt.date
    z["offset"] = (
        z.ts - pd.to_datetime(z.GPSDateTime, format=fmt + ".%f", errors="coerce")
    ).dt.total_seconds()
    a["time"] = pd.to_datetime(
        a.noise_captured_at, format="mixed", utc=True
    ).dt.tz_localize(None)
    z = z.join(
        x.groupby("video_id").agg(
            lat=("latitude", "first"),
            lon=("longitude", "first"),
            db=("decibel", "median"),
        )
    )
    z["lag"] = z.offset.where(z.offset < 300).groupby(z.day).transform("median").copy()
    # May 6 GPS reverted to 2021. Adjacent recording days bracket clock drift.
    daily = z.groupby("day").lag.first().interpolate()
    z["lag"] = z.day.map(daily)
    z["start"] = z.ts - pd.to_timedelta(z.lag, unit="s")
    z["finish"] = z.start + pd.to_timedelta(z.Duration, unit="s")
    m = (
        a.time.to_numpy(dtype="datetime64[ns]")[None, :]
        - z.finish.to_numpy(dtype="datetime64[ns]")[:, None]
    ) / np.timedelta64(1, "s")
    sel = (m >= 0) & (m <= 120)
    z["candidates"] = sel.sum(1)
    r = a.iloc[sel.argmax(1)].copy()
    r.index = z.index
    r.loc[z.candidates.ne(1), :] = np.nan
    z["noise_id"] = r.noise_id
    z["gap"] = (r.time - z.finish).dt.total_seconds()
    z["meters"] = np.hypot(
        111200 * (r.noise_latitude - z.lat), 97800 * (r.noise_longitude - z.lon)
    )
    z["meters"] = z.meters.where(z.lat.between(28, 29) & z.lon.between(76, 78))
    z["mid"] = (r.noise_min_db + r.noise_max_db) / 2
    z["rd"] = r.noise_itinerary_id
    z["r_lat"] = r.noise_latitude
    z["r_lon"] = r.noise_longitude

    s = pd.read_parquet("../streetscope/data/delhi/gps_index/gps_timeseries.parquet")
    s["gps_datetime"] = s.gps_datetime.astype("datetime64[ns]")
    c = pd.read_csv("../streetscope/data/delhi/gps_timeseries.csv.gz")
    c = c[
        c.gps_measure_mode.str.startswith("3-", na=False)
        & c.video_id.str.startswith("day_8_")
    ].copy()
    c["gps_datetime"] = pd.to_datetime(c.gps_datetime, format=fmt + ".%f").astype(
        "datetime64[ns]"
    )
    for key, col in [("lat", "gps_latitude"), ("lon", "gps_longitude")]:
        c[key] = (
            c[col]
            .str.extract(r"""(\d+) deg (\d+)' ([.\d]+)""")
            .astype(float)
            .dot([1, 1 / 60, 1 / 3600])
        )
    s = s[["video_id", "gps_datetime", "lat", "lon"]]
    s = pd.concat([s, c[s.columns]], ignore_index=True)
    s = s[s.lat.between(28, 29) & s.lon.between(76, 78)].sort_values("gps_datetime")
    s = s.rename(columns={"video_id": "scope_id", "lat": "slat", "lon": "slon"})
    z["center"] = z.start + (z.finish - z.start) / 2
    u = pd.merge_asof(
        z.reset_index().sort_values("center"),
        s,
        left_on="center",
        right_on="gps_datetime",
        direction="nearest",
        tolerance=pd.Timedelta(seconds=180),
    ).set_index("video_id")
    u["dt"] = (u.gps_datetime - u.center).dt.total_seconds()
    u["dist"] = np.hypot((u.slat - u.r_lat) * 111200, (u.slon - u.r_lon) * 97800)
    if len(u) != 192 or not u.noise_id.dropna().is_unique or not u.index.is_unique:
        raise ValueError("Check clip and stop identities")
    u["location_status"] = np.select(
        [u.candidates.ne(1), u.dist.isna(), u.dist.le(50)],
        ["unmatched", "rider_only", "within_50m"],
        default="review",
    )
    u["road_class"] = u.noise_id.map(roads)
    u["group"] = u.road_class.map(ROAD_GROUP)
    return u[
        [
            "ts",
            "lag",
            "start",
            "finish",
            "VideoFrameRate",
            "Duration",
            "GPSDateTime",
            "GPSMeasureMode",
            "GPSDOP",
            "lat",
            "lon",
            "candidates",
            "noise_id",
            "gap",
            "rd",
            "r_lat",
            "r_lon",
            "meters",
            "scope_id",
            "gps_datetime",
            "slat",
            "slon",
            "dt",
            "dist",
            "location_status",
            "road_class",
            "group",
            "db",
            "mid",
        ]
    ]


def main():
    OUT.mkdir(exist_ok=True)
    x = pd.read_parquet(ROOT / "astra_all.parquet")
    linked, roads = prepare_riders()
    u = match(x, linked, roads)
    end = x.groupby("video_id").frame_number.max() / u.VideoFrameRate
    if not (
        (u.Duration - end).gt(0) & (u.Duration - end).le(50 / u.VideoFrameRate)
    ).all():
        raise ValueError("EXIF and final frame disagree")
    print(pd.crosstab(u.lat.eq(0), u.location_status))
    print(u.loc[u.lat.eq(0), ["gap", "dist"]].describe())
    print(u.loc[u.lat.round(4).eq(28.5799), "location_status"].value_counts())
    print(u.loc[u.GPSMeasureMode.gt(0), "meters"].describe())
    u.to_csv(OUT / "location_check.csv")
    y = x[["video_id", "frame_path", "frame_number", "decibel", "status"]].join(
        u[
            [
                "VideoFrameRate",
                "location_status",
                "noise_id",
                "r_lat",
                "r_lon",
                "road_class",
            ]
        ],
        on="video_id",
        validate="m:1",
    )
    y["elapsed_s"] = y.frame_number / y.VideoFrameRate
    y.to_parquet(OUT / "frames.parquet", index=False)
    print(u.Duration.sum(), y.VideoFrameRate.value_counts())
    print(
        u[u.location_status.eq("within_50m")]
        .groupby("road_class")
        .db.agg(["count", "median"])
    )


if __name__ == "__main__":
    main()
