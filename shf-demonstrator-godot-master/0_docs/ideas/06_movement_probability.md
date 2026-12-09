# Idea F: Probability of occupant movement from sensor data

Status: concept. Part of the shared architecture in [00_index.md](00_index.md).

## 1. Description and goal

Estimate, **from sensor data alone**, where the occupants probably are and which way they
probably went, and visualise it: a heatmap on the floor plan, per-room probabilities, and a most
probable path. In the simulated setting the demonstrator also knows the truth (the people in
Godot), so it can show both side by side.

This is the core message of the Smart Home Forensik context: **"What do ordinary smart-home
sensors reveal about the people living in the house?"** Combined with idea D (sensor selection)
and idea E (replay), visitors can see how the picture sharpens or blurs with different sensor
sets.

Goals:

* Live mode: probability updates within 1-2 s of a sensor event.
* Replay mode: smoothed estimates over a whole recording (uses future evidence too).
* Evaluation: accuracy against ground truth, per sensor scenario, shown in Grafana.
* Strict separation: ground-truth poses are used **only** for evaluation and parameter
  learning, never as input to the estimate.

## 2. Current state (from the code)

* Nothing like this exists yet.
* Useful building blocks: `MotionSensor.py` (circle detection + hold time) gives a first
  observation model; `godot_game_sh3d_obj` bakes a navmesh at runtime (walkable floor with door
  links), knows door states, and moves people; Grafana and TimescaleDB are in place.
* Missing inputs: room polygons and adjacency for the SH3D house (Phase 0 / idea C), sensors in the
  SH3D coordinate frame (idea A), stored ground truth (`game_events`, idea E).

## 3. Models

### 3.1 Room-level HMM (discrete Bayes filter) - start here

