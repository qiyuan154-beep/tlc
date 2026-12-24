-- Dynamic dispatch, global simulation clock and future identity foundation.
-- All people/contact data in sim remain synthetic and must never be treated as real PII.

ALTER TABLE sim.passenger ADD COLUMN IF NOT EXISTS display_name text;
ALTER TABLE sim.passenger ADD COLUMN IF NOT EXISTS phone_masked text;
ALTER TABLE sim.passenger ADD COLUMN IF NOT EXISTS email_alias text;
ALTER TABLE sim.passenger ADD COLUMN IF NOT EXISTS contact_preference text;
ALTER TABLE sim.passenger ADD COLUMN IF NOT EXISTS accessibility_note text;

ALTER TABLE sim.driver ADD COLUMN IF NOT EXISTS display_name text;
ALTER TABLE sim.driver ADD COLUMN IF NOT EXISTS phone_masked text;
ALTER TABLE sim.driver ADD COLUMN IF NOT EXISTS email_alias text;
ALTER TABLE sim.driver ADD COLUMN IF NOT EXISTS service_years smallint;
ALTER TABLE sim.driver ADD COLUMN IF NOT EXISTS rating numeric(3,2);
ALTER TABLE sim.driver ADD COLUMN IF NOT EXISTS vehicle_plate_masked text;
ALTER TABLE sim.driver ADD COLUMN IF NOT EXISTS service_language text;

-- These three tables are derived runtime queues. Rebuild them so init-db remains
-- repeatable after the event-driven schema in 12_runtime_engine.sql has been applied.
DROP VIEW IF EXISTS sim.v_zone_dynamic_state CASCADE;
DROP VIEW IF EXISTS sim.v_driver_live_state CASCADE;
DROP VIEW IF EXISTS sim.v_dispatch_match_live CASCADE;
DROP VIEW IF EXISTS sim.v_passenger_request_live CASCADE;
DROP TABLE IF EXISTS sim.dispatch_match CASCADE;
DROP TABLE IF EXISTS sim.driver_offer CASCADE;
DROP TABLE IF EXISTS sim.passenger_request CASCADE;

CREATE TABLE IF NOT EXISTS sim.passenger_request (
    passenger_request_id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    simulation_run_id bigint NOT NULL REFERENCES sim.simulation_run(simulation_run_id) ON DELETE CASCADE,
    order_id bigint NOT NULL UNIQUE REFERENCES sim.order_request(order_id) ON DELETE CASCADE,
    passenger_id bigint NOT NULL REFERENCES sim.passenger(passenger_id) ON DELETE RESTRICT,
    request_at timestamptz NOT NULL,
    desired_pickup_at timestamptz NOT NULL,
    pickup_zone_id smallint NOT NULL REFERENCES core.taxi_zone(zone_id),
    dropoff_zone_id smallint NOT NULL REFERENCES core.taxi_zone(zone_id),
    party_size smallint NOT NULL DEFAULT 1 CHECK (party_size BETWEEN 1 AND 6),
    service_class text NOT NULL CHECK (service_class IN ('standard','xl','wav','premium')),
    max_wait_seconds integer NOT NULL CHECK (max_wait_seconds BETWEEN 60 AND 3600),
    status text NOT NULL CHECK (status IN ('completed','cancelled','unassigned')),
    cancelled_at timestamptz,
    cancel_reason text,
    completed_at timestamptz,
    source_label text NOT NULL DEFAULT 'SYNTHETIC' CHECK (source_label='SYNTHETIC'),
    created_at timestamptz NOT NULL DEFAULT now(),
    CHECK (desired_pickup_at >= request_at),
    CHECK (cancelled_at IS NULL OR cancelled_at >= request_at),
    CHECK (completed_at IS NULL OR completed_at >= request_at),
    CHECK ((status='cancelled')=(cancelled_at IS NOT NULL))
);

