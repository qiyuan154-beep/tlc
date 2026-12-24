import duckdb


def test_new_york_spring_dst_buckets_are_merged_with_weighted_metrics():
    """02:00 and 03:00 wall-clock buckets collapse at the spring DST gap."""
    con = duckdb.connect()
    row = con.execute("""
      WITH raw(bucket_local,trip_count,avg_wait,total_pay) AS (VALUES
        (TIMESTAMP '2025-03-09 02:00:00', 10, 60.0, 100.0),
        (TIMESTAMP '2025-03-09 03:00:00', 30, 120.0, 450.0)
      ), normalized AS (
        SELECT timezone('America/New_York',bucket_local) bucket_at,* EXCLUDE(bucket_local)
        FROM raw
      )
      SELECT count(*) source_rows,sum(trip_count) trip_count,
             sum(avg_wait*trip_count)/sum(trip_count) avg_wait,sum(total_pay) total_pay
      FROM normalized GROUP BY bucket_at
    """).fetchone()
    con.close()
    assert row == (2, 40, 105.0, 550.0)

