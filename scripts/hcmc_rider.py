"""Freeze HCMC noise logs and verify rider photos using the field exporter."""

import hashlib
import json
import sys
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
from urllib.parse import urlsplit

import requests
from PIL import Image

sys.path.insert(0, str(Path("../mw_rider_routes").resolve()))
import export_data as field  # noqa: E402

ROOT = Path("data/rider/hcmc")


def snapshot():
    source = ROOT / "source.json"
    if not source.exists():
        columns = (
            "id,day,itinerary_id,part,title,captured_at,note,latitude,"
            "longitude,min_db,max_db,photo_url,photo_name"
        )
        response = requests.get(
            f"{field.SUPABASE_URL}/rest/v1/{field.NOISE_TABLE}",
            params={
                "select": columns,
                "order": "captured_at.desc",
                "itinerary_id": "like.hcmc*",
            },
            headers={
                "apikey": field.SUPABASE_ANON_KEY,
                "Authorization": f"Bearer {field.SUPABASE_ANON_KEY}",
                "Prefer": "count=exact",
            },
            timeout=30,
        )
        response.raise_for_status()
        records = response.json()
        if len(records) != int(response.headers["content-range"].split("/")[-1]):
            raise ValueError("Incomplete campaign export")
        source.write_text(json.dumps(records))
    data = json.loads(source.read_text())
    if len(data) != len({r["id"] for r in data}) or not all(
        field.campaign_of(r["itinerary_id"]) == "hcmc" for r in data
    ):
        raise ValueError("Unexpected campaign or duplicate ID")
    return data


def check_photo(row):
    url = row.pop("photo_url")
    if url:
        if (
            urlsplit(url).hostname != urlsplit(field.SUPABASE_URL).hostname
            or urlsplit(url).scheme != "https"
            or Path(row["id"]).name != row["id"]
        ):
            raise ValueError(row["id"])
        path = ROOT / "photos" / (row["id"] + ".jpg")
        if not path.exists():
            temp = path.with_suffix(".partial")
            if not field.download_image(url, str(temp)):
                raise ValueError(row["id"])
            with Image.open(temp) as im:
                im.verify()
            temp.replace(path)
        row["photo_sha256"] = hashlib.sha256(path.read_bytes()).hexdigest()
    else:
        row["photo_sha256"] = None
    return row


if __name__ == "__main__":
    ROOT.mkdir(parents=True, exist_ok=True)
    data = snapshot()
    with ThreadPoolExecutor(4) as pool:
        rows = list(pool.map(check_photo, data))
    (ROOT / "noise.json").write_text(json.dumps(rows))
    print(len(rows), sum(bool(r["photo_sha256"]) for r in rows))
