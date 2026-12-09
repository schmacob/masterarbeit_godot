# Future feature ideas: index and shared reference architecture

Status: **concept / ideas, not decisions.** Written 2026-10-19 against branch `dev_hw`
(working tree with uncommitted changes in `godot_game_sh3d_obj/project/scripts/`).

This folder holds one concept document per idea, plus this index. Every idea fits into
**one shared backend architecture** (described below), so the ideas can be built in any order
without redesigning the plumbing each time.

| # | Idea | File | Size (rough) |
|---|---|---|---|
| A | Smart sensors, real hardware and simulated | [01_smart_sensors_real_and_simulated.md](01_smart_sensors_real_and_simulated.md) | L (15-25 PD) |
| B | Two monitors: Godot game + Grafana dashboard | [02_dual_monitor_grafana.md](02_dual_monitor_grafana.md) | S-M (4-8 PD) |
| C | Several maps (floor plans / houses) selectable | [03_map_selection.md](03_map_selection.md) | M (5-16 PD, two phases) |
| D | Choosing which sensors are used / placed | [04_sensor_selection.md](04_sensor_selection.md) | M (5-9 PD) |
| E | Time manipulation: record, replay, slider, speed | [05_time_manipulation_replay.md](05_time_manipulation_replay.md) | L (9-14 PD) |
| F | Probability of occupant movement (heatmap, path) | [06_movement_probability.md](06_movement_probability.md) | M-L (8-20 PD) |

PD = person-days for one developer who already knows this repository. The estimates are for
orientation only; they assume the shared foundations (Phase 0 below) are done once and not
re-counted in every idea.

---

## 1. What the code does today (verified)

This is the baseline every concept builds on. It was read from the files, not from older plans.

### Deployments

| | Web deployment | Hardware kiosk (`dev_hw`) |
|---|---|---|
| Entry page | `frontend/index.html` (33 % Chart.js dashboard + 67 % Godot iframe) | `frontend/kiosk.html` (fullscreen iframe only), the NGINX default index |
| Godot build | `godot_game` exported to `frontend/godot/` | `godot_game_sh3d_obj` exported to `frontend/godot-obj/` |
| Display | any browser | Dell thin client, Chromium started by `demonstrator-setup/kiosk.service` under `cage` (one window only) |
| Backend | Docker Compose: `nginx`, `flask`, `mqtt-broker` (Mosquitto, 1883 + WebSocket 9001), `timescaledb`, `sensor_sim`, `grafana` | same stack, on the thin client |

Both Godot projects are Godot **4.3** and are exported as **WebAssembly** (`make build-game`,
`make build-game-obj`). Web exports can only use HTTP(S), WebSocket and WebRTC; there is no raw
TCP/UDP, so no plain MQTT on port 1883 from the browser. `godot_game_sh3d_obj` also has a
`Linux/X11` export preset, and a native build exists in `build/sh3d-viewer.x86_64`, but the
kiosk does not use it.

### The two Godot projects

| | `godot_game` (web) | `godot_game_sh3d_obj` (kiosk) |
|---|---|---|
| Scene source | procedural: `house.json` + `visual.json` fetched over HTTP at runtime from `/config/maps/{map}/` | Sweet Home 3D OBJ (`res://home/home.obj`), imported **at edit time** and packed into the `.pck`; `prepare-obj.py` writes `home_openings.json` and `home_scene.json` |
| Semantics | room polygons, door/window `device_id`s, sensor overlays from `sensors.json` | one house mesh; 12 openings with **numeric** ids (export order); no rooms; no sensors |
| People | capsule `Player.gd`, drag to move | 3 `Mannequin.gd` (Quaternius glTF people), **multi-touch**: each finger steers the nearest person; `SMART_NAVIGATION` switch (currently `false`: straight line, slide along walls, navmesh only keeps them on the floor) |
| Doors/windows | click near a door when a player is close | `OpeningsController` shows an animated `DoorPrompt` badge near people; tap toggles `Opening.set_open()`, which swings the leaf and moves a `NavigationLink3D` between `OPEN_LAYER`/`SHUT_LAYER` |
| Backend link | `HttpBridge` autoload: `JavaScriptBridge.eval("window.parent.onGameEvent(...)")` -> parent page -> `POST /api/game-event`; also `notifySensorSelection` / `notifyMapChange` callbacks from the page | **none**: no autoload, no events, no HTTP |

