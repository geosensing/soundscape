"""Compare like field days, without assigning waypoint weights to stops."""

import json
from pathlib import Path

import numpy as np
import pandas as pd

BASE = Path("data/derived")
ROUTES = Path("../missing-women-rider-route-tool")


def paired(data, outcome, block=None):
    keys = ["day", block] if block else ["day"]
    by = data.groupby([*keys, "group"])[outcome].mean().unstack().dropna()
    if block:
        by = by.groupby(level="day").mean()
    return by.assign(gap=by.major - by.local)


def estimate(by):
    from geoestimate import Sample
    from scipy.stats import sem, t

    fit = Sample(by.reset_index(), cluster="day").mean("gap")
    interval = t.interval(0.95, len(by) - 1, loc=by.gap.mean(), scale=sem(by.gap))
    np.testing.assert_allclose(fit.confidence_interval, interval)
    return fit.estimate, *interval


def check_plan(r):
    plan = json.loads((ROUTES / "plan.json").read_text())
    trips = {
        (d["day"], f"{t['itineraryId']}-{t['part']}"): t["coords"]
        for d in plan["days"]
        for t in d["trips"]
    }
    if set(zip(r.day, r.itinerary)) - trips.keys():
        raise ValueError("Stop absent from route plan")
    pts = pd.read_csv("../streetscope/sampling/delhi/sampled_points/sampled_points.csv")

    # Local tangent-plane approximation at Delhi's latitude, in meters.
    def distances(lat, lon):
        return np.hypot(
            111200 * (lat[:, None] - pts.lat.to_numpy()),
            97800 * (lon[:, None] - pts.lon.to_numpy()),
        )

    # A split itinerary can repeat its joining waypoint.
    visits = np.array([point for trip in trips.values() for point in trip])
    lat, lon = np.unique(visits.round(6), axis=0).T
    match = distances(lat, lon) < 1
    if not ((match.sum(0) == 1).all() and (match.sum(1) == 1).all()):
        raise ValueError("Check duplicate or missing waypoints")
    near = distances(r.latitude.to_numpy(), r.longitude.to_numpy()).min(1)
    return dict(
        Waypoints=len(pts),
        NearPoint=(near <= 50).sum(),
        Routes=r.route.nunique(),
        PlanRoutes=plan["uniqueItineraries"],
        WayMedian=np.median(near),
    )


def stop_comparison(x, r, v):
    # Keep linkage independent of the sound levels being compared.
    linked = x[x.location_status.eq("within_50m")].copy()
    if linked.groupby("noise_id").video_id.nunique().ne(1).any():
        raise ValueError("More than one clip at a linked stop")
    linked["power"] = 10 ** (linked.decibel / 10)
    stops = (
        linked.groupby(["noise_id", "video_id"])
        .agg(
            samples=("decibel", "size"),
            valid=("decibel", "count"),
            typical=("decibel", "median"),
            average=("decibel", "mean"),
            power=("power", "mean"),
            loudest=("decibel", "max"),
        )
        .reset_index()
    )
    stops["energy"] = 10 * np.log10(stops.pop("power"))
    stops = stops.merge(
        r[["stop_id", "max_db", "group", "day"]],
        left_on="noise_id",
        right_on="stop_id",
        validate="1:1",
    ).drop(columns="stop_id")
    if len(stops) != v["Checked"] or stops.valid.eq(0).any():
        raise ValueError("Linked stops changed")
    stops.to_csv("data/derived/stops.csv", index=False)
    v.update(
        VideoHigher=stops.loudest.gt(stops.max_db).sum(),
        VideoFive=stops.loudest.gt(stops.max_db + 5).sum(),
    )
    summaries = []
    for key, label in [
        ("typical", "Video median"),
        ("average", "Video mean"),
        ("energy", "Video energy average"),
        ("loudest", "Video maximum"),
        ("max_db", "Rider maximum"),
    ]:
        values = stops[key]
        by = paired(stops, key)
        gap, low, high = estimate(by)
        summaries.append(
            (label, values.mean(), values.median(), values.ge(85).sum(), gap, low, high)
        )
        v[key.replace("_", "").title() + "Gap"] = gap
    stops["excess"] = stops.max_db - stops.loudest
    v["Extra"], v["ExtraLow"], v["ExtraHigh"] = estimate(paired(stops, "excess"))
    v["StopDays"] = len(by)
    v["TypicalStop"] = stops.typical.median()
    v["AverageStop"] = stops.average.mean()
    v["MeanLoudest"] = stops.loudest.mean()
    v["TypicalLoudest"] = stops.loudest.median()
    v["FullStopMax"] = stops.loudest.ge(85).sum()
    v["FullStopMed"] = stops.typical.ge(85).sum()
    v["FullStopLogged"] = stops.max_db.ge(85).sum()
    table = pd.DataFrame(
        summaries,
        columns=["summary", "mean", "median", "reached", "gap", "low", "high"],
    )
    table["percent"] = 100 * table.reached / len(stops)
    table.to_csv(BASE / "stop_summary.csv", index=False)
    print(table.round(2))


