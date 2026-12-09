# Idea E: Time manipulation, record and replay sensor data

Status: concept. Part of the shared architecture in [00_index.md](00_index.md).

## 1. Description and goal

Record a time frame of what happened (people moving, doors opening, sensor readings) and play it
back: with a time slider, faster or slower, paused, stepped. During playback, Godot shows the
recorded people as "ghosts" walking through the house, and Grafana shows the same moment of the
sensor data, so visitors can connect "what happened" with "what the sensors saw".

Goals:

* **Record**: mark a time window (start/stop button, or "keep the last 5 minutes").
* **Replay**: play, pause, seek, speed 0.25x to 60x, step, loop.
* **Synchronised views**: Godot (ghosts, door states, optional trails) and Grafana (charts up to
  the replay cursor) follow one replay clock.
* **Re-simulation** ("what-if"): feed a recorded walk through the simulator again with another
  sensor set (idea D) and compare what idea F can infer.

Non-goal: editing recordings; long-term archive management beyond simple retention rules.

## 2. Current state (from the code)

* TimescaleDB stores only `sensor_readings(time, location, sensor_type, value, map)`. **Game
  events (positions, doors) are not stored**: Flask publishes them to MQTT and only
  `sensor_sim` consumes them. Without them a replay could not show people.
* There is no notion of a recording or session on `dev_hw` (session management was removed).
* Grafana dashboards use relative ranges (`now-5m`, `now-15m`) with 1-5 s refresh.
* Godot can already set doors programmatically (`Opening.set_open()`), and people can be moved
  programmatically (`Mannequin.walk_to()`, or by setting `global_position`).

## 3. Concepts

### 3.1 Recording = bookmark + frozen copy

Everything is stored continuously (idea A, schema v2: `sensor_readings`, `game_events`). A
**recording** is a named time window plus metadata (map, scenario versions, notes). When a
recording is stopped, its rows are copied into `rec_sensor_readings` / `rec_game_events` (keyed by
`recording_id`), so a retention policy can drop old live data (TimescaleDB drops whole chunks by
age and cannot spare a window) without losing recordings.

### 3.2 One replay clock

The **replay service** is the only authority for replay time:

```
state = { recording_id, mode: review|resimulate, cursor, speed, playing, loop, t_start, t_end }
```

All UIs (operator panel, optional Godot slider) send commands to it; all views (Godot, Grafana,
inference) follow its `replay/clock`. No view keeps its own replay timer.

### 3.3 Modes

| Mode | What happens | Live inputs |
|---|---|---|
| **Review** | ghosts in Godot at recorded poses, doors in recorded state, Grafana shows the recording window up to the cursor | live touch steering paused, live people hidden, simulator idle; real sensors keep being stored but are not shown |
| **Re-simulate** | recorded poses/doors are published on `replay/game/...`; `sensor-sim` (with the chosen scenario) produces new readings tagged with a `run_id`; can run faster than real time | same as review |
| **Rewind live** | shortcut: a temporary recording of the last N minutes, played in review mode, then back to live | paused while replaying |

### 3.4 Seeking

Seek must reconstruct state at the cursor, not just stream from it:

* opening states: last `game_events` row per `device_id` with `time <= cursor` (`DISTINCT ON`);
* sensor values: last reading per `sensor_id` with `time <= cursor`;
* poses: interpolation between the two samples around the cursor.

### 3.5 Speed

* Poses are sent to Godot at a fixed 10 Hz of wall time regardless of speed; Godot interpolates.
* At high speed, sensor events are aggregated per frame (`events` list) instead of one message
  each.
* Ghost animation: `Mannequin._move()` scales the walk animation with speed but clamps it to
  0.5-1.5, so above about 3x ghosts should glide (no walk cycle) or be drawn as dots with trails.

## 4. Research: tools and technologies

### 4.1 Storage and queries

| Feature (TimescaleDB) | Use here |
|---|---|
| hypertables | `game_events`, `sensor_readings`, `rec_*` |
| `time_bucket()` | downsampling at high playback speed and for overview charts |
| continuous aggregates | precomputed per-minute summaries for long recordings (real-time aggregation is disabled by default in recent versions, so query the raw table for the recent edge) |
| `DISTINCT ON (...) ORDER BY time DESC` | state reconstruction at a seek position |
| retention / compression policies | drop or compress old live chunks; recordings live in `rec_*` |

### 4.2 Record/replay tooling

| Tool | What it does | Fit |
|---|---|---|
| `mqtt-recorder` (Python) | records topics to CSV, replays them, loop option; no documented speed factor | debugging broker traffic |
| `mqtt_logger` (Python) | MQTT -> SQLite, `Playback.play(speed=2)` | debugging, offline experiments |
| `mqtt-recorder-rs` (Rust) | record/replay with `--speed` | debugging |
| **Custom replay service on TimescaleDB** | reads the DB, owns the clock, publishes frames, handles seek and modes | **recommended**: the data already lives in the DB, and seek/state reconstruction/re-simulation are domain logic the generic tools do not have |

### 4.3 Keeping Grafana in sync

