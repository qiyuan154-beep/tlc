-- Event-driven runtime engine. sim.order_request is the immutable plan source.
-- A/B/C are transient queues; sim.simulated_trip is the durable synthetic ledger.

DROP VIEW IF EXISTS sim.v_zone_dynamic_state CASCADE;
DROP VIEW IF EXISTS sim.v_driver_live_state CASCADE;
DROP VIEW IF EXISTS sim.v_dispatch_match_live CASCADE;
DROP VIEW IF EXISTS sim.v_passenger_request_live CASCADE;
DROP TABLE IF EXISTS sim.dispatch_match CASCADE;
DROP TABLE IF EXISTS sim.driver_offer CASCADE;
DROP TABLE IF EXISTS sim.passenger_request CASCADE;

CREATE TABLE sim.passenger_request (
    passenger_request_id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    simulation_run_id bigint NOT NULL REFERENCES sim.simulation_run(simulation_run_id) ON DELETE CASCADE,
    order_id bigint NOT NULL UNIQUE REFERENCES sim.order_request(order_id) ON DELETE CASCADE,
    passenger_id bigint NOT NULL UNIQUE REFERENCES sim.passenger(passenger_id) ON DELETE RESTRICT,
    request_at timestamptz NOT NULL,
    desired_pickup_at timestamptz NOT NULL,
    pickup_zone_id smallint NOT NULL REFERENCES core.taxi_zone(zone_id),
    dropoff_zone_id smallint NOT NULL REFERENCES core.taxi_zone(zone_id),
    party_size smallint NOT NULL CHECK (party_size BETWEEN 1 AND 6),
    service_class text NOT NULL CHECK (service_class IN ('standard','xl','wav','premium')),
    max_wait_seconds integer NOT NULL CHECK (max_wait_seconds BETWEEN 60 AND 3600),
    status text NOT NULL DEFAULT 'waiting' CHECK (status='waiting'),
    inserted_at timestamptz NOT NULL DEFAULT clock_timestamp(),
    source_label text NOT NULL DEFAULT 'SYNTHETIC' CHECK (source_label='SYNTHETIC'),
    CHECK (desired_pickup_at>=request_at)
);

CREATE TABLE sim.driver_offer (
    driver_offer_id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    simulation_run_id bigint NOT NULL REFERENCES sim.simulation_run(simulation_run_id) ON DELETE CASCADE,
    order_id bigint NOT NULL UNIQUE REFERENCES sim.order_request(order_id) ON DELETE CASCADE,
    source_request_id bigint NOT NULL,
    passenger_id bigint NOT NULL REFERENCES sim.passenger(passenger_id) ON DELETE RESTRICT,
    driver_id bigint NOT NULL UNIQUE REFERENCES sim.driver(driver_id) ON DELETE RESTRICT,
    offered_at timestamptz NOT NULL,
    predicted_available_at timestamptz NOT NULL,
    expected_pickup_at timestamptz,
    availability_rule text NOT NULL CHECK (availability_rule IN ('idle','finishing_5m')),
    availability_lead_minutes smallint NOT NULL CHECK (availability_lead_minutes IN (0,5)),
    response_status text NOT NULL DEFAULT 'pending' CHECK (response_status IN ('pending','accepted')),
    accepted_at timestamptz,
    score numeric(10,4),
    inserted_at timestamptz NOT NULL DEFAULT clock_timestamp(),
    source_label text NOT NULL DEFAULT 'SYNTHETIC' CHECK (source_label='SYNTHETIC'),
    CHECK (predicted_available_at<=offered_at+make_interval(mins=>availability_lead_minutes)),
    CHECK (accepted_at IS NULL OR accepted_at>=offered_at)
);

