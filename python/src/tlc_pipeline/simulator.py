from __future__ import annotations

import random
from collections import defaultdict
from dataclasses import dataclass
from datetime import timedelta
from heapq import heappop, heappush

import psycopg
from psycopg.rows import dict_row


@dataclass
class DriverState:
    driver_id: int
    platform_id: int
    available_at: object
    zone_id: int


class DriverIndex:
    """Find the same earliest eligible driver without scanning the full fleet."""

    def __init__(self, drivers: list[DriverState]):
        self.drivers = {driver.driver_id: driver for driver in drivers}
        self.order = {driver.driver_id: index for index, driver in enumerate(drivers)}
        self.version = {driver.driver_id: 0 for driver in drivers}
        self.platform = defaultdict(list)
        self.zone = defaultdict(list)
        for driver in drivers:
            self._push(driver)

    def _push(self, driver: DriverState) -> None:
        entry = (driver.available_at, self.order[driver.driver_id],
                 self.version[driver.driver_id], driver.driver_id)
        heappush(self.platform[driver.platform_id], entry)
        heappush(self.zone[(driver.platform_id, driver.zone_id)], entry)

    def _first(self, heap: list) -> DriverState | None:
        while heap:
            at, _, version, driver_id = heap[0]
            if self.version[driver_id] == version and self.drivers[driver_id].available_at == at:
                return self.drivers[driver_id]
            heappop(heap)
        return None

    def first_available(self, platform_id: int, at) -> DriverState | None:
        driver = self._first(self.platform[platform_id])
        return driver if driver is not None and driver.available_at <= at else None

    def first_eligible(self, platform_id: int, zone_id: int, pickup_at) -> DriverState | None:
        # Cross-zone pickup needs 20 minutes; same-zone pickup needs 5 minutes.
        cross = self.first_available(platform_id, pickup_at - timedelta(minutes=20))
        nearby = self._first(self.zone[(platform_id, zone_id)])
        if nearby is not None and nearby.available_at > pickup_at - timedelta(minutes=5):
            nearby = None
        candidates = [driver for driver in (cross, nearby) if driver is not None]
        return min(candidates, key=lambda driver: (driver.available_at, self.order[driver.driver_id])) if candidates else None

    def update(self, driver: DriverState, available_at, zone_id: int) -> None:
        self.version[driver.driver_id] += 1
        driver.available_at = available_at
        driver.zone_id = zone_id
        self._push(driver)


def _trip_metrics(trip: dict, source: str) -> tuple:
    return (
        trip["trip_miles"], trip["trip_seconds"], trip["base_passenger_fare"],
        trip["bcf"], trip["sales_tax"], source,
    )


