"""Package original Soundscape frames locally. No network or publishing."""

import csv
import hashlib
import shutil
import subprocess
from pathlib import Path
from zipfile import ZipFile

OUT = Path("data/archives/zenodo")
HCMC = Path("data/archives/hcmc")


def inventory(city):
    if city == "delhi":
        command = (
            'cat(basename(arrow::read_parquet("data/annotations/'
            'inventory.parquet")$frame_path),sep="\\n")'
        )
        names = subprocess.check_output(
            ["Rscript", "--vanilla", "-e", command], text=True
        ).splitlines()
        expected = dict.fromkeys(names)
        root = Path("data/frames")
        count = 12728
    else:
        with (HCMC / "frame_metadata.csv").open() as stream:
            expected = {
                r["frame_filename"]: r["md5_hash"] for r in csv.DictReader(stream)
            }
        root = HCMC / "frames"
        count = 14203
    files = sorted(root.rglob("*.jpg"))
    if (
        len(files) != count
        or len(expected) != count
        or {f.name for f in files} != set(expected)
        or any(f.is_symlink() or not f.name.startswith(city + "_") for f in files)
    ):
        raise ValueError(f"Check {city} image inventory")
    return files, expected


def package(city):
    files, expected = inventory(city)
    archive = OUT / f"{city}.zip"
    partial = archive.with_suffix(".partial")
    if not archive.exists():
        if (
            shutil.disk_usage(OUT).free
            < sum(f.stat().st_size for f in files) + 3_000_000_000
        ):
            raise OSError("Insufficient disk space")
        with ZipFile(partial, "w") as z:
            for f in files:
                z.write(f, f"{city}/{f.name}")
    rows = []
    with ZipFile(archive if archive.exists() else partial) as z:
        if z.namelist() != [f"{city}/{f.name}" for f in files]:
            raise ValueError(archive)
        for f, name in zip(files, z.namelist(), strict=True):
            data = z.read(name)
            if data != f.read_bytes():
                raise ValueError(name)
            if (
                expected[f.name]
                and hashlib.md5(data, usedforsecurity=False).hexdigest()
                != expected[f.name]
            ):
                raise ValueError(name)
            rows.append((city, name, len(data), hashlib.sha256(data).hexdigest()))
    if not archive.exists():
        partial.replace(archive)
    print(city, len(rows), archive.stat().st_size, flush=True)
    return rows


if __name__ == "__main__":
    OUT.mkdir(parents=True, exist_ok=True)
    shutil.copyfile("scripts/ZENODO.md", OUT / "README.md")
    rows = package("delhi") + package("hcmc")
    with (OUT / "images.csv").open("w", newline="") as stream:
        writer = csv.writer(stream)
        writer.writerow(["city", "member", "bytes", "sha256"])
        writer.writerows(rows)
    with (OUT / "SHA256SUMS").open("w") as stream:
        for name in ["delhi.zip", "hcmc.zip", "images.csv", "README.md"]:
            with (OUT / name).open("rb") as source:
                digest = hashlib.file_digest(source, "sha256").hexdigest()
                print(digest, name, sep="  ", file=stream)