CREATE TABLE sim.dispatch_match (
    dispatch_match_id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    simulation_run_id bigint NOT NULL REFERENCES sim.simulation_run(simulation_run_id) ON DELETE CASCADE,
    order_id bigint NOT NULL UNIQUE REFERENCES sim.order_request(order_id) ON DELETE CASCADE,
    source_request_id bigint NOT NULL,
    source_offer_id bigint NOT NULL,
    order_code text NOT NULL,
    passenger_id bigint NOT NULL REFERENCES sim.passenger(passenger_id) ON DELETE RESTRICT,
    driver_id bigint NOT NULL REFERENCES sim.driver(driver_id) ON DELETE RESTRICT,
    platform_id smallint NOT NULL REFERENCES core.platform(platform_id),
    linked_trip_id bigint REFERENCES core.trip_sample(trip_id) ON DELETE RESTRICT,
    requested_at timestamptz NOT NULL,
    matched_at timestamptz NOT NULL,
    trip_start_at timestamptz,
    expected_end_at timestamptz,
    planned_end_at timestamptz NOT NULL,
    pickup_zone_id smallint NOT NULL REFERENCES core.taxi_zone(zone_id),
    dropoff_zone_id smallint NOT NULL REFERENCES core.taxi_zone(zone_id),
    trip_miles numeric(12,3),
    trip_seconds integer,
    base_passenger_fare numeric(12,2),
    bcf numeric(12,2),
    sales_tax numeric(12,2),
    final_status text NOT NULL CHECK (final_status IN ('completed','cancelled')),
    process_status text NOT NULL CHECK (process_status IN ('driver_arriving','in_trip')),
    cancel_reason text,
    eta_method text NOT NULL,
    eta_confidence numeric(5,4) NOT NULL CHECK (eta_confidence BETWEEN 0 AND 1),
    inserted_at timestamptz NOT NULL DEFAULT clock_timestamp(),
    source_label text NOT NULL DEFAULT 'SYNTHETIC' CHECK (source_label='SYNTHETIC'),
    CHECK (trip_start_at IS NULL OR trip_start_at>=matched_at),
    CHECK (expected_end_at IS NULL OR trip_start_at IS NULL OR expected_end_at>trip_start_at),
    CHECK (planned_end_at>=matched_at)
);

CREATE TABLE IF NOT EXISTS sim.simulated_trip (
    simulated_trip_id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    simulation_run_id bigint NOT NULL REFERENCES sim.simulation_run(simulation_run_id) ON DELETE CASCADE,
    order_id bigint NOT NULL UNIQUE REFERENCES sim.order_request(order_id) ON DELETE CASCADE,
    order_code text NOT NULL,
    passenger_id bigint NOT NULL REFERENCES sim.passenger(passenger_id) ON DELETE RESTRICT,
    driver_id bigint REFERENCES sim.driver(driver_id) ON DELETE RESTRICT,
    platform_id smallint NOT NULL REFERENCES core.platform(platform_id),
    linked_trip_id bigint REFERENCES core.trip_sample(trip_id) ON DELETE RESTRICT,
    requested_at timestamptz NOT NULL,
    matched_at timestamptz,
    trip_start_at timestamptz,
    expected_end_at timestamptz,
    actual_end_at timestamptz NOT NULL,
    pickup_zone_id smallint NOT NULL REFERENCES core.taxi_zone(zone_id),
    dropoff_zone_id smallint NOT NULL REFERENCES core.taxi_zone(zone_id),
    trip_miles numeric(12,3),
    trip_seconds integer,
    base_passenger_fare numeric(12,2),
    bcf numeric(12,2),
    sales_tax numeric(12,2),
    status text NOT NULL CHECK (status IN ('completed','cancelled','unassigned')),
    cancel_reason text,
    eta_method text,
    eta_confidence numeric(5,4) CHECK (eta_confidence BETWEEN 0 AND 1),
    trip_metric_source text NOT NULL CHECK (trip_metric_source IN ('REAL_TLC_SAMPLE','SYNTHETIC_ESTIMATE')),
    archived_at timestamptz NOT NULL DEFAULT clock_timestamp(),
    source_label text NOT NULL DEFAULT 'SYNTHETIC' CHECK (source_label='SYNTHETIC'),
    CHECK (actual_end_at>=requested_at),
    CHECK (trip_start_at IS NULL OR actual_end_at>trip_start_at),
    CHECK ((status='completed' AND driver_id IS NOT NULL AND trip_start_at IS NOT NULL) OR status<>'completed')
);

CREATE TABLE IF NOT EXISTS sim.dispatch_runtime_state (
    runtime_id smallint PRIMARY KEY DEFAULT 1 CHECK (runtime_id=1),
    simulation_run_id bigint NOT NULL REFERENCES sim.simulation_run(simulation_run_id) ON DELETE CASCADE,
    processed_until timestamptz NOT NULL,
    runtime_epoch bigint NOT NULL DEFAULT 1,
    reset_at timestamptz NOT NULL DEFAULT clock_timestamp(),
    last_tick_at timestamptz,
    last_tick_summary jsonb NOT NULL DEFAULT '{}'::jsonb
);

