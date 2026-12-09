# Idea D: Choosing which sensors are used and placed

Status: concept. Part of the shared architecture in [00_index.md](00_index.md).

## 1. Description and goal

An operator (or a web visitor) chooses which sensors are installed in the house, for example
with a dropdown checkbox list grouped by room and type, or with presets such as "motion sensors
only" or "door contacts only". The choice changes:

* which simulated sensors produce data at all (a sensor that is not installed must not produce
  data, as in a real house);
* which sensors are shown in Grafana and, in analysis mode, in Godot;
* which evidence the movement inference of idea F may use.

The research story behind it (Smart Home Forensik): **"How much does each sensor reveal about
the people in the house?"** Record a walk once (idea E), then compare what different sensor sets
let an analyst reconstruct (idea F).

Optional extension: **placing** sensors, i.e. moving a sensor to another spot or turning it, in
an "installer mode".

## 2. Current state (from the code)

* `frontend/index.html` (web) has a sensor picker: it flattens `sensors.json` into keys like
  `motion-kitchen-pir-01`, builds a checkbox dropdown, stores the selection in `localStorage`,
  adds/removes Chart.js cards and calls `window.notifySensorSelection(...)` in the Godot iframe.
  `godot_game/Main.gd` shows/hides translucent overlay meshes (`_create_sensor_overlay`: circle or
  rectangle detection areas) accordingly.
* The selection is **display only**: `sensor_sim` still simulates every sensor in the file, and
  every reading is stored.
* `config_generation/gen_godot_config.py` generates `sensors.json` from the YAML `sensors:`
  section and from doors/windows with `is_equipped_with_sensor: true`.
* The kiosk project has no sensors, and `DEV_HW_PLAN.md` C1 removes overlays and the selection
  callback from the kiosk game. This concept therefore keeps the selector in HTML and shows
  sensor markers in Godot only in an explicit analysis mode.

## 3. Concepts

| Term | Meaning | Owner |
|---|---|---|
| **Catalogue** | every sensor that *can* exist on a map, with type, default position, detection parameters (`sensors.json` v2, idea A) | map package (idea C) |
| **Scenario** | a named subset of the catalogue plus optional overrides (position, yaw, hold time, noise) | control-api, DB |
| **Active scenario** | the scenario in effect now, with a version number that changes on every edit | control-api, retained `state/active` |
| **Preset** | a saved scenario shipped with the map (`full`, `motion-only`, `contacts-only`, `budget-3`) | map package |

Semantics per source:

| Source | Deselected means |
|---|---|
| `sim` | not simulated at all; no readings are produced |
| `real` | the device still sends (it cannot be switched off); the normaliser tags it `active: false`; dashboards and inference ignore it by default |

Every change creates a new scenario version and is stored with its timestamp, so recordings
(idea E) and inference (idea F) know exactly which sensors were active at any moment.

## 4. Research: tools and options

### 4.1 Selector UI

| Option | Pros | Cons | Fit |
|---|---|---|---|
| **HTML checkbox list in the operator panel** (extend the existing `buildPicker()` from `index.html`; group by room/type; presets as buttons) | outside Godot; already written once; easy touch sizing (64 px rows as in `DEV_HW_PLAN.md` C4) | needs a REST backend instead of `localStorage` | **recommended** |
| HTML library (Tom Select, Choices.js) | searchable multi-select out of the box, vanilla JS | dropdown-with-search is awkward on a touchscreen; another dependency | for the laptop/`/operator/` page only, if the list gets long |
| Native `<select multiple>` | no code | poor UX on touch | no |
| Godot `PopupMenu` / `MenuButton` with `add_check_item()` + `set_item_checked()` | works in a native build | check state must be toggled by own code; the kiosk project disables `emulate_mouse_from_touch`, so stock controls may not react to touch without the manual hit-testing `DoorPrompt.gd` uses | only if a native build without HTML is chosen |
| Grafana multi-value variable `var-sensor` | free | filters Grafana only; the data screen has no input | complementary, driven by kiosk-controller |

### 4.2 Authoring sensor positions

