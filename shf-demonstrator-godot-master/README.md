# SHF Demonstrator

A Smart Home Forensics demonstrator: visitors steer people through a virtual
apartment on a touchscreen, open and close doors and windows, and watch the
resulting smart home sensor data on a second screen.

## Architecture

```
Godot game (native, kiosk touchscreen)
   │  game/*  (positions, door states, commands)        ▲ commands, touch on/off
   ▼                                                     │
Mosquitto (MQTT broker, :1883) ◀── sensors/* ── sensor_sim (Python)
   │
   ▼
hub (Python) ──▶ TimescaleDB ──▶ Grafana (second monitor)
```

Everything talks MQTT. The game's topics and payloads are listed in
[`godot_game_sh3d_obj/project/scripts/GameBridge.gd`](godot_game_sh3d_obj/project/scripts/GameBridge.gd);
the hub ([`hub/hub.py`](hub/hub.py)) stores them in the tables of
[`timescaledb/init/001_schema.sql`](timescaledb/init/001_schema.sql). Next steps are in
[`0_docs/todos/2026-11-24_mqtt_native_plan.md`](0_docs/todos/2026-11-24_mqtt_native_plan.md).

## Repository

| Folder | Content |
|---|---|
| `godot_game_sh3d_obj/` | The game (Godot 4.3) and `prepare-obj.py`, see its [README](godot_game_sh3d_obj/README.md) |
| `sweet_home_3d/` | The apartment as drawn in Sweet Home 3D, and its OBJ export |
| `hub/` | Stores the MQTT traffic in TimescaleDB (later also publishes the game config) |
| `sensor_sim/` | Sensor simulator (still on the old topics `game/position`, `game/door`; to be reworked) |
| `config/` | Sensor definitions read by `sensor_sim` |
| `mqtt/`, `timescaledb/` | Broker config, database schema |
| `grafana_setup/` | Grafana datasource, the dashboard (http://localhost:3000/d/shf-demonstrator) and its images, see its [README](grafana_setup/README.md) |
| `demonstrator-setup/` | Thin client setup: Docker install, kiosk service and X11 session |
| `0_docs/` | Current plan (`todos/`), feature ideas (`ideas/`) and [how to prepare the apartment in Sweet Home 3D](0_docs/howto_sweet_home_3d.md) |

## Running it

```bash
docker compose up -d      # broker, database, Grafana, simulator
make build-native         # build the game → build/sh3d-viewer.x86_64
./build/sh3d-viewer.x86_64
```

Watch the traffic with `docker exec shf_mqtt_broker mosquitto_sub -t '#' -v`.

On the thin client, `demonstrator-setup/install_kiosk_files.sh` installs a
service that starts the game fullscreen on the touch monitor and Grafana on the
other one; the monitors are configured in `demonstrator-setup/kiosk.env`.
