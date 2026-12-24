-- Existing databases used a global UNIQUE(linked_trip_id), which prevented
-- reproducible simulation runs from retaining their earlier batches.
ALTER TABLE sim.order_request
    DROP CONSTRAINT IF EXISTS order_request_linked_trip_id_key;

CREATE UNIQUE INDEX IF NOT EXISTS order_request_simulation_run_id_linked_trip_id_key
    ON sim.order_request(simulation_run_id, linked_trip_id);