| Option | Pros | Cons |
|---|---|---|
| **Catalogue JSON per map** (generated, then hand-edited) | simple, versioned | coordinates typed by hand |
| Sensors drawn in **Sweet Home 3D** as furniture with a naming convention (for example name `sensor:motion:kitchen-pir-01`), exported by `prepare-obj.py` | positions authored visually in the same tool as the house; ends up in the same coordinate frame automatically | needs a small sensor model or box in SH3D and a parser in `prepare-obj.py` |
| YAML `sensors:` section (existing `gen_godot_config.py`) | already works for procedural maps | not for SH3D maps |
| **Installer mode in Godot** (drag a marker, rotate with a second finger) | intuitive at the stand | needs touch UI in Godot; Godot only reports the dropped position, the backend validates and stores |

Recommendation: catalogue JSON generated from SH3D furniture (or YAML) for the defaults; scenario
overrides via REST; installer mode as a later extension.

## 5. Interfaces

### 5.1 REST (control-api)

* `GET /api/maps/{map_id}/sensors` -> catalogue.
* `GET /api/scenarios?map={map_id}` -> presets + saved scenarios.
* `GET /api/scenario/active` -> `{"scenario_id": ..., "version": 17, "sensors": [...], "overrides": {...}}`.
* `PUT /api/scenario/active` body:

```json
{
  "map": "sh3d-home",
  "base": "motion-only",
  "sensors": ["kitchen-pir-01", "hallway-pir-01", "living-pir-01"],
  "overrides": {
    "hallway-pir-01": { "position": [7.8, 4.1], "detection": { "yaw_deg": 270 } }
  }
}
```

  Response `200 {"version": 18}`. control-api writes `control_state` + a row in
  `scenario_history(time, session, map, version, sensors, overrides)` and republishes
  `state/active`.
* `POST /api/scenarios` saves the current set as a named scenario.

### 5.2 MQTT

* `shf/v1/{session}/state/active` (retained) carries `sensors[]`, `scenario_version`, `overrides`.
* `sensor-sim`: (re)builds its sensor objects from catalogue + scenario; stops publishing removed
  sensors and publishes an explicit `{"value": null, "extra": {"removed": true}}` once so that
  dashboards show a gap instead of a stale value.
* normaliser (real sensors): tags readings with `extra.active` from the scenario.
* `inference`: restricts its observation model to active sensors; resets or keeps its belief
  depending on the open question below.
* kiosk-controller / Grafana: either `var-sensor=...` in the URL, or (preferred, no reload)
  panel SQL that joins the active set from `control_state`:

```sql
SELECT time, value, sensor_id AS metric
FROM sensor_readings r
WHERE $__timeFilter(time) AND session = '$session' AND map = '$map'
  AND sensor_id IN (SELECT jsonb_array_elements_text(value->'sensors')
                    FROM control_state WHERE key = 'active')
```

### 5.3 Gateway <-> Godot (WebSocket)

Backend -> Godot (forwarded from `state/active`, only rendered in analysis/installer mode):

```json
{ "v": 1, "type": "state.active",
  "data": { "map": "sh3d-home", "mode": "live", "overlays": { "analysis": true },
            "sensors": [
              { "sensor_id": "kitchen-pir-01", "type": "motion", "position": [4.2, 3.1],
                "detection": { "shape": "cone", "range_m": 5.0, "fov_deg": 110, "yaw_deg": 135 } },
              { "sensor_id": "front-door-contact", "type": "contact", "attached_to": "front-door" }
            ] } }
```

Live values for the markers come as `sensor.state` (idea A), so a marker can pulse when its PIR
fires.

Godot -> backend (installer mode only):

```json
{ "v": 1, "type": "sensor.place",
  "data": { "sensor_id": "hallway-pir-01", "x": 7.8, "z": 4.1, "yaw_deg": 270 } }
```

The gateway forwards it to control-api (REST call or `cmd/control` topic), which validates it
(inside the map, assigns the room from `rooms.json`) and creates a new scenario version. Godot
does not decide the room or whether the placement is valid.

### 5.4 Godot changes (`godot_game_sh3d_obj`)

