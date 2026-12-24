from pathlib import Path


def test_schema_has_exactly_twenty_tables():
    sql=(Path(__file__).parents[2]/"sql"/"01_schema.sql").read_text(encoding="utf-8")
    assert sql.count("CREATE TABLE IF NOT EXISTS") == 20


def test_cancelled_orders_cannot_link_real_trip():
    sql=(Path(__file__).parents[2]/"sql"/"01_schema.sql").read_text(encoding="utf-8")
    assert "status = 'cancelled' AND linked_trip_id IS NULL" in sql


def test_zone_display_name_is_not_assumed_unique():
    sql=(Path(__file__).parents[2]/"sql"/"01_schema.sql").read_text(encoding="utf-8")
    assert "UNIQUE(borough, zone_name)" not in sql


def test_sampling_filters_invalid_request_times():
    source=(Path(__file__).parents[1]/"src"/"tlc_pipeline"/"transform.py").read_text(encoding="utf-8")
    assert "pickup_datetime >= request_datetime" in source


def test_sample_allocator_does_not_force_every_stratum():
    source=(Path(__file__).parents[1]/"src"/"tlc_pipeline"/"transform.py").read_text(encoding="utf-8")
    assert "greatest(1" not in source
    assert "bonus_count" in source

