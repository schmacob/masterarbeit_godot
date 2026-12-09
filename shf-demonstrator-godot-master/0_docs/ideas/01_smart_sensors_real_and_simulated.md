# Idea A: Smart sensors, real hardware and simulated

Status: concept. Part of the shared architecture in [00_index.md](00_index.md).

## 1. Description and goal

The demonstrator should show sensor data from two kinds of sources, side by side and in the same
format:

* **Simulated sensors** whose values are derived from what happens in Godot: where the people
  are, which doors and windows are open, what the user interacts with. Examples: a PIR motion
  sensor fires when a person walks inside its detection area; a contact sensor mirrors a door;
  CO2 rises in an occupied room with closed windows.
* **Real hardware sensors** (Zigbee, Wi-Fi/ESPHome, possibly the existing Smart Home Forensik
  installation) that measure the physical world, for example a motion sensor and a door contact
  mounted at the demonstrator stand.

Goal: visitors see that "walking through the virtual house" and "walking past the real stand"
produce the same kind of data, which then flows into Grafana (idea B), can be replayed (idea E)
and analysed (idea F).

Non-goals: building custom sensor hardware; controlling actuators (lights, locks) - possible later
through the same bus, but not part of this idea.

## 2. Current state (from the code)

* `sensor_sim/` already simulates **motion** (`MotionSensor.py`: circle around `map_position`,
  radius from `detection_area_params.radius`, fires only while a player moves, holds for
  `detection_hold_seconds`) and **contact** (`ContactSensor.py`: mirrors `door`/`window` events by
  `device_id`). It ticks every second and publishes every sensor every tick to
  `sensors/{type}/{id}`.
* The positions come from `game/position` messages, which only `godot_game` sends (through
  `HttpBridge` -> `window.parent.onGameEvent` -> `POST /api/game-event`).
* **The kiosk project `godot_game_sh3d_obj` sends nothing**, has no room polygons, and its
  openings have numeric ids that do not match `sensors.json` (`front-door`, ...).
* `config/maps/default/sensors.json` is in the coordinate frame of the old procedural house.
* No real sensors are connected to this stack. The `SHF-SHoT` Grafana dashboard in
  `grafana_setup/dashboards/` shows that a real installation exists elsewhere, writing to
  InfluxDB with measurements `motionSensor`, `doorSensor`, `windowSensor`, `temperatureSensor`,
  `vocSensor`, `powerSensor` and a `location` tag.

## 3. What lives where (design principle applied)

| Godot (`godot_game_sh3d_obj`) | Backend |
|---|---|
| Reports `person.pose` (world metres, throttled) | Converts poses to rooms (room polygons from the map package) |
| Reports `opening.state` when a user toggles a door/window | Decides which sensors exist and are active (ideas C, D) |
| Reports `interaction` (later: kettle, light switch, item pick-up) | Simulates every sensor type, adds noise, latency, battery, packet loss |
| Executes `person.goal` (walks a virtual resident via the navmesh) | Decides routines for virtual residents (when nobody plays) |
| Optionally shows diegetic feedback (a lamp lights up when a light sensor/switch is on) | Normalises real sensors to the same message format, stores everything |

Godot never computes "is this person in the kitchen" or "would this PIR see them". It reports
facts; the simulator interprets them.

## 4. Sensor model

### 4.1 Sensor catalogue (per map, `config/maps/{map_id}/sensors.json`, version 2)

