"""Verify the restricted Soundscape draft against the local annotation inputs."""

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
    draft = response.json()
    if draft["submitted"] or draft["metadata"]["access_right"] != "restricted":
        raise ValueError("Expected a restricted, unpublished draft")
    entries = {item["filename"]: item for item in draft["files"]}
    names = {"README.md", "images.csv", "SHA256SUMS", "delhi-720p.zip", "hcmc-720p.zip"}
    if entries.keys() - names or len(entries) != len(draft["files"]):
        raise ValueError("Unexpected draft inventory")
    for name, entry in entries.items():
        path = ROOT / name
        with path.open("rb") as stream:
            digest = hashlib.file_digest(stream, "md5").hexdigest()
        if (
            entry["filesize"] != path.stat().st_size
            or digest != entry["checksum"].split(":")[-1]
        ):
            raise ValueError(f"Size or checksum mismatch for {name}")
        print("Verified", name, entry["filesize"])
    if names - entries.keys():
        raise SystemExit("Pending " + ", ".join(sorted(names - entries.keys())))


if __name__ == "__main__":
    main()