CREATE INDEX IF NOT EXISTS ix_runtime_request_time ON sim.passenger_request(request_at,pickup_zone_id);
CREATE INDEX IF NOT EXISTS ix_runtime_offer_time ON sim.driver_offer(offered_at,driver_id);
CREATE INDEX IF NOT EXISTS ix_runtime_process_end ON sim.dispatch_match(planned_end_at,driver_id,passenger_id);
CREATE INDEX IF NOT EXISTS ix_simulated_trip_time ON sim.simulated_trip(actual_end_at,pickup_zone_id,status);
CREATE INDEX IF NOT EXISTS ix_simulated_trip_driver_range ON sim.simulated_trip(driver_id,trip_start_at,actual_end_at);
CREATE INDEX IF NOT EXISTS ix_simulated_trip_passenger_range ON sim.simulated_trip(passenger_id,trip_start_at,actual_end_at);

CREATE OR REPLACE FUNCTION sim.advance_dispatch_runtime(p_target timestamptz) RETURNS jsonb LANGUAGE plpgsql AS $$
DECLARE
  v_run bigint; v_from timestamptz; v_end integer; v_row record;
  v_request_count integer:=0; v_offer_count integer:=0; v_match_count integer:=0; v_archive_count integer:=0;
  v_conflict boolean; v_request_id bigint; v_offer_id bigint;