```json
{
  "version": 2,
  "map": "sh3d-home",
  "frame": "world_m",
  "sensors": [
    {
      "sensor_id": "kitchen-pir-01",
      "type": "motion",
      "source": "sim",
      "label": "Kitchen PIR",
      "room": "kitchen",
      "position": [4.2, 3.1],
      "height_m": 2.2,
      "detection": { "shape": "cone", "range_m": 5.0, "fov_deg": 110, "yaw_deg": 135,
                     "clip_to_room": true },
      "behaviour": { "hold_s": 10, "p_detect": 0.95, "p_false_per_min": 0.01 },
      "report": { "on_change": true, "heartbeat_s": 60 }
    },
    {
      "sensor_id": "front-door-contact",
      "type": "contact",
      "source": "sim",
      "attached_to": "front-door",
      "room": "hallway"
    },
    {
      "sensor_id": "stand-pir-real",
      "type": "motion",
      "source": "real",
      "label": "PIR at the stand (Zigbee)",
      "binding": { "adapter": "zigbee2mqtt", "friendly_name": "stand_pir", "property": "occupancy" },
      "room": "hallway",
      "position": [1.0, 4.5]
    }
  ]
}
```

* `source: real` entries bind a physical device to a place in the virtual house, so real
  readings can be shown in the right room (in Grafana, and later in idea F).
* `clip_to_room: true` replaces wall ray-casting: a PIR only sees inside its own room polygon.
  Simple, deterministic, and needs no Godot physics.

### 4.2 Sensor types and what drives them

| Type | Simulated from | Real device examples | Value |
|---|---|---|---|
| `motion` (PIR) | pose inside detection area **and** moving; hold time | Zigbee PIR (Aqara, Sonoff SNZB-03), ESPHome PIR | 0/1 |
| `presence` (mmWave) | pose inside area, also when standing still | Sonoff SNZB-06P, HLK-LD2410 with ESPHome | 0/1 |
| `contact` | `opening.state` | Zigbee door/window contact | 0 closed / 1 open |
| `temperature`, `humidity` | slow model per room: occupants + open windows + outside temperature | Zigbee/ESPHome climate sensor | degC, % |
| `co2` / `voc` | per-room mass balance: + per occupant, - with open window | SCD4x, SGP4x with ESPHome | ppm / index |
| `power` (smart plug / meter) | `interaction` with an appliance (kettle on 2 kW for 90 s) | Shelly / Zigbee plug | W |
| `light` / `switch` | `interaction` with a switch, or room entry | Zigbee switch | 0/1 |
| `door_lock`, `bed_occupancy`, `ble_rssi` | later | | |

### 4.3 Simulation behaviour (backend)

Recommended changes to `sensor_sim` (Python, stays a separate container):

1. Load the map package: room polygons, openings, sensor catalogue (`shapely` for point-in-polygon
   and cone/room intersection).
2. **Event-driven** for binary sensors (publish on change + heartbeat), **tick-driven** for
   analogue ones (every 10-60 s), instead of publishing every sensor every second.
3. Realism knobs per sensor: detection probability, false alarms, hold time, latency, dropped
   messages, battery. These matter for idea F, where inference must cope with imperfect data.
4. Optional **virtual residents**: when the kiosk has been idle for N minutes, a routine engine
   (simple Markov chain over rooms with time-of-day weights) sends `person.goal` commands; Godot
   walks the mannequin there via the navmesh and reports real poses. The backend decides *where*,
   Godot only animates *how*. This needs `Mannequin.SMART_NAVIGATION = true` (it is currently
   `false`).

## 5. Research: tools and technologies

### 5.1 MQTT broker

| Broker | Strengths | Weaknesses | Fit |
|---|---|---|---|
| **Mosquitto** (already used) | tiny, single binary, WebSocket listener already configured on `:9001`, ACL and password files, per-listener settings | single-threaded, no clustering (irrelevant here) | **keep** |
| EMQX | MQTT 5, rule engine, clustering, dashboard | heavy for a thin client; licence changed to BSL 1.1 from v5.9 | only if a rule engine or many clients are needed |
| NanoMQ | multi-threaded, small footprint, edge bridging | younger project, no clustering | no advantage here |

Recommendation: **keep Mosquitto**. Add a password/ACL file before exposing `:9001` or `:1883`
outside the thin client (today `allow_anonymous true` and both ports are published by Compose).