CREATE TABLE IF NOT EXISTS sim.driver_offer (
    driver_offer_id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    simulation_run_id bigint NOT NULL REFERENCES sim.simulation_run(simulation_run_id) ON DELETE CASCADE,
    passenger_request_id bigint NOT NULL REFERENCES sim.passenger_request(passenger_request_id) ON DELETE CASCADE,
    driver_id bigint NOT NULL REFERENCES sim.driver(driver_id) ON DELETE CASCADE,
    offered_at timestamptz NOT NULL,
    predicted_available_at timestamptz NOT NULL,
    expected_pickup_at timestamptz,
    availability_rule text NOT NULL CHECK (availability_rule IN ('idle','finishing_5m')),
    availability_lead_minutes smallint NOT NULL CHECK (availability_lead_minutes IN (0,5)),
    response_status text NOT NULL CHECK (response_status IN ('pending','accepted','rejected','expired','cancelled')),
    responded_at timestamptz,
    response_seconds integer CHECK (response_seconds IS NULL OR response_seconds>=0),
    score numeric(10,4),
    score_detail jsonb NOT NULL DEFAULT '{}'::jsonb,
    source_label text NOT NULL DEFAULT 'SYNTHETIC' CHECK (source_label='SYNTHETIC'),
    CHECK (predicted_available_at <= offered_at + make_interval(mins=>availability_lead_minutes)),
    CHECK (responded_at IS NULL OR responded_at >= offered_at),
    UNIQUE(passenger_request_id,driver_id,offered_at)
);

CREATE TABLE IF NOT EXISTS sim.dispatch_match (
    dispatch_match_id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    simulation_run_id bigint NOT NULL REFERENCES sim.simulation_run(simulation_run_id) ON DELETE CASCADE,
    passenger_request_id bigint NOT NULL REFERENCES sim.passenger_request(passenger_request_id) ON DELETE CASCADE,
    driver_offer_id bigint NOT NULL UNIQUE REFERENCES sim.driver_offer(driver_offer_id) ON DELETE RESTRICT,
    order_id bigint NOT NULL REFERENCES sim.order_request(order_id) ON DELETE CASCADE,
    driver_id bigint NOT NULL REFERENCES sim.driver(driver_id) ON DELETE RESTRICT,
    matched_at timestamptz NOT NULL,
    trip_start_at timestamptz,
    expected_end_at timestamptz,
    actual_end_at timestamptz,
    match_status text NOT NULL CHECK (match_status IN ('accepted','driver_arriving','in_trip','completed','cancelled')),
    cancelled_at timestamptz,
    cancel_reason text,
    eta_method text NOT NULL,
    eta_confidence numeric(5,4) CHECK (eta_confidence BETWEEN 0 AND 1),
    source_label text NOT NULL DEFAULT 'SYNTHETIC' CHECK (source_label='SYNTHETIC'),
    created_at timestamptz NOT NULL DEFAULT now(),
    CHECK (trip_start_at IS NULL OR trip_start_at >= matched_at),
    CHECK (expected_end_at IS NULL OR trip_start_at IS NULL OR expected_end_at > trip_start_at),
    CHECK (actual_end_at IS NULL OR trip_start_at IS NULL OR actual_end_at > trip_start_at),
    CHECK (cancelled_at IS NULL OR cancelled_at >= matched_at),
    CHECK ((match_status='cancelled')=(cancelled_at IS NOT NULL))
);

CREATE TABLE IF NOT EXISTS sim.project_clock (
    clock_id smallint PRIMARY KEY DEFAULT 1 CHECK (clock_id=1),
    simulation_run_id bigint NOT NULL REFERENCES sim.simulation_run(simulation_run_id) ON DELETE CASCADE,
    anchor_simulated_at timestamptz NOT NULL,
    anchor_real_at timestamptz NOT NULL DEFAULT clock_timestamp(),
    speed_multiplier numeric(10,2) NOT NULL DEFAULT 10 CHECK (speed_multiplier BETWEEN 0.1 AND 3600),
    clock_state text NOT NULL DEFAULT 'paused' CHECK (clock_state IN ('running','paused')),
    version bigint NOT NULL DEFAULT 1,
    updated_at timestamptz NOT NULL DEFAULT now(),
    updated_by text NOT NULL DEFAULT 'system'
);

