from __future__ import annotations

from dataclasses import dataclass
from datetime import timedelta
import heapq

import psycopg
from psycopg.rows import dict_row


@dataclass
class State:
    free_at: object
    zone: int


def dispatch(trips: list[dict], driver_count: int, cross_zone_minutes: int) -> dict[str,float]:
    # 与逐司机扫描口径一致：优先同区 5 分钟接驾，其次跨区；同类中取最早空闲司机。
    # 区域堆 + 全局堆配合惰性失效，将每单从 O(司机数) 降为 O(log 司机数)。
    states: dict[int,list[State]] = {}
    for trip in trips:
        states.setdefault(trip["platform_id"], [])
    per_platform=max(1,driver_count//max(1,len(states)))
    start=trips[0]["pickup_at"]-timedelta(minutes=15)
    zone_heaps: dict[int,dict[int,list]] = {}
    zone_leaders: dict[int,list] = {}
    versions: dict[int,list[int]] = {}
    for platform_id in states:
        states[platform_id]=[State(start,trips[0]["pickup_zone_id"]) for _ in range(per_platform)]
        zone_heaps[platform_id]={}
        zone_leaders[platform_id]=[]
        versions[platform_id]=[0]*per_platform
        for idx,state in enumerate(states[platform_id]):
            entry=(state.free_at,idx,state.zone,0)
            heapq.heappush(zone_heaps[platform_id].setdefault(state.zone,[]),entry)
        for zone_heap in zone_heaps[platform_id].values():
            heapq.heappush(zone_leaders[platform_id],zone_heap[0])
    completed=0; empty_minutes=0.0; waits=[]

    def valid_driver_top(heap,platform_id):
        while heap:
            free_at,idx,zone,version=heap[0]
            state=states[platform_id][idx]
            if version==versions[platform_id][idx] and zone==state.zone and free_at==state.free_at:
                return free_at,idx,zone,version
            heapq.heappop(heap)
        return None

    def valid_zone_leader(platform_id):
        leaders=zone_leaders[platform_id]
        while leaders:
            entry=leaders[0]
            current=valid_driver_top(zone_heaps[platform_id].get(entry[2],[]),platform_id)
            if current==entry:
                return entry
            heapq.heappop(leaders)
        return None

    for trip in trips:
        platform_id=trip["platform_id"]
        pickup=trip["pickup_at"]
        candidate=valid_driver_top(zone_heaps[platform_id].get(trip["pickup_zone_id"],[]),platform_id)
        reposition=5
        if candidate is None or candidate[0]+timedelta(minutes=5)>pickup:
            # 跨区候选必须排除上客区；同区司机不能用更长的跨区接驾时间放宽条件。
            candidate=valid_zone_leader(platform_id)
            skipped=None
            if candidate is not None and candidate[2]==trip["pickup_zone_id"]:
                skipped=heapq.heappop(zone_leaders[platform_id])
                candidate=valid_zone_leader(platform_id)
            if skipped is not None:
                heapq.heappush(zone_leaders[platform_id],skipped)
            reposition=cross_zone_minutes
            if candidate is None or candidate[0]+timedelta(minutes=reposition)>pickup:
                continue
        _,idx,_,_=candidate
        state=states[platform_id][idx]
        previous_zone=state.zone
        completed+=1; empty_minutes+=reposition; waits.append(reposition)
        state.free_at=trip["dropoff_at"]; state.zone=trip["dropoff_zone_id"]
        versions[platform_id][idx]+=1
        entry=(state.free_at,idx,state.zone,versions[platform_id][idx])
        heapq.heappush(zone_heaps[platform_id].setdefault(state.zone,[]),entry)
        # 原区域和下客区域的最早空闲司机都可能变化，两者都要刷新区域代表。
        for zone in {previous_zone,state.zone}:
            zone_top=valid_driver_top(zone_heaps[platform_id].get(zone,[]),platform_id)
            if zone_top is not None:
                heapq.heappush(zone_leaders[platform_id],zone_top)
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