### Data pipeline

```
Godot (godot_game only) --JS bridge--> page --POST /api/game-event--> Flask --MQTT game/{type}--> sensor_sim
sensor_sim --MQTT sensors/{type}/{id} (1 s tick)--> Flask --> INSERT sensor_readings + Socket.IO "sensor_update"
Grafana --SQL--> TimescaleDB
```

* Flask accepts event types `position`, `door`, `window`, `map` and publishes `game/{type}` with
  envelope `{"time": ..., "payload": ...}`; `/api/heartbeat` publishes `game/heartbeat`.
* `sensor_sim` keeps player positions, simulates **motion** (circle radius + hold time) and
  **contact** (mirrors door/window state by `device_id`) from `config/maps/{map}/sensors.json`,
  and reloads on `game/map`.
* TimescaleDB table: `sensor_readings(time, location, sensor_type, value, map)`; `location`
  actually stores the sensor id.

### Findings that affect all ideas

1. **The kiosk game emits nothing.** `godot_game_sh3d_obj` has no bridge, so on the hardware the
   simulator never sees a person and only `kiosk.html` heartbeats reach the backend.
2. **Coordinate frames do not match.** `config/maps/default/sensors.json` is in the frame of the
   old procedural 15 m x 10 m house. The Sweet Home 3D house is placed with its OBJ bounding-box
   minimum at the origin (`Main.gd`: `mi.position = -aabb.position * UNIT_SCALE`), so positions,
   room polygons and sensor positions need one documented transform per map.
3. **No stable ids in the SH3D project.** Opening ids are export indices (0..11) and change when
   the plan is edited; `sensors.json` refers to `device_id`s like `front-door` that do not exist
   there. Rooms exist in the `.sh3d` (`prepare-obj.py` already iterates `<room>` elements) but
   are not exported.
4. **Grafana is not provisioned.** `docker-compose.yml` mounts the empty, root-owned `./grafana/`
   instead of `./grafana_setup/` (already noted in `DEV_HW_PLAN.md` A1). The provisioned
   dashboards also filter on a `session_id` column that the current schema does not have, and
   `SHF-SHoT-*.json` queries an InfluxDB datasource (uid `P951FEA4DE68E13C5`) that is not
   provisioned here. That dashboard shows what the **real** sensor setup of the Smart Home
   Forensik project measures (`motionSensor`, `doorSensor`, `windowSensor`, `temperatureSensor`,
   `vocSensor`, `powerSensor`, tagged by `location`), which is useful input for idea A.
5. **MQTT client ids.** Both `flask_app/src/MQTTClient.py` and `sensor_sim/src/MQTTClient.py`
   assign `client_id = "flask_app"` after constructing the paho client. Depending on the paho
   version this is either ignored (random id) or both clients share the id and the broker keeps
   disconnecting one of them. Pass distinct ids to the constructor.
6. **Topic naming drift.** `SENSOR_SIMULATOR_TASKS.md` and `GODOT.md` describe session-scoped
   topics (`game/{session_id}/...`); the code uses `game/{type}` and `sensors/{type}/{id}`
   without a session.
7. **Plan conflict to resolve consciously.** `DEV_HW_PLAN.md` says the kiosk game shows *no*
   sensor data, overlays or map picker ("Grafana owns all of that"). Ideas C, D, E and F need
   some of that. The concepts below keep the default kiosk view free of data, and put new
   controls into an HTML **operator panel** and new overlays into an explicit **analysis mode**.