BEGIN
  SELECT simulation_run_id,processed_until INTO v_run,v_from FROM sim.dispatch_runtime_state WHERE runtime_id=1 FOR UPDATE;
  IF v_run IS NULL THEN RAISE EXCEPTION 'dispatch runtime is not initialized'; END IF;
  IF p_target<v_from THEN RAISE EXCEPTION 'target % is before processed cursor %; reset is required',p_target,v_from; END IF;
  SELECT least(p_target,window_end) INTO p_target FROM sim.simulation_run WHERE simulation_run_id=v_run;

  -- Archive processes that ended before this tick.
  INSERT INTO sim.simulated_trip(simulation_run_id,order_id,order_code,passenger_id,driver_id,platform_id,linked_trip_id,
    requested_at,matched_at,trip_start_at,expected_end_at,actual_end_at,pickup_zone_id,dropoff_zone_id,
    trip_miles,trip_seconds,base_passenger_fare,bcf,sales_tax,status,cancel_reason,eta_method,eta_confidence,trip_metric_source)
  SELECT simulation_run_id,order_id,order_code,passenger_id,driver_id,platform_id,linked_trip_id,requested_at,matched_at,
    trip_start_at,expected_end_at,planned_end_at,pickup_zone_id,dropoff_zone_id,trip_miles,trip_seconds,
    base_passenger_fare,bcf,sales_tax,final_status,cancel_reason,eta_method,eta_confidence,
    CASE WHEN linked_trip_id IS NULL THEN 'SYNTHETIC_ESTIMATE' ELSE 'REAL_TLC_SAMPLE' END
  FROM sim.dispatch_match WHERE planned_end_at<=p_target ON CONFLICT(order_id) DO NOTHING;
  GET DIAGNOSTICS v_archive_count=ROW_COUNT;
  DELETE FROM sim.dispatch_match WHERE planned_end_at<=p_target;

  -- Requests become visible only when their scheduled request time is reached.
  INSERT INTO sim.passenger_request(simulation_run_id,order_id,passenger_id,request_at,desired_pickup_at,
    pickup_zone_id,dropoff_zone_id,party_size,service_class,max_wait_seconds)
  SELECT o.simulation_run_id,o.order_id,o.passenger_id,o.requested_at,
    coalesce(ev.pickup_at,o.requested_at+interval '8 minutes'),o.pickup_zone_id,o.dropoff_zone_id,
    1+(o.order_id%4)::smallint,coalesce(ev.vehicle_class,'standard'),300+(o.order_id%6)::integer*120
  FROM sim.order_request o
  LEFT JOIN LATERAL (SELECT min(e.event_at) FILTER(WHERE e.event_type='picked_up') pickup_at,max(d.vehicle_class) vehicle_class
    FROM sim.assignment_event e LEFT JOIN sim.driver d USING(driver_id) WHERE e.order_id=o.order_id) ev ON true
  WHERE o.simulation_run_id=v_run AND o.requested_at>v_from AND o.requested_at<=p_target
    AND NOT EXISTS(SELECT 1 FROM sim.simulated_trip t WHERE t.order_id=o.order_id)
    AND NOT EXISTS(SELECT 1 FROM sim.dispatch_match m WHERE m.order_id=o.order_id)
  ORDER BY o.requested_at,o.order_id ON CONFLICT DO NOTHING;
  GET DIAGNOSTICS v_request_count=ROW_COUNT;

  -- Any due request rejected by the one-active-request-per-passenger constraint is retained as unassigned history.
  INSERT INTO sim.simulated_trip(simulation_run_id,order_id,order_code,passenger_id,platform_id,linked_trip_id,
    requested_at,actual_end_at,pickup_zone_id,dropoff_zone_id,trip_miles,trip_seconds,base_passenger_fare,bcf,sales_tax,
    status,cancel_reason,trip_metric_source)
  SELECT o.simulation_run_id,o.order_id,o.order_code,o.passenger_id,o.platform_id,o.linked_trip_id,o.requested_at,
    least(p_target,o.requested_at+interval '1 second'),o.pickup_zone_id,o.dropoff_zone_id,o.trip_miles,o.trip_seconds,
    o.base_passenger_fare,o.bcf,o.sales_tax,'unassigned','passenger_already_requesting',o.trip_metric_source
  FROM sim.order_request o
  WHERE o.simulation_run_id=v_run AND o.requested_at>v_from AND o.requested_at<=p_target
    AND NOT EXISTS(SELECT 1 FROM sim.passenger_request r WHERE r.order_id=o.order_id)
    AND NOT EXISTS(SELECT 1 FROM sim.dispatch_match m WHERE m.order_id=o.order_id)
    AND NOT EXISTS(SELECT 1 FROM sim.simulated_trip t WHERE t.order_id=o.order_id)
  ON CONFLICT(order_id) DO NOTHING;

  -- Driver offers appear at their deterministic event time, never earlier than 5 minutes before availability.
  INSERT INTO sim.driver_offer(simulation_run_id,order_id,source_request_id,passenger_id,driver_id,offered_at,
    predicted_available_at,expected_pickup_at,availability_rule,availability_lead_minutes,score)
  SELECT r.simulation_run_id,r.order_id,r.passenger_request_id,r.passenger_id,ev.driver_id,
    greatest(ev.offered_at,coalesce(prev.previous_end-interval '5 minutes',ev.offered_at)),
    greatest(ev.offered_at,coalesce(prev.previous_end,ev.offered_at)),ev.pickup_at,
    CASE WHEN prev.previous_end IS NULL OR prev.previous_end<=ev.offered_at THEN 'idle' ELSE 'finishing_5m' END,
    CASE WHEN prev.previous_end IS NULL OR prev.previous_end<=ev.offered_at THEN 0 ELSE 5 END,
    100-greatest(0,extract(epoch FROM (coalesce(prev.previous_end,ev.offered_at)-ev.offered_at))/60*4)
  FROM sim.passenger_request r
  JOIN LATERAL (SELECT min(e.driver_id) FILTER(WHERE e.driver_id IS NOT NULL) driver_id,
      min(e.event_at) FILTER(WHERE e.event_type='offered') offered_at,
      min(e.event_at) FILTER(WHERE e.event_type='picked_up') pickup_at
    FROM sim.assignment_event e WHERE e.order_id=r.order_id) ev ON ev.driver_id IS NOT NULL AND ev.offered_at IS NOT NULL
  LEFT JOIN LATERAL (SELECT max(t.actual_end_at) previous_end FROM sim.simulated_trip t WHERE t.driver_id=ev.driver_id) prev ON true
  WHERE greatest(ev.offered_at,coalesce(prev.previous_end-interval '5 minutes',ev.offered_at))<=p_target
  ORDER BY ev.offered_at,r.order_id ON CONFLICT DO NOTHING;
  GET DIAGNOSTICS v_offer_count=ROW_COUNT;

  -- Accepted offers move A+B into C. A/B rows are physically deleted after the process record is copied.
  FOR v_row IN
    SELECT b.*,r.passenger_request_id,o.order_code,o.platform_id,o.linked_trip_id,o.requested_at,o.pickup_zone_id,o.dropoff_zone_id,
      o.trip_miles,o.trip_seconds,o.base_passenger_fare,o.bcf,o.sales_tax,o.status final_status,o.cancel_reason,o.trip_metric_source,
      greatest(coalesce(ev.accepted_at,b.offered_at),b.offered_at) matched_at,ev.pickup_at,
      coalesce(ev.completed_at,ev.cancelled_at,o.requested_at+make_interval(secs=>greatest(o.trip_seconds,60))) planned_end_at
    FROM sim.driver_offer b JOIN sim.passenger_request r USING(order_id) JOIN sim.order_request o USING(order_id)
    JOIN LATERAL (SELECT min(event_at) FILTER(WHERE event_type='accepted') accepted_at,
      min(event_at) FILTER(WHERE event_type='picked_up') pickup_at,min(event_at) FILTER(WHERE event_type='completed') completed_at,
      min(event_at) FILTER(WHERE event_type='cancelled') cancelled_at FROM sim.assignment_event WHERE order_id=o.order_id) ev ON true
    WHERE greatest(coalesce(ev.accepted_at,b.offered_at),b.offered_at)<=p_target
    ORDER BY greatest(coalesce(ev.accepted_at,b.offered_at),b.offered_at),o.order_id
  LOOP
    v_conflict:=false;
    IF v_row.pickup_at IS NOT NULL THEN
      SELECT EXISTS(
        SELECT 1 FROM sim.dispatch_match m WHERE (m.driver_id=v_row.driver_id OR m.passenger_id=v_row.passenger_id)
          AND m.trip_start_at IS NOT NULL AND tstzrange(m.trip_start_at,m.planned_end_at,'[)') && tstzrange(v_row.pickup_at,v_row.planned_end_at,'[)')
        UNION ALL SELECT 1 FROM sim.simulated_trip t WHERE (t.driver_id=v_row.driver_id OR t.passenger_id=v_row.passenger_id)
          AND t.trip_start_at IS NOT NULL AND tstzrange(t.trip_start_at,t.actual_end_at,'[)') && tstzrange(v_row.pickup_at,v_row.planned_end_at,'[)')
      ) INTO v_conflict;
    END IF;
    IF v_conflict THEN
      INSERT INTO sim.simulated_trip(simulation_run_id,order_id,order_code,passenger_id,platform_id,linked_trip_id,
        requested_at,actual_end_at,pickup_zone_id,dropoff_zone_id,trip_miles,trip_seconds,base_passenger_fare,bcf,sales_tax,
        status,cancel_reason,trip_metric_source)
      VALUES(v_row.simulation_run_id,v_row.order_id,v_row.order_code,v_row.passenger_id,v_row.platform_id,v_row.linked_trip_id,
        v_row.requested_at,p_target,v_row.pickup_zone_id,v_row.dropoff_zone_id,v_row.trip_miles,v_row.trip_seconds,
        v_row.base_passenger_fare,v_row.bcf,v_row.sales_tax,'unassigned','time_overlap_rejected',v_row.trip_metric_source)
      ON CONFLICT(order_id) DO NOTHING;
    ELSE
      INSERT INTO sim.dispatch_match(simulation_run_id,order_id,source_request_id,source_offer_id,order_code,passenger_id,
        driver_id,platform_id,linked_trip_id,requested_at,matched_at,trip_start_at,expected_end_at,planned_end_at,
        pickup_zone_id,dropoff_zone_id,trip_miles,trip_seconds,base_passenger_fare,bcf,sales_tax,final_status,process_status,
        cancel_reason,eta_method,eta_confidence)
      VALUES(v_row.simulation_run_id,v_row.order_id,v_row.passenger_request_id,v_row.driver_offer_id,v_row.order_code,
        v_row.passenger_id,v_row.driver_id,v_row.platform_id,v_row.linked_trip_id,v_row.requested_at,v_row.matched_at,
        v_row.pickup_at,CASE WHEN v_row.pickup_at IS NULL THEN NULL ELSE v_row.pickup_at+make_interval(secs=>greatest(v_row.trip_seconds,60)) END,
        v_row.planned_end_at,v_row.pickup_zone_id,v_row.dropoff_zone_id,v_row.trip_miles,v_row.trip_seconds,
        v_row.base_passenger_fare,v_row.bcf,v_row.sales_tax,v_row.final_status,
        CASE WHEN v_row.pickup_at IS NOT NULL AND v_row.pickup_at<=p_target THEN 'in_trip' ELSE 'driver_arriving' END,
        v_row.cancel_reason,'linked_trip_duration_with_zone_history',0.78)
      ON CONFLICT(order_id) DO NOTHING;
      v_match_count:=v_match_count+1;
    END IF;
    DELETE FROM sim.driver_offer WHERE order_id=v_row.order_id;
    DELETE FROM sim.passenger_request WHERE order_id=v_row.order_id;
  END LOOP;

  -- Requests cancelled before matching or expired without a driver are archived and removed from A/B.
  INSERT INTO sim.simulated_trip(simulation_run_id,order_id,order_code,passenger_id,platform_id,linked_trip_id,requested_at,
    actual_end_at,pickup_zone_id,dropoff_zone_id,trip_miles,trip_seconds,base_passenger_fare,bcf,sales_tax,status,cancel_reason,trip_metric_source)
  SELECT o.simulation_run_id,o.order_id,o.order_code,o.passenger_id,o.platform_id,o.linked_trip_id,o.requested_at,
    coalesce(ev.cancelled_at,o.requested_at+make_interval(secs=>r.max_wait_seconds)),o.pickup_zone_id,o.dropoff_zone_id,
    o.trip_miles,o.trip_seconds,o.base_passenger_fare,o.bcf,o.sales_tax,
    CASE WHEN ev.cancelled_at IS NOT NULL THEN 'cancelled' ELSE 'unassigned' END,
    coalesce(o.cancel_reason,'no_driver_before_wait_limit'),o.trip_metric_source
  FROM sim.passenger_request r JOIN sim.order_request o USING(order_id)
  LEFT JOIN LATERAL (SELECT min(event_at) cancelled_at FROM sim.assignment_event WHERE order_id=o.order_id AND event_type='cancelled') ev ON true
  WHERE (ev.cancelled_at IS NOT NULL AND ev.cancelled_at<=p_target)
     OR (o.status='unassigned' AND o.requested_at+make_interval(secs=>r.max_wait_seconds)<=p_target)
  ON CONFLICT(order_id) DO NOTHING;
  DELETE FROM sim.driver_offer b USING sim.simulated_trip t WHERE b.order_id=t.order_id;
  DELETE FROM sim.passenger_request r USING sim.simulated_trip t WHERE r.order_id=t.order_id;

  UPDATE sim.dispatch_match SET process_status=CASE WHEN trip_start_at IS NOT NULL AND trip_start_at<=p_target THEN 'in_trip' ELSE 'driver_arriving' END;

  -- A large forward jump may create and finish a process in the same tick.
  INSERT INTO sim.simulated_trip(simulation_run_id,order_id,order_code,passenger_id,driver_id,platform_id,linked_trip_id,
    requested_at,matched_at,trip_start_at,expected_end_at,actual_end_at,pickup_zone_id,dropoff_zone_id,
    trip_miles,trip_seconds,base_passenger_fare,bcf,sales_tax,status,cancel_reason,eta_method,eta_confidence,trip_metric_source)
  SELECT simulation_run_id,order_id,order_code,passenger_id,driver_id,platform_id,linked_trip_id,requested_at,matched_at,
    trip_start_at,expected_end_at,planned_end_at,pickup_zone_id,dropoff_zone_id,trip_miles,trip_seconds,
    base_passenger_fare,bcf,sales_tax,final_status,cancel_reason,eta_method,eta_confidence,
    CASE WHEN linked_trip_id IS NULL THEN 'SYNTHETIC_ESTIMATE' ELSE 'REAL_TLC_SAMPLE' END
  FROM sim.dispatch_match WHERE planned_end_at<=p_target ON CONFLICT(order_id) DO NOTHING;
  GET DIAGNOSTICS v_end=ROW_COUNT;
  v_archive_count:=v_archive_count+v_end;
  DELETE FROM sim.dispatch_match WHERE planned_end_at<=p_target;

  UPDATE sim.dispatch_runtime_state SET processed_until=p_target,last_tick_at=clock_timestamp(),
    last_tick_summary=jsonb_build_object('from',v_from,'to',p_target,'requests_inserted',v_request_count,
      'offers_inserted',v_offer_count,'matches_started',v_match_count,'trips_archived',v_archive_count)
  WHERE runtime_id=1;
  RETURN (SELECT last_tick_summary FROM sim.dispatch_runtime_state WHERE runtime_id=1);
