-- Synthetic passenger feedback for completed runtime trips.
-- Reviews are regenerated with the runtime ledger after a clock rewind.
CREATE TABLE IF NOT EXISTS sim.driver_review (
  review_id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  simulated_trip_id bigint NOT NULL UNIQUE REFERENCES sim.simulated_trip(simulated_trip_id) ON DELETE CASCADE,
  simulation_run_id bigint NOT NULL REFERENCES sim.simulation_run(simulation_run_id) ON DELETE CASCADE,
  driver_id bigint NOT NULL REFERENCES sim.driver(driver_id) ON DELETE CASCADE,
  passenger_id bigint NOT NULL REFERENCES sim.passenger(passenger_id) ON DELETE CASCADE,
  rating smallint NOT NULL CHECK (rating BETWEEN 1 AND 5),
  review_text text NOT NULL CHECK (length(review_text) BETWEEN 1 AND 500),
  reviewed_at timestamptz NOT NULL,
  generation_method text NOT NULL DEFAULT 'deterministic_completed_trip_v1',
  source_label text NOT NULL DEFAULT 'SYNTHETIC' CHECK (source_label = 'SYNTHETIC')
);
CREATE INDEX IF NOT EXISTS ix_driver_review_driver_time ON sim.driver_review(driver_id,reviewed_at DESC);
CREATE INDEX IF NOT EXISTS ix_driver_review_run_time ON sim.driver_review(simulation_run_id,reviewed_at DESC);

-- Hourly counts are stored as integers so the average is never rounded repeatedly.
CREATE TABLE IF NOT EXISTS sim.driver_score_snapshot (
  driver_id bigint NOT NULL REFERENCES sim.driver(driver_id) ON DELETE CASCADE,
  hour_at timestamptz NOT NULL,
  review_count integer NOT NULL CHECK (review_count >= 0),
  rating_sum integer NOT NULL CHECK (rating_sum >= review_count AND rating_sum <= review_count * 5),
  low_rating_count integer NOT NULL CHECK (low_rating_count BETWEEN 0 AND review_count),
  source_label text NOT NULL DEFAULT 'SYNTHETIC' CHECK (source_label = 'SYNTHETIC'),
  PRIMARY KEY (driver_id,hour_at)
);

-- Separate searchable text from the operational rating record.
-- This is only a text-search source; it is not yet a vector or BM25 index.
CREATE TABLE IF NOT EXISTS knowledge.review_chunk (
  review_id bigint PRIMARY KEY REFERENCES sim.driver_review(review_id) ON DELETE CASCADE,
  body text NOT NULL,
  source_label text NOT NULL DEFAULT 'SYNTHETIC' CHECK (source_label = 'SYNTHETIC'),
  search_vector tsvector GENERATED ALWAYS AS (to_tsvector('simple',body)) STORED
);
CREATE INDEX IF NOT EXISTS ix_review_chunk_fts ON knowledge.review_chunk USING gin(search_vector);

CREATE OR REPLACE FUNCTION sim.record_driver_review() RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN
  INSERT INTO sim.driver_score_snapshot(driver_id,hour_at,review_count,rating_sum,low_rating_count)
  VALUES(NEW.driver_id,date_trunc('hour',NEW.reviewed_at),1,NEW.rating,CASE WHEN NEW.rating<=2 THEN 1 ELSE 0 END)
  ON CONFLICT(driver_id,hour_at) DO UPDATE SET
    review_count=sim.driver_score_snapshot.review_count+1,
    rating_sum=sim.driver_score_snapshot.rating_sum+EXCLUDED.rating_sum,
    low_rating_count=sim.driver_score_snapshot.low_rating_count+EXCLUDED.low_rating_count;
  INSERT INTO knowledge.review_chunk(review_id,body) VALUES(NEW.review_id,NEW.review_text);
  RETURN NEW;
END $$;
DROP TRIGGER IF EXISTS trg_record_driver_review ON sim.driver_review;
CREATE TRIGGER trg_record_driver_review AFTER INSERT ON sim.driver_review
FOR EACH ROW EXECUTE FUNCTION sim.record_driver_review();

CREATE OR REPLACE FUNCTION sim.generate_driver_review() RETURNS trigger LANGUAGE plpgsql AS $$
DECLARE v_roll integer; v_rating smallint; v_wait_seconds numeric;
BEGIN
  IF NEW.status <> 'completed' THEN RETURN NEW; END IF;
  v_roll:=mod(hashtext(NEW.order_code)::bigint+2147483648,100);
  v_rating:=CASE WHEN v_roll<3 THEN 1 WHEN v_roll<10 THEN 2
                 WHEN v_roll<24 THEN 3 WHEN v_roll<62 THEN 4 ELSE 5 END;
  v_wait_seconds:=extract(epoch FROM NEW.trip_start_at-NEW.requested_at);
  IF v_wait_seconds>600 THEN v_rating:=greatest(1,v_rating-1); END IF;
  INSERT INTO sim.driver_review(simulated_trip_id,simulation_run_id,driver_id,passenger_id,rating,review_text,reviewed_at)
  VALUES(NEW.simulated_trip_id,NEW.simulation_run_id,NEW.driver_id,NEW.passenger_id,v_rating,
    CASE
      WHEN v_wait_seconds>600 THEN '模拟评价：接驾等待较长，建议复核派单与到达时间。'
      WHEN v_rating=5 THEN '模拟评价：本次行程整体体验较好。'
      WHEN v_rating=4 THEN '模拟评价：本次行程基本顺利。'
      WHEN v_rating=3 THEN '模拟评价：本次体验一般。'
      ELSE '模拟评价：本次体验较差，建议人工复核。'
    END,NEW.actual_end_at)
  ON CONFLICT(simulated_trip_id) DO NOTHING;
  RETURN NEW;
