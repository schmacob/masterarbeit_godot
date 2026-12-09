-- Schema of the demonstrator database. Filled by the hub (hub/hub.py) from MQTT.
-- Runs only when the database volume is empty; to apply a change, drop the volume
-- (docker compose down; docker volume rm <project>_tsdata) and start again.
--
-- Positions are world metres on the floor (x right, z down on screen), as the game
-- sends them. No automatic deletion (no retention policy) for now.

CREATE EXTENSION IF NOT EXISTS timescaledb;

-- Where each person is. Source: game/player_positions/pos (at most 5×/s, only on change).
-- Together with opening_states this is enough to replay a time period.
CREATE TABLE player_positions (
  time       TIMESTAMPTZ NOT NULL,
  map        TEXT        NOT NULL,
  player_id  TEXT        NOT NULL,                 -- "p1"
  x          REAL        NOT NULL,
  z          REAL        NOT NULL,
  moving     BOOLEAN     NOT NULL
);
SELECT create_hypertable('player_positions', 'time');
CREATE INDEX ON player_positions (player_id, time DESC);

-- Door and window changes. Source: game/doors_windows/state (a snapshot of all of them).
-- Only openings that changed are stored, except for the first snapshot after the hub
-- starts or the game comes online, which is stored completely.
CREATE TABLE opening_states (
  time       TIMESTAMPTZ NOT NULL,
  map        TEXT        NOT NULL,
  opening_id TEXT        NOT NULL,                 -- "0"
  name       TEXT,                                 -- "Front door"
  kind       TEXT        NOT NULL,                 -- door | window
  open       BOOLEAN     NOT NULL
);
SELECT create_hypertable('opening_states', 'time');
CREATE INDEX ON opening_states (opening_id, time DESC);

-- Sensor values. Source: sensors/<type>/<id> (sensor_sim, later real sensors).
CREATE TABLE sensor_readings (
  time        TIMESTAMPTZ      NOT NULL,
  map         TEXT             NOT NULL,
  sensor_id   TEXT             NOT NULL,          -- "kitchen-pir-01"
  sensor_type TEXT             NOT NULL,          -- motion | contact | …
  room        TEXT,
  value       DOUBLE PRECISION NOT NULL,
  source      TEXT             NOT NULL DEFAULT 'sim'   -- sim | real
);
SELECT create_hypertable('sensor_readings', 'time');
CREATE INDEX ON sensor_readings (sensor_id, time DESC);

-- Rare things: commands to the game, game online/offline, config changes.
-- Source: game/player_positions/{set,reset}, game/doors_windows/set,
-- game/input_type/touch_enabled, game/status, config/*.
CREATE TABLE events (
  time    TIMESTAMPTZ NOT NULL,
  topic   TEXT        NOT NULL,
  payload JSONB                                    -- the message as sent (text → JSON string)
);
SELECT create_hypertable('events', 'time');
CREATE INDEX ON events (topic, time DESC);