8. **Monitor numbering.** The idea list says "monitor 1 = Godot, monitor 2 = Grafana";
   `DEV_HW_PLAN.md` says the opposite. The numbering does not matter; what matters is that the
   touchscreen is mapped to the Godot output (see idea B).

---

## 2. Design principle

> **Most logic lives outside Godot.** Godot is a *visualiser* (it shows the house, people,
> doors, and optionally overlays) and an *event source* (it reports what people and users did).
> Everything that decides, simulates, stores, infers, schedules or replays is a backend service.

Concretely:

| In Godot | In the backend |
|---|---|
| Rendering the house, people, doors, overlays | Which map is active, which sensors exist and are active |
| Walking animation and navmesh path following | Where virtual residents *want* to go (routines) |
| Reporting poses, door toggles, interactions (raw facts, world metres) | Which room a position is in, what a sensor would detect |
| Applying commands: load map X, open door Y, show ghost at Z, draw heatmap H | Sensor simulation, normalising real sensors, storage |
| Minimal touch UI that already exists (door badges) | Recording, replay clock, inference, Grafana control |

Reasons: the same backend serves the web build and the kiosk build; Python services can be
tested without a GPU; both Godot projects stay thin and replaceable; and logic does not have
to be written twice in GDScript, since `godot_game` and `godot_game_sh3d_obj` are independent
projects that share no code.

---

## 3. Shared reference architecture

```mermaid
flowchart LR
  subgraph Client["Browser or kiosk (thin client)"]
    G["Godot game<br/>(visualiser + event source)"]
    K["kiosk.html / index.html<br/>+ operator panel (HTML)"]
    GW2["Grafana window<br/>(kiosk mode)"]
  end

  subgraph Backend["Docker Compose backend"]
    NG["nginx<br/>static, /api, /ws, /config, /maps"]
    GGW["game-gateway<br/>WebSocket <-> MQTT"]
    API["control-api (Flask)<br/>maps, sensors, scenario,<br/>recordings, replay commands"]
    MQ[("Mosquitto<br/>shf/v1/...")]
    SIM["sensor-sim<br/>(simulated sensors,<br/>virtual residents)"]
    ADP["sensor adapters<br/>(Zigbee2MQTT + normaliser,<br/>optional Home Assistant)"]
    ING["ingestor"]
    DB[("TimescaleDB")]
    REP["replay service<br/>(replay clock)"]
    INF["inference service<br/>(HMM / particle filter)"]
    GRA["Grafana"]
  end

  KC["kiosk-controller<br/>(host, systemd)"]

  G <-- "WS /ws/game (JSON)" --> NG
  K <-- "REST /api" --> NG
  NG <--> GGW
  NG <--> API
  GGW <--> MQ
  API <--> MQ
  API <--> DB
  SIM <--> MQ
  ADP --> MQ
  MQ --> ING --> DB
  REP <--> DB
  REP <--> MQ
  INF <--> MQ
  INF --> DB
  GRA --> DB
  GW2 --> GRA
  KC -- "subscribe state" --> MQ
  KC -- "Chrome DevTools: navigate" --> GW2
```

### Services

| Service | New / existing | Responsibility | Used by ideas |
|---|---|---|---|
| `nginx` | existing | static files, `/api` -> control-api, **new** `/ws/` -> game-gateway, `/maps/` map packages | all |
| `game-gateway` | **new** (or a `flask-sock` route inside Flask at first) | the only endpoint Godot talks to: one plain WebSocket, JSON messages, validation, session tagging, bridge to MQTT | A, C, D, E, F |
| `control-api` | existing Flask, extended | REST for maps, sensor catalogue, active scenario, recordings, replay commands; writes retained `state/active` | B, C, D, E |
| `Mosquitto` | existing | internal bus; canonical topics below | all |
| `sensor-sim` | existing `sensor_sim`, extended | simulated sensors from poses/doors/rooms; optional virtual residents | A, D, E |
| sensor adapters | **new** | real hardware: Zigbee2MQTT (and/or ESPHome, Home Assistant) + a small normaliser to the canonical format | A |
| `ingestor` | split out of Flask (`handle_mqtt_message`) | MQTT -> TimescaleDB for sensors, game events, inference | A, E, F |
| `TimescaleDB` | existing, schema v2 | single store for everything the demonstrator shows or replays | all |
| `replay` | **new** | replay clock (cursor, speed, play/pause), re-publishes history | E (F) |
| `inference` | **new** | occupancy / movement probability from sensor streams | F |
| `Grafana` | existing, provisioning fixed | dashboards for monitor 2 and the web page | B, C, D, E, F |
| `kiosk-controller` | **new**, host side | starts/places windows, follows `state/active` and steers the Grafana window (URL, time range) | B, C, E |

