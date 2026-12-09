"""hub: stores the demonstrator's MQTT traffic in TimescaleDB.

Subscribes to game/#, sensors/# and config/#, turns each message into rows of
the tables in timescaledb/init/001_schema.sql and writes them:

    game/player_positions/pos      → player_positions   one row per person
    game/doors_windows/state       → opening_states     only openings that changed
    sensors/<type>/<id>            → sensor_readings
    commands, game/status, config  → events             topic + payload as JSON

Retained messages are skipped: the broker hands them out on every subscribe,
so they are old states that were stored when they were first sent.

MQTT runs in its own thread and only queues messages; the main loop writes
them. If the database is away, the write is retried until it is back, so
nothing received is lost while the hub runs.

Planned (see 0_docs/todos/2026-11-24_mqtt_native_plan.md): publish the game's
configuration on config/current. Until then the map is fixed by $MAP.
"""

import json
import logging
import os
import queue
import time
from datetime import datetime, timezone

import paho.mqtt.client as mqtt
import psycopg
from psycopg.types.json import Jsonb

MQTT_HOST = os.environ.get("MQTT_HOST", "mqtt-broker")
MQTT_PORT = int(os.environ.get("MQTT_PORT", "1883"))
DB_DSN = os.environ.get("DB_DSN", "postgresql://shftwin:shftwin@timescaledb:5432/shftwin")
MAP = os.environ.get("MAP", "home")
STATS_INTERVAL_S = 60

logging.basicConfig(level=os.environ.get("LOG_LEVEL", "INFO").upper(),
                    format="%(asctime)s %(levelname)s %(message)s")
log = logging.getLogger("hub")

EVENT_TOPICS = {
    "game/player_positions/set",
    "game/player_positions/reset",
    "game/doors_windows/set",
    "game/input_type/touch_enabled",
    "game/status",
}

SQL = {
    "player_positions": "INSERT INTO player_positions (time, map, player_id, x, z, moving) "
                        "VALUES (%s, %s, %s, %s, %s, %s)",
    "opening_states":   "INSERT INTO opening_states (time, map, opening_id, name, kind, open) "
                        "VALUES (%s, %s, %s, %s, %s, %s)",
    "sensor_readings":  "INSERT INTO sensor_readings (time, map, sensor_id, sensor_type, room, value, source) "
                        "VALUES (%s, %s, %s, %s, %s, %s, %s)",
    "events":           "INSERT INTO events (time, topic, payload) VALUES (%s, %s, %s)",
}


def parse_time(value) -> datetime:
    """The message's own time if it has a valid one, else now (UTC)."""
    if isinstance(value, str):
        try:
            return datetime.fromisoformat(value)
        except ValueError:
            pass
    return datetime.now(timezone.utc)


class Ingest:
    """Turns one MQTT message into rows, per table."""

    def __init__(self):
        # Opening id → open, as last stored. Empty means: store the next snapshot completely.
        self.last_openings: dict[str, bool] = {}

    def rows(self, topic: str, text: str) -> dict[str, list[tuple]]:
        try:
            data = json.loads(text)
        except json.JSONDecodeError:
            data = text                                   # e.g. game/status "online"

        if topic == "game/player_positions/pos":
            t = parse_time(data.get("time"))
            return {"player_positions": [
                (t, MAP, p["id"], p["x"], p["z"], p["moving"]) for p in data["players"]]}

        if topic == "game/doors_windows/state":
            t = parse_time(data.get("time"))
            openings = data["openings"]
            changed = [o for o in openings if self.last_openings.get(o["id"]) != o["open"]]
            self.last_openings = {o["id"]: o["open"] for o in openings}
            return {"opening_states": [
                (t, MAP, o["id"], o.get("name"), o["kind"], o["open"]) for o in changed]}

        parts = topic.split("/")
        if parts[0] == "sensors" and len(parts) == 3:
            # sensors/<type>/<id>: {"time", "id", "label", "room", "value"} (room and label optional)
            return {"sensor_readings": [(
                parse_time(data.get("time")), MAP, parts[2], parts[1],
                data.get("room"), float(data["value"]), data.get("source", "sim"))]}

        if topic in EVENT_TOPICS or parts[0] == "config":
            if topic == "game/status" and data == "online":
                self.last_openings = {}                   # the game's next snapshot is complete
            t = parse_time(data.get("time") if isinstance(data, dict) else None)
            return {"events": [(t, topic, Jsonb(data))]}

        return {}                                         # not stored (e.g. old game/position)


def connect_db() -> psycopg.Connection:
    while True:
        try:
            conn = psycopg.connect(DB_DSN, autocommit=True)
            log.info("database connected")
            return conn
        except psycopg.OperationalError as e:
            log.warning("database not reachable (%s), retrying in 3 s", str(e).strip().splitlines()[0])
            time.sleep(3)


def start_mqtt(inbox: queue.Queue) -> mqtt.Client:
    client = mqtt.Client(mqtt.CallbackAPIVersion.VERSION2, client_id="hub")

    def on_connect(c, _userdata, _flags, reason, _props):
        log.info("MQTT connected (%s)", reason)
        c.subscribe([("game/#", 0), ("sensors/#", 0), ("config/#", 0)])

    def on_message(_c, _userdata, msg):
        if not msg.retain:
            inbox.put((msg.topic, msg.payload.decode("utf-8", errors="replace")))

    client.on_connect = on_connect
    client.on_message = on_message
    client.connect_async(MQTT_HOST, MQTT_PORT)
    client.loop_start()                                   # reconnects on its own
    return client


def main() -> None:
    inbox: queue.Queue = queue.Queue()
    ingest = Ingest()
    conn = connect_db()
    start_mqtt(inbox)

    counts: dict[str, int] = {}
    next_stats = time.monotonic() + STATS_INTERVAL_S
    while True:
        try:
            topic, text = inbox.get(timeout=1.0)
        except queue.Empty:
            topic = None

        if topic is not None:
            try:
                batches = ingest.rows(topic, text)
            except (KeyError, TypeError, ValueError, AttributeError) as e:
                log.warning("skipped %s: unexpected payload (%r): %.200s", topic, e, text)
                batches = {}
            while batches:
                try:
                    with conn.transaction(), conn.cursor() as cur:
                        for table, rows in batches.items():
                            if rows:
                                cur.executemany(SQL[table], rows)
                                counts[table] = counts.get(table, 0) + len(rows)
                    break
                except psycopg.OperationalError as e:
                    log.warning("database lost (%s), reconnecting", str(e).strip().splitlines()[0])
                    conn.close()
                    conn = connect_db()                   # then write the same rows again
                except psycopg.Error as e:
                    log.warning("skipped %s: rejected by the database (%s)", topic, e)
                    break

        if time.monotonic() >= next_stats:
            log.info("stored in the last %d s: %s", STATS_INTERVAL_S,
                     ", ".join(f"{n} {t}" for t, n in sorted(counts.items())) or "nothing")
            counts.clear()
            next_stats = time.monotonic() + STATS_INTERVAL_S


if __name__ == "__main__":
    main()