END $$;
DROP TRIGGER IF EXISTS trg_generate_driver_review ON sim.simulated_trip;
CREATE TRIGGER trg_generate_driver_review AFTER INSERT ON sim.simulated_trip
FOR EACH ROW EXECUTE FUNCTION sim.generate_driver_review();

-- Idempotent backfill for trips archived before this migration.
INSERT INTO sim.driver_review(simulated_trip_id,simulation_run_id,driver_id,passenger_id,rating,review_text,reviewed_at)
SELECT t.simulated_trip_id,t.simulation_run_id,t.driver_id,t.passenger_id,
  CASE
    WHEN extract(epoch FROM t.trip_start_at-t.requested_at)>600 THEN
      greatest(1,CASE WHEN mod(hashtext(t.order_code)::bigint+2147483648,100)<3 THEN 1
                      WHEN mod(hashtext(t.order_code)::bigint+2147483648,100)<10 THEN 2
                      WHEN mod(hashtext(t.order_code)::bigint+2147483648,100)<24 THEN 3
                      WHEN mod(hashtext(t.order_code)::bigint+2147483648,100)<62 THEN 4 ELSE 5 END-1)
    ELSE CASE WHEN mod(hashtext(t.order_code)::bigint+2147483648,100)<3 THEN 1
              WHEN mod(hashtext(t.order_code)::bigint+2147483648,100)<10 THEN 2
              WHEN mod(hashtext(t.order_code)::bigint+2147483648,100)<24 THEN 3
              WHEN mod(hashtext(t.order_code)::bigint+2147483648,100)<62 THEN 4 ELSE 5 END
  END,
  CASE WHEN extract(epoch FROM t.trip_start_at-t.requested_at)>600
         THEN '模拟评价：接驾等待较长，建议复核派单与到达时间。'
       WHEN mod(hashtext(t.order_code)::bigint+2147483648,100)>=62 THEN '模拟评价：本次行程整体体验较好。'
       WHEN mod(hashtext(t.order_code)::bigint+2147483648,100)>=24 THEN '模拟评价：本次行程基本顺利。'
       WHEN mod(hashtext(t.order_code)::bigint+2147483648,100)>=10 THEN '模拟评价：本次体验一般。'
       ELSE '模拟评价：本次体验较差，建议人工复核。' END,
  t.actual_end_at
FROM sim.simulated_trip t WHERE t.status='completed'
ON CONFLICT(simulated_trip_id) DO NOTHING;

-- Rewinds must remove the generated feedback together with its source ledger.
CREATE OR REPLACE FUNCTION sim.reset_dispatch_runtime(p_target timestamptz DEFAULT NULL) RETURNS jsonb LANGUAGE plpgsql AS $$
DECLARE v_run bigint; v_start timestamptz; v_target timestamptz; v_epoch bigint;
BEGIN
  SELECT simulation_run_id,window_start INTO v_run,v_start FROM sim.simulation_run WHERE status='completed' ORDER BY completed_at DESC LIMIT 1;
  IF v_run IS NULL THEN RAISE EXCEPTION 'no completed simulation run'; END IF;
  v_target:=greatest(v_start,coalesce(p_target,v_start));
  TRUNCATE knowledge.review_chunk,sim.driver_review,sim.driver_score_snapshot,
    sim.driver_offer,sim.passenger_request,sim.dispatch_match,sim.simulated_trip RESTART IDENTITY;
  SELECT coalesce(runtime_epoch,0)+1 INTO v_epoch FROM sim.dispatch_runtime_state WHERE runtime_id=1;
  INSERT INTO sim.dispatch_runtime_state(runtime_id,simulation_run_id,processed_until,runtime_epoch,reset_at,last_tick_summary)
  VALUES(1,v_run,v_start,coalesce(v_epoch,1),clock_timestamp(),'{}')
  ON CONFLICT(runtime_id) DO UPDATE SET simulation_run_id=excluded.simulation_run_id,processed_until=excluded.processed_until,
    runtime_epoch=excluded.runtime_epoch,reset_at=excluded.reset_at,last_tick_at=NULL,last_tick_summary='{}';
  IF v_target>v_start THEN PERFORM sim.advance_dispatch_runtime(v_target); END IF;
  RETURN jsonb_build_object('simulation_run_id',v_run,'reset_to',v_target,'runtime_epoch',coalesce(v_epoch,1));
END $$;