### Canonical MQTT topics (proposal)

Prefix `shf/v1/{session}/`. `{session}` is `kiosk` on the hardware; in the web deployment the
gateway assigns one per browser connection, which restores the per-user isolation that the
original architecture (`smart-home-architecture.html`) intended.

| Topic (after prefix) | Publisher | Retained | Meaning |
|---|---|---|---|
| `game/pose/{person_id}` | gateway (from Godot) | no | position of a person, world metres |
| `game/opening/{device_id}` | gateway | yes | door/window open state |
| `game/interaction/{object_id}` | gateway | no | other user actions (pick up, switch, ...) |
| `game/lifecycle` | gateway | no | `hello`, `map.loaded`, disconnect |
| `sensor/{sensor_id}` | sensor-sim, adapters | no | one reading in the canonical format |
| `state/active` | control-api | yes | active map, active sensor set, mode (`live` / `replay`), analysis overlays on/off |
| `cmd/godot` | control-api, sensor-sim, replay | no | commands for Godot (`map.load`, `person.goal`, `opening.set`, ...) |
| `replay/clock` | replay | yes | cursor, speed, playing |
| `replay/game/...`, `replay/sensor/{sensor_id}` | replay | no | historical messages, same payloads as live |
| `inference/occupancy`, `inference/path`, `inference/metrics` | inference | no | probability outputs |
| `sys/heartbeat/{client}` | all | no | liveness |

Existing topics (`game/{type}`, `sensors/{type}/{id}`) can be bridged during migration: the
gateway or ingestor publishes both until `sensor_sim` and Flask are switched over.

### Canonical message envelope (MQTT payload)

```json
{
  "v": 1,
  "ts": "2026-10-19T10:15:02.120Z",
  "session": "kiosk",
  "map": "sh3d-home",
  "source": "sim",
  "data": { "sensor_type": "motion", "room": "kitchen", "value": 1 }
}
```

