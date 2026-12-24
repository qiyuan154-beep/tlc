import json

from tlc_pipeline.downloader import register_local_files


def test_register_local_files_builds_manifest(tmp_path):
    parquet = tmp_path / "fhvhv_tripdata_2025-01.parquet"
    parquet.write_bytes(b"test-only-fixture")
    items = register_local_files(tmp_path)
    assert items[0]["source_year"] == 2025
    assert items[0]["source_month"] == 1
    assert len(items[0]["sha256"]) == 64
    manifest = json.loads((tmp_path / "manifest.json").read_text(encoding="utf-8"))
    assert manifest["registration_method"] == "user_local_files"