CREATE TABLE IF NOT EXISTS sim.dynamic_incident (
    incident_id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    simulation_run_id bigint NOT NULL REFERENCES sim.simulation_run(simulation_run_id) ON DELETE CASCADE,
    incident_code text NOT NULL,
    incident_type text NOT NULL CHECK (incident_type IN ('demand_surge','supply_shortage','oversupply','weather_delay','event_release','airport_queue','road_disruption')),
    starts_at timestamptz NOT NULL,
    ends_at timestamptz NOT NULL,
    zone_id smallint NOT NULL REFERENCES core.taxi_zone(zone_id),
    severity text NOT NULL CHECK (severity IN ('info','warning','critical')),
    demand_multiplier numeric(5,2) NOT NULL DEFAULT 1 CHECK (demand_multiplier BETWEEN 0.2 AND 5),
    supply_multiplier numeric(5,2) NOT NULL DEFAULT 1 CHECK (supply_multiplier BETWEEN 0.2 AND 3),
    travel_time_multiplier numeric(5,2) NOT NULL DEFAULT 1 CHECK (travel_time_multiplier BETWEEN 0.5 AND 4),
    title text NOT NULL,
    description text NOT NULL,
    detection_rule jsonb NOT NULL,
    source_label text NOT NULL DEFAULT 'SCENARIO_INJECTED' CHECK (source_label='SCENARIO_INJECTED'),
    CHECK (ends_at>starts_at),
    UNIQUE(simulation_run_id,incident_code)
);

CREATE TABLE IF NOT EXISTS sim.incident_strategy (
    incident_strategy_id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    incident_id bigint NOT NULL REFERENCES sim.dynamic_incident(incident_id) ON DELETE CASCADE,
    strategy_code text NOT NULL,
    strategy_title text NOT NULL,
    priority smallint NOT NULL CHECK (priority BETWEEN 1 AND 5),
    action_steps jsonb NOT NULL,
    trigger_metric text NOT NULL,
    trigger_threshold numeric(18,4) NOT NULL,
    expected_wait_change_pct numeric(7,4) NOT NULL CHECK (expected_wait_change_pct BETWEEN -1 AND 1),
    expected_completion_change_pct numeric(7,4) NOT NULL CHECK (expected_completion_change_pct BETWEEN -1 AND 1),
    estimated_driver_minutes integer NOT NULL DEFAULT 0 CHECK (estimated_driver_minutes>=0),
    monitoring_metric text NOT NULL,
    rollback_condition text NOT NULL,
    confidence numeric(5,4) NOT NULL CHECK (confidence BETWEEN 0 AND 1),
    source_label text NOT NULL DEFAULT 'SCENARIO_INJECTED' CHECK (source_label='SCENARIO_INJECTED'),
    UNIQUE(incident_id,strategy_code)
);

CREATE TABLE IF NOT EXISTS sim.passenger_account (
    passenger_account_id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    passenger_id bigint NOT NULL UNIQUE REFERENCES sim.passenger(passenger_id) ON DELETE CASCADE,
    login_name text NOT NULL UNIQUE,
    password_hash text,
    password_algorithm text CHECK (password_algorithm IS NULL OR password_algorithm IN ('argon2id','bcrypt')),
    account_status text NOT NULL DEFAULT 'pending_activation' CHECK (account_status IN ('pending_activation','active','locked','disabled')),
    phone_masked text NOT NULL,
    email_alias text NOT NULL,
    last_login_at timestamptz,
    created_at timestamptz NOT NULL DEFAULT now(),
    source_label text NOT NULL DEFAULT 'SYNTHETIC' CHECK (source_label='SYNTHETIC'),
    CHECK (account_status<>'active' OR password_hash IS NOT NULL)
);

CREATE TABLE IF NOT EXISTS sim.driver_account (
    driver_account_id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    driver_id bigint NOT NULL UNIQUE REFERENCES sim.driver(driver_id) ON DELETE CASCADE,
    login_name text NOT NULL UNIQUE,
    password_hash text,
    password_algorithm text CHECK (password_algorithm IS NULL OR password_algorithm IN ('argon2id','bcrypt')),
    account_status text NOT NULL DEFAULT 'pending_activation' CHECK (account_status IN ('pending_activation','active','locked','disabled')),
    phone_masked text NOT NULL,
    email_alias text NOT NULL,
    last_login_at timestamptz,
    created_at timestamptz NOT NULL DEFAULT now(),
    source_label text NOT NULL DEFAULT 'SYNTHETIC' CHECK (source_label='SYNTHETIC'),
    CHECK (account_status<>'active' OR password_hash IS NOT NULL)
);

