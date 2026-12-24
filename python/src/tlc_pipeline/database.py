from __future__ import annotations

import csv
import json
from pathlib import Path

import duckdb
import psycopg


def require_url(database_url: str | None) -> str:
    if not database_url:
        raise RuntimeError("未设置 DATABASE_URL。请复制 .env.example 为 .env 后配置。")
    return database_url


def execute_sql_files(database_url: str, files: list[Path]) -> None:
    with psycopg.connect(database_url, autocommit=True) as conn:
        for path in files:
            sql = "\n".join(line for line in path.read_text(encoding="utf-8").splitlines() if not line.startswith("\\"))
            conn.execute(sql)


def register_manifest(database_url: str, manifest_path: Path, seed: int) -> int:
    manifest = json.loads(manifest_path.read_text(encoding="utf-8"))
    batch_key = f"tlc-{seed}-" + "-".join(f"{x['source_year']}{x['source_month']:02d}" for x in manifest["files"])
    with psycopg.connect(database_url) as conn:
        batch_id = conn.execute("""
          INSERT INTO raw.ingest_batch(batch_key,source_kind,status,random_seed,config)
          VALUES (%s,'TLC_HVFHV','loaded',%s,%s)
          ON CONFLICT(batch_key) DO UPDATE SET status='loaded' RETURNING batch_id
        """, (batch_key, seed, json.dumps({"files": len(manifest["files"])}))).fetchone()[0]
        for item in manifest["files"]:
            conn.execute("""
              INSERT INTO raw.source_file(batch_id,source_url,local_path,source_year,source_month,byte_size,sha256,etag,download_status,downloaded_at)
              VALUES (%s,%s,%s,%s,%s,%s,%s,%s,'complete',now())
              ON CONFLICT(source_url) DO UPDATE SET local_path=excluded.local_path,byte_size=excluded.byte_size,sha256=excluded.sha256
            """, (batch_id,item["source_url"],item["local_path"],item["source_year"],item["source_month"],item["byte_size"],item["sha256"],item.get("etag")))
    return batch_id


def copy_csv(database_url: str, table: str, columns: list[str], csv_path: Path) -> int:
    count = 0
    with psycopg.connect(database_url) as conn, csv_path.open("rb") as source:
        statement = f"COPY {table} ({','.join(columns)}) FROM STDIN WITH (FORMAT CSV, HEADER TRUE, NULL '')"
        with conn.cursor().copy(statement) as copy:
            while chunk := source.read(1024 * 1024):
                copy.write(chunk)
        with csv_path.open("r", encoding="utf-8", newline="") as check:
            count = max(0, sum(1 for _ in check) - 1)
    return count