def study_data():
    u = pd.read_csv(BASE / "location_check.csv")
    c = pd.read_csv(BASE / "clips.csv").query("count > 0")
    x = pd.read_parquet(BASE / "frames.parquet")
    t = pd.read_csv(BASE / "thresholds.csv").set_index("dB")
    d = x.decibel.dropna()
    a = pd.read_parquet("data/rider/rider_stops.parquet")
    r = pd.read_parquet(BASE / "riders.parquet")
    audit = json.loads(Path("data/rider/readings.json").read_text())["exclusions"]
    reasons = [row["reason"] for row in audit]
    q = r.groupby("group").peak.agg(["sum", "size", "mean"])
    k = r[~r.traffic].groupby("group").peak.mean()
    r["high"] = 100 * r.peak.astype(float)
    days = paired(r, "high")
    air = a[a.exclude_laptop_photo.eq(False)]
    pair = air[air.noise_id.isin(r.stop_id)]
    annotations = Path("data/annotations")
    models = pd.read_parquet(annotations / "readings.parquet", columns=["model"])
    if models["model"].isna().any() or models["model"].nunique() != 1:
        raise ValueError("Expected one production model across all readings")
    model = models["model"].iat[0]
    rev = pd.read_parquet(annotations / "validation.parquet").dropna(
        subset=["review_db"]
    )
    if model not in rev:
        raise ValueError(f"Missing validation predictions for {model}")
    reviewed = rev[model]
    z = u[u.lat.eq(0)]
    good = u[u.location_status.eq("within_50m")]
    major = good.group.eq("major")
    home = good.group.eq("local")
    if len(u) != 192 or len(c) != 190 or len(d) != 11038 or len(z) != 25:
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
        RiderN=len(r) + len(audit),
        RiderPeak=r.peak.sum(),
        RiderPct=100 * r.peak.mean(),
        MaxMed=r.max_db.median(),
        Missing=reasons.count("missing"),
        Inverted=reasons.count("inverted"),
        Duplicates=reasons.count("duplicate"),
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
        Overlap=reviewed.count(),
        Close=reviewed.sub(rev.review_db).abs().le(1).sum(),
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

    return r, x, days, v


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


def main():
    r, x, daily, v = study_data()

    r["route"] = r.itinerary.str.split("-").str[0].astype(int)
    if r.groupby("route").day.nunique().max() != 1:
        raise ValueError("Itineraries cross days")
    r["date"] = r.timestamp.str[:10]
    if (
        r.groupby("day").date.nunique().max() != 1
        or r.groupby("date").day.nunique().max() != 1
    ):
        raise ValueError("Field day is not a calendar date")
    v.update(check_plan(r))
    stop_comparison(x, r, v)
    daily.join(r.groupby(["day", "group"]).size().unstack().add_suffix("_n")).join(
        r.groupby("day").date.first()
    ).to_csv(BASE / "days.csv")
    loo = (daily.gap.sum() - daily.gap) / (len(daily) - 1)
    v.update(
        LOMin=loo.min(),
        LOMax=loo.max(),
        Gap=daily.gap.mean(),
        MajorDay=daily.major.mean(),
        LocalDay=daily.local.mean(),
        Mixed=r.groupby("route").group.nunique().eq(2).sum(),
        Traffic=r.traffic.sum(),
    )
    tab = []

    def add(label, data=None, outcome="high", block=None):
        by = daily if data is None else paired(data, outcome, block)
        point, lo, hi = estimate(by)
        tab.append([label, len(by), by.major.mean(), by.local.mean(), point, lo, hi])
        return lo, hi

    v["Lower"], v["Upper"] = add("Maximum at least 85 dB")
    add("Exclude traffic stops and jams", r[~r.traffic])
    add("Compare within itineraries", r, block="route")
    r["period"] = r.timestamp.str[11:13].astype(int) // 2
    add("Within two-hour periods", r, block="period")
    add(
        "At least two stops per class",
        r[
            r.day.isin(
                r.groupby(["day", "group"])
                .size()
                .unstack()
                .dropna()
                .query("major>=2 and local>=2")
                .index
            )
        ],
    )
    for level in [80, 90]:
        add(f"Maximum at least {level} dB", r.assign(high=100 * r.max_db.ge(level)))
    add("Mean minimum (dB)", r, "min_db")
    add("Mean maximum (dB)", r, "max_db")
    data = pd.DataFrame(
        tab, columns=["comparison", "days", "major", "local", "gap", "low", "high"]
    )
    data.to_csv(BASE / "contrasts.csv", index=False)
    print(data.round(2).to_string(index=False))
    # One observation per second on both frame rates, with the same window length.
    early = x[
        x.elapsed_s.lt(20)
        & x.elapsed_s.mod(1).eq(0)
        & x.location_status.eq("within_50m")
    ]
    windows = (
        early.groupby(["video_id", "noise_id"])
        .decibel.agg(["size", "count", "median", "max"])
        .reset_index()
    )
    windows = windows.query("size==20 and count>=16").merge(
        r, left_on="noise_id", right_on="stop_id", validate="1:1"
    )
    for col, tag in [("major", "Major"), ("local", "Home")]:
        subset = windows[windows.group.eq(col)]
        v[tag + "Logged"] = 100 * subset.peak.mean()
        v[tag + "Window"] = len(subset)
        v[tag + "Typical"] = subset["median"].median()
        v[tag + "High"] = 100 * subset["max"].ge(85).mean()
    v.update(
        PairWindows=len(windows),
        Discordant=windows["max"].ge(85).ne(windows.peak).sum(),
        ClipOnly=(windows["max"].ge(85) & ~windows.peak).sum(),
        RiderOnly=(windows["max"].lt(85) & windows.peak).sum(),
    )
    windows.assign(video_peak=windows["max"].ge(85)).groupby("group").agg(
        video=("video_peak", "mean"),
        n=("day", "size"),
        logged=("peak", "mean"),
        typical=("median", "median"),
    ).to_csv(BASE / "windows.csv")
    write_values(v)


if __name__ == "__main__":
    main()
