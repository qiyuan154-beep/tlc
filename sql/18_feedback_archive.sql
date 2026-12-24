-- Persistent synthetic feedback archive. No FK points to resettable sim tables.
CREATE SCHEMA IF NOT EXISTS feedback;

CREATE TABLE IF NOT EXISTS feedback.driver_review (
  archive_review_id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  simulation_run_key text NOT NULL,
  order_code text NOT NULL,
  driver_code text NOT NULL,
  passenger_code text NOT NULL,
  platform_id smallint,
  pickup_zone_id smallint,
  dropoff_zone_id smallint,
  requested_at timestamptz NOT NULL,
  trip_start_at timestamptz NOT NULL,
  trip_end_at timestamptz NOT NULL,
  rating smallint NOT NULL CHECK (rating BETWEEN 1 AND 5),
  review_text text NOT NULL,
  generation_method text NOT NULL,
  source_label text NOT NULL DEFAULT 'SYNTHETIC' CHECK (source_label='SYNTHETIC'),
  first_recorded_at timestamptz NOT NULL DEFAULT clock_timestamp(),
  last_seen_at timestamptz NOT NULL DEFAULT clock_timestamp(),
  replay_count integer NOT NULL DEFAULT 1 CHECK (replay_count>=1),
  UNIQUE(simulation_run_key,order_code),
  CHECK (trip_end_at>trip_start_at AND trip_start_at>=requested_at)
);
CREATE INDEX IF NOT EXISTS ix_feedback_driver ON feedback.driver_review(simulation_run_key,driver_code,trip_end_at DESC);
CREATE INDEX IF NOT EXISTS ix_feedback_time ON feedback.driver_review(trip_end_at DESC);
CREATE INDEX IF NOT EXISTS ix_feedback_rating ON feedback.driver_review(rating,trip_end_at DESC);

-- Independent text corpus for later BM25/vector indexing and retrieval evaluation.
CREATE TABLE IF NOT EXISTS feedback.review_text (
  archive_review_id bigint PRIMARY KEY REFERENCES feedback.driver_review(archive_review_id) ON DELETE RESTRICT,
  body text NOT NULL,
  source_label text NOT NULL DEFAULT 'SYNTHETIC' CHECK (source_label='SYNTHETIC'),
  search_vector tsvector GENERATED ALWAYS AS (to_tsvector('simple',body)) STORED
);
CREATE INDEX IF NOT EXISTS ix_feedback_review_text_fts ON feedback.review_text USING gin(search_vector);

CREATE OR REPLACE VIEW feedback.v_driver_summary AS
SELECT simulation_run_key,driver_code,count(*) review_count,
  round(avg(rating),2) average_rating,
  count(*) FILTER(WHERE rating<=2) low_rating_count,
  min(trip_end_at) first_trip_at,max(trip_end_at) last_trip_at
FROM feedback.driver_review GROUP BY simulation_run_key,driver_code;

CREATE OR REPLACE FUNCTION feedback.archive_simulated_review() RETURNS trigger LANGUAGE plpgsql AS $$
DECLARE v_archive_id bigint;
BEGIN
  INSERT INTO feedback.driver_review(simulation_run_key,order_code,driver_code,passenger_code,
    platform_id,pickup_zone_id,dropoff_zone_id,requested_at,trip_start_at,trip_end_at,
    rating,review_text,generation_method)
  SELECT sr.run_key,t.order_code,d.driver_code,p.passenger_code,
    t.platform_id,t.pickup_zone_id,t.dropoff_zone_id,t.requested_at,t.trip_start_at,t.actual_end_at,
    NEW.rating,NEW.review_text,NEW.generation_method
  FROM sim.simulated_trip t JOIN sim.simulation_run sr USING(simulation_run_id)
  JOIN sim.driver d ON d.driver_id=NEW.driver_id
  JOIN sim.passenger p ON p.passenger_id=NEW.passenger_id
  WHERE t.simulated_trip_id=NEW.simulated_trip_id
  ON CONFLICT(simulation_run_key,order_code) DO UPDATE SET
    last_seen_at=clock_timestamp(),replay_count=feedback.driver_review.replay_count+1
  RETURNING archive_review_id INTO v_archive_id;
  IF v_archive_id IS NULL THEN RAISE EXCEPTION 'cannot archive simulated review %',NEW.review_id; END IF;
  INSERT INTO feedback.review_text(archive_review_id,body)
  VALUES(v_archive_id,NEW.review_text) ON CONFLICT(archive_review_id) DO NOTHING;
  RETURN NEW;
END $$;
DROP TRIGGER IF EXISTS trg_archive_simulated_review ON sim.driver_review;
CREATE TRIGGER trg_archive_simulated_review AFTER INSERT ON sim.driver_review
FOR EACH ROW EXECUTE FUNCTION feedback.archive_simulated_review();

-- Existing live reviews are copied once, without recording an artificial replay.
INSERT INTO feedback.driver_review(simulation_run_key,order_code,driver_code,passenger_code,
  platform_id,pickup_zone_id,dropoff_zone_id,requested_at,trip_start_at,trip_end_at,
  rating,review_text,generation_method)
SELECT sr.run_key,t.order_code,d.driver_code,p.passenger_code,
  t.platform_id,t.pickup_zone_id,t.dropoff_zone_id,t.requested_at,t.trip_start_at,t.actual_end_at,
  r.rating,r.review_text,r.generation_method
FROM sim.driver_review r JOIN sim.simulated_trip t USING(simulated_trip_id)
JOIN sim.simulation_run sr ON sr.simulation_run_id=t.simulation_run_id
JOIN sim.driver d ON d.driver_id=r.driver_id JOIN sim.passenger p ON p.passenger_id=r.passenger_id
ON CONFLICT(simulation_run_key,order_code) DO NOTHING;
INSERT INTO feedback.review_text(archive_review_id,body)
SELECT archive_review_id,review_text FROM feedback.driver_review
ON CONFLICT(archive_review_id) DO NOTHING;
