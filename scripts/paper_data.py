"""Generate the manuscript's reported values from local study outputs."""

from pathlib import Path

import pandas as pd

root = Path("output/delhi_recode")


def study_data():
    derived = Path("data/derived")
    u = pd.read_csv(derived / "location_check.csv")
    c = pd.read_csv(derived / "clips.csv").query("count > 0")
    x = pd.read_parquet(derived / "frames.parquet")
    t = pd.read_csv(derived / "thresholds.csv").set_index("dB")
    d = x.decibel.dropna()
    a = pd.read_csv(root / "rider_stops.csv")
    b = pd.read_parquet("output/rider/analysis/delhi_rider_data.parquet")
    r = b[b.min_db.le(b.max_db)].copy()
    r["peak"] = r.max_db.ge(85)
    r["group"] = r.road_type.map(
        dict.fromkeys(["trunk", "primary", "secondary"], "major")
        | {"residential": "local"}
    )
    q = r.groupby("group").peak.agg(["sum", "size", "mean"])
    k = r[~(r.is_traffic_stop | r.is_traffic_jam)].groupby("group").peak.mean()
    days = r.groupby(["day", "group"]).peak.mean().unstack().dropna()
    air = a[a.exclude_laptop_photo.eq(False)]
    pair = air[air.noise_id.isin(r.stop_id)]
    rev = pd.read_csv(root / "astra_review.csv")
    z = u[u.lat.eq(0)]
    good = u[u.location_status.eq("within_50m")]
    major = good.road_class.isin(["trunk", "primary", "secondary"])
    home = good.road_class.eq("residential")
    if (
        len(u) != 192
        or len(c) != 190
        or len(d) != 11038
        or len(r) != 461
        or len(z) != 25
    ):
        raise ValueError("Review sample and caption changes before publication")
    for level, row in t.iterrows():
        assert row.at_least == d.ge(level).sum()
    v = dict(
        Typical=d.median(),
        Lo=d.quantile(0.25),
        Hi=d.quantile(0.75),
        Clips=len(c),
        Total=len(u),
        Frames=len(x),
        Valid=len(d),
        AnyPeak=c.n85.gt(0).sum(),
        Repeated=c.run85.sum(),
        Loud=c["median"].ge(80).sum(),
        Peaks=d.ge(85).sum(),
        FramePct=t.loc[85, "pct_readable"],
        RoadN=q.loc["major", "size"],
        RoadHits=q.loc["major", "sum"],
        RoadPct=100 * q.loc["major", "mean"],
        HomeN=q.loc["local", "size"],
        HomeHits=q.loc["local", "sum"],
        HomePct=100 * q.loc["local", "mean"],
        Days=len(days),
        Higher=days.major.gt(days.local).sum(),
        FilteredRoad=100 * k.major,
        FilteredHome=100 * k.local,
        Stops=len(r),
        RiderN=len(b),
        RiderPeak=r.peak.sum(),
        RiderPct=100 * r.peak.mean(),
        MaxMed=r.max_db.median(),
        Missing=b.min_db.isna().sum(),
        Inverted=b.min_db.gt(b.max_db).sum(),
        EqMean=c.energy_db.mean(),
        EqDrop=c.energy_without_100.mean(),
        EqHigh=c.energy_db.ge(80).mean() * 100,
        EqMiddle=c.energy_db.between(70, 80, inclusive="left").mean() * 100,
        Extreme=d.ge(100).sum(),
        ClipLength=u.Duration.median(),
        Minutes=u.Duration.sum() / 60,
        Fast=u.VideoFrameRate.eq(100).sum(),
        Slow=u.VideoFrameRate.eq(50).sum(),
        Dates=u.ts.str[:10].nunique(),
        Blanks=x.status.eq("display_unreadable").sum(),
        Outside=x.status.eq("out_of_range").sum(),
        LowBound=x.decibel.fillna(30).median(),
        HighBound=x.decibel.fillna(130).median(),
        HighCoverage=c.coverage.ge(0.8).sum(),
        CleanMed=c.loc[c.coverage.ge(0.8), "median"].median(),
        Review=len(rev),
        Overlap=rev.decibel.count(),
        Close=rev.abs_error.le(1).sum(),
        AirN=len(air),
        PM=air.pm25.median(),
        Pairs=len(pair),
        Rho=f"{pair.pm25.rank().corr(pair.noise_max_db.rank()):.2f}",
        Zeros=len(z),
        Near=z.dist.le(50).sum(),
        Far=z.dist.gt(50).sum(),
        Distance=z.dist.median(),
        Lag=z.lag.median(),
        Matches=u.noise_id.count(),
        Checked=len(good),
        Stadium=u.lat.round(4).eq(28.5799).sum(),
        MainMed=good[major].db.median(),
        ResMed=good[home].db.median(),
        MainCount=major.sum(),
        ResCount=home.sum(),
    )

    return r, x, v


def fmt(value):
    if isinstance(value, str):
        return value
    return format(value, ",.1f" if isinstance(value, float) else ",")


def write_values(v):
    Path("ms/values.tex").write_text(
        "".join(
            r"\newcommand{\dn" + name + "}{" + fmt(value) + "}\n"
            for name, value in v.items()
        )
    )
