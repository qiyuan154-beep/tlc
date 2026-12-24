from __future__ import annotations

import hashlib
import json
import re
from pathlib import Path
from typing import Iterable

import httpx


TLC_URL = "https://d37ci6vzurychx.cloudfront.net/trip-data/fhvhv_tripdata_{year}-{month:02d}.parquet"


def sha256_file(path: Path, chunk_size: int = 8 * 1024 * 1024) -> str:
    digest = hashlib.sha256()
    with path.open("rb") as source:
        while chunk := source.read(chunk_size):
            digest.update(chunk)
    return digest.hexdigest()


def download_with_resume(url: str, destination: Path, timeout: float = 60.0) -> dict:
    """下载到 .part，支持 HTTP Range 续传；完成后原子重命名。"""
    destination.parent.mkdir(parents=True, exist_ok=True)
    partial = destination.with_suffix(destination.suffix + ".part")
    existing = partial.stat().st_size if partial.exists() else 0
    headers = {"Range": f"bytes={existing}-"} if existing else {}
    mode = "ab" if existing else "wb"
    with httpx.Client(follow_redirects=True, timeout=httpx.Timeout(timeout, read=timeout)) as client:
        with client.stream("GET", url, headers=headers) as response:
            if existing and response.status_code == 200:
                existing, mode = 0, "wb"
            response.raise_for_status()
            with partial.open(mode) as target:
                for chunk in response.iter_bytes(1024 * 1024):
                    target.write(chunk)
    partial.replace(destination)
    return {
        "source_url": url,
        "local_path": str(destination.resolve()),
        "byte_size": destination.stat().st_size,
        "sha256": sha256_file(destination),
        "etag": response.headers.get("etag"),
        "download_status": "complete",
    }


def download_months(raw_dir: Path, months: Iterable[tuple[int, int]]) -> list[dict]:
    manifest_path = raw_dir / "manifest.json"
    if manifest_path.exists():
        manifest = json.loads(manifest_path.read_text(encoding="utf-8"))
    else:
        manifest = {"files": []}
    known = {item["source_url"]: item for item in manifest["files"]}
    for year, month in months:
        url = TLC_URL.format(year=year, month=month)
        destination = raw_dir / f"fhvhv_tripdata_{year}-{month:02d}.parquet"
        if destination.exists() and url in known and known[url].get("download_status") == "complete":
            continue
        item = download_with_resume(url, destination)
        item.update({"source_year": year, "source_month": month})
        known[url] = item
        manifest["files"] = sorted(known.values(), key=lambda x: x["source_url"])
        manifest_path.write_text(json.dumps(manifest, ensure_ascii=False, indent=2), encoding="utf-8")
    return manifest["files"]


def register_local_files(raw_dir: Path, months: set[tuple[int, int]] | None = None) -> list[dict]:
    """登记用户手动下载的官方文件，并生成 load 所需 manifest。"""
    pattern = re.compile(r"^fhvhv_tripdata_(20\d{2})-(0[1-9]|1[0-2])\.parquet$")
    items = []
    for path in sorted(raw_dir.glob("fhvhv_tripdata_*.parquet")):
        match = pattern.match(path.name)
        if not match:
            continue
        year, month = int(match.group(1)), int(match.group(2))
        if months is not None and (year, month) not in months:
            continue
        items.append({
            "source_url": TLC_URL.format(year=year, month=month),
            "local_path": str(path.resolve()),
            "byte_size": path.stat().st_size,
            "sha256": sha256_file(path),
            "etag": None,
            "download_status": "complete",
            "source_year": year,
            "source_month": month,
        })
    if not items:
        selected = "指定月份" if months else "任何月份"
        raise FileNotFoundError(f"{raw_dir} 中未找到{selected}的 fhvhv_tripdata_YYYY-MM.parquet")
    (raw_dir / "manifest.json").write_text(
        json.dumps({"files": items, "registration_method": "user_local_files"}, ensure_ascii=False, indent=2),
        encoding="utf-8",
    )
    return items

