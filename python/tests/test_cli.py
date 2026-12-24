from tlc_pipeline.cli import parse_months


def test_parse_months():
    assert parse_months("2024-12,2025-01") == [(2024,12),(2025,1)]
    assert parse_months("2024-11:2025-02") == [(2024,11),(2024,12),(2025,1),(2025,2)]

