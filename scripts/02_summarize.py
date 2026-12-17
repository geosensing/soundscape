# /// script
# requires-python = ">=3.11"
# dependencies = ["pandas", "numpy", "pyarrow"]
# ///
"""Describe Delhi meter displays and rider stop maxima separately."""

from pathlib import Path

import numpy as np
import pandas as pd

ROOT = Path("output/delhi_recode")
OUT = Path("data/derived")


def videos(x):
    g = x.groupby("video_id")
    if (
        len(x) != 12728
        or not x.frame_path.is_unique
        or not g.frame_number.diff().dropna().eq(50).all()
    ):
        raise ValueError("Check source inventory and sampling interval")
    if not x.status.eq("ok").equals(x.decibel.notna()):
        raise ValueError("Unexpected reading status")
    d = x.decibel.dropna()
    clips = g.decibel.agg(["size", "count", "median", "max"])
    # Within a clip the sampling interval is constant. Give each clip one vote.
    energy = 10 ** (x.decibel / 10)
    clips["energy_db"] = 10 * np.log10(energy.groupby(x.video_id).mean())
    clips["energy_without_100"] = 10 * np.log10(
        energy.where(x.decibel < 100).groupby(x.video_id).mean()
    )
    clips["interval_s"] = 50 / g.VideoFrameRate.first()
    clips["l10"] = g.decibel.quantile(0.9)
    clips["l90"] = g.decibel.quantile(0.1)
    print(clips[["energy_db", "energy_without_100", "l10", "l90"]].describe())
    valid = clips.energy_db.dropna()
    print(
        ">=70, 70 to <80, >=80",
        valid.ge(70).sum(),
        valid.between(70, 80, inclusive="left").sum(),
        valid.ge(80).sum(),
    )
    clips["n85"] = x.decibel.ge(85).groupby(x.video_id).sum()
    clips["run85"] = (
        x.decibel.ge(85)
        .rolling(5)
        .sum()
        .eq(5)
        .where(x.video_id.eq(x.video_id.shift(4)), False)
        .groupby(x.video_id)
        .any()
    )
    clips["coverage"] = clips["count"] / clips["size"]
    clips.sort_values("median", ascending=False).to_csv(OUT / "clips.csv")
    print("Frames, usable, clips", len(x), len(d), len(clips))
    print(d.quantile([0.1, 0.25, 0.5, 0.75, 0.9, 0.95, 0.99]))
    for v in [clips.query("count>0"), clips.query("coverage>=0.8")]:
        print(
            "clips, median, any 85, five consecutive, median >=75, >=80",
            len(v),
            v["median"].median(),
            v.n85.gt(0).sum(),
            v.run85.sum(),
            v["median"].ge(75).sum(),
            v["median"].ge(80).sum(),
        )
    e = 10 ** (d / 10)
    print(
        "Energy proxy, excluding >=100, share >=100",
        10 * np.log10(e.mean()),
        10 * np.log10(e[d < 100].mean()),
        e[d >= 100].sum() / e.sum(),
    )
    t = pd.DataFrame(index=pd.Index([55, 65, 70, 75, 80, 85, 90, 95, 100], name="dB"))
    t["at_least"] = [d.ge(k).sum() for k in t.index]
    t["pct_readable"] = 100 * t.at_least / len(d)
    t["pct_low"] = 100 * t.at_least / len(x)
    t["pct_high"] = 100 * (t.at_least + len(x) - len(d)) / len(x)
    weights = (50 / x.VideoFrameRate).where(x.decibel.notna())
    t["pct_time"] = [
        100 * weights[x.decibel.ge(k)].sum() / weights.sum() for k in t.index
    ]
    t.to_csv(OUT / "thresholds.csv")
    print(t)
    return t


def riders():
    a = pd.read_csv(ROOT / "rider_stops.csv")
    field = a.loc[a.exclude_laptop_photo.eq(False)]
    print("Field PM2.5", field.pm25.describe())
    b = pd.read_parquet("output/rider/analysis/delhi_rider_data.parquet")
    r = a.dropna(subset=["noise_id"]).merge(
        b, left_on="noise_id", right_on="stop_id", suffixes=("_air", ""), validate="1:1"
    )
    if len(r) != 465 or not all(
        np.allclose(r["noise_" + k], r[k], equal_nan=True)
        for k in ["min_db", "max_db", "latitude", "longitude"]
    ):
        raise ValueError("Rider exports disagree")
    r = r[r.min_db.le(r.max_db)].copy()
    r["peak"] = r.max_db.ge(85)
    print("Rider stops, median max, >=85", len(r), r.max_db.median(), r.peak.sum())
    pair = r[r.exclude_laptop_photo.eq(False) & r.pm25.notna()]
    print(
        "Air pairs, rank correlation",
        len(pair),
        pair.pm25.rank().corr(pair.max_db.rank()),
    )
    roads = r.groupby("road_type").agg(
        stops=("stop_id", "size"),
        median_min=("min_db", "median"),
        median_max=("max_db", "median"),
        peaks=("peak", "sum"),
    )
    roads["pct"] = 100 * roads.peaks / roads.stops
    roads.to_csv(OUT / "roads.csv")
    print(roads)
    return roads


if __name__ == "__main__":
    OUT.mkdir(exist_ok=True)
    videos(pd.read_parquet("data/derived/frames.parquet"))
    riders()
