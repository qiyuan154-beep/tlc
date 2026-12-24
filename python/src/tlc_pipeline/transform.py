from __future__ import annotations

from collections import defaultdict
from pathlib import Path

import duckdb


REQUIRED_COLUMNS = {
    "hvfhs_license_num", "request_datetime", "pickup_datetime", "dropoff_datetime",
    "PULocationID", "DOLocationID", "trip_miles", "trip_time", "base_passenger_fare", "driver_pay"
}


def connect() -> duckdb.DuckDBPyConnection:
    con = duckdb.connect()
    con.execute("SET preserve_insertion_order=false")
    con.execute("SET threads TO 4")
    return con


def parquet_literal(files: list[Path]) -> str:
    if not files:
        raise ValueError("没有 Parquet 文件。请先执行 tlc download。")
    escaped = ["'" + str(path.resolve()).replace("'", "''") + "'" for path in files]
    return "[" + ",".join(escaped) + "]"


def inspect_files(files: list[Path]) -> dict:
    con = connect()
    source = parquet_literal(files)
    columns = con.execute(f"DESCRIBE SELECT * FROM read_parquet({source}, union_by_name=true)").fetchall()
    names = {row[0] for row in columns}
    return {
        "files": len(files),
        "columns": [row[0] for row in columns],
        "missing_required": sorted(REQUIRED_COLUMNS - names),
        "rows": con.execute(f"SELECT count(*) FROM read_parquet({source}, union_by_name=true)").fetchone()[0],
    }


def build_aggregates(files: list[Path], output_dir: Path) -> tuple[Path, Path]:
    output_dir.mkdir(parents=True, exist_ok=True)
    hourly = output_dir / "hourly_zone_metric.parquet"
    od = output_dir / "od_metric.parquet"
    source = parquet_literal(files)
    con = connect()
    common = f"read_parquet({source}, union_by_name=true, filename=true)"
    con.execute(f"""
        COPY (
          SELECT filename source_path,
                 date_trunc('hour', pickup_datetime) bucket_local,
                 hvfhs_license_num,
                 PULocationID::SMALLINT pickup_zone_id,
                 count(*)::BIGINT trip_count,
                 avg(date_diff('second', request_datetime, pickup_datetime))
                    FILTER (WHERE request_datetime IS NOT NULL AND pickup_datetime >= request_datetime) avg_wait_seconds,
                 avg(trip_miles) avg_trip_miles,
                 avg(driver_pay) avg_driver_pay,
                 sum(driver_pay) total_driver_pay
          FROM {common}
          WHERE pickup_datetime IS NOT NULL AND dropoff_datetime > pickup_datetime
            AND PULocationID BETWEEN 1 AND 265 AND DOLocationID BETWEEN 1 AND 265
            AND hvfhs_license_num IN ('HV0002','HV0003','HV0004','HV0005')
          GROUP BY ALL
        ) TO '{str(hourly).replace("'", "''")}' (FORMAT PARQUET, COMPRESSION ZSTD)
    """)
    con.execute(f"""
        COPY (
          SELECT filename source_path, date_trunc('month', pickup_datetime)::DATE service_date,
                 PULocationID::SMALLINT pickup_zone_id, DOLocationID::SMALLINT dropoff_zone_id,
                 hvfhs_license_num, count(*)::BIGINT trip_count,
                 avg(trip_time) avg_trip_seconds, avg(trip_miles) avg_trip_miles
          FROM {common}
          WHERE pickup_datetime IS NOT NULL AND dropoff_datetime > pickup_datetime
            AND PULocationID BETWEEN 1 AND 265 AND DOLocationID BETWEEN 1 AND 265
            AND hvfhs_license_num IN ('HV0002','HV0003','HV0004','HV0005')
          GROUP BY ALL
        ) TO '{str(od).replace("'", "''")}' (FORMAT PARQUET, COMPRESSION ZSTD)
    """)
    return hourly, od


