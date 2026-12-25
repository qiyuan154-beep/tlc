from __future__ import annotations

import json
import platform
import shutil
import sys
from pathlib import Path

import typer
from rich.console import Console
from rich.table import Table

from .database import execute_sql_files, load_derived, register_manifest, require_url, validate_database
from .downloader import download_months, register_local_files
from .experiment import run_strategy_experiment
from .geo import prepare_zones
from .settings import Settings
from .simulator import run_simulation
from .transform import build_aggregates, build_stratified_sample, inspect_files

app = typer.Typer(no_args_is_help=True, help="NYC TLC 流式、增量、可恢复数据管道")
console = Console()


def settings() -> Settings:
    return Settings.load()


def parse_months(value: str) -> list[tuple[int,int]]:
    result=[]
    for token in value.split(","):
        token=token.strip()
        if ":" in token:
            start,end=token.split(":",1)
            sy,sm=(int(x) for x in start.split("-")); ey,em=(int(x) for x in end.split("-"))
            cursor=sy*12+(sm-1); finish=ey*12+(em-1)
            if cursor>finish: raise typer.BadParameter(f"非法月份范围: {token}")
            while cursor<=finish:
                result.append((cursor//12,cursor%12+1)); cursor+=1
        else:
            year,month=token.split("-")
            result.append((int(year),int(month)))
    for y,m in result:
        if not 2019<=y<=2100 or not 1<=m<=12: raise typer.BadParameter(f"非法月份: {y}-{m:02d}")
    return result


def parquet_files(s: Settings) -> list[Path]:
    manifest=s.raw_dir/"manifest.json"
    if manifest.exists():
        payload=json.loads(manifest.read_text(encoding="utf-8"))
        selected=[Path(item["local_path"]) for item in payload.get("files",[])]
        missing=[str(path) for path in selected if not path.exists()]
        if missing: raise FileNotFoundError(f"manifest 中的文件不存在: {missing}")
        if selected: return selected
    return sorted(s.raw_dir.glob("fhvhv_tripdata_*.parquet"))


@app.command()
def doctor() -> None:
    """检查本机工具和配置，不修改系统。"""
    s=settings(); table=Table("检查项","结果")
    for name,value in [("Python",sys.version.split()[0]),("平台",platform.platform()),("项目目录",str(s.root)),("Node",shutil.which("node") or "未找到"),("npm",shutil.which("npm") or "未找到"),("psql",shutil.which("psql") or "未找到"),("DATABASE_URL","已配置" if s.database_url else "未配置")]: table.add_row(name,value)
    console.print(table)


@app.command()
def download(months: str = typer.Option("2025-01", help="逗号分隔，如 2024-12,2025-01")) -> None:
    items=download_months(settings().raw_dir,parse_months(months)); console.print_json(data=items)


@app.command("register-local")
def register_local(months: str | None=typer.Option(None,help="月份、逗号列表或范围，例如 2025-01 或 2024-01:2025-12")) -> None:
    """扫描 data/raw 下用户手动下载的官方 Parquet，计算 SHA-256 并登记。"""
    selected=set(parse_months(months)) if months else None
    console.print_json(data=register_local_files(settings().raw_dir,selected))


@app.command("prepare-zones")
def prepare_zones_command() -> None:
    geojson,csv_path=prepare_zones(settings().geo_dir); console.print(f"[green]完成[/green] {geojson}\n{csv_path}")


@app.command()
def inspect() -> None:
    result=inspect_files(parquet_files(settings())); console.print_json(data=result)
    if result["missing_required"]: raise typer.Exit(2)


@app.command()
def aggregate() -> None:
    result=build_aggregates(parquet_files(settings()),settings().derived_dir); console.print(result)


@app.command()
def sample(target: int=typer.Option(500_000,min=1), seed: int=typer.Option(20251103)) -> None:
    result=build_stratified_sample(parquet_files(settings()),settings().derived_dir,target,seed); console.print(f"[green]完成[/green] {result}")


@app.command("init-db")
def init_db() -> None:
    s=settings(); url=require_url(s.database_url)
    execute_sql_files(url,[s.root/'sql'/'00_bootstrap.sql',s.root/'sql'/'01_schema.sql',s.root/'sql'/'15_run_scoped_trip_constraint.sql',s.root/'sql'/'02_seed_reference.sql',s.root/'sql'/'03_views.sql',s.root/'sql'/'06_operational_derivatives.sql',s.root/'sql'/'08_decision_support.sql',s.root/'sql'/'10_dynamic_dispatch.sql',s.root/'sql'/'12_runtime_engine.sql',s.root/'sql'/'14_interactive_market.sql',s.root/'sql'/'16_live_strategy.sql',s.root/'sql'/'17_driver_reviews.sql',s.root/'sql'/'18_feedback_archive.sql',s.root/'sql'/'22_contextual_review_materials.sql'])
    console.print("[green]数据库结构初始化完成[/green]")


@app.command("load")
def load(seed: int=typer.Option(20251103)) -> None:
    s=settings(); url=require_url(s.database_url)
    register_manifest(url,s.raw_dir/'manifest.json',seed)
    result=load_derived(url,s.derived_dir,s.geo_dir); console.print_json(data=result)


@app.command()
def simulate(target: int=typer.Option(1_000_000,min=1),seed: int=typer.Option(20251103),cancel_ratio: float=typer.Option(0.20,min=0,max=0.5)) -> None:
    s=settings(); url=require_url(s.database_url)
    execute_sql_files(url,[s.root/'sql'/'15_run_scoped_trip_constraint.sql'])
    result=run_simulation(url,seed,target,cancel_ratio)
    execute_sql_files(url,[s.root/'sql'/'07_refresh_operational_derivatives.sql'])
    execute_sql_files(url,[s.root/'sql'/'09_refresh_strategy_analysis.sql'])
    execute_sql_files(url,[s.root/'sql'/'13_refresh_runtime_support.sql'])
    result["operational_derivatives"]="refreshed"
    console.print_json(data=result)


@app.command()
def experiment(run_id: int | None=typer.Option(None,help="默认使用最近完成的模拟批次")) -> None:
    """在相同行程和司机规模上比较基线与缩短跨区调度时间的情景。"""
    console.print_json(data=run_strategy_experiment(require_url(settings().database_url),run_id))


@app.command()
def validate() -> None:
    results=validate_database(require_url(settings().database_url)); console.print_json(data=results)
    if not all(item["ok"] for item in results): raise typer.Exit(2)


@app.command("small-e2e")
def small_e2e(months: str=typer.Option("2025-01"),target: int=typer.Option(20_000,min=100)) -> None:
    """先跑小规模端到端；真实下载仍是整月文件，数据库样本受 target 控制。"""
    s=settings(); download_months(s.raw_dir,parse_months(months)); prepare_zones(s.geo_dir)
    report=inspect_files(parquet_files(s));
    if report["missing_required"]: raise RuntimeError(f"缺少官方字段: {report['missing_required']}")
    build_aggregates(parquet_files(s),s.derived_dir); build_stratified_sample(parquet_files(s),s.derived_dir,target,20251103)
    url=require_url(s.database_url); execute_sql_files(url,[s.root/'sql'/'00_bootstrap.sql',s.root/'sql'/'01_schema.sql',s.root/'sql'/'15_run_scoped_trip_constraint.sql',s.root/'sql'/'02_seed_reference.sql',s.root/'sql'/'03_views.sql',s.root/'sql'/'06_operational_derivatives.sql',s.root/'sql'/'08_decision_support.sql',s.root/'sql'/'10_dynamic_dispatch.sql',s.root/'sql'/'12_runtime_engine.sql',s.root/'sql'/'14_interactive_market.sql',s.root/'sql'/'16_live_strategy.sql',s.root/'sql'/'17_driver_reviews.sql',s.root/'sql'/'18_feedback_archive.sql',s.root/'sql'/'22_contextual_review_materials.sql'])
    register_manifest(url,s.raw_dir/'manifest.json',20251103); console.print_json(data=load_derived(url,s.derived_dir,s.geo_dir))


if __name__ == "__main__": app()

