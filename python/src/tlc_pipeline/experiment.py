from __future__ import annotations

from dataclasses import dataclass
from datetime import timedelta

import psycopg
from psycopg.rows import dict_row


@dataclass
class State:
    free_at: object
    zone: int


def dispatch(trips: list[dict], driver_count: int, cross_zone_minutes: int) -> dict[str,float]:
    states: dict[int,list[State]] = {}
    for trip in trips:
        states.setdefault(trip["platform_id"], [])
    per_platform=max(1,driver_count//max(1,len(states)))
    start=trips[0]["pickup_at"]-timedelta(minutes=15)
    for platform_id in states:
        states[platform_id]=[State(start,trips[0]["pickup_zone_id"]) for _ in range(per_platform)]
    completed=0; empty_minutes=0.0; waits=[]
    for trip in trips:
        candidates=[]
        for state in states[trip["platform_id"]]:
            reposition=5 if state.zone==trip["pickup_zone_id"] else cross_zone_minutes
            if state.free_at+timedelta(minutes=reposition)<=trip["pickup_at"]:
                candidates.append((reposition,state))
        if not candidates: continue
        reposition,state=min(candidates,key=lambda x:(x[0],x[1].free_at))
        completed+=1; empty_minutes+=reposition; waits.append(reposition)
        state.free_at=trip["dropoff_at"]; state.zone=trip["dropoff_zone_id"]
    total=len(trips)
    return {"completion_rate":completed/total if total else 0,"avg_pickup_minutes":sum(waits)/len(waits) if waits else 0,"empty_minutes":empty_minutes}


def run_strategy_experiment(database_url: str, run_id: int | None=None) -> dict:
    """在同一连续行程集和司机数上重放两套派单参数，结果明确标为情景注入。"""
    with psycopg.connect(database_url,row_factory=dict_row) as conn:
        if run_id is None:
            row=conn.execute("SELECT simulation_run_id FROM sim.simulation_run WHERE status='completed' ORDER BY simulation_run_id DESC LIMIT 1").fetchone()
            if not row: raise RuntimeError("没有已完成的 simulation_run")
            run_id=row["simulation_run_id"]
        driver_count=conn.execute("SELECT count(*) n FROM sim.driver WHERE simulation_run_id=%s",(run_id,)).fetchone()["n"]
        trips=conn.execute("""SELECT t.platform_id,t.pickup_at,t.dropoff_at,t.pickup_zone_id,t.dropoff_zone_id
          FROM sim.order_request o JOIN core.trip_sample t ON t.trip_id=o.linked_trip_id
          WHERE o.simulation_run_id=%s AND o.status='completed' ORDER BY t.pickup_at""",(run_id,)).fetchall()
        if not trips: raise RuntimeError("该模拟批次没有完成行程")
        scenarios={"baseline":dispatch(trips,driver_count,20),"optimized":dispatch(trips,driver_count,12)}
        units={"completion_rate":"ratio","avg_pickup_minutes":"minutes","empty_minutes":"minutes"}
        for strategy,metrics in scenarios.items():
            for code,value in metrics.items():
                conn.execute("""INSERT INTO sim.strategy_result(simulation_run_id,scenario_code,strategy_code,metric_code,metric_value,metric_unit,assumptions)
                  VALUES (%s,'reposition_time',%s,%s,%s,%s,%s::jsonb)
                  ON CONFLICT(simulation_run_id,scenario_code,strategy_code,metric_code) DO UPDATE SET metric_value=excluded.metric_value,assumptions=excluded.assumptions""",
                  (run_id,strategy,code,value,units[code],'{"baseline_cross_zone_minutes":20,"optimized_cross_zone_minutes":12}'))
        return {"simulation_run_id":run_id,"strategies":scenarios,"notice":"情景注入结果，仅适用于当前模拟参数"}
