-- Persistent strategy journal. Runtime resets must never truncate this table.
CREATE TABLE IF NOT EXISTS analytics.live_strategy_case (
  case_id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  simulation_run_id bigint NOT NULL,
  simulation_run_key text NOT NULL,
  runtime_epoch bigint NOT NULL,
  observed_at timestamptz NOT NULL,
  bucket_at timestamptz NOT NULL,
  zone_id smallint NOT NULL,
  zone_name text NOT NULL,
  signal_code text NOT NULL,
  signal_class text NOT NULL CHECK(signal_class IN ('OBSERVED_SYNTHETIC','SCENARIO_INJECTED')),
  severity smallint NOT NULL CHECK(severity BETWEEN 1 AND 5),
  strategy_code text NOT NULL,
  title text NOT NULL,
  evidence jsonb NOT NULL,
  action_steps jsonb NOT NULL CHECK(jsonb_typeof(action_steps)='array'),
  expected_effect text NOT NULL,
  tradeoff text NOT NULL,
  rollback_condition text NOT NULL,
  source_refs jsonb NOT NULL DEFAULT '[]'::jsonb,
  model_name text,
  ai_analysis jsonb,
  ai_generated_at timestamptz,
  followup jsonb,
  followup_recorded_at timestamptz,
  review_status text NOT NULL DEFAULT 'proposed' CHECK(review_status IN ('proposed','reviewed','applied','dismissed')),
  review_note text,
  reviewed_at timestamptz,
  created_at timestamptz NOT NULL DEFAULT now(),
  UNIQUE(simulation_run_id,runtime_epoch,bucket_at,zone_id,signal_code)
);
ALTER TABLE analytics.live_strategy_case ADD COLUMN IF NOT EXISTS followup jsonb;
ALTER TABLE analytics.live_strategy_case ADD COLUMN IF NOT EXISTS followup_recorded_at timestamptz;
CREATE INDEX IF NOT EXISTS ix_live_strategy_case_recent ON analytics.live_strategy_case(created_at DESC,case_id DESC);
CREATE INDEX IF NOT EXISTS ix_live_strategy_case_zone_time ON analytics.live_strategy_case(zone_id,observed_at DESC);
CREATE INDEX IF NOT EXISTS ix_live_strategy_case_run ON analytics.live_strategy_case(simulation_run_id,runtime_epoch,bucket_at DESC);