def build_stratified_sample(files: list[Path], output_dir: Path, target_rows: int, seed: int) -> Path:
    """按月/星期/小时/上车区/平台比例分层；稳定 hash 排序保证同种子可复现。

    分层键第一维是月份（strftime '%Y-%m'）。当输入跨多个月时，按月分批做
    内部分层抽样，每月配额用 Hamilton 最大余数法分配，等价于全局按月分层。
    分批可显著降低 DuckDB 临时目录占用，避免全量物化导致的 OOM。
    """
    if target_rows <= 0:
        raise ValueError("target_rows 必须大于 0")
    output_dir.mkdir(parents=True, exist_ok=True)
    output = output_dir / "trip_sample.parquet"

    # 按月份分组文件（文件名形如 fhvhv_tripdata_2024-01.parquet）
    month_groups: dict[str, list[Path]] = defaultdict(list)
    ungrouped: list[Path] = []
    for f in files:
        ym = f.stem.rsplit("_", 1)[-1]
        if "-" in ym and len(ym.split("-")) == 2 and all(p.isdigit() for p in ym.split("-")):
            month_groups[ym].append(f)
        else:
            ungrouped.append(f)
    if ungrouped:
        month_groups["_ungrouped"].extend(ungrouped)

    # 单月或无法分组：直接跑原 SQL，行为与旧版完全一致
    if len(month_groups) == 1:
        _run_stratified_sql(files, output, target_rows, seed)
        return output

    # 多月：先算每月行数（轻量 count，不物化全量字段）
    con = connect()
    monthly_rows: dict[str, int] = {}
    for ym, fs in month_groups.items():
        src = parquet_literal(fs)
        monthly_rows[ym] = con.execute(
            f"SELECT count(*) FROM read_parquet({src}, union_by_name=true)"
        ).fetchone()[0]
    con.close()

    total_rows = sum(monthly_rows.values())
    if total_rows == 0:
        raise ValueError("输入文件无有效数据")

    # Hamilton 最大余数法：按月行数比例分配 target_rows
    raw = {ym: target_rows * n / total_rows for ym, n in monthly_rows.items()}
    base = {ym: int(v) for ym, v in raw.items()}
    bonus = target_rows - sum(base.values())
    if bonus > 0:
        # 余数降序，相同余数用 hash(ym+seed) 打破并列，保证可复现
        order = sorted(
            monthly_rows.keys(),
            key=lambda y: (raw[y] - base[y], hash(y + str(seed))),
            reverse=True,
        )
        for y in order[:bonus]:
            base[y] += 1

    # 每月单独抽样，写到临时 parquet
    # 支持断点续传：已存在且非空的临时文件直接复用，跳过该月 SQL
    tmp_files: list[Path] = []
    for ym, fs in month_groups.items():
        t = base[ym]
        if t <= 0:
            continue
        tmp_output = output_dir / f"_sample_tmp_{ym}.parquet"
        if tmp_output.exists() and tmp_output.stat().st_size > 1024:
            # 断点续传：该月已完成，复用已有文件
            tmp_files.append(tmp_output)
            continue
        _run_stratified_sql(fs, tmp_output, t, seed)
        tmp_files.append(tmp_output)

    # 合并所有月份到最终 parquet
    con = connect()
    src_list = parquet_literal(tmp_files)
    path = str(output).replace("'", "''")
    con.execute(
        f"COPY (SELECT * FROM read_parquet({src_list}, union_by_name=true)) "
        f"TO '{path}' (FORMAT PARQUET, COMPRESSION ZSTD)"
    )
    con.close()

    # 清理临时文件
    for f in tmp_files:
        try:
            f.unlink()
        except OSError:
            pass

    return output


