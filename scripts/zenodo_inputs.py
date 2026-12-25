"""Rebuild Delhi's 720p inputs and verify both cities against annotation hashes."""

import csv
import hashlib
import io
import shutil
import subprocess
from concurrent.futures import ProcessPoolExecutor
from pathlib import Path
from zipfile import ZipFile

from PIL import Image

OUT = Path("data/archives/zenodo-720p")


def inventory(city):
    if city == "delhi":
        code = (
            'd=arrow::read_parquet("data/annotations/readings.parquet");'
            "write.csv(data.frame(frame_filename=basename(d$frame_path),"
            "sha256=d$sha256),row.names=FALSE)"
        )
        text = subprocess.check_output(["Rscript", "--vanilla", "-e", code], text=True)
    else:
        text = Path("data/annotations/hcmc/readings.csv").read_text()
    rows = list(csv.DictReader(io.StringIO(text)))
    expected = {r["frame_filename"]: r["sha256"] for r in rows}
    if len(rows) != len(expected) or len(rows) != {"delhi": 12728, "hcmc": 14203}[city]:
        raise ValueError(city)
    for name in expected:
        if (
            Path(name).name != name
            or not name.startswith(city + "_")
            or not name.endswith(".jpg")
        ):
            raise ValueError(name)
    return expected


def image_bytes(name):
    if name.startswith("delhi_"):
        buffer = io.BytesIO()
        with Image.open(Path("data/frames") / name) as im:
            im.resize((1280, 720), Image.Resampling.LANCZOS).save(
                buffer, "JPEG", quality=85
            )
        return buffer.getvalue()
    return (Path("data/frames_720p/hcmc") / name).read_bytes()


def package(city):
    expected = inventory(city)
    names = sorted(expected)
    dest = OUT / f"{city}-720p.zip"
    temp = dest.with_suffix(".partial")
    if not dest.exists():
        if shutil.disk_usage(OUT).free < 5_000_000_000:
            raise OSError("Insufficient disk space")
        with ProcessPoolExecutor(4) as pool, ZipFile(temp, "w") as z:
            for i, (name, data) in enumerate(
                zip(names, pool.map(image_bytes, names, buffersize=24), strict=True)
            ):
                if hashlib.sha256(data).hexdigest() != expected[name]:
                    raise ValueError(name)
                z.writestr(city + "/" + name, data)
                if i % 2000 == 0:
                    print(city, i, flush=True)
    rows = []
    with ZipFile(dest if dest.exists() else temp) as z:
        if z.namelist() != [city + "/" + name for name in names]:
            raise ValueError(city)
        for name in names:
            member = city + "/" + name
            data = z.read(member)
            with Image.open(io.BytesIO(data)) as im:
                if im.size != (1280, 720) or im.format != "JPEG":
                    raise ValueError(member)
            if hashlib.sha256(data).hexdigest() != expected[name]:
                raise ValueError(member)
            rows.append([city, member, len(data), expected[name]])
    if not dest.exists():
        temp.replace(dest)
    print(city, len(rows), dest.stat().st_size, flush=True)
    return rows


if __name__ == "__main__":
    OUT.mkdir(exist_ok=True, parents=True)
    rows = package("delhi") + package("hcmc")
    with (OUT / "images.csv").open("w", newline="") as stream:
        w = csv.writer(stream)
        w.writerow(["city", "member", "bytes", "sha256"])
        w.writerows(rows)
    shutil.copyfile("scripts/ZENODO_INPUTS.md", OUT / "README.md")
    with (OUT / "SHA256SUMS").open("w") as stream:
        for name in ["delhi-720p.zip", "hcmc-720p.zip", "images.csv", "README.md"]:
            with (OUT / name).open("rb") as f:
                print(
                    hashlib.file_digest(f, "sha256").hexdigest(),
                    name,
                    sep="  ",
                    file=stream,
                )