END $$;

CREATE OR REPLACE FUNCTION sim.reset_dispatch_runtime(p_target timestamptz DEFAULT NULL) RETURNS jsonb LANGUAGE plpgsql AS $$
DECLARE v_run bigint; v_start timestamptz; v_target timestamptz; v_epoch bigint;
BEGIN
  SELECT simulation_run_id,window_start INTO v_run,v_start FROM sim.simulation_run WHERE status='completed' ORDER BY completed_at DESC LIMIT 1;
  IF v_run IS NULL THEN RAISE EXCEPTION 'no completed simulation run'; END IF;
  v_target:=greatest(v_start,coalesce(p_target,v_start));
  TRUNCATE sim.driver_offer,sim.passenger_request,sim.dispatch_match,sim.simulated_trip RESTART IDENTITY;
  SELECT coalesce(runtime_epoch,0)+1 INTO v_epoch FROM sim.dispatch_runtime_state WHERE runtime_id=1;
  INSERT INTO sim.dispatch_runtime_state(runtime_id,simulation_run_id,processed_until,runtime_epoch,reset_at,last_tick_summary)
  VALUES(1,v_run,v_start,coalesce(v_epoch,1),clock_timestamp(),'{}')
  ON CONFLICT(runtime_id) DO UPDATE SET simulation_run_id=excluded.simulation_run_id,processed_until=excluded.processed_until,
    runtime_epoch=excluded.runtime_epoch,reset_at=excluded.reset_at,last_tick_at=NULL,last_tick_summary='{}';
  IF v_target>v_start THEN PERFORM sim.advance_dispatch_runtime(v_target); END IF;
  RETURN jsonb_build_object('simulation_run_id',v_run,'reset_to',v_target,'runtime_epoch',coalesce(v_epoch,1));