def _run_stratified_sql(files: list[Path], output: Path, target_rows: int, seed: int) -> None:
    """对单批文件做分层抽样；原 SQL 逻辑保留。

    target_rows 由调用方按月配额传入；stratum_key 第一维是月份，分月做时
    月内 stratum 与全局 stratum 一一对应，sample_probability 计算口径不变。

    单月 Parquet 可能缺早期不存在的列（如 cbd_congestion_fee）。这里先
    DESCRIBE 查实际列，缺失的可选列在 WHERE 和 SELECT 里用 NULL 替代，
    保证 DuckDB Binder 不会因为引用不存在的列而报错。
    """
    source = parquet_literal(files)
    con = connect()
    actual = {row[0] for row in con.execute(
        f"DESCRIBE SELECT * FROM read_parquet({source}, union_by_name=true)"
    ).fetchall()}

    def c(name: str) -> str:
        return name if name in actual else "NULL"

    # 可选列（inspect 的 REQUIRED_COLUMNS 之外的所有引用列）
    c_dispatch = c("dispatching_base_num")
    c_origin = c("originating_base_num")
    c_on_scene = c("on_scene_datetime")
    c_tolls = c("tolls")
    c_bcf = c("bcf")
    c_sales_tax = c("sales_tax")
    c_cong = c("congestion_surcharge")
    c_airport = c("airport_fee")
    c_tips = c("tips")
    c_cbd = c("cbd_congestion_fee")
    c_shared_req = c("shared_request_flag")
    c_shared_match = c("shared_match_flag")
    c_wav_req = c("wav_request_flag")
    c_wav_match = c("wav_match_flag")

    path = str(output).replace("'", "''")
    con.execute(f"""
      COPY (
        WITH eligible AS (
          SELECT *, filename source_path, file_row_number + 1 source_row_number,
                 strftime(pickup_datetime, '%Y-%m') || '|' || dayofweek(pickup_datetime) || '|' ||
                 hour(pickup_datetime) || '|' || PULocationID || '|' || hvfhs_license_num stratum_key
          FROM read_parquet({source}, union_by_name=true, filename=true, file_row_number=true)
          WHERE pickup_datetime IS NOT NULL AND dropoff_datetime > pickup_datetime
            AND (request_datetime IS NULL OR pickup_datetime >= request_datetime)
            AND trip_time > 0 AND trip_time <= 86400 AND trip_miles BETWEEN 0 AND 1000
            AND PULocationID BETWEEN 1 AND 265 AND DOLocationID BETWEEN 1 AND 265
            AND hvfhs_license_num IN ('HV0002','HV0003','HV0004','HV0005')
            AND (base_passenger_fare IS NULL OR base_passenger_fare >= -100)
            AND ({c_tolls} IS NULL OR {c_tolls} >= 0)
            AND ({c_bcf} IS NULL OR {c_bcf} >= 0)
            AND ({c_sales_tax} IS NULL OR {c_sales_tax} >= 0)
            AND ({c_cong} IS NULL OR {c_cong} >= 0)
            AND ({c_airport} IS NULL OR {c_airport} >= 0)
            AND ({c_tips} IS NULL OR {c_tips} >= 0)
            AND (driver_pay IS NULL OR driver_pay >= 0)
            AND ({c_cbd} IS NULL OR {c_cbd} >= 0)
            AND (upper(coalesce(cast({c_shared_match} as varchar),'')) <> 'Y'
                 OR upper(coalesce(cast({c_shared_req} as varchar),'')) = 'Y')
        ), counts AS (
          SELECT stratum_key, count(*) n, sum(count(*)) OVER () total_n FROM eligible GROUP BY stratum_key
        ), quotas AS (
          SELECT *, least({target_rows}, total_n) desired_n,
                 least({target_rows}, total_n) * n::DOUBLE / total_n quota
          FROM counts
        ), allocations AS (
          SELECT *, floor(quota)::BIGINT base_n,
                 row_number() OVER (ORDER BY quota-floor(quota) DESC, hash(stratum_key || {seed})) bonus_rank,
                 desired_n-sum(floor(quota)::BIGINT) OVER () bonus_count
          FROM quotas
        ), allocated AS (
          SELECT *, base_n + CASE WHEN bonus_rank <= bonus_count THEN 1 ELSE 0 END target_n
          FROM allocations
        ), ranked AS (
          SELECT e.*, c.n, c.total_n, c.target_n,
                 row_number() OVER (PARTITION BY e.stratum_key ORDER BY hash(e.source_path || e.source_row_number || {seed})) rn
          FROM eligible e JOIN allocated c USING(stratum_key)
        )
        SELECT source_path, source_row_number, hvfhs_license_num,
               {c_dispatch} dispatching_base_num, {c_origin} originating_base_num,
               request_datetime, {c_on_scene} on_scene_datetime, pickup_datetime, dropoff_datetime,
               PULocationID pickup_zone_id, DOLocationID dropoff_zone_id, trip_miles, trip_time trip_seconds,
               base_passenger_fare, {c_tolls} tolls, {c_bcf} bcf, {c_sales_tax} sales_tax,
               {c_cong} congestion_surcharge, {c_airport} airport_fee, {c_tips} tips, driver_pay,
               {c_cbd} cbd_congestion_fee,
               {c_shared_req} shared_request_flag, {c_shared_match} shared_match_flag,
               {c_wav_req} wav_request_flag, {c_wav_match} wav_match_flag,
               target_n::DOUBLE / n sample_probability, n::DOUBLE / target_n sample_weight,
               stratum_key, {seed}::BIGINT sample_seed
        FROM ranked WHERE target_n > 0 AND rn <= target_n
      ) TO '{path}' (FORMAT PARQUET, COMPRESSION ZSTD)
    """)