| Option | How | Pros | Cons |
|---|---|---|---|
| **a. Navigate once per load/seek** | kiosk-controller sets `from=<t_start>&to=<t_end>` (epoch ms) via Chrome DevTools `Page.navigate` (idea B) | exact original timestamps | reload on every seek |
| **b. Cursor-driven SQL** | panels add `AND time <= (SELECT cursor FROM replay_state)` and refresh every 1 s; an annotation query `SELECT cursor AS time, 'now' AS text FROM replay_state` draws the cursor line | no reloads while playing; charts "grow" with the cursor | dashboards need a replay variant (`$mode` variable) |
| c. Time-shifted re-publication | replay writes rows with `time = now - offset` into a `replay_readings` table; live dashboards (`now-15m`) show it moving | works with unchanged live dashboards | timestamps no longer original; confusing for analysis |
| d. Grafana Live push | replay pushes frames to `/api/live/push/replay` | sub-second | no history in the panel; seek empties the panel |

Recommendation: **a + b** (navigate to the recording window once, then let cursor-driven queries
and the annotation follow the clock). Use the annotations API to mark recordings permanently
(`POST /api/annotations` with `time`/`timeEnd` = recording window, tag `recording`).

### 4.4 Data to replay that was not recorded here

The CASAS datasets (Washington State University; real homes with PIR motion, door and
temperature sensors, some with activity labels, published on Zenodo) can be imported as
recordings. They have their own floor plans, so a matching map (idea C, YAML or SH3D) is needed;
that would make a strong demo: "this is real data from a real home, replayed in our twin".

## 5. Interfaces

### 5.1 REST (control-api; replay commands are forwarded to the replay service)

| Method + path | Body / result |
|---|---|
| `POST /api/recordings/start` | `{"name": "Demo 14:00"}` -> `{"id": 12, "t_start": "..."}` |
| `POST /api/recordings/{id}/stop` | -> `{"t_end": "...", "rows": 41230}` (copies into `rec_*`) |
| `POST /api/recordings/quick` | `{"last_s": 300}` -> new recording of the last 5 minutes |
| `GET /api/recordings?map=sh3d-home` | list |
| `GET /api/recordings/{id}/export?format=jsonl` | file download (one envelope per line) |
| `POST /api/recordings/import` | upload JSONL or a CASAS file + target map |
| `POST /api/replay/load` | `{"recording_id": 12, "mode": "review"}` or `{"recording_id": 12, "mode": "resimulate", "scenario": "contacts-only"}` |
| `POST /api/replay/play` / `pause` / `stop` | `{"speed": 4}` optional |
| `POST /api/replay/seek` | `{"cursor": "2026-10-19T14:03:10Z"}` or `{"offset_s": -10}` |
| `GET /api/replay/state` | current clock |

`replay/load` also switches the map to the recording's map (idea C) and sets `state/active.mode`
to `replay`; `stop` restores `live`.

### 5.2 MQTT

| Topic (after `shf/v1/{session}/`) | Payload `data` |
|---|---|
| `replay/clock` (retained while loaded) | `{"recording_id": 12, "mode": "review", "cursor": "2026-10-19T14:03:10.400Z", "speed": 4, "playing": true, "t_start": "...", "t_end": "...", "loop": false}` |
| `replay/game/pose/{person_id}` | same as live pose + `t_orig` |
| `replay/game/opening/{device_id}` | same as live + `t_orig` |
| `replay/sensor/{sensor_id}` | recorded (review) or re-simulated (resimulate, with `run_id`) reading |

The ingestor ignores `source: replay`; re-simulated readings go to `resim_readings(run_id, ...)`.

### 5.3 Gateway <-> Godot (WebSocket)

Backend -> Godot:

```json
{ "v": 1, "type": "replay.clock",
  "data": { "recording_id": 12, "mode": "review", "cursor": "2026-10-19T14:03:10.400Z",
            "speed": 4, "playing": true, "t_start": "2026-10-19T14:00:00Z", "t_end": "2026-10-19T14:10:00Z" } }
```

```json
{ "v": 1, "type": "replay.frame",
  "data": { "cursor": "2026-10-19T14:03:10.400Z",
            "poses": [ { "person_id": "p1", "x": 4.31, "z": 2.87, "heading_deg": 92 },
                       { "person_id": "p2", "x": 9.02, "z": 6.40, "heading_deg": 180 } ],
            "openings": [ { "device_id": "front-door", "open": true } ],
            "events": [ { "sensor_id": "kitchen-pir-01", "value": 1 } ] } }
```

`openings` contains only changes, except in the first frame after a seek, which contains the
full reconstructed state. Godot -> backend, only if an in-game slider is built:

```json
{ "v": 1, "type": "replay.command", "data": { "action": "seek", "cursor": "2026-10-19T14:05:00Z" } }
```

### 5.4 Godot changes (`godot_game_sh3d_obj`)