CREATE INDEX IF NOT EXISTS ix_passenger_request_run_time ON sim.passenger_request(simulation_run_id,request_at,pickup_zone_id);
CREATE INDEX IF NOT EXISTS ix_driver_offer_driver_time ON sim.driver_offer(driver_id,offered_at,response_status);
CREATE INDEX IF NOT EXISTS ix_dispatch_match_driver_time ON sim.dispatch_match(driver_id,trip_start_at,actual_end_at);
CREATE INDEX IF NOT EXISTS ix_dispatch_match_request_time ON sim.dispatch_match(passenger_request_id,matched_at);
CREATE INDEX IF NOT EXISTS ix_driver_shift_live_range ON sim.driver_shift(driver_id,online_at,offline_at);
CREATE INDEX IF NOT EXISTS ix_passenger_request_live_time ON sim.passenger_request(simulation_run_id,request_at,cancelled_at,completed_at);
CREATE INDEX IF NOT EXISTS ix_dynamic_incident_time_zone ON sim.dynamic_incident(starts_at,ends_at,zone_id);
CREATE INDEX IF NOT EXISTS ix_incident_strategy_priority ON sim.incident_strategy(priority DESC,incident_id);

CREATE OR REPLACE FUNCTION sim.reject_overlapping_driver_match() RETURNS trigger LANGUAGE plpgsql AS $$
DECLARE conflict_id bigint;
BEGIN
  IF NEW.trip_start_at IS NULL OR coalesce(NEW.actual_end_at,NEW.expected_end_at) IS NULL THEN RETURN NEW; END IF;
  SELECT dispatch_match_id INTO conflict_id FROM sim.dispatch_match
  WHERE driver_id=NEW.driver_id AND dispatch_match_id<>coalesce(NEW.dispatch_match_id,-1)
    AND trip_start_at IS NOT NULL AND coalesce(actual_end_at,expected_end_at) IS NOT NULL
    AND tstzrange(trip_start_at,coalesce(actual_end_at,expected_end_at),'[)') &&
        tstzrange(NEW.trip_start_at,coalesce(NEW.actual_end_at,NEW.expected_end_at),'[)')
  LIMIT 1;
  IF conflict_id IS NOT NULL THEN RAISE EXCEPTION 'driver % has overlapping match %',NEW.driver_id,conflict_id; END IF;
  RETURN NEW;
END $$;

DROP TRIGGER IF EXISTS trg_dispatch_match_no_overlap ON sim.dispatch_match;
CREATE TRIGGER trg_dispatch_match_no_overlap BEFORE INSERT OR UPDATE ON sim.dispatch_match
FOR EACH ROW EXECUTE FUNCTION sim.reject_overlapping_driver_match();

CREATE OR REPLACE VIEW sim.v_project_clock AS
SELECT c.clock_id,c.simulation_run_id,c.clock_state,c.speed_multiplier,c.version,c.updated_at,
       greatest(r.window_start,least(r.window_end,
         CASE WHEN c.clock_state='running'
              THEN c.anchor_simulated_at+(clock_timestamp()-c.anchor_real_at)*c.speed_multiplier::double precision
              ELSE c.anchor_simulated_at END)) simulated_at,
       r.window_start,r.window_end,
       CASE WHEN (CASE WHEN c.clock_state='running'
                       THEN c.anchor_simulated_at+(clock_timestamp()-c.anchor_real_at)*c.speed_multiplier::double precision
                       ELSE c.anchor_simulated_at END)>=r.window_end
            THEN true ELSE false END reached_end
FROM sim.project_clock c JOIN sim.simulation_run r USING(simulation_run_id);

CREATE OR REPLACE VIEW sim.v_passenger_request_live AS
SELECT pr.*,pc.simulated_at,z.zone_name pickup_zone,dz.zone_name dropoff_zone,p.passenger_code,
       CASE WHEN pr.request_at>pc.simulated_at THEN 'scheduled'
            WHEN pr.cancelled_at IS NOT NULL AND pr.cancelled_at<=pc.simulated_at THEN 'cancelled'
            WHEN dm.actual_end_at IS NOT NULL AND dm.actual_end_at<=pc.simulated_at THEN 'completed'
            WHEN dm.trip_start_at IS NOT NULL AND dm.trip_start_at<=pc.simulated_at THEN 'in_trip'
            WHEN dm.matched_at IS NOT NULL AND dm.matched_at<=pc.simulated_at THEN 'matched'
            WHEN pr.status='unassigned' AND pr.request_at+make_interval(secs=>pr.max_wait_seconds)<=pc.simulated_at THEN 'expired'
            ELSE 'waiting' END live_status,
       dm.dispatch_match_id,dm.driver_id,dm.matched_at,dm.trip_start_at,dm.expected_end_at,dm.actual_end_at
