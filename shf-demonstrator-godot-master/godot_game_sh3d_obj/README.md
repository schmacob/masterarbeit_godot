# SH3D OBJ Viewer (the kiosk game)

The touchscreen game of the demonstrator. It shows an apartment drawn in
**Sweet Home 3D** and exported to OBJ, with people that visitors steer by touch
and doors and windows they can open and close. Godot's own importer reads the
OBJ and MTL, so the look is exactly what Sweet Home 3D renders; `Main.gd` only
places, lights and frames it.

The game talks to everything else **over MQTT only**: positions and door states
out, commands in. See the header of [`scripts/GameBridge.gd`](project/scripts/GameBridge.gd)
for the topics and payloads, and [`scripts/MqttLink.gd`](project/scripts/MqttLink.gd)
for the connection (broker `tcp://localhost:1883`, override with
`-- --broker=tcp://host:1883`).

## Running it

```bash
make godot          # editor
make build-native   # native Linux export → build/sh3d-viewer.x86_64 (run by the kiosk)
make shot-obj       # render a PNG to /tmp without watching the window
```

## Changing the apartment

1. Edit `sweet_home_3d/home.sh3d` in Sweet Home 3D.
2. **3D view → Export to OBJ format** into `sweet_home_3d/` (same name as the `.sh3d`).
3. `make prepare-obj`: writes `project/home/` (house mesh, one mesh per swinging
   door leaf or window sash, `home_openings.json`, `home_scene.json`). Why this step
   is needed (missing UVs crash Godot's importer, too many surfaces drop geometry,
   door leaves must be cut out) is explained at the top of `prepare-obj.py`.
4. `make build-native`.

## Scripts

| Script | Role |
|---|---|
| `Main.gd` | Loads and places the house, camera, lights, ground, navigation mesh; spawns people; touch input |
| `Mannequin.gd`, `Appearance.gd` | A person: walking (straight or navmesh routed, `SMART_NAVIGATION`), animation, look |
| `Opening.gd`, `OpeningsController.gd` | Doors and windows: swinging, walk-through links, badges near people |
| `DoorPrompt.gd`, `DoorIcon.gd` | The touch badge beside a door or window and its animated icon |
| `MqttLink.gd` (autoload) | MQTT connection, reconnect, `game/status`, JSON publish/subscribe |
| `GameBridge.gd` | Maps the game to its MQTT topics |
| `DebugOrbit.gd` | Temporary mouse camera for visual checks (`debug_free_camera`) |
| `addons/mqtt/` | [godot-mqtt](https://github.com/goatchurchprime/godot-mqtt), unmodified (MIT) |