| File | Change |
|---|---|
| **new** `scripts/SensorMarkers.gd` | builds one marker per active sensor from `state.active`: small icon mesh at `position` (height from catalogue), translucent detection area (circle/cone/box, same idea as `godot_game`'s `_create_sensor_overlay`), contact sensors as a coloured dot on the opening (`attached_to` -> `Opening` by `device_id`); pulses on `sensor.state`; hidden unless `overlays.analysis` |
| **new** (later) `scripts/SensorInstaller.gd` | installer mode: touch-drag markers using the same manual hit-testing pattern as `DoorPrompt.gd` (claims touches that start on a marker, lets all others steer people); sends `sensor.place` |
| `scripts/Main.gd` | add `SensorMarkers` node; react to `overlays` changes |
| `autoload/Backend.gd` | route `state.active` / `sensor.state` to listeners (signals) |

Rendering note: the Web export uses the Compatibility renderer, so no `Decal` nodes
(`DEV_HW_PLAN.md`); detection areas are unshaded transparent meshes slightly above the floor.

### 5.5 Operator panel (HTML, outside Godot)

* `frontend/operator/` (stand-alone page for a laptop/tablet) and the same component as a hidden
  drawer in `kiosk.html` (opened by a long press in a corner + PIN, so visitors do not open it).
* Sections: map (idea C), **sensors** (presets + checkbox list grouped by room, with type icons and
  "real"/"sim" badges), mode/analysis toggle, replay controls (idea E).
* Talks only to control-api (REST); listens to `state/active` via a small read-only WebSocket or
  polling, so several operator pages stay in sync.

### 5.6 Web export versus desktop kiosk

* Web deployment: `index.html` replaces its `localStorage` picker by the REST scenario of the
  visitor's session; `godot_game` can keep its overlay code but should read the catalogue v2.
* Kiosk: operator drawer in `kiosk.html` + `/operator/`; Godot only renders markers in analysis
  mode.
* Native build: would need the selector in Godot (see 4.1), one more reason to stay on WASM.

## 6. Dependencies

* A: catalogue v2, simulator that obeys the active set, normaliser for real sensors.
* C: catalogue and presets per map; changing the map resets the scenario.
* E: recordings store the scenario version(s); "re-simulate a recording with another sensor
  set" needs the replay service to feed recorded poses into `sensor-sim`.
* F: observation model restricted to active sensors; comparison runs over several scenarios.
* B: Grafana filtering by active set.

## 7. Open questions

1. When the set changes during a live session, should idea F's belief be reset or continue?
2. Should deselected real sensors still be stored (for later analysis) or dropped?
3. Is placement (installer mode) needed, or are fixed positions plus on/off enough?
4. How many sensors per map are realistic? (Decides between a plain list and a searchable list.)
5. Who may change the set at the public kiosk: anyone (as a game element) or only the operator?
6. Should scenarios have a "cost" or "privacy score" shown to visitors (gamification of the
   trade-off)?

## 8. Effort estimate (rough)

| Work package | PD |
|---|---|
| Scenario model, REST endpoints, `scenario_history`, `state/active` | 1-2 |
| `sensor-sim` obeys the active set; normaliser tagging | 1 |
| Operator panel sensor section (HTML) incl. presets | 1-2 |
| Grafana queries joined with the active set | 0.5-1 |
| `SensorMarkers.gd` (analysis mode) | 1-2 |
| SH3D furniture -> catalogue export in `prepare-obj.py` | 1 |
| Installer mode (later) | +2-3 |
| **Total** | **5-9 (+2-3 installer mode)** |

## 9. Sources

* Godot `PopupMenu` check items (`add_check_item`, `set_item_checked`; check state toggled by own code):
  <https://docs.godotengine.org/en/4.2/classes/class_popupmenu.html>
* Tom Select / Choices.js overview: <https://alternativeto.net/software/tom-select/>,
  <https://www.wmtips.com/technologies/compare/choices.js-vs-select2>
* Grafana dashboard URL variables (multi-value `var-<name>`): <https://grafana.com/docs/grafana/v12.4/dashboards/build-dashboards/create-dashboard-url-variables/>
* Godot WebSocket client: <https://docs.godotengine.org/en/4.1/classes/class_websocketpeer.html>