def load_derived(database_url: str, derived_dir: Path, geo_dir: Path) -> dict:
    """DuckDB 负责 Parquet→CSV 流式转换，PostgreSQL COPY 负责批量装载。"""
    con = duckdb.connect()
    temp = derived_dir / "load_tmp"
    temp.mkdir(exist_ok=True)
    results = {}
    zone_csv = geo_dir / "taxi_zones_enriched.csv"
    with psycopg.connect(database_url) as pg:
        pg.execute("TRUNCATE core.taxi_zone CASCADE")
    results["zones"] = copy_csv(database_url,"core.taxi_zone",["zone_id","borough","zone_name","service_zone","centroid_lon","centroid_lat"],zone_csv)
    with psycopg.connect(database_url) as pg:
        pg.execute("TRUNCATE core.trip_sample,core.hourly_zone_metric,core.od_metric RESTART IDENTITY CASCADE")
    source_map = temp / "source_map.csv"
    platform_map = temp / "platform_map.csv"
    with psycopg.connect(database_url) as pg:
        with source_map.open("w", newline="", encoding="utf-8") as target:
            writer = csv.writer(target); writer.writerow(["source_file_id","local_path"])
            writer.writerows(pg.execute("SELECT source_file_id,local_path FROM raw.source_file"))
        with platform_map.open("w", newline="", encoding="utf-8") as target:
            writer = csv.writer(target); writer.writerow(["platform_id","hvfhs_license_num"])
            writer.writerows(pg.execute("SELECT platform_id,hvfhs_license_num FROM core.platform"))
    source_map_sql = str(source_map.resolve()).replace("'","''")
    platform_map_sql = str(platform_map.resolve()).replace("'","''")
    sample_csv = temp / "trip_sample.csv"
    sample_path = str((derived_dir/'trip_sample.parquet').resolve()).replace("'","''")
    sample_out = str(sample_csv.resolve()).replace("'","''")
    con.execute(f"""COPY (SELECT sf.source_file_id,s.source_row_number,p.platform_id,s.dispatching_base_num,s.originating_base_num,
      timezone('America/New_York',s.request_datetime),timezone('America/New_York',s.on_scene_datetime),
      CASE WHEN timezone('America/New_York',s.dropoff_datetime)<=timezone('America/New_York',s.pickup_datetime)
        THEN timezone('America/New_York',s.dropoff_datetime)-greatest(s.trip_seconds,1)*interval '1 second'
        ELSE timezone('America/New_York',s.pickup_datetime) END,
      timezone('America/New_York',s.dropoff_datetime),
      s.pickup_zone_id,s.dropoff_zone_id,s.trip_miles,s.trip_seconds,s.base_passenger_fare,s.tolls,s.bcf,s.sales_tax,s.congestion_surcharge,s.airport_fee,s.tips,s.driver_pay,s.cbd_congestion_fee,
      upper(coalesce(cast(s.shared_request_flag as varchar),''))='Y',upper(coalesce(cast(s.shared_match_flag as varchar),''))='Y',
      upper(coalesce(cast(s.wav_request_flag as varchar),''))='Y',upper(coalesce(cast(s.wav_match_flag as varchar),''))='Y',
      s.sample_probability,s.sample_weight,s.stratum_key,s.sample_seed,'REAL_TLC_SAMPLE'
      FROM read_parquet('{sample_path}') s
      JOIN read_csv_auto('{source_map_sql}',header=true) sf ON lower(replace(sf.local_path,'\\','/'))=lower(replace(s.source_path,'\\','/'))
      JOIN read_csv_auto('{platform_map_sql}',header=true) p USING(hvfhs_license_num)
      ) TO '{sample_out}' (HEADER,DELIMITER ',')""")
    sample_columns = ["source_file_id","source_row_number","platform_id","dispatching_base_num","originating_base_num","request_at","on_scene_at","pickup_at","dropoff_at","pickup_zone_id","dropoff_zone_id","trip_miles","trip_seconds","base_passenger_fare","tolls","bcf","sales_tax","congestion_surcharge","airport_fee","tips","driver_pay","cbd_congestion_fee","shared_request_flag","shared_match_flag","wav_request_flag","wav_match_flag","sample_probability","sample_weight","stratum_key","sample_seed","source_label"]
    results["trip_sample"] = copy_csv(database_url,"core.trip_sample",sample_columns,sample_csv)
    hourly_csv = temp / "hourly.csv"
    hourly_in = str((derived_dir/'hourly_zone_metric.parquet').resolve()).replace("'","''")
    hourly_out = str(hourly_csv.resolve()).replace("'","''")
    # TLC timestamps are New York wall-clock values without an offset.  During the
    # spring DST transition DuckDB maps both the non-existent 02:00 bucket and the
    # 03:00 bucket to the same UTC instant.  Merge *after* timezone conversion so
    # the PostgreSQL unique key remains valid without dropping either bucket's
    # trips.  Averages must be weighted by trip_count when buckets are merged.
    con.execute(f"""COPY (
      WITH normalized AS (
        SELECT sf.source_file_id,
               timezone('America/New_York',h.bucket_local) bucket_at,
               p.platform_id,h.pickup_zone_id,h.trip_count,
               h.avg_wait_seconds,h.avg_trip_miles,h.avg_driver_pay,h.total_driver_pay
        FROM read_parquet('{hourly_in}') h
        JOIN read_csv_auto('{source_map_sql}',header=true) sf
          ON lower(replace(sf.local_path,'\\','/'))=lower(replace(h.source_path,'\\','/'))
        JOIN read_csv_auto('{platform_map_sql}',header=true) p USING(hvfhs_license_num)
      )
      SELECT source_file_id,bucket_at,platform_id,pickup_zone_id,
             sum(trip_count)::BIGINT trip_count,
             sum(avg_wait_seconds*trip_count)/nullif(sum(trip_count) FILTER (WHERE avg_wait_seconds IS NOT NULL),0) avg_wait_seconds,
             sum(avg_trip_miles*trip_count)/nullif(sum(trip_count) FILTER (WHERE avg_trip_miles IS NOT NULL),0) avg_trip_miles,
             sum(avg_driver_pay*trip_count)/nullif(sum(trip_count) FILTER (WHERE avg_driver_pay IS NOT NULL),0) avg_driver_pay,
             sum(total_driver_pay) total_driver_pay,
             'REAL_TLC_DERIVED' source_label
      FROM normalized
      GROUP BY source_file_id,bucket_at,platform_id,pickup_zone_id
    ) TO '{hourly_out}' (HEADER,DELIMITER ',')""")
    results["hourly"] = copy_csv(database_url,"core.hourly_zone_metric",["source_file_id","bucket_at","platform_id","pickup_zone_id","trip_count","avg_wait_seconds","avg_trip_miles","avg_driver_pay","total_driver_pay","source_label"],hourly_csv)
    od_csv = temp / "od.csv"
    od_in = str((derived_dir/'od_metric.parquet').resolve()).replace("'","''")
    od_out = str(od_csv.resolve()).replace("'","''")
    con.execute(f"""COPY (SELECT sf.source_file_id,o.service_date,o.pickup_zone_id,o.dropoff_zone_id,p.platform_id,o.trip_count,o.avg_trip_seconds,o.avg_trip_miles,'REAL_TLC_DERIVED'
      FROM read_parquet('{od_in}') o JOIN read_csv_auto('{source_map_sql}',header=true) sf ON lower(replace(sf.local_path,'\\','/'))=lower(replace(o.source_path,'\\','/'))
      JOIN read_csv_auto('{platform_map_sql}',header=true) p USING(hvfhs_license_num)) TO '{od_out}' (HEADER,DELIMITER ',')""")
    results["od"] = copy_csv(database_url,"core.od_metric",["source_file_id","service_date","pickup_zone_id","dropoff_zone_id","platform_id","trip_count","avg_trip_seconds","avg_trip_miles","source_label"],od_csv)
    return results


