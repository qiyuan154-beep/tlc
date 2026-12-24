\set ON_ERROR_STOP on

-- Manual passenger and driver actions within the current simulation epoch.
-- Retained rows from older epochs are audit history, not live supply/demand.
CREATE TABLE IF NOT EXISTS sim.interactive_driver_state (
  driver_id bigint PRIMARY KEY REFERENCES sim.driver(driver_id) ON DELETE CASCADE,
  simulation_run_id bigint NOT NULL REFERENCES sim.simulation_run(simulation_run_id),
  runtime_epoch bigint NOT NULL,
  zone_id smallint NOT NULL REFERENCES core.taxi_zone(zone_id),
  online boolean NOT NULL DEFAULT false,
  updated_at timestamptz NOT NULL,
  source_label text NOT NULL DEFAULT 'SYNTHETIC' CHECK (source_label='SYNTHETIC')
);

CREATE TABLE IF NOT EXISTS sim.interactive_request (
  request_id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  simulation_run_id bigint NOT NULL REFERENCES sim.simulation_run(simulation_run_id),
  runtime_epoch bigint NOT NULL,
  passenger_id bigint NOT NULL REFERENCES sim.passenger(passenger_id),
  platform_id smallint NOT NULL REFERENCES core.platform(platform_id),
  pickup_zone_id smallint NOT NULL REFERENCES core.taxi_zone(zone_id),
  dropoff_zone_id smallint NOT NULL REFERENCES core.taxi_zone(zone_id),
  requested_at timestamptz NOT NULL,
  status text NOT NULL DEFAULT 'waiting' CHECK (status IN ('waiting','matched','in_trip','completed','cancelled')),
  cancelled_at timestamptz,
  completed_at timestamptz,
  source_label text NOT NULL DEFAULT 'SYNTHETIC' CHECK (source_label='SYNTHETIC'),
  CHECK (pickup_zone_id<>dropoff_zone_id),
  CHECK (cancelled_at IS NULL OR cancelled_at>=requested_at),
  CHECK (completed_at IS NULL OR completed_at>=requested_at)
);
CREATE UNIQUE INDEX IF NOT EXISTS ux_interactive_passenger_active
  ON sim.interactive_request(passenger_id) WHERE status IN ('waiting','matched','in_trip');
CREATE INDEX IF NOT EXISTS ix_interactive_request_market
  ON sim.interactive_request(runtime_epoch,status,pickup_zone_id,requested_at);

CREATE TABLE IF NOT EXISTS sim.interactive_match (
  match_id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  request_id bigint NOT NULL UNIQUE REFERENCES sim.interactive_request(request_id),
  driver_id bigint NOT NULL REFERENCES sim.driver(driver_id),
  accepted_at timestamptz NOT NULL,
  started_at timestamptz,
  expected_end_at timestamptz NOT NULL,
  ended_at timestamptz,
  status text NOT NULL CHECK (status IN ('matched','in_trip','completed','cancelled')),
  source_label text NOT NULL DEFAULT 'SYNTHETIC' CHECK (source_label='SYNTHETIC'),
  CHECK (expected_end_at>accepted_at),
  CHECK (ended_at IS NULL OR ended_at>=accepted_at)
);
CREATE UNIQUE INDEX IF NOT EXISTS ux_interactive_driver_active
  ON sim.interactive_match(driver_id) WHERE status IN ('matched','in_trip');

CREATE OR REPLACE FUNCTION sim.retire_interactive_epoch() RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN
  IF NEW.runtime_epoch IS DISTINCT FROM OLD.runtime_epoch THEN
    UPDATE sim.interactive_request SET status='cancelled',cancelled_at=greatest(requested_at,OLD.processed_until)
      WHERE runtime_epoch=OLD.runtime_epoch AND status IN ('waiting','matched','in_trip');
    UPDATE sim.interactive_match SET status='cancelled',ended_at=greatest(accepted_at,OLD.processed_until)
      WHERE status IN ('matched','in_trip') AND request_id IN
        (SELECT request_id FROM sim.interactive_request WHERE runtime_epoch=OLD.runtime_epoch);
    UPDATE sim.interactive_driver_state SET online=false WHERE runtime_epoch=OLD.runtime_epoch;
  END IF;
  RETURN NEW;
END $$;
DROP TRIGGER IF EXISTS trg_retire_interactive_epoch ON sim.dispatch_runtime_state;
CREATE TRIGGER trg_retire_interactive_epoch AFTER UPDATE ON sim.dispatch_runtime_state
FOR EACH ROW EXECUTE FUNCTION sim.retire_interactive_epoch();