| File | Change |
|---|---|
| **new** `scripts/ReplayController.gd` | reacts to `state.active.mode` and `replay.*`: on enter, pauses touch steering, hides/freezes live people and door badges, spawns ghosts; applies frames (lerp positions between frames, apply door changes); on exit, removes ghosts and restores live state |
| **new** `scripts/Ghost.gd` (or a flag on `Mannequin`) | remote-controlled person: no physics/navigation, position set directly, translucent tint (via `Appearance.set_accent` / material alpha), optional trail (`ImmediateMesh` line of the last N seconds) |
| `scripts/Opening.gd` | `set_open(open, origin)`; with `origin == "replay"` the change is not reported upstream (prevents recorded doors being stored as new live events) |
| `scripts/OpeningsController.gd` | hide `DoorPrompt` badges while in replay; ignore taps |
| `scripts/Main.gd` | gate `_unhandled_input()` by mode; stop `PoseReporter` in replay mode |
| optional `scripts/ui/ReplayBar.gd` | slider + play/pause on the touchscreen; must use manual touch hit-testing like `DoorPrompt.gd` because `emulate_mouse_from_touch` is off; otherwise keep the slider in the HTML operator panel (recommended) |
| optional small replay banner | "Replay 14:03:10, 4x" as a diegetic-looking label; only in replay mode (does not violate the "no data in the live game" rule, because it is an analysis mode) |

### 5.5 Operator panel (HTML)

Record button with elapsed time, "last 5 min" button, recordings list, a range slider
(`<input type="range">` mapped to `t_start..t_end`), play/pause, speed buttons
(0.5x, 1x, 4x, 16x, 60x), step +-10 s, loop, mode switch review/re-simulate, scenario picker for
re-simulation (idea D).

### 5.6 Web export versus desktop kiosk

* Both: the replay stream is plain WebSocket JSON to Godot; nothing protocol-specific.
* Web deployment with several visitors: replay state is per session (`shf/v1/{session}/replay/...`),
  so one visitor's replay does not affect another's live view.
* Kiosk: Grafana sync via kiosk-controller (CDP) + cursor-driven queries; the web deployment uses
  only cursor-driven queries (no CDP), with the dashboard embedded in `index.html`.
* Performance: at 10 Hz frames with a few people, message volume is tiny; WASM without threads is
  fine.

## 6. Dependencies

* A: game events and readings must be stored (`game_events` table) with stable ids.
* B: Grafana time control (kiosk-controller, replay dashboard variant).
* C: a recording belongs to a map; loading a replay loads its map first.
* D: scenario versions stored with recordings; re-simulation uses another scenario.
* F: smoothing over a whole recording, and the probability view synchronised with the cursor;
  re-simulation runs provide the "which sensor set reveals what" comparison.

## 7. Open questions

1. Retention: how long are live data and recordings kept at a public stand (privacy, real
   sensors)? Who may export recordings?
2. Should visitors be able to rewind at the kiosk, or only the operator?
3. Should the live people disappear during replay, or stay frozen and dimmed next to the ghosts?
4. Are multiple overlapping recordings needed, or one at a time?
5. What happens if a recording's map package changed since recording (ids renamed)? Version the
   map package and store its version in the recording.
6. Is re-simulation needed in phase 1, or review mode only?

## 8. Effort estimate (rough)

| Work package | PD |
|---|---|
| `game_events` storage (if not done in A), recordings model, REST, frozen copy | 2-3 |
| Replay service: clock, frames, seek/state reconstruction, speed, loop | 3-4 |
| Godot: `ReplayController`, ghosts, input gating, no-echo openings, trails | 2-3 |
| Grafana replay dashboard (cursor-driven SQL, annotations) + kiosk-controller navigation | 1-2 |
| Operator panel replay controls | 1-2 |
| **Subtotal** | **9-14** |
| Re-simulation mode (sim subscribes to `replay/game/...`, `run_id`, comparison view) | +2-3 |
| CASAS import + matching map | +2-3 |

## 9. Sources

* TimescaleDB continuous aggregates and real-time aggregation: <https://docs.timescale.com/use-timescale/latest/continuous-aggregates/about-continuous-aggregates/>,
  <https://docs.timescale.com/use-timescale/latest/continuous-aggregates/hierarchical-continuous-aggregates>,
  <https://www.tigerdata.com/docs/use-timescale/latest/continuous-aggregates/create-a-continuous-aggregate>
* `mqtt-recorder`: <https://pypi.org/project/mqtt-recorder/1.2.0/>; `mqtt_logger` (playback speed):
  <https://pypi.org/project/mqtt_logger/0.2.5/>; `mqtt-recorder-rs`: <https://crates-io.ganymede-static.progval.net/crates/mqtt-recorder-rs/1.2.1>
* Grafana time range URL parameters (`from`, `to`, `time`, `time.window`): <https://grafana.com/docs/grafana/latest/dashboards/use-dashboards/>
* Grafana annotations HTTP API: <https://grafana.com/docs/grafana/v12.4/developer-resources/api-reference/http-api/annotations.md>
* Grafana Live HTTP push: <https://grafana.com/docs/grafana/next/setup-grafana/set-up-grafana-live/>
* Chrome DevTools Protocol from Python: <https://pypi.org/project/pychrome/>
* CASAS datasets: <https://www.zenodo.org/records/17180309>, <https://zenodo.org/records/15713190>, <https://github.com/WSU-CASAS>
