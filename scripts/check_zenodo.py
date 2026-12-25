"""Verify the published Soundscape files against the release checksums."""

import configparser
import hashlib
from pathlib import Path

import requests

ROOT = Path("data/archives/zenodo-720p")
URL = "https://zenodo.org/api/deposit/depositions/25619874"


def main():
    config = configparser.ConfigParser()
    config.read(Path.home() / ".config/zenodo.ini")
    token = config["zenodo"]["api_token"]
    response = requests.get(
        URL, headers={"Authorization": f"Bearer {token}"}, timeout=30
    )
    response.raise_for_status()
    record = response.json()
    if (
        not record["submitted"]
        or record["doi"] != "10.5281/zenodo.25619874"
        or record["metadata"]["access_right"] != "restricted"
    ):
        raise ValueError("Expected a published record with restricted files")
    entries = {item["filename"]: item for item in record["files"]}
    names = {
        "README.md",
        "images.csv",
        "SHA256SUMS",
        "delhi-720p.zip",
        "hcmc-720p.zip",
    }
    if entries.keys() != names or len(entries) != len(record["files"]):
        raise ValueError("Unexpected file inventory")
    # Use Zenodo’s MD5 checksums even after removing local copies.
    expected = {
        line.split()[1]: line.split()[0]
        for line in Path("scripts/zenodo.md5").read_text().splitlines()
    }
    for name, entry in entries.items():
        digest = entry["checksum"].split(":")[-1]
        if digest != expected[name]:
            raise ValueError(f"Published checksum mismatch for {name}")
        path = ROOT / name
        if not path.exists():
            print("Verified remote", name, entry["filesize"])
            continue
        with path.open("rb") as stream:
            local = hashlib.file_digest(stream, "md5").hexdigest()
        if entry["filesize"] != path.stat().st_size or local != digest:
            raise ValueError(f"Size or checksum mismatch for {name}")
        print("Verified", name, entry["filesize"])


if __name__ == "__main__":
    main()