FROM sim.passenger_request pr JOIN sim.v_project_clock pc USING(simulation_run_id)
JOIN core.taxi_zone z ON z.zone_id=pr.pickup_zone_id JOIN core.taxi_zone dz ON dz.zone_id=pr.dropoff_zone_id
JOIN sim.passenger p USING(passenger_id)
LEFT JOIN LATERAL (SELECT * FROM sim.dispatch_match x WHERE x.passenger_request_id=pr.passenger_request_id ORDER BY x.matched_at LIMIT 1) dm ON true;

CREATE OR REPLACE VIEW sim.v_dispatch_match_live AS
SELECT dm.*,pc.simulated_at,o.order_code,d.driver_code,p.passenger_code,pu.zone_name pickup_zone,dz.zone_name dropoff_zone,
       CASE WHEN dm.matched_at>pc.simulated_at THEN 'scheduled'
            WHEN dm.cancelled_at IS NOT NULL AND dm.cancelled_at<=pc.simulated_at THEN 'cancelled'
            WHEN dm.actual_end_at IS NOT NULL AND dm.actual_end_at<=pc.simulated_at THEN 'completed'
            WHEN dm.trip_start_at IS NOT NULL AND dm.trip_start_at<=pc.simulated_at THEN 'in_trip'
            ELSE 'driver_arriving' END live_status,
       o.trip_miles,o.trip_seconds,o.base_passenger_fare,o.trip_metric_source
FROM sim.dispatch_match dm JOIN sim.v_project_clock pc USING(simulation_run_id)
JOIN sim.order_request o USING(order_id) JOIN sim.driver d USING(driver_id)
JOIN sim.passenger_request pr USING(passenger_request_id) JOIN sim.passenger p ON p.passenger_id=pr.passenger_id
JOIN core.taxi_zone pu ON pu.zone_id=pr.pickup_zone_id JOIN core.taxi_zone dz ON dz.zone_id=pr.dropoff_zone_id;

CREATE OR REPLACE VIEW sim.v_driver_live_state AS
SELECT d.driver_id,d.driver_code,d.platform_id,d.vehicle_class,d.rating,d.phone_masked,pc.simulated_at,
       coalesce(active.dropoff_zone_id,last_trip.dropoff_zone_id,d.home_zone_id) current_zone_id,
       CASE WHEN active.dispatch_match_id IS NULL THEN 'idle'
            WHEN active.expected_end_at<=pc.simulated_at+interval '5 minutes' THEN 'finishing_5m'
            ELSE 'busy' END availability_status,
       (active.dispatch_match_id IS NULL OR active.expected_end_at<=pc.simulated_at+interval '5 minutes') available_for_offer,
       active.dispatch_match_id current_match_id,active.expected_end_at,current_shift.offline_at
FROM sim.driver d JOIN sim.v_project_clock pc USING(simulation_run_id)
LEFT JOIN LATERAL (SELECT s.offline_at FROM sim.driver_shift s WHERE s.driver_id=d.driver_id AND pc.simulated_at>=s.online_at AND pc.simulated_at<s.offline_at ORDER BY s.online_at DESC LIMIT 1) current_shift ON true
LEFT JOIN LATERAL (SELECT dm.dispatch_match_id,pr.dropoff_zone_id,dm.expected_end_at FROM sim.dispatch_match dm JOIN sim.passenger_request pr USING(passenger_request_id)
  WHERE dm.driver_id=d.driver_id AND dm.trip_start_at<=pc.simulated_at AND coalesce(dm.actual_end_at,dm.expected_end_at)>pc.simulated_at ORDER BY dm.trip_start_at DESC LIMIT 1) active ON true