def validate_database(database_url: str) -> list[dict]:
    checks = {
        "base_table_count": "SELECT count(*)=45 ok, count(*) value FROM information_schema.tables WHERE table_schema IN ('raw','core','sim','analytics','knowledge') AND table_type='BASE TABLE'",
        "cancel_not_real": "SELECT count(*)=0 ok,count(*) value FROM sim.order_request WHERE status='cancelled' AND linked_trip_id IS NOT NULL",
        "trip_time_order": "SELECT count(*)=0 ok,count(*) value FROM core.trip_sample WHERE dropoff_at<=pickup_at",
        "source_labels": "SELECT count(*)=0 ok,count(*) value FROM core.trip_sample WHERE source_label<>'REAL_TLC_SAMPLE'",
        "order_snapshot_match": "SELECT count(*)=0 ok,count(*) value FROM sim.order_request o JOIN core.trip_sample t ON t.trip_id=o.linked_trip_id WHERE o.trip_metric_source<>'REAL_TLC_SAMPLE' OR o.trip_miles IS DISTINCT FROM t.trip_miles OR o.trip_seconds IS DISTINCT FROM t.trip_seconds OR o.base_passenger_fare IS DISTINCT FROM t.base_passenger_fare OR o.bcf IS DISTINCT FROM t.bcf OR o.sales_tax IS DISTINCT FROM t.sales_tax",
        "runtime_final_exclusive": "SELECT count(*)=0 ok,count(*) value FROM sim.simulated_trip t WHERE EXISTS(SELECT 1 FROM sim.passenger_request r WHERE r.order_id=t.order_id) OR EXISTS(SELECT 1 FROM sim.driver_offer o WHERE o.order_id=t.order_id) OR EXISTS(SELECT 1 FROM sim.dispatch_match m WHERE m.order_id=t.order_id)",
        "driver_trip_overlap": "WITH all_trip AS (SELECT order_id,driver_id,trip_start_at,planned_end_at end_at FROM sim.dispatch_match UNION ALL SELECT order_id,driver_id,trip_start_at,actual_end_at FROM sim.simulated_trip) SELECT count(*)=0 ok,count(*) value FROM all_trip a JOIN all_trip b ON a.driver_id=b.driver_id AND a.order_id<b.order_id AND a.driver_id IS NOT NULL AND a.trip_start_at IS NOT NULL AND b.trip_start_at IS NOT NULL AND tstzrange(a.trip_start_at,a.end_at,'[)') && tstzrange(b.trip_start_at,b.end_at,'[)')",
        "passenger_trip_overlap": "WITH all_trip AS (SELECT order_id,passenger_id,trip_start_at,planned_end_at end_at FROM sim.dispatch_match UNION ALL SELECT order_id,passenger_id,trip_start_at,actual_end_at FROM sim.simulated_trip) SELECT count(*)=0 ok,count(*) value FROM all_trip a JOIN all_trip b ON a.passenger_id=b.passenger_id AND a.order_id<b.order_id AND a.trip_start_at IS NOT NULL AND b.trip_start_at IS NOT NULL AND tstzrange(a.trip_start_at,a.end_at,'[)') && tstzrange(b.trip_start_at,b.end_at,'[)')",
        "account_password_plaintext": "SELECT count(*)=0 ok,count(*) value FROM (SELECT password_hash FROM sim.passenger_account UNION ALL SELECT password_hash FROM sim.driver_account) x WHERE password_hash IS NOT NULL AND password_hash !~ '^\\$(argon2|2[aby])\\$'",
    }
    with psycopg.connect(database_url) as conn:
        results = [{"check": name, "ok": row[0], "value": row[1]} for name, sql in checks.items() if (row := conn.execute(sql).fetchone())]
        batch = conn.execute("SELECT batch_id FROM raw.ingest_batch ORDER BY batch_id DESC LIMIT 1").fetchone()
        if batch:
            for item in results:
                conn.execute("""INSERT INTO analytics.data_quality_result(batch_id,check_code,check_name,status,checked_rows,failed_rows,details)
                  VALUES (%s,%s,%s,%s,%s,%s,%s::jsonb)
                  ON CONFLICT(batch_id,check_code) DO UPDATE SET status=excluded.status,checked_rows=excluded.checked_rows,failed_rows=excluded.failed_rows,details=excluded.details,checked_at=now()""",
                  (batch[0],item["check"],item["check"],"pass" if item["ok"] else "fail",item["value"],0 if item["ok"] else item["value"],json.dumps(item)))
        return results