* `ts`: ISO 8601 UTC with milliseconds, stamped by the publisher (the gateway stamps Godot
  messages with server time and keeps Godot's own time as `data.ts_client`).
* `source`: `game`, `sim`, `real`, `replay`, `inference`. The ingestor never re-stores
  `replay` messages.
* `map`: id of the map package the data belongs to (idea C).

### Godot <-> backend contract (one WebSocket)

Godot opens **one** WebSocket to `/ws/game` (same origin as the page, through NGINX, so no
CORS; `wss://` when the page is served over HTTPS). Every frame is a JSON text message:

```json
{ "v": 1, "type": "person.pose", "ts": "2026-10-19T10:15:02.120Z", "data": { } }
```

| Direction | `type` | Introduced by |
|---|---|---|
| Godot -> backend | `hello`, `person.pose`, `opening.state`, `interaction`, `pong` | A |
| Godot -> backend | `map.loaded` | C |
| Godot -> backend | `replay.command` (only if an in-game slider is built) | E |
| backend -> Godot | `welcome`, `state.active`, `ping` | A, C, D |
| backend -> Godot | `person.goal`, `opening.set` | A (virtual residents), E |
| backend -> Godot | `map.load` | C |
| backend -> Godot | `sensor.state` (for diegetic or analysis-mode markers only) | A, D |
| backend -> Godot | `replay.clock`, `replay.frame` | E |
| backend -> Godot | `inference.occupancy`, `inference.path` | F |

Why a WebSocket gateway rather than the alternatives:

| Option | Web export | Desktop export | Backend -> Godot | Verdict |
|---|---|---|---|---|
| Existing `HttpBridge` (JS bridge -> page -> `POST /api/game-event`) | yes | **no** (prints only) | only via extra JS callbacks | keep as legacy; fine for a first "emit events" step |
| `HTTPRequest` polling | yes | yes | polling only | too slow/chatty for replay and overlays |
| **`WebSocketPeer` -> game-gateway** | yes | yes | yes, push | **recommended** |
| MQTT over WebSocket from Godot (`godot-mqtt` addon) to Mosquitto `:9001` | yes | yes (TCP or WS) | yes | good for prototypes; but Godot then knows topic layout and the broker must be exposed with ACLs |

### Coordinates and ids (shared conventions)

* **World frame** = Godot metres. `y` up; positions on the floor are sent as `{x, z}`. Origin =
  minimum corner of the house mesh bounding box, exactly as `Main.gd` places it.
* Each map package records the transform from its source (Sweet Home 3D centimetres, plan `y` =
  OBJ `z`) to the world frame, so Python services can convert without Godot:
  `world = (sh3d_cm - origin_cm) * 0.01`.
* **Stable ids**: `person_id` (`p1`, `p2`, ...), `device_id` for openings and `room_id` for rooms
  (slugs of the Sweet Home 3D names, written by `prepare-obj.py`), `sensor_id` from the sensor
  catalogue, `map_id` from the map package folder name.

### Single source of truth

| State | Owner | Where it is stored | How others learn about it |
|---|---|---|---|
| Map packages (geometry, rooms, openings, sensor catalogue) | toolchain (`prepare-obj.py`, `gen_godot_config.py`) | `config/maps/{map_id}/` served at `/maps/` | REST + `state/active` |
| Active map, active sensor set, mode, overlays | control-api | DB table `control_state` | retained `state/active`; gateway forwards `state.active` |
| Live poses, door states, sensor readings | Godot / sim / real sensors | TimescaleDB (via ingestor) | MQTT |
| Recordings (named time windows) | control-api | DB table `recordings` | REST |
| Replay clock | replay service | memory (+ `replay/clock` retained) | MQTT, gateway |
| Inference results | inference service | DB (room probabilities), MQTT (grids) | MQTT, gateway, Grafana |

### Database schema v2 (proposal, TimescaleDB)

```sql
CREATE TABLE sensor_readings (            -- hypertable
  time        TIMESTAMPTZ NOT NULL,
  session     TEXT NOT NULL DEFAULT 'kiosk',
  map         TEXT NOT NULL,
  sensor_id   TEXT NOT NULL,
  sensor_type TEXT NOT NULL,
  room        TEXT,
  source      TEXT NOT NULL,              -- sim | real
  value       DOUBLE PRECISION,
  extra       JSONB                        -- battery, lux, raw vendor payload ...
);
CREATE TABLE game_events (                -- hypertable: poses, openings, interactions
  time TIMESTAMPTZ NOT NULL, session TEXT, map TEXT,
  kind TEXT, entity_id TEXT, x REAL, z REAL, data JSONB
);
CREATE TABLE recordings (id SERIAL PRIMARY KEY, session TEXT, map TEXT, name TEXT,
  t_start TIMESTAMPTZ, t_end TIMESTAMPTZ, sensor_set JSONB, notes TEXT);
CREATE TABLE control_state (key TEXT PRIMARY KEY, value JSONB, updated TIMESTAMPTZ);
CREATE TABLE inference_room_prob (        -- hypertable
  time TIMESTAMPTZ NOT NULL, session TEXT, map TEXT, method TEXT, room TEXT, p REAL);
```

The Grafana dashboards then filter by `session`, `map`, `source` and `sensor_id` variables.

### Web export versus desktop kiosk (summary)

| Constraint | Web (WASM in browser) | Kiosk today (WASM in Chromium) | Kiosk alternative (native Linux build) |
|---|---|---|---|
| Protocols from Godot | HTTP(S), WebSocket, WebRTC | same | anything (TCP, UDP, MQTT, WS) |
| `JavaScriptBridge` | yes | yes | no |
| Renderer | Compatibility (WebGL2) only | same | Forward+ / Vulkan if the GPU supports it |
| HTML UI around the game | yes (`index.html`) | yes (`kiosk.html`) | no, UI would have to be in Godot |
| Backend URL | derived from `window.location` | same | command-line user arg (`OS.get_cmdline_user_args()`, as `--shot` already does) |

Recommendation: stay on the WASM build in Chromium for the kiosk (matches `DEV_HW_PLAN.md`), use
only WebSocket and HTTP from Godot, and put new controls into HTML around the game. That keeps
both deployments identical from the backend's point of view.

---

## 4. Dependencies between ideas

```mermaid
flowchart TD
  P0["Phase 0: foundations<br/>(gateway, schema v2, ids, Grafana provisioning)"]
  A["A: sensors real + simulated"]
  B["B: dual monitor + Grafana"]
  C["C: map selection"]
  D["D: sensor selection"]
  E["E: record / replay"]
  F["F: movement probability"]
  P0 --> A
  P0 --> B
  A --> B
  A --> D
  C --> D
  A --> E
  B --> E
  A --> F
  C --> F
  D -.improves.-> F
  E -.offline analysis.-> F
```

| | needs | helps |
|---|---|---|
| A | Phase 0 | everything (it produces the data) |
| B | Phase 0, A for content | E (time control), F (Grafana view of probabilities) |
| C | Phase 0 | D, F (per-map catalogue and room graph) |
| D | A, C (catalogue per map) | F (what-if: which sensors reveal what), E (re-simulation with another set) |
| E | A (stored game events + readings), B (Grafana time control) | F (smoothing over the whole recording, ground truth comparison) |
| F | A, C (rooms, walkable area) | the demonstrator's research story (Smart Home Forensik: what do sensors reveal) |

## 5. Suggested phasing

| Phase | Content | Outcome |
|---|---|---|
| 0 | Fix Grafana provisioning mount and `session_id` mismatch; distinct MQTT client ids; schema v2; `prepare-obj.py` exports rooms, stable `device_id`s and the world transform; `game-gateway` + `Backend` autoload in `godot_game_sh3d_obj` | kiosk game feeds the pipeline again |
| 1 | A (simulated sensors on the SH3D house, first real sensors) + B (two windows, kiosk dashboard) | `DEV_HW_PLAN.md` acceptance criteria reachable with live data |
| 2 | C phase 1 (maps baked into the build) + D (operator panel, scenarios) | demos with different houses and sensor sets |
| 3 | E (recordings, replay clock, ghosts, Grafana time sync) | "rewind the last 10 minutes" |
| 4 | F (room-level HMM first, then grid heatmap), C phase 2 (runtime map packages) | "what the sensors reveal about you" |

## 6. Related documents in the repository

* `smart-home-architecture.html`: original learning architecture (NGINX, Flask, Redis, Mosquitto,
  custom subscriber, TimescaleDB, Grafana, Godot web export). The reference architecture above
  keeps all of it and adds services next to it.
* `ROADMAP.md`: phases 1-6 of the web project (phase 5 Godot integration, phase 6 Grafana).
* `DEV_HW_PLAN.md`: two-monitor kiosk, visuals, interaction popups (written for `godot_game`;
  the kiosk now shows `godot_game_sh3d_obj`).
* `SENSOR_SIMULATOR_TASKS.md`: original simulator task list and topic table.
* `godot_game/GODOT.md`, `godot_game_sh3d_obj/README.md`: per-project notes.
* `grafana_setup/README.md`: provisioning and dashboard notes.