END $$;

CREATE OR REPLACE VIEW sim.v_passenger_request_live AS
SELECT r.*,p.passenger_code,p.phone_masked,pu.zone_name pickup_zone,dz.zone_name dropoff_zone,'waiting'::text live_status
FROM sim.passenger_request r JOIN sim.passenger p USING(passenger_id)
JOIN core.taxi_zone pu ON pu.zone_id=r.pickup_zone_id JOIN core.taxi_zone dz ON dz.zone_id=r.dropoff_zone_id;

CREATE OR REPLACE VIEW sim.v_dispatch_match_live AS
SELECT m.*,p.passenger_code,d.driver_code,pu.zone_name pickup_zone,dz.zone_name dropoff_zone,
       m.process_status live_status,m.planned_end_at actual_end_at,o.trip_metric_source
FROM sim.dispatch_match m JOIN sim.passenger p USING(passenger_id) JOIN sim.driver d USING(driver_id)
JOIN core.taxi_zone pu ON pu.zone_id=m.pickup_zone_id JOIN core.taxi_zone dz ON dz.zone_id=m.dropoff_zone_id
JOIN sim.order_request o USING(order_id);

CREATE OR REPLACE VIEW sim.v_driver_live_state AS
WITH c AS (SELECT simulated_at,simulation_run_id FROM sim.v_project_clock),
active AS (SELECT DISTINCT ON(driver_id) driver_id,dropoff_zone_id,expected_end_at,planned_end_at,dispatch_match_id,process_status FROM sim.dispatch_match ORDER BY driver_id,matched_at DESC),
last_trip AS (SELECT DISTINCT ON(driver_id) driver_id,dropoff_zone_id,actual_end_at FROM sim.simulated_trip WHERE driver_id IS NOT NULL ORDER BY driver_id,actual_end_at DESC),
next_offer AS (SELECT e.driver_id,min(e.event_at) next_offer_at FROM sim.assignment_event e CROSS JOIN c
  WHERE e.driver_id IS NOT NULL AND e.event_type='offered' AND e.event_at>=c.simulated_at GROUP BY e.driver_id)