### 5.2 Real sensor integration

| Option | What it is | Pros | Cons |
|---|---|---|---|
| **Zigbee2MQTT** (standalone Docker) | Zigbee coordinator stick -> MQTT, one JSON state topic per device (`zigbee2mqtt/<friendly_name>`) | widest Zigbee device support, no Home Assistant needed, JSON payloads (`occupancy`, `contact`, `temperature`, `battery`, `linkquality`), retained device list on `zigbee2mqtt/bridge/devices` | needs a coordinator stick; keep it away from USB 3 ports (2.4 GHz interference) |
| ESPHome (MQTT mode) | firmware for ESP32 sensor nodes (PIR, mmWave LD2410, CO2) | cheap, flexible, publishes `<prefix>/binary_sensor/<name>/state` | building/flashing nodes |
| Home Assistant + MQTT Statestream | full smart-home hub; statestream publishes every entity state to MQTT | handles any ecosystem (Wi-Fi, BLE, Homematic, cloud) | large dependency, another UI to maintain; JSON-quoted states |
| Node-RED | low-code flows | quick prototyping of mappings, many nodes | logic hidden in flows, harder to test and version |
| Bridge from the existing InfluxDB (SHF-SHoT) | read the real lab's data | reuses an installation that already works | different store and naming; depends on that lab's network |

Recommendation: **Zigbee2MQTT standalone** for the hardware at the stand (motion + door contact +
one climate sensor is enough to tell the story), plus a **small Python normaliser** service that
maps vendor topics to `shf/v1/{session}/sensor/{sensor_id}` using the `binding` entries of the
catalogue. Home Assistant only if non-Zigbee devices must be integrated; Node-RED is fine for
experiments but the production mapping should be versioned Python. If the Smart Home Forensik
lab data should appear, add a read-only adapter (Influx -> canonical MQTT) rather than a second
Grafana datasource, so ideas E and F see one consistent store.

### 5.3 Ingest and storage

| Option | Pros | Cons |
|---|---|---|
| **Custom Python ingestor** (today inside Flask) | full control: routing by `source`, never store `replay`, session/map tagging; matches the learning goal stated in `smart-home-architecture.html` | own code to maintain |
| Telegraf `mqtt_consumer` -> `outputs.postgresql` | no code, can create tables automatically | schema follows Telegraf's tag/field model; less control over replay and dedup rules |

| Store | Pros | Cons | Fit |
|---|---|---|---|
| **TimescaleDB** (already used) | SQL, joins with config tables (recordings, active sensors), `time_bucket`, continuous aggregates, native Grafana datasource | hypertable/schema design needed | **keep** |
| InfluxDB 3 Core | fast ingest, MIT licence | Core has a per-query file limit (the old 72 h limit became a Parquet-file cap) and no compactor, which hurts long recordings and replay | not for this project |
| Prometheus | great for service health metrics | pull-based metrics, not an event store; short default retention | optional for monitoring the services themselves |

Recommendation: **custom ingestor (split out of Flask) + TimescaleDB schema v2** (see index).

### 5.4 Simulation approaches

| Option | Use |
|---|---|
| **Extend own `sensor_sim`** (position/door driven) | main path; the only one that reacts to Godot |
| Virtual residents (Markov routine) in `sensor_sim` | unattended demos, data for idea F |
| `mqtt-simulator` (DamascenoRafael, JSON-configured random publishers) | background noise sensors (outside temperature, power baseline) without code |
| CASAS datasets (WSU, motion + door + temperature in real homes, on Zenodo) | import as recordings for idea E/F: "real-world" data in the same pipeline |
| OpenSHS (open smart home simulator, research tool) | reference for dataset generation; not needed as a dependency |

### 5.5 Transport from Godot

