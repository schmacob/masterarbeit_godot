# Plan: native kiosk export with MQTT as the only Godot interface

Date: 2026-11-24 · Branch: `dev_hw` · Project: `godot_game_sh3d_obj`

## Goal

- The kiosk runs the **native Linux export** of `godot_game_sh3d_obj`. The web export was removed
  on 2026-11-25.
- Godot talks to the backend **only over MQTT**, using the
  [godot-mqtt](https://github.com/goatchurchprime/godot-mqtt) addon (pure GDScript, MQTT 3.1.1).
  The legacy path (`HttpBridge` → JS `onGameEvent` → `POST /api/game-event` → Flask → MQTT) is not used.
- Godot does not load config files from paths. It requests its config over MQTT.

## Phase 0: Preparation

- [x] Move the web export to legacy: `frontend/godot-obj/` and `frontend/kiosk.html` are now in
      `frontend/legacy/` (reachable at `/legacy/kiosk.html`); NGINX's default index is `index.html`
      again, as on `master`. Still buildable with `make build-game-obj-web`.
- [x] `make build-native` target using the existing "Linux/X11" preset (`export_presets.cfg`) →
      `build/sh3d-viewer.x86_64`. Built and started successfully on the dev machine (Forward+/Vulkan).
- [ ] **Go/no-go test on the thin client:** multi-touch under X11 (Wayland is experimental in
      Godot 4.3), and frame rate with Forward+ vs. Compatibility
      (`GAME_ARGS="--rendering-method gl_compatibility"` in `kiosk.env`). Also check that
      `kiosk.service` starts X on a cold boot.
- [x] Replace the browser kiosk service: `kiosk.service` (template) runs `xinit session.sh`, an
      X11 session with openbox that starts the binary fullscreen (`--screen`), maps the
      touchscreen and optionally opens Grafana. Settings live in `demonstrator-setup/kiosk.env`;
      `install_kiosk_files.sh` fills in user, UID and repo path. Restarts on exit or crash.

## Phase 1: MQTT link in Godot

- [x] Add godot-mqtt to `godot_game_sh3d_obj/project/addons/mqtt` (only `mqtt.gd`, licence and
      readme; commit `47eee87`, unmodified).
- [x] One autoload, `scripts/MqttLink.gd`, that:
  - connects to `tcp://localhost:1883` (web build: page host, port 9001), overridable with the
    user argument `-- --broker=tcp://host:1883`, and retries every 3 s (10 s connect timeout);
  - sets a last will and a retained `game/status` (`online` / `offline`); this replaces the
    heartbeat from `kiosk.html`;
  - offers `publish_json(topic, data, retain)`, `subscribe(filter, handler)` with JSON-decoded
    payloads (subscriptions are renewed after a reconnect) and the signals `connected` /
    `disconnected`. Payloads are UTF-8 (the addon itself only handles ASCII, so it runs in
    binary mode).
- Tested against the local Docker broker: connect, retained `online`, last will `offline` on
  kill, JSON/bool/number/UTF-8 payloads, `+`/`#` filters. Overlapping filters get each message
  twice (Mosquitto delivers once per matching subscription), so filters must not overlap.

## Phase 2: First topics

Positions are in world metres, on the floor plane (`x`, `z`), as placed by `Main.gd`.

Implemented in `scripts/GameBridge.gd` (final formats, decided 2026-11-25):

| # | Topic | Dir | Payload | Notes |
|---|---|---|---|---|
| 1 | `game/player_positions/pos` | out | `{"time":"2026-11-25T10:15:02.120Z","players":[{"id":"p1","x":4.21,"z":7.85,"moving":true}]}` | Retained. All people, at most 5×/s, only when something changed |
| 2 | `game/player_positions/set` | in | `{"id":"p1","x":4.2,"z":7.9}` | Walks there, like a touch (a finger holding that person lets go) |
| 3 | `game/player_positions/reset` | in | `{"players":[{"id":"p1","x":4.2,"z":7.9}]}` | Places the listed people at once, on the nearest walkable floor |
| 4 | `game/doors_windows/state` | out | `{"time":…,"openings":[{"id":"0","name":"Front door","kind":"door","open":true}]}` | Retained. All openings, only when one has finished moving and something changed |
| 5 | `game/doors_windows/set` | in | `{"id":"0","open":true}` | Like a tap on its badge; reverses a swing already running |
| 6 | `game/input_type/touch_enabled` | in | `true` / `false` (retained by the sender) | `false`: touches ignored, badges hidden; MQTT commands still work |

- Positions: world metres on the floor (`x` right, `z` down on screen), origin at the minimum corner
  of the Sweet Home 3D model, rounded to cm. Ids are strings (`"p1"`…, openings `"0"`–`"11"`).
- No `source` field: who did what follows from the `set` / `reset` / `touch_enabled` messages.
- Both state topics are also sent once after every (re)connect, so their retained values never
  describe an earlier run of the game.
- Invalid commands are ignored with a warning in `godot.log`.
- Fixed on the way: in straight-walking mode a person sent behind a wall walked on the spot for
  ever (and reported `moving` 5×/s); they now stop after 0.5 s without progress.

- [x] Implement the topics.
- [x] Tested with `mosquitto_sub` / `mosquitto_pub` against the local Docker broker.
- [ ] Check on the thin client: touch off/on with a finger on the screen, badges disappear.
- Later (Phase 3): opening ids become names from Sweet Home 3D; the SH3D door names must be made
  unique first (today they are all "Door", "Window" or "Front door").

## Phase 3: Config over MQTT

Decided 2026-11-25 (details follow in step 5 below):
- The backend publishes the active config **retained** on `config/current`; no request topic.
- The game can later ask for a change (map, settings from in-game buttons) on `config/select`;
  the backend switches and republishes `config/current`.
- Published by the new Python **hub** (not Flask, which is removed).
- Without a config the game waits and retries; it never reads config files itself.

## Phase 4: Backend follow-up

- [ ] Make `sensor_sim` read the new `game/…` topics and `config/current`, then drop the old topics
      `game/position`, `game/door`, `game/window`, `game/heartbeat`, `game/map`.
- [ ] Generate sensors from the Sweet Home 3D file (hidden sensor blocks in `Home.xml`), which the
      config-over-MQTT work enables.

## Steps from 2026-11-25

Architecture: everything talks MQTT. Flask, NGINX and the web pages are gone; a small Python
**hub** (one container) stores the MQTT topics in TimescaleDB (Python rather than Telegraf: the
payloads need shaping, commands must be stored as the record of who did what, and retained
messages must not be stored twice) and publishes the config. `sensor_sim` stays its own container.

1. [x] **Cleanup.** Removed: the procedural Godot project (`legacy/godot_game`), `frontend/`
       (web dashboard, web builds, legacy kiosk page), `nginx/`, `flask_app/` and both services,
       `config_generation/` and the procedural maps (only `config/maps/default/sensors.json` stays,
       for `sensor_sim`), the Web export preset, Mosquitto's WebSocket listener (9001), the old
       root plan documents, and `0_docs/` except `ideas/` and this plan. `sensor_sim` keeps
       running unchanged, with two fixes: it skips non-JSON messages (the retained plain-text
       `game/status` crashed it on every start) and uses its own MQTT client id (it used
       `flask_app`, so the broker kept disconnecting one of the two).
2. [x] **Hub** (`hub/hub.py`, service `hub`): stores `game/*`, `sensors/*` and `config/*` in
       TimescaleDB. Tables (`timescaledb/init/001_schema.sql`, decided 2026-11-25):
       `player_positions` (one row per person), `opening_states` (only openings that changed;
       complete after the hub starts or the game comes online), `sensor_readings`, `events`
       (commands, `game/status`, `config/*`, payload as JSONB). Retained messages are not stored.
       No raw message log (a replay rebuilds a period from positions and opening states), no
       automatic deletion for now, old data dropped. The map is fixed by `MAP=home` until the
       hub publishes `config/current` (step 5). Tested locally end to end, including a broker
       restart while the game was running.
       - Sensor messages on `sensors/<type>/<id>` now follow the game's style:
         `{"time":"…Z","id":"kitchen-pir-01","label":"…","room":"kitchen","value":0}` (flat, no
         `payload` wrapper, no `map`; the hub adds the active map).
       - Later: `sensor_sim` sends only changes (today it sends every sensor every tick).
3. [x] **Grafana dashboard** `grafana_setup/dashboards/shf-demonstrator.json` (uid `shf-demonstrator`):
       layout, German titles and styles of the original SHF-SHoT dashboard
       (`grafana_setup/reference/`), queries on the hub's tables. Grafana now mounts
       `grafana_setup/{provisioning,dashboards,img}` directly (the root-owned `grafana/` is unused).
       - Layout for the **portrait** Grafana monitor (1080 × 1920, no scrolling).
       - Grundriss (2026-11-26): **Business Charts** panel (Apache ECharts plugin
         `volkovlabs-echarts-panel` 7.2.2, preinstalled by `docker-compose.yml`) instead of a
         screenshot with markers: walls, rooms and garden drawn from the Sweet Home 3D geometry,
         doors/windows coloured by state, people with a one-minute trail (cut on jumps), faded while
         the game is offline. Data-driven, so one panel serves every map (decided over one
         dashboard per map). The geometry is a constant in the panel query for now; in step 5 the
         hub writes it from `config/current` into tables (`maps`, `rooms`, `walls`, `openings`,
         `sensors`) and the panel reads those, filtered by the active map.
       - Values are only stored on change: every query carries the last value from before the
         time range and holds the latest until now; the original's `insertNulls: 5000` is off.
       - Türkontakt / Fensterkontakt from `opening_states` (the game) until contact sensors exist.
       - Raumtemperatur, VOC-Index, Smart-Meter read `sensor_readings` types `temperature`, `voc`,
         `power`; empty until something publishes them.
       - Bewegungsmelder shows sensor ids until labels come from the config (step 5).
       - Missing: `Ostfalia.svg`, `innovation-hub.png`, `qr-code.svg` in `grafana_setup/img/`.
4. [ ] **Test on the thin client** (game, hub, database, Grafana on the second monitor).
5. [ ] **Further plans:** config over MQTT (Phase 3 above), sensors from Sweet Home 3D, ideas in
       `0_docs/ideas/`. How to enter names, rooms and sensors in Sweet Home 3D (the format the
       toolchain will read): `0_docs/howto_sweet_home_3d.md`. Agreed so far:
       - **Stable ids from Sweet Home 3D.** Doors and windows today have their position in the
         `.sh3d` as id (`prepare-obj.py`: `"id": i`), so adding or removing one shifts every later
         id and stored history ends up on the wrong opening. Sweet Home 3D gives every element a
         permanent UUID (`doorOrWindow-04a1664e-8e46-…`) that survives renaming and moving. Use its
         first 8 hex characters (`04a1664e`) as the id of openings and of sensors (hidden blocks);
         `prepare-obj.py` checks they are unique.
       - **Id and label are separate.** The label is the element's name in Sweet Home 3D
         ("Bewegungsmelder Küche", "Haustür"), freely editable; it is never derived from the id.
       - **Names live in the config, not in every message.** Readings become
         `{"time","id","value"}`, door states drop `name`. The hub writes id → label, room, kind from
         `config/current` into two small tables (`sensors`, `openings`) that Grafana joins.