def run_simulation(database_url: str, seed: int, target: int, cancel_ratio: float = 0.20) -> dict:
    """Build a traceable operating simulation; cancelled requests never link a real trip."""
    rng = random.Random(seed)
    with psycopg.connect(database_url, row_factory=dict_row) as conn:
        # Spread the requested input across the full imported time range.
        # Taking the first N rows silently truncates a multi-year sample.
        trips = conn.execute("""WITH ranked AS (
            SELECT trip_id,platform_id,pickup_at,dropoff_at,pickup_zone_id,dropoff_zone_id,
                trip_miles,trip_seconds,base_passenger_fare,bcf,sales_tax,
                row_number() OVER (ORDER BY pickup_at,trip_id) AS rn,
                count(*) OVER () AS total
            FROM core.trip_sample
          )
          SELECT trip_id,platform_id,pickup_at,dropoff_at,pickup_zone_id,dropoff_zone_id,
              trip_miles,trip_seconds,base_passenger_fare,bcf,sales_tax
          FROM ranked
          WHERE floor(rn::numeric * %s / total) > floor((rn - 1)::numeric * %s / total)
          ORDER BY pickup_at,trip_id""", (target,target)).fetchall()
        if not trips:
            raise RuntimeError("core.trip_sample 为空，请先完成下载、聚合、抽样与导入。")

        ny_dates=conn.execute("""SELECT (%s::timestamptz AT TIME ZONE 'America/New_York')::date AS first_ny,
            (%s::timestamptz AT TIME ZONE 'America/New_York')::date AS last_ny""",
            (trips[0]["pickup_at"],trips[-1]["pickup_at"])).fetchone()
        run_key=f"sim-{ny_dates['first_ny']}-{ny_dates['last_ny']}-{target}-{seed}-time-spread-v1"
        conn.execute("DELETE FROM sim.simulation_run WHERE run_key=%s",(run_key,))
        run_id = conn.execute("""INSERT INTO sim.simulation_run(run_key,base_batch_id,seed,window_start,window_end,config,status)
          VALUES (%s,(SELECT batch_id FROM raw.ingest_batch ORDER BY batch_id DESC LIMIT 1),%s,%s,%s,%s::jsonb,'running')
          RETURNING simulation_run_id""",
          (run_key,seed,trips[0]["pickup_at"],trips[-1]["dropoff_at"],
           '{"method":"temporal_even_sample_of_core_trip_sample","cancel_stage_model":"reserve_driver_non_overlap"}')).fetchone()["simulation_run_id"]

        platform_ids = sorted({t["platform_id"] for t in trips})
        drivers: list[DriverState] = []
        reserve_drivers: list[DriverState] = []
        per_platform = max(5, len(trips)//max(1,len(platform_ids)*8))
        reserve_per_platform = max(20, round(len(trips)*cancel_ratio/max(1,len(platform_ids)*20)))
        initial_at=trips[0]["pickup_at"]-timedelta(minutes=15)
        for platform_id in platform_ids:
            for i in range(per_platform):
                home_zone=rng.choice(trips)["pickup_zone_id"]
                row = conn.execute("""INSERT INTO sim.driver(simulation_run_id,driver_code,platform_id,home_zone_id,vehicle_class)
                  VALUES (%s,%s,%s,%s,%s) RETURNING driver_id""",
                  (run_id,f"D{platform_id:02d}{i+1:05d}",platform_id,home_zone,
                   rng.choice(["standard","standard","xl","wav"]))).fetchone()
                drivers.append(DriverState(row["driver_id"],platform_id,initial_at,home_zone))
            for i in range(reserve_per_platform):
                home_zone=rng.choice(trips)["pickup_zone_id"]
                row = conn.execute("""INSERT INTO sim.driver(simulation_run_id,driver_code,platform_id,home_zone_id,vehicle_class,synthetic_profile)
                  VALUES (%s,%s,%s,%s,'standard','{"role":"cancel_stage_reserve"}'::jsonb) RETURNING driver_id""",
                  (run_id,f"R{platform_id:02d}{i+1:05d}",platform_id,home_zone)).fetchone()
                reserve_drivers.append(DriverState(row["driver_id"],platform_id,initial_at,home_zone))

        driver_index = DriverIndex(drivers)
        reserve_index = DriverIndex(reserve_drivers)

        passenger_ids=[]
        for i in range(max(10,len(trips)//3)):
            row=conn.execute("INSERT INTO sim.passenger(simulation_run_id,passenger_code,segment) VALUES (%s,%s,%s) RETURNING passenger_id",
                (run_id,f"P{i+1:06d}",rng.choice(["commuter","leisure","airport","occasional","frequent"]))).fetchone()
            passenger_ids.append(row["passenger_id"])

        completed=unassigned=0
        for idx,t in enumerate(trips,1):
            reposition = lambda d: timedelta(minutes=5 if d.zone_id==t["pickup_zone_id"] else 20)
            passenger_id=rng.choice(passenger_ids)
            # Seeded second-level lead time: reproducible, but not mechanically aligned to whole minutes.
            requested_at=t["pickup_at"]-timedelta(seconds=rng.randint(120,1080))
            metrics=_trip_metrics(t,"SYNTHETIC_ESTIMATE")
            driver=driver_index.first_eligible(t["platform_id"],t["pickup_zone_id"],t["pickup_at"])
            if driver is None:
                conn.execute("""INSERT INTO sim.order_request(
                    simulation_run_id,order_code,passenger_id,platform_id,requested_at,pickup_zone_id,dropoff_zone_id,status,
                    trip_miles,trip_seconds,base_passenger_fare,bcf,sales_tax,trip_metric_source)
                  VALUES (%s,%s,%s,%s,%s,%s,%s,'unassigned',%s,%s,%s,%s,%s,%s)""",
                  (run_id,f"O{idx:07d}",passenger_id,t["platform_id"],requested_at,t["pickup_zone_id"],t["dropoff_zone_id"],*metrics))
                unassigned+=1
                continue

            metrics=_trip_metrics(t,"REAL_TLC_SAMPLE")
            order_id=conn.execute("""INSERT INTO sim.order_request(
                simulation_run_id,order_code,passenger_id,platform_id,linked_trip_id,requested_at,pickup_zone_id,dropoff_zone_id,status,
                trip_miles,trip_seconds,base_passenger_fare,bcf,sales_tax,trip_metric_source)
              VALUES (%s,%s,%s,%s,%s,%s,%s,%s,'completed',%s,%s,%s,%s,%s,%s) RETURNING order_id""",
              (run_id,f"O{idx:07d}",passenger_id,t["platform_id"],t["trip_id"],requested_at,
               t["pickup_zone_id"],t["dropoff_zone_id"],*metrics)).fetchone()["order_id"]
            if driver.zone_id != t["pickup_zone_id"]:
                arrived_at = driver.available_at + reposition(driver)
                conn.execute("""INSERT INTO sim.reposition_event(simulation_run_id,driver_id,order_id,from_zone_id,to_zone_id,departed_at,arrived_at,reason,metadata)
                  VALUES (%s,%s,%s,%s,%s,%s,%s,'pickup_reposition',%s::jsonb)""",
                  (run_id,driver.driver_id,order_id,driver.zone_id,t["pickup_zone_id"],driver.available_at,arrived_at,
                   '{"notice":"zone-level transfer assumption; not a GPS route"}'))
            offer_at=max(requested_at+timedelta(seconds=rng.randint(2,20)),
                         driver.available_at-timedelta(seconds=rng.randint(60,300)))
            accepted_at=min(t["pickup_at"]-timedelta(seconds=40),offer_at+timedelta(seconds=rng.randint(8,75)))
            events=[("offered",offer_at),("accepted",accepted_at),
                    ("arrived",t["pickup_at"]-timedelta(seconds=30)),("picked_up",t["pickup_at"]),("completed",t["dropoff_at"])]
            for kind,at in events:
                conn.execute("INSERT INTO sim.assignment_event(order_id,driver_id,event_type,event_at,zone_id) VALUES (%s,%s,%s,%s,%s)",
                  (order_id,driver.driver_id,kind,at,t["dropoff_zone_id"] if kind=="completed" else t["pickup_zone_id"]))
            driver_index.update(driver,t["dropoff_at"],t["dropoff_zone_id"]); completed+=1

        # Seeded Bernoulli draws avoid forcing a conspicuously round total.
        cancellation_count=sum(rng.random()<cancel_ratio for _ in trips)
        cancel_specs=[]
        for i in range(cancellation_count):
            t=rng.choice(trips)
            requested_at=t["pickup_at"]+timedelta(seconds=rng.randint(-1800,1800))
            cancel_specs.append((requested_at,i,t))
        cancel_specs.sort(key=lambda item:item[0])
        stage_counts={"before_dispatch":0,"after_accept":0,"after_arrive":0}
        for requested_at,i,t in cancel_specs:
            stage=rng.choices(["before_dispatch","after_accept","after_arrive"],weights=[45,35,20],k=1)[0]
            reserve=None
            if stage!="before_dispatch":
                reserve=reserve_index.first_available(t["platform_id"],requested_at)
                if reserve is None: stage="before_dispatch"
            offered_at=requested_at+timedelta(seconds=10)
            accepted_at=requested_at+timedelta(seconds=30)
            arrived_at=accepted_at+timedelta(seconds=rng.randint(120,300))
            if stage=="before_dispatch":
                cancelled_at=requested_at+timedelta(seconds=rng.randint(30,240))
                reason=rng.choice(["no_driver","price","changed_plan"])
            elif stage=="after_accept":
                cancelled_at=accepted_at+timedelta(seconds=rng.randint(60,300))
                reason=rng.choice(["wait_too_long","changed_plan","price"])
            else:
                cancelled_at=arrived_at+timedelta(seconds=rng.randint(30,120))
                reason=rng.choice(["changed_plan","driver_vehicle_issue","pickup_problem"])
            metrics=_trip_metrics(t,"SYNTHETIC_ESTIMATE")
            order_id=conn.execute("""INSERT INTO sim.order_request(
                simulation_run_id,order_code,passenger_id,platform_id,requested_at,pickup_zone_id,dropoff_zone_id,status,cancel_reason,
                trip_miles,trip_seconds,base_passenger_fare,bcf,sales_tax,trip_metric_source)
              VALUES (%s,%s,%s,%s,%s,%s,%s,'cancelled',%s,%s,%s,%s,%s,%s,%s) RETURNING order_id""",
              (run_id,f"C{i+1:07d}",rng.choice(passenger_ids),t["platform_id"],requested_at,
               t["pickup_zone_id"],t["dropoff_zone_id"],reason,*metrics)).fetchone()["order_id"]
            staged_events=[]
            if stage!="before_dispatch": staged_events.extend([("offered",offered_at),("accepted",accepted_at)])
            if stage=="after_arrive": staged_events.append(("arrived",arrived_at))
            for kind,at in staged_events:
                conn.execute("""INSERT INTO sim.assignment_event(order_id,driver_id,event_type,event_at,zone_id,metadata)
                  VALUES (%s,%s,%s,%s,%s,%s::jsonb)""",
                  (order_id,reserve.driver_id,kind,at,t["pickup_zone_id"],'{"cancel_flow":true}'))
            conn.execute("""INSERT INTO sim.assignment_event(order_id,driver_id,event_type,event_at,zone_id,metadata)
              VALUES (%s,%s,'cancelled',%s,%s,%s::jsonb)""",
              (order_id,reserve.driver_id if reserve else None,cancelled_at,t["pickup_zone_id"],f'{{"stage":"{stage}"}}'))
            if reserve:
                reserve_index.update(reserve,cancelled_at,t["pickup_zone_id"])
            stage_counts[stage]+=1

        for d in [*drivers,*reserve_drivers]:
            conn.execute("""INSERT INTO sim.driver_shift(driver_id,online_at,offline_at,start_zone_id,end_zone_id)
              VALUES (%s,%s,%s,%s,%s)""",
              (d.driver_id,initial_at,max(d.available_at,trips[0]["pickup_at"]+timedelta(hours=1)),
               trips[0]["pickup_zone_id"],d.zone_id))
        conn.execute("UPDATE sim.simulation_run SET status='completed',completed_at=now() WHERE simulation_run_id=%s",(run_id,))
        return {"simulation_run_id":run_id,"real_completed_linked":completed,
                "synthetic_cancelled":len(cancel_specs),"cancellation_stages":stage_counts,
                "unassigned":unassigned,"drivers":len(drivers)+len(reserve_drivers),"passengers":len(passenger_ids)}

