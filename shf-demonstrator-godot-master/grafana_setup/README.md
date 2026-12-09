# Grafana setup

Mounted into the `grafana` service by `docker-compose.yml`; nothing has to be copied by hand.

| Folder | Mounted at | Content |
|---|---|---|
| `provisioning/` | `/etc/grafana/provisioning` | Datasource `TimescaleDB` (uid `timescaledb`) and the dashboard provider |
| `dashboards/` | `/var/lib/grafana/dashboards` | `shf-demonstrator.json`, loaded at start and rechecked every 30 s |
| `img/` | `/usr/share/grafana/public/img/shf` | Logos and QR code of the header |
| `reference/` | – (not loaded) | `SHF-SHoT-influxdb.json`, the original dashboard of the real lab (InfluxDB) that the new one copies |

Dashboard: http://localhost:3000/d/shf-demonstrator (anonymous viewers allowed; admin / admin).
The kiosk opens it with `?orgId=1&kiosk` on the second monitor (`demonstrator-setup/kiosk.env`),
which stands in **portrait** (1080 × 1920): the layout fills it exactly, without scrolling.

The floor plan needs the **Business Charts** plugin (`volkovlabs-echarts-panel`, Apache ECharts).
`docker-compose.yml` installs it in a pinned version before Grafana starts
(`GF_PLUGINS_PREINSTALL_SYNC`); this needs internet the first time.

## Panels and data

Layout, titles and styles follow the original. Queries read the hub's tables
(`timescaledb/init/001_schema.sql`). Values are only stored when they change, so every chart
draws the last value from before the visible time range and holds the latest one until now.

| Panel | Source |
|---|---|
| Grundriss | Business Charts: walls, rooms and garden drawn from the Sweet Home 3D geometry; doors and windows from `opening_states` (grey / blue = closed, orange = open); people from `player_positions` with a trail of the last minute (cut where someone was placed somewhere else); people are faded while the game is offline |
| Raumtemperatur, VOC-Index, Smart-Meter | `sensor_readings` with `sensor_type` `temperature`, `voc`, `power`, one line per room. Empty until something publishes these types |
| Bewegungsmelder | `sensor_readings` with `sensor_type` `motion`, one row per sensor |
| Türkontakt, Fensterkontakt | `opening_states` (doors / windows) |

The floor-plan geometry (walls, rooms, door positions in game metres) is for now a constant in
the panel's query A, extracted once from `sweet_home_3d/home.sh3d`. When the apartment changes, it
has to be extracted again; in step 5 of the plan the hub stores it from `config/current` instead.

## Images

These files are in `img/` (present; if one is missing, the header shows its alt text):

| File | Used for |
|---|---|
| `Ostfalia.svg` | Logo, top left |
| `innovation-hub.png` | Logo, top middle |
| `qr-code-pws.svg` | QR code to the project page, top right |