SELECT d.driver_id,d.driver_code,d.platform_id,d.vehicle_class,d.rating,d.phone_masked,c.simulated_at,
  coalesce(a.dropoff_zone_id,l.dropoff_zone_id,d.home_zone_id) current_zone_id,
  CASE WHEN a.dispatch_match_id IS NULL AND (n.next_offer_at<=c.simulated_at+interval '5 minutes'
              OR l.actual_end_at>=c.simulated_at-interval '5 minutes') THEN 'idle'
       WHEN a.dispatch_match_id IS NOT NULL AND coalesce(a.expected_end_at,a.planned_end_at)<=c.simulated_at+interval '5 minutes' THEN 'finishing_5m'
       WHEN a.dispatch_match_id IS NOT NULL THEN 'busy' ELSE 'standby' END availability_status,
  (a.dispatch_match_id IS NULL AND (n.next_offer_at<=c.simulated_at+interval '5 minutes'
       OR l.actual_end_at>=c.simulated_at-interval '5 minutes'))
       OR (a.dispatch_match_id IS NOT NULL AND coalesce(a.expected_end_at,a.planned_end_at)<=c.simulated_at+interval '5 minutes') available_for_offer,
  a.dispatch_match_id current_match_id,coalesce(a.expected_end_at,a.planned_end_at) expected_end_at,
  n.next_offer_at,l.actual_end_at last_trip_end_at,s.offline_at