* **Hidden state**: the room of the occupant, `s_t in {rooms} + {outside}`; time step 1 s.
* **Transitions**: stay with high probability; move only to rooms connected by an opening
  (`rooms.json` adjacency from `openings.json`). If a door has a contact sensor and it reports
  "closed", that transition gets (near) zero probability; doors without sensors use an average
  (the estimator must not peek at Godot's door state).
* **Observations** per step, for each active sensor:
  * PIR `k`: `P(fire | s) = p_detect * coverage(k, s) + p_false`, where `coverage` is the fraction of
    room `s` inside the detection area (computed once from the catalogue and room polygons). Use
    rising edges and the hold time: "still 1 within the hold period" is weak evidence; "0" after
    the hold period is real negative evidence.
  * Door contact between rooms `i` and `j`: an open/close event makes a transition `i <-> j` in that
    second very likely.
  * Slow sensors (CO2, temperature, power) as weak, delayed evidence; optional in phase 2.
* **Filtering** (live): `alpha_t = normalise((alpha_{t-1} A) * e_t)` -> `P(room | evidence so far)`.
* **Smoothing** (replay): forward-backward over the recording -> `P(room_t | all evidence)`.
* **Most probable path**: Viterbi -> room sequence; drawn as a polyline through the door centres.

Tiny state space (about 10 rooms), so plain NumPy runs it in microseconds on the thin client.

### 3.2 Grid-based Bayes filter or particle filter - for a spatial heatmap

* **State**: position `(x, z)` (optionally velocity) on the walkable floor.
* **Motion model**: random walk with walking speed up to about 1.5 m/s, constrained to the
  walkable area and to openings (closed doors block if known from a contact sensor).
* **Measurement model**: PIR detection cone clipped to its room (same geometry as the simulator,
  but with the estimator's own noise assumptions), negative evidence for silent sensors.
* **Output**: histogram on a 0.25 m grid (heatmap) and per-room sums.
* Particle filter with 2000-5000 particles and systematic resampling at 2 Hz is cheap in NumPy;
  a grid filter (convolution + elementwise update) is deterministic and easy to render.

### 3.3 Several occupants

With binary sensors, telling two people apart is hard (data association). Stages:

1. **"Where is someone"**: one heatmap of expected occupancy (sum over people), no identities.
2. **Count per room** (factorised HMM or occupancy-count states) when two people are in
   different rooms.
3. Identity tracking only if sensors carry identity (for example BLE tags); out of scope.

### 3.4 Parameter learning and evaluation

The simulation records ground truth (`game_events` poses) next to sensor readings, so parameters
can be estimated by counting: room transition rates, PIR detection and false-alarm rates.
Evaluation per scenario (idea D) and per recording (idea E):

| Metric | Meaning |
|---|---|
| room accuracy | share of seconds where the most probable room equals the true room |
| Brier score / log-likelihood | quality of the probabilities, not only the top choice |
| mean distance error (grid) | metres between expected position and true position |
| transition delay | seconds until the estimate follows a real room change |

## 4. Research: tools and technologies

### 4.1 Python libraries

| Library | What it offers | Caveats | Fit |
|---|---|---|---|
| **NumPy / SciPy** (custom code) | forward algorithm, forward-backward, Viterbi and a grid/particle filter in a few hundred lines | own tests needed | **recommended core** |
| `shapely` | polygons, intersections (detection cone ∩ room), point-in-polygon | | **recommended** for geometry |
| `hmmlearn` | classic HMMs (`CategoricalHMM`, Gaussian HMMs), EM training, scaling forward-backward | in limited-maintenance mode; built for one observation symbol per step, so multi-sensor binary vectors need encoding | optional, offline parameter fitting |
| `pomegranate` v1 | PyTorch rewrite, `DenseHMM` / `SparseHMM`, custom distributions | heavy dependency (PyTorch) for a thin client; README listed Viterbi as not yet implemented; API incompatible with v0.x | not needed |
| `filterpy` | Kalman filters, basic particle filter helpers | teaching-oriented, slow for many particles | reference only |
| `particles` (N. Chopin) | sequential Monte Carlo incl. smoothing algorithms | more general than needed | option if smoothing for the particle filter is wanted |
| `pfilter` | small NumPy SIR particle filter | simple by design | option for a quick prototype |

### 4.2 Literature and data

* Room-level occupancy with location-aware HMMs (Yoshida et al., WoWMoM 2018): an HMM whose
  observation features depend on the occupant's room; reports better accuracy than a
  conventional HMM.
* PIR-based occupancy estimation with HMMs (University of Auckland), office settings.
* Edge-based room-level tracking that corrects errors with a state/transition model of rooms
  and doorway crossings ("Mind the gaps", 2018).
* CASAS datasets (motion + door sensors in real homes, some activity labels) for testing the
  estimator on real data (requires a matching map, idea C).

### 4.3 Visualisation options

| Where | Option | Notes |
|---|---|---|
| Godot | **room tint**: one transparent floor polygon per room, colour = probability | simplest, readable from the top-down camera; polygons from `rooms.json` (triangulated like `godot_game`'s floor builder) |
| Godot | **heatmap texture**: `Image` (grid, 8-bit) -> `ImageTexture` on a plane over the building, custom shader maps value to colour | Compatibility renderer: no `Decal`, so a plane slightly above the floor with an unshaded transparent material; linear filtering smooths cells |
| Godot | **probable path**: polyline through door centres, or particle cloud via `MultiMeshInstance3D` | path fades with age |
| Grafana | state timeline per room with probability colours; heatmap panel rooms x time; Canvas floor plan with rooms coloured by latest probability; accuracy stat | respects "no data in the live game" by default |

Recommendation: compute everything in the inference service; show it in **Grafana by default**
and in **Godot only in analysis mode** (operator toggle), where the contrast "real people vs what
the sensors suggest" is most striking.

## 5. Architecture for this idea

```mermaid
flowchart LR
  S["sensor/# (active sensors only)"] --> INF["inference service"]
  ST["state/active (map, scenario)"] --> INF
  RC["replay/clock + replay/sensor/#"] --> INF
  GT["game/pose/# (ground truth)"] -. evaluation only .-> EV["evaluator (same service, separate module)"]
  INF --> O["inference/occupancy, inference/path"]
  INF --> DB[("inference_room_prob")]
  EV --> M["inference/metrics"]
  O --> GW["game-gateway -> Godot overlays"]
  DB --> GR["Grafana"]
  M --> GR
```

## 6. Interfaces

### 6.1 MQTT (after `shf/v1/{session}/`)

`inference/occupancy`, 1-2 Hz and on every relevant sensor event:

```json
{
  "v": 1, "ts": "2026-10-19T10:30:01.000Z", "session": "kiosk", "map": "sh3d-home",
  "source": "inference",
  "data": {
    "method": "room-hmm",
    "scenario_version": 18,
    "t": "2026-10-19T10:30:01.000Z",
    "rooms": { "kitchen": 0.71, "hallway": 0.22, "living": 0.05, "bedroom": 0.02 },
    "grid": { "origin": [0.0, 0.0], "cell_m": 0.25, "w": 53, "h": 37,
              "encoding": "u8-base64", "data": "AAABAgMEBQ..." }
  }
}
```

(`grid` only for the grid/particle methods; 53 x 37 cells are about 2 KB base64.)

`inference/path`:

```json
{ "data": { "method": "viterbi", "window_s": 120,
            "rooms": ["hallway", "kitchen"],
            "polyline": [[7.9, 4.0], [8.5, 3.0], [6.0, 2.2]] } }
```

`inference/metrics` (simulation only):

```json
{ "data": { "window_s": 300, "scenario_version": 18, "room_accuracy": 0.83,
            "brier": 0.21, "mean_dist_m": 1.7 } }
```

### 6.2 REST (control-api -> inference)

* `PUT /api/inference/config` `{"method": "room-hmm" | "grid" | "particles", "params": {...}}`
* `POST /api/inference/runs` `{"recording_id": 12, "scenario": "contacts-only", "method": "room-hmm", "smoothing": true}`
  -> offline run over a recording (idea E), results stored with `run_id` and playable in sync with
  the replay clock.
* `GET /api/inference/runs/{id}/metrics`

### 6.3 Database

* `inference_room_prob(time, session, map, method, run_id, room, p)` at 1 Hz (hypertable).
* `inference_metrics(time, session, map, scenario_version, run_id, metric, value)`.
* Grids are not stored in live mode (only published); offline runs may store them compressed.

### 6.4 Gateway <-> Godot (WebSocket)

Backend -> Godot, forwarded only while `state/active.overlays.heatmap` (or `.path`) is true:

```json
{ "v": 1, "type": "inference.occupancy", "data": { "...": "same data as the MQTT message" } }
{ "v": 1, "type": "inference.path", "data": { "...": "same data as the MQTT message" } }
```

No messages from Godot to the inference service.

### 6.5 Godot changes (`godot_game_sh3d_obj`)

| File | Change |
|---|---|
| **new** `scripts/overlays/OccupancyOverlay.gd` | room-tint mode: builds one transparent `MeshInstance3D` per room from `rooms.json` (via `Geometry2D.triangulate_polygon`), sets alpha/colour from `rooms`; heatmap mode: plane over the building bounds from `map.json`, `Image.create(w, h, false, Image.FORMAT_L8)`, fills it from `Marshalls.base64_to_raw(grid.data)`, `ImageTexture.update()`; fades between updates |
| **new** `shaders/heatmap.gdshader` | value -> colour via a `GradientTexture1D`, alpha by value; must compile for the Compatibility renderer (WebGL2) |
| **new** `scripts/overlays/PathOverlay.gd` | polyline (thin strip mesh) through `polyline` points, fading tail |
| `scripts/Main.gd` | add the overlays below people and door badges (render priority / small height offset), toggle by `state.active.overlays` |
| `autoload/Backend.gd` | route `inference.*` messages |
| optional build-time helper | a `--export-navmesh <path>` user argument (like the existing `--shot`) that bakes the navmesh and writes its polygons to `walkable.json` for the map package; Godot acts as a build tool here, the inference logic stays in Python |

### 6.6 Map package inputs (idea C)

* `rooms.json`: polygons, names, indoor/outdoor, adjacency via openings.
* `openings.json`: door centres (path drawing), which doors carry contact sensors (from the
  catalogue).
* `walkable.json`: either rasterised room polygons (ignores furniture) or the exported navmesh
  (accounts for furniture; recommended for the grid/particle method).

### 6.7 Web export versus desktop kiosk

* Data volume is small (a few KB per second), fine over WebSocket in WASM without threads.
* Compatibility renderer: overlays must be plain transparent meshes plus a simple shader; no
  decals, no screen-space effects.
* In the web deployment each session gets its own inference instance or state
  (`shf/v1/{session}/inference/...`); limit concurrent sessions or share one service with per-session
  beliefs.

## 7. Dependencies

* A: sensor stream in the canonical format, catalogue with detection geometry, stored ground truth.
* C: rooms, adjacency, walkable area per map.
* D: active sensor set defines the observation model; comparisons across scenarios.
* E: smoothing over recordings, synchronised replay of estimates, re-simulation runs.
* B: Grafana is the default place to show the probabilities.

## 8. Open questions

1. One occupant or several in the first version? (Recommendation: "where is someone" first.)
2. Should visitors see the ground-truth comparison live ("the system thinks you are in the
   kitchen")? It is the strongest demo moment, and a privacy statement in itself.
3. Should real sensors (idea A) feed the same estimator, mapped onto the virtual house?
4. Which parameters are fixed by hand and which are learned from recorded simulation data?
5. Accuracy target and latency target for a convincing demo?
6. Is the heatmap allowed in the default kiosk view, or only in analysis mode (`DEV_HW_PLAN.md`
   rule)?

## 9. Effort estimate (rough)

| Work package | PD |
|---|---|
| Room-level HMM service (filtering, smoothing, Viterbi), config, MQTT/DB output | 3-4 |
| Evaluation module (metrics vs ground truth), Grafana panels | 2-3 |
| Godot room tint + path overlay, analysis-mode toggle | 2-3 |
| Parameter learning from recorded simulation data | 1 |
| **Subtotal (room level)** | **8-11** |
| Grid or particle filter, heatmap shader overlay, `walkable.json` (navmesh export) | +4-6 |
| Offline runs over recordings, comparison across scenarios | +1-3 |

## 10. Sources

* hmmlearn (limited maintenance, `CategoricalHMM`, scaling forward-backward): <https://hmmlearn.readthedocs.io/en/latest/changelog.html>,
  <https://science.ecosyste.ms/projects/68208>
* pomegranate v1 (PyTorch, `DenseHMM`/`SparseHMM`): <https://pomegranate.readthedocs.io/en/latest/tutorials/B_Model_Tutorial_4_Hidden_Markov_Models.html>,
  <https://github.com/jmschrei/pomegranate>
* filterpy: <https://github.com/rlabbe/filterpy>, <https://filterpy.readthedocs.io/>
* particles (sequential Monte Carlo): <https://particles-sequential-monte-carlo-in-python.readthedocs.io/en/latest/overview.html>
* pfilter: <https://pypi.org/project/pfilter>
* Location-aware HMM for indoor occupancy (Yoshida et al., 2018): <https://hal-cea.archives-ouvertes.fr/cea-02313771>
* PIR occupancy with HMMs (University of Auckland): <https://researchspace.auckland.ac.nz/handle/2292/25700>
* Edge-based room-level localisation ("Mind the gaps"): <https://murex.mahidol.ac.th/en/publications/mind-the-gaps-edge-based-monitoring-for-continuous-room-level-loc/>
* CASAS datasets: <https://www.zenodo.org/records/17180309>, <https://github.com/WSU-CASAS>
* Grafana Canvas panel (floor plans with data-driven elements): <https://grafana.com/blog/2023/05/11/use-canvas-panels-to-customize-visualizations-in-grafana>
* Godot runtime images/textures and WebSocket: <https://docs.godotengine.org/en/4.3/tutorials/io/runtime_file_loading_and_saving.html>,
  <https://docs.godotengine.org/en/4.1/classes/class_websocketpeer.html>
