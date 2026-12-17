"""Score repeated Sol readings on identical frames, including abstentions."""

from itertools import combinations
from statistics import mean, median

from delhi_batch import ASTRA, OUT, SOL
from delhi_compare import load, write


def votes(draws):
    numbers = sorted(v for v in draws if v is not None)
    majority = next((v for v in numbers if numbers.count(v) >= 2), None)
    # Use integer tenths to handle ties and the inclusive 1 dB cutoff.
    pairs = [(round((b - a) * 10), (a + b) / 2) for a, b in combinations(numbers, 2)]
    gap = min((d for d, _ in pairs), default=11)
    consensus = None
    if gap <= 10:
        consensus = round(mean(m for d, m in pairs if d == gap), 2)
    return {
        "majority": majority,
        "median": median(numbers) if len(numbers) == 3 else None,
        "consensus": consensus,
    }


def metrics(rows, name, ref):
    def error(r, k):
        return None if r[k] is None else round(abs(r[k] - float(r[ref])), 2)

    def hit(e):
        return e is not None and e <= 1

    pairs = [(error(r, "first"), error(r, name)) for r in rows]
    matched = [(a, b) for a, b in pairs if a is not None and b is not None]
    numeric = [b for _, b in pairs if b is not None]

    def mse(values):
        return round(mean(v * v for v in values), 4) if values else None

    return dict(
        reference=ref,
        method=name,
        n=len(rows),
        returned=len(numeric),
        within_1=sum(hit(e) for e in numeric),
        over_5=sum(e > 5 for e in numeric),
        gained=sum(hit(b) and not hit(a) for a, b in pairs),
        lost=sum(hit(a) and not hit(b) for a, b in pairs),
        mse=mse(numeric),
        shared=len(matched),
        first_shared_mse=mse([a for a, b in matched]),
        shared_mse=mse([b for a, b in matched]),
    )


def main():
    results = []
    for r in load(OUT / "sol_draws.csv"):
        draws = [float(r[k]) if r[k] else None for k in (SOL, "draw2", "draw3")]
        results.append(
            dict(
                frame_path=r["frame_path"],
                position=r["position"],
                review_db=r["review_db"],
                second_db=r["second_db"],
                second_status=r["second_status"],
                first=draws[0],
                second=draws[1],
                third=draws[2],
                **votes(draws),
                astra=float(r[ASTRA]) if r[ASTRA] else None,
            )
        )
    if len({r["frame_path"] for r in results}) != len(results) or len(results) != 100:
        raise ValueError("Expected 100 distinct frames")
    write("sol_votes.csv", results)
    stats = [
        metrics([r for r in results if r[ref]], name, ref)
        for ref in ("review_db", "second_db")
        for name in (
            "first",
            "second",
            "third",
            "majority",
            "median",
            "consensus",
            "astra",
        )
    ]
    write("sol_vote_scores.csv", stats)


if __name__ == "__main__":
    main()