FROM sim.driver d JOIN c USING(simulation_run_id)
JOIN sim.driver_shift s ON s.driver_id=d.driver_id AND c.simulated_at>=s.online_at AND c.simulated_at<s.offline_at
LEFT JOIN active a ON a.driver_id=d.driver_id LEFT JOIN last_trip l ON l.driver_id=d.driver_id
LEFT JOIN next_offer n ON n.driver_id=d.driver_id;

CREATE OR REPLACE VIEW sim.v_zone_dynamic_state AS
WITH c AS (SELECT simulated_at,simulation_run_id FROM sim.v_project_clock),
r AS (SELECT pickup_zone_id,count(*) waiting_requests FROM sim.passenger_request GROUP BY pickup_zone_id),
d AS (SELECT current_zone_id zone_id,count(*) FILTER(WHERE availability_status='idle') idle_drivers,
  count(*) FILTER(WHERE availability_status='finishing_5m') finishing_drivers,
  count(*) FILTER(WHERE availability_status='busy') busy_drivers,
  count(*) FILTER(WHERE availability_status='standby') standby_drivers FROM sim.v_driver_live_state GROUP BY current_zone_id),
t AS (SELECT pickup_zone_id,count(*) active_trips FROM sim.dispatch_match WHERE process_status='in_trip' GROUP BY pickup_zone_id),
i AS (SELECT x.zone_id,string_agg(x.title,'；') active_incidents,max(x.demand_multiplier) demand_multiplier,
  min(x.supply_multiplier) supply_multiplier,max(x.travel_time_multiplier) travel_time_multiplier
  FROM sim.dynamic_incident x JOIN c USING(simulation_run_id) WHERE c.simulated_at>=x.starts_at AND c.simulated_at<x.ends_at GROUP BY x.zone_id)
SELECT z.zone_id,z.zone_name,z.borough,z.centroid_lon,z.centroid_lat,c.simulated_at,coalesce(r.waiting_requests,0) raw_waiting_requests,
  round(coalesce(r.waiting_requests,0)*coalesce(i.demand_multiplier,1))::bigint waiting_requests,
  coalesce(d.idle_drivers,0) idle_drivers,coalesce(d.finishing_drivers,0) finishing_drivers,
  round((coalesce(d.idle_drivers,0)+coalesce(d.finishing_drivers,0))*coalesce(i.supply_multiplier,1))::bigint available_drivers,
  coalesce(d.busy_drivers,0) busy_drivers,coalesce(d.standby_drivers,0) standby_drivers,
  coalesce(t.active_trips,0) active_trips,coalesce(i.active_incidents,'') active_incidents,
  coalesce(i.demand_multiplier,1) demand_multiplier,coalesce(i.supply_multiplier,1) supply_multiplier,
  coalesce(i.travel_time_multiplier,1) travel_time_multiplier,'MIXED_DERIVED'::text source_label
FROM core.taxi_zone z CROSS JOIN c LEFT JOIN r ON r.pickup_zone_id=z.zone_id LEFT JOIN d ON d.zone_id=z.zone_id
LEFT JOIN t ON t.pickup_zone_id=z.zone_id LEFT JOIN i ON i.zone_id=z.zone_id
WHERE coalesce(r.waiting_requests,0)+coalesce(d.idle_drivers,0)+coalesce(d.finishing_drivers,0)+coalesce(d.busy_drivers,0)+coalesce(t.active_trips,0)>0 OR i.zone_id IS NOT NULL;

CREATE OR REPLACE VIEW analytics.v_unified_trip_ledger AS
SELECT 'REAL_TLC_SAMPLE'::text record_class,t.trip_id::text record_id,t.request_at,t.pickup_at trip_start_at,t.dropoff_at actual_end_at,
  t.pickup_zone_id,t.dropoff_zone_id,t.platform_id,NULL::bigint passenger_id,NULL::bigint driver_id,'completed'::text status,t.trip_miles,t.trip_seconds,t.base_passenger_fare,t.bcf,t.sales_tax
FROM core.trip_sample t
UNION ALL
SELECT 'SYNTHETIC'::text,st.simulated_trip_id::text,st.requested_at,st.trip_start_at,st.actual_end_at,st.pickup_zone_id,st.dropoff_zone_id,
  st.platform_id,st.passenger_id,st.driver_id,st.status,st.trip_miles,st.trip_seconds,st.base_passenger_fare,st.bcf,st.sales_tax
FROM sim.simulated_trip st;