See the comparison table in [00_index.md](00_index.md#godot---backend-contract-one-websocket).
Recommendation: **`WebSocketPeer` to a `game-gateway`** service. A minimal first step that changes
less is to copy `godot_game/project/autoload/HttpBridge.gd` into `godot_game_sh3d_obj` (it already
works with `kiosk.html`'s `window.onGameEvent`), but ideas C-F all need backend -> Godot messages,
which the JS bridge path only provides through extra callbacks and only in the web export.

For the gateway: a new small **FastAPI** service (plain WebSocket, async MQTT client) or, with
fewer moving parts, a **`flask-sock`** route in the existing Flask app (plain WebSocket, no
greenlet server required). Note that the existing Flask-SocketIO endpoint speaks the Socket.IO
protocol, which Godot does not support out of the box.

## 6. Architecture for this idea

```mermaid
sequenceDiagram
  participant G as Godot (sh3d_obj)
  participant W as game-gateway
  participant M as Mosquitto
  participant S as sensor-sim
  participant Z as Zigbee2MQTT + normaliser
  participant I as ingestor
  participant D as TimescaleDB
  G->>W: person.pose {p1, x, z}
  W->>M: shf/v1/kiosk/game/pose/p1
  M->>S: pose
  S->>M: shf/v1/kiosk/sensor/kitchen-pir-01 {value: 1, source: sim}
  Z->>M: shf/v1/kiosk/sensor/stand-pir-real {value: 1, source: real}
  M->>I: game + sensor messages
  I->>D: INSERT game_events / sensor_readings
  M-->>W: sensor/# (optional)
  W-->>G: sensor.state (analysis mode / diegetic only)
```

## 7. Interfaces

### 7.1 Godot -> gateway (WebSocket `/ws/game`, JSON text frames)

```json
{ "v": 1, "type": "hello", "ts": "2026-10-19T10:15:00.000Z",
  "data": { "client": "kiosk", "project": "godot_game_sh3d_obj", "build": "2026-10-19",
            "map": "sh3d-home", "people": ["p1", "p2", "p3"] } }
```

```json
{ "v": 1, "type": "person.pose", "ts": "2026-10-19T10:15:02.120Z",
  "data": { "person_id": "p1", "x": 4.31, "z": 2.87, "heading_deg": 92.0, "speed": 1.4,
            "controlled_by": "touch" } }
```

* Throttled to <= 5 Hz per person and only when moved > 5 cm (same rate as `godot_game`'s
  `_publish_interval`), plus one message when a person stops.
* `controlled_by`: `touch`, `resident` (virtual resident), `replay` (never sent upstream, see E).

```json
{ "v": 1, "type": "opening.state", "ts": "2026-10-19T10:15:05.400Z",
  "data": { "device_id": "front-door", "kind": "door", "open": true, "origin": "user" } }
```

```json
{ "v": 1, "type": "interaction", "ts": "2026-10-19T10:16:00.000Z",
  "data": { "person_id": "p2", "object_id": "kitchen-kettle", "action": "switch_on" } }
```

### 7.2 Gateway -> Godot

```json
{ "v": 1, "type": "welcome", "data": { "session": "kiosk", "server_time": "2026-10-19T10:15:00.010Z" } }
{ "v": 1, "type": "person.goal", "data": { "person_id": "p3", "x": 9.5, "z": 6.0, "reason": "routine" } }
{ "v": 1, "type": "sensor.state", "data": { "sensor_id": "kitchen-pir-01", "type": "motion", "value": 1 } }
```

`sensor.state` is only forwarded when the operator enabled analysis mode or for diegetic effects,
to respect the `DEV_HW_PLAN.md` rule "no numbers in the game".

### 7.3 Gateway / services -> MQTT

| Topic | Payload `data` |
|---|---|
| `shf/v1/kiosk/game/pose/p1` | `{person_id, x, z, heading_deg, speed, controlled_by, ts_client}` |
| `shf/v1/kiosk/game/opening/front-door` (retained) | `{device_id, kind, open, origin}` |
| `shf/v1/kiosk/sensor/kitchen-pir-01` | `{sensor_type, room, value, unit?, extra?}` with `source: sim/real` |

### 7.4 REST (control-api)

* `GET /api/maps/{map_id}/sensors` -> catalogue (also served statically at
  `/maps/{map_id}/sensors.json`).
* `GET /api/sensors/live?map=...` -> latest value per sensor (replaces the 5-minute dump of
  `/api/sensor`).

### 7.5 Godot changes (`godot_game_sh3d_obj`)

| File | Change |
|---|---|
| `project.godot` | add `[autoload] Backend="*res://autoload/Backend.gd"` (the project has no autoloads yet) |
| **new** `autoload/Backend.gd` | `WebSocketPeer` client: URL from `window.location` on web (`JavaScriptBridge.eval("location.host")`, `ws`/`wss` by protocol), from `--backend=` user arg on desktop; `poll()` in `_process`; reconnect with backoff; `send(type, data)`; signal `message(type, data)`; send queue while disconnected (drop poses, keep door states) |
| **new** `scripts/PoseReporter.gd` | samples group `"people"` at 5 Hz, sends `person.pose`; added by `Main.gd` after `_spawn_people()` |
| `scripts/Main.gd` | give people stable ids (`p1`..`pN`, set as meta or property next to `set_color`); add the reporter; send `hello` once the navmesh is ready |
| `scripts/Opening.gd` | add `device_id` (from `home_openings.json`); `set_open(open, origin := "user")`; new signal `state_changed(opening, origin)` |
| `scripts/OpeningsController.gd` | connect `state_changed`; send `opening.state` only for `origin == "user"`; handle incoming `opening.set` (used by E) |
| `scripts/Mannequin.gd` | `walk_to()` already exists and is enough for `person.goal`; virtual residents need `SMART_NAVIGATION = true` or a per-person flag |
| toolchain `prepare-obj.py` (Python, not Godot) | export `home_rooms.json` (room polygons + slugged names from `<room>`), stable `device_id`s for openings, and the world transform (`origin_cm` = OBJ bounding-box minimum, `unit_scale`) |

### 7.6 Web export versus desktop kiosk

| | Web / kiosk WASM | Native desktop build |
|---|---|---|
| Transport | `WebSocketPeer` to same-origin `/ws/game` (works) | same URL, given via `--backend=ws://localhost/ws/game` |
| HTTPS pages | must use `wss://` (mixed content otherwise) | n/a |
| Threads | `variant/thread_support=false` today: poll in `_process`, fine | n/a |
| Legacy path | `HttpBridge` via `JavaScriptBridge` works | `HttpBridge` only prints |

NGINX needs one new block (sketch):

```nginx
location /ws/ {
  proxy_pass http://game-gateway:8000;
  proxy_http_version 1.1;
  proxy_set_header Upgrade $http_upgrade;
  proxy_set_header Connection "upgrade";
  proxy_read_timeout 1h;
}
```

## 8. Dependencies

* Phase 0 of the index (gateway, schema v2, stable ids, rooms export).
* Idea C defines the map package that holds rooms and the sensor catalogue.
* Ideas B, D, E, F consume this idea's data.

## 9. Open questions

1. Which real sensors are available, and which ecosystem does the Smart Home Forensik lab use
   (the `SHF-SHoT` dashboard suggests a custom InfluxDB pipeline)? Should its data appear here?
2. Where are real sensors mounted relative to the virtual house? (The `binding` + `position`
   fields assume a "this real PIR stands for the hallway" mapping.)
3. Should real and simulated sensors of the same room both feed idea F, or be shown separately?
4. Do we need per-visitor sessions on the kiosk (for example a new session id per idle reset), or
   one continuous `kiosk` session?
5. Gateway as its own FastAPI service, or a `flask-sock` route in Flask first?
6. Privacy: real sensors at a public stand record visitors. Retention period and signage?

## 10. Effort estimate (rough)

| Work package | PD |
|---|---|
| Gateway (WS <-> MQTT, sessions, validation) + NGINX route | 2-3 |
| `Backend.gd`, `PoseReporter.gd`, opening/person ids in `godot_game_sh3d_obj` | 2-3 |
| `prepare-obj.py`: rooms, stable ids, transform | 1-2 |
| Schema v2 + ingestor split | 2-3 |
| `sensor_sim` v2: catalogue v2, rooms, cones, event-driven, analogue models | 4-7 |
| Virtual residents (routine engine + `person.goal`) | 2-3 |
| Real sensors: Zigbee2MQTT + normaliser + 3 devices | 2-4 (plus hardware lead time) |
| **Total** | **15-25** |

## 11. Sources

* Godot WebSocket / WebRTC in web exports: <https://docs.godotengine.org/en/4.4/tutorials/networking/websocket.html>,
  <https://docs.godotengine.org/en/4.2/tutorials/networking/webrtc.html>,
  <https://docs.godotengine.org/en/4.1/classes/class_websocketpeer.html>
* `godot-mqtt` (GDScript MQTT client, TCP and WebSocket, MIT): <https://github.com/goatchurchprime/godot-mqtt>
* Broker comparisons (vendor-written, EMQX): <https://www.emqx.com/en/blog/the-ultimate-guide-to-mqtt-broker-comparison>,
  <https://www.emqx.com/en/blog/mosquitto-vs-nanomq-2023-mqtt-broker-comparison>
* Mosquitto configuration (ACL, password file, per-listener settings): <https://mosquitto.org/man/mosquitto-conf-5.html>,
  <https://man.archlinux.org/man/mosquitto.conf.5.en>
* Zigbee2MQTT topics and messages: <https://www.zigbee2mqtt.io/guide/usage/mqtt_topics_and_messages.html>;
  occupancy example device: <https://www.zigbee2mqtt.io/devices/SNZB-06P.html>
* Zigbee2MQTT vs ZHA, standalone operation: <https://computingforgeeks.com/zha-vs-zigbee2mqtt/>,
  <https://pimylifeup.com/docker-zigbee2mqtt/>
* ESPHome LD2410 presence sensor: <https://esphome.io/components/sensor/ld2410/>
* Home Assistant MQTT Statestream: <https://www.home-assistant.io/integrations/mqtt_statestream>
* Telegraf MQTT -> PostgreSQL/TimescaleDB: <https://www.influxdata.com/integrations/mqtt-timescaledb/>,
  <https://www.tigerdata.com/learn/mqtt-to-postgresql>
* InfluxDB 3 Core limits: <https://community.influxdata.com/t/announcing-influxdb-3-enterprise-free-for-at-home-use-and-an-update-on-influxdb-3-core-s-72-hour-limitation/56109>,
  <https://community.influxdata.com/t/influxdb-3-core-seems-to-ignore-the-72-hour-query-time-range-limit/57443>
* InfluxDB vs Prometheus / TimescaleDB (vendor pages): <https://www.influxdata.com/comparison/influxdb-vs-prometheus/>,
  <https://www.influxdata.com/comparison/influxdb-vs-timescaledb/>
* `mqtt-simulator`: <https://github.com/damascenorafael/mqtt-simulator>
* CASAS datasets: <https://www.zenodo.org/records/17180309>, <https://github.com/WSU-CASAS>
* OpenSHS: <https://www.mdpi.com/1424-8220/17/5/1003>
* flask-sock: <https://blog.miguelgrinberg.com/post/add-a-websocket-route-to-your-flask-2-x-application>
* FastAPI WebSocket + MQTT patterns: <https://pypi.org/project/fastapi-websocket-pubsub>,
  <https://lightrun.com/answers/tiangolo-fastapi-question-using-mqtt-with-fastapi>
