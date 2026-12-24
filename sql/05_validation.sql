\set ON_ERROR_STOP on

DO $$
DECLARE n integer;
BEGIN
  SELECT count(*) INTO n FROM information_schema.tables
  WHERE table_schema IN ('raw','core','sim','analytics','knowledge') AND table_type='BASE TABLE';
  IF n <> 45 THEN RAISE EXCEPTION 'Expected 45 base tables, found %', n; END IF;
END $$;

SELECT 'invalid_trip_time' check_code, count(*) failed_rows
FROM core.trip_sample WHERE dropoff_at <= pickup_at
UNION ALL
SELECT 'cancel_linked_real_trip', count(*)
FROM sim.order_request WHERE status='cancelled' AND linked_trip_id IS NOT NULL
UNION ALL
SELECT 'completed_without_real_trip', count(*)
FROM sim.order_request WHERE status='completed' AND linked_trip_id IS NULL
UNION ALL
SELECT 'shared_match_without_request', count(*)
FROM core.trip_sample WHERE shared_match_flag IS TRUE AND shared_request_flag IS NOT TRUE;