LEFT JOIN LATERAL (SELECT pr.dropoff_zone_id FROM sim.dispatch_match dm JOIN sim.passenger_request pr USING(passenger_request_id)
  WHERE dm.driver_id=d.driver_id AND coalesce(dm.actual_end_at,dm.expected_end_at)<=pc.simulated_at ORDER BY coalesce(dm.actual_end_at,dm.expected_end_at) DESC LIMIT 1) last_trip ON true
WHERE current_shift.offline_at IS NOT NULL;

CREATE OR REPLACE VIEW sim.v_zone_dynamic_state AS
WITH clock AS (SELECT * FROM sim.v_project_clock),
requests AS (SELECT pickup_zone_id,count(*) FILTER(WHERE live_status='waiting') waiting_requests,count(*) FILTER(WHERE live_status='matched') matched_requests FROM sim.v_passenger_request_live GROUP BY pickup_zone_id),
drivers AS (SELECT current_zone_id zone_id,count(*) FILTER(WHERE availability_status='idle') idle_drivers,count(*) FILTER(WHERE availability_status='finishing_5m') finishing_drivers,count(*) FILTER(WHERE availability_status='busy') busy_drivers FROM sim.v_driver_live_state GROUP BY current_zone_id),
trips AS (SELECT pr.pickup_zone_id,count(*) active_trips FROM sim.v_dispatch_match_live dm JOIN sim.passenger_request pr USING(passenger_request_id) WHERE dm.live_status='in_trip' GROUP BY pr.pickup_zone_id),
incidents AS (SELECT i.zone_id,string_agg(i.title,'；' ORDER BY i.severity DESC) active_incidents,max(i.demand_multiplier) demand_multiplier,min(i.supply_multiplier) supply_multiplier,max(i.travel_time_multiplier) travel_time_multiplier FROM sim.dynamic_incident i JOIN clock c USING(simulation_run_id) WHERE c.simulated_at>=i.starts_at AND c.simulated_at<i.ends_at GROUP BY i.zone_id)
SELECT z.zone_id,z.zone_name,z.borough,z.centroid_lon,z.centroid_lat,c.simulated_at,
       coalesce(r.waiting_requests,0) raw_waiting_requests,
       round(coalesce(r.waiting_requests,0)*coalesce(i.demand_multiplier,1))::bigint waiting_requests,
       coalesce(d.idle_drivers,0) idle_drivers,coalesce(d.finishing_drivers,0) finishing_drivers,
       round((coalesce(d.idle_drivers,0)+coalesce(d.finishing_drivers,0))*coalesce(i.supply_multiplier,1))::bigint available_drivers,
       coalesce(d.busy_drivers,0) busy_drivers,coalesce(t.active_trips,0) active_trips,
       coalesce(i.active_incidents,'') active_incidents,coalesce(i.demand_multiplier,1) demand_multiplier,
       coalesce(i.supply_multiplier,1) supply_multiplier,coalesce(i.travel_time_multiplier,1) travel_time_multiplier,
       'MIXED_DERIVED'::text source_label
FROM core.taxi_zone z CROSS JOIN clock c LEFT JOIN requests r ON r.pickup_zone_id=z.zone_id
LEFT JOIN drivers d ON d.zone_id=z.zone_id LEFT JOIN trips t ON t.pickup_zone_id=z.zone_id LEFT JOIN incidents i ON i.zone_id=z.zone_id
WHERE coalesce(r.waiting_requests,0)+coalesce(d.idle_drivers,0)+coalesce(d.finishing_drivers,0)+coalesce(d.busy_drivers,0)+coalesce(t.active_trips,0)>0 OR i.zone_id IS NOT NULL;

CREATE OR REPLACE VIEW analytics.v_dynamic_strategy_detail AS
SELECT s.*,i.simulation_run_id,i.incident_code,i.incident_type,i.starts_at,i.ends_at,i.zone_id,i.severity,
       i.title incident_title,i.description,i.detection_rule,z.zone_name,z.borough,pc.simulated_at,
       CASE WHEN pc.simulated_at>=i.starts_at AND pc.simulated_at<i.ends_at THEN 'active'
            WHEN pc.simulated_at<i.starts_at THEN 'upcoming' ELSE 'closed' END incident_status
FROM sim.incident_strategy s JOIN sim.dynamic_incident i USING(incident_id)
JOIN core.taxi_zone z ON z.zone_id=i.zone_id JOIN sim.v_project_clock pc USING(simulation_run_id);

