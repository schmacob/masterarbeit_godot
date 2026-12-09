# Idea B: Two monitors, Godot game + Grafana dashboard

Status: concept. Part of the shared architecture in [00_index.md](00_index.md). Builds on
`DEV_HW_PLAN.md` Part A, which already plans most of the kiosk plumbing; this document adds the
research, the remote-control interface the other ideas need, and the dashboard concept.

## 1. Description and goal

The Dell thin client drives two displays:

| Screen | Content | Input |
|---|---|---|
| Game screen (touch) | Godot smart-home twin (`godot_game_sh3d_obj`, WASM in Chromium) | touchscreen, multi-touch |
| Data screen | Grafana dashboard with the sensor data of idea A | none |

The idea list numbers them "monitor 1 = Godot, monitor 2 = Grafana", `DEV_HW_PLAN.md` the other
way round. The numbering is irrelevant; the touchscreen must be mapped to whichever output shows
the game.

Goals:

* Both screens come up fullscreen from a cold boot, with no browser chrome, no cursor, no
  screen blanking.
* Grafana shows live data with low latency (1-5 s) and never drifts into an empty time range.
* The backend can **steer** the Grafana screen: switch map variable (idea C), sensor filter
  (idea D), time range during replay (idea E), show probability panels (idea F).
* The same dashboards also work in the web deployment.

## 2. Current state (from the code)

* `demonstrator-setup/kiosk.service` runs `cage -- chromium --kiosk --remote-debugging-port=9222
  http://localhost`. `cage` is a single-application compositor: one window, so no second screen
  with different content.
* `Makefile` has commented-out `kiosk-godot` / `kiosk-grafana` targets; `DEV_HW_PLAN.md` A2/A5
  proposes two Chromium instances with separate `--user-data-dir`, `--app=` + `--start-fullscreen`,
  an X session script, `xrandr` layout and `xinput map-to-output` for the touchscreen.
* Grafana runs from `grafana/grafana:latest` with anonymous Viewer access and
  `GF_DASHBOARDS_MIN_REFRESH_INTERVAL=1s`, but its provisioning mount points to the empty
  `./grafana/` instead of `./grafana_setup/`, and the provisioned dashboards query a
  `session_id` column that does not exist (see index, findings 4).
* `--remote-debugging-port=9222` is already set: useful for steering the window (section 5.4).

## 3. What lives where

Godot is not involved in this idea at all, apart from being one of the two windows. Everything
here is host configuration (session, windows, touch mapping), Grafana provisioning, and a small
**kiosk-controller** that follows backend state.

## 4. Research: tools and technologies

### 4.1 Display server and session

| Option | Window placement | Touch mapping | Notes | Fit |
|---|---|---|---|---|
| **X11 + minimal WM (Openbox) or no WM**, started by a systemd unit / autologin | clients may position themselves: Chromium honours `--window-position` when each instance has its **own** `--user-data-dir` | `xinput map-to-output "<device>" HDMI-2` | mature, predictable, what `DEV_HW_PLAN.md` proposes | **recommended** |
| Wayland + sway | Wayland clients cannot position themselves; use compositor rules `for_window [app_id="..."] move to output HDMI-2, fullscreen enable` | `input type:touch map_to_output HDMI-2` | deterministic once app_ids are known (check with `swaymsg -t get_tree`); reports of Chromium focus issues on some builds | good alternative |
| Wayland + labwc | Openbox-style rules by app_id / WM_CLASS; no documented rule that pins a window to an output | `map_to_output` in config | used by Raspberry Pi OS; less suited for strict two-output kiosks | not first choice |
| `cage` (today) | single application | n/a | cannot show two different apps on two outputs | replace |

### 4.2 Launching the windows

| Option | Pros | Cons |
|---|---|---|
| **Two Chromium instances** (`--app=URL --user-data-dir=/tmp/chrome-<n> --window-position=X,Y --window-size=W,H --start-fullscreen --noerrdialogs --disable-session-crashed-bubble`) | no extra software, both windows are plain web pages | must keep profiles separate, otherwise the second launch opens in the first window |
| `grafana-kiosk` (Grafana Labs utility) for the Grafana screen | handles anonymous login, kiosk modes (`full`, `tv`, `disabled`), window position/size, hides time picker/links via flags, disables background throttling so auto-refresh keeps running | one more binary; Chrome/Chromium only |
| Native Godot build for the game screen (`--screen N --fullscreen` or `--position`) + Chromium for Grafana | Forward+ renderer possible, one browser less | loses `kiosk.html` (no HTML operator panel around the game), Godot 4.3 user reports of `--screen` problems on non-primary screens; different build than the web deployment |

Recommendation: **X11 + Openbox (or no WM) + two Chromium instances**, exactly as in
`DEV_HW_PLAN.md` A2/A5. Consider `grafana-kiosk` for the Grafana window if login or throttling
problems appear. Keep the game in WASM so `kiosk.html` can host the operator panel used by ideas
C, D and E.

### 4.3 Grafana kiosk and URL parameters

| Need | Mechanism |
|---|---|
| Hide navigation | `?kiosk` (full) or `&kiosk=tv` (keeps a reduced top bar); older behaviour varies by version |
| Hide controls in scenes-powered dashboards (Grafana 11+) | `_dash.hideTimePicker`, `_dash.hideVariables`, `_dash.hideLinks` |
| Relative live window | `from=now-15m&to=now` plus `refresh=5s` (min refresh is already 1 s via env) |
| Absolute window (replay, idea E) | `from=<epoch ms>&to=<epoch ms>`, or `time=<ms>&time.window=<ms>` (centred window) |
| Select map / sensors / session | dashboard variables in the URL: `var-map=sh3d-home&var-sensor=kitchen-pir-01&var-sensor=front-door-contact&var-session=kiosk` |
| No login prompt | `GF_AUTH_ANONYMOUS_ENABLED=true`, `GF_AUTH_ANONYMOUS_ORG_ROLE=Viewer` (already set) |
| Embedding in an iframe (web page, wrapper) | `GF_SECURITY_ALLOW_EMBEDDING=true` (otherwise Grafana sends `X-Frame-Options: deny`) |
| Mark events on the time axis | annotations API `POST /api/annotations` with `dashboardUID`, `time`, `timeEnd`, `tags`, `text` |

Pin the Grafana image to a tested version instead of `latest`; URL parameters and kiosk
behaviour changed between major versions.

### 4.4 Getting live data into Grafana

| Option | Latency | History | Notes | Fit |
|---|---|---|---|---|
| **SQL panels on TimescaleDB with `refresh=1s..5s`** | 1-5 s | yes | simplest; works for replay; `time_bucket` for aggregates | **default** |
| Grafana MQTT datasource plugin (Grafana Live) | sub-second | **no** (only what arrives while the panel is open; dashboard time range ignored) | needs Grafana >= 11; subscribe to `shf/v1/kiosk/sensor/#` | optional "live ticker" panels |
| Grafana Live HTTP push `/api/live/push/:streamId` (Influx line protocol) | sub-second | no | backend services (inference, replay) can push frames straight into panels | optional for F/E |

### 4.5 Steering the Grafana window from the backend

| Option | How | Pros | Cons |
|---|---|---|---|
| **A. Chrome DevTools Protocol** | kiosk-controller connects to `localhost:9222`, sends `Page.navigate` with a new URL (new variables or time range) | no Grafana changes; works with any URL parameter | full dashboard reload (about 1 s flash); debugging port must stay bound to localhost; recent Chrome versions restrict remote debugging on the default profile, so use a dedicated `--user-data-dir` (needed anyway) |
| B. Wrapper page | `grafana-host.html` with a fullscreen Grafana iframe; listens on the backend WebSocket and swaps the iframe `src` | pure web, no CDP | needs `allow_embedding`; still a reload per change |
| C. State-driven queries | panels read the active map / sensor set / replay cursor from DB tables (`control_state`) inside their SQL, refresh every 1-2 s | no reload at all, smooth | only for things expressible in SQL; the time axis is still the dashboard's |

Recommendation: **C for map / sensor filters** (no reloads; queries join `control_state`), **A for
time-range jumps** in replay mode (idea E). B is the fallback if CDP is not acceptable.

## 5. Recommended setup

### 5.1 Host session (sketch, following `DEV_HW_PLAN.md` A5)

```sh
#!/bin/sh
# demonstrator-setup/session.sh (sketch)
until curl -sf -o /dev/null http://localhost; do sleep 1; done
xrandr --output HDMI-1 --mode 1920x1080 --pos 0,0 \
       --output HDMI-2 --mode 1920x1080 --pos 1920,0
xinput map-to-output "$TOUCH_DEVICE" "$GAME_OUTPUT"
xset s off -dpms
chromium --app="http://localhost/kiosk.html" --user-data-dir=/var/lib/kiosk/game \
  --window-position="$GAME_POS" --window-size=1920,1080 --start-fullscreen \
  --noerrdialogs --disable-session-crashed-bubble --disable-features=TranslateUI &
chromium --app="$GRAFANA_URL" --user-data-dir=/var/lib/kiosk/grafana \
  --remote-debugging-port=9222 \
  --window-position="$GRAFANA_POS" --window-size=1920,1080 --start-fullscreen \
  --noerrdialogs --disable-session-crashed-bubble --disable-features=TranslateUI &
exec kiosk-controller      # follows state/active, steers the Grafana window
```

### 5.2 kiosk-controller (host-side, small Python program, systemd unit)

* Subscribes to `shf/v1/kiosk/state/active` and `shf/v1/kiosk/replay/clock`.
* Builds the Grafana URL from a template and navigates the Grafana window via CDP when the
  dashboard, map or replay window changes (debounced).
* Watchdog: if a window disappears or the page is blank for more than N seconds, restart it.
* Publishes `shf/v1/kiosk/sys/heartbeat/kiosk-controller`.

### 5.3 Dashboards (provisioned from `grafana_setup/`)

| Dashboard | Panels | Used by |
|---|---|---|
| **Kiosk overview** (default on the data screen) | state timeline per motion/contact sensor; room climate (temp, CO2); "who is where" table (latest pose -> room, from `game_events`); sensor counts real vs sim; current map + mode as a text/stat panel | A, B |
| Floor plan | Canvas panel with the map's plan image and one element per sensor (colour by value) | A, C, F |
| Replay | same as overview, absolute time range, annotation for the recording window and cursor | E |
| Inference | room probability state timeline, heatmap rooms x time, accuracy vs ground truth | F |

All queries filter with `session`, `map`, `source` and `sensor_id` (schema v2). Known Canvas
pitfall: background images with "contain/cover" sizing shift overlay elements on resize; fix the
panel size for the kiosk resolution.

### 5.4 Grafana URL template

```
http://localhost:3000/d/{uid}/{slug}?kiosk&_dash.hideTimePicker&_dash.hideVariables
  &refresh=5s&from=now-15m&to=now
  &var-session=kiosk&var-map={map_id}
```

## 6. Interfaces

| From -> To | Protocol | Message |
|---|---|---|
| control-api -> MQTT | MQTT, retained | `shf/v1/kiosk/state/active` `{map, sensors[], mode, overlays, grafana: {dashboard_uid}}` |
| MQTT -> kiosk-controller | MQTT (TCP 1883, localhost) | same |
| kiosk-controller -> Grafana window | Chrome DevTools Protocol over WebSocket `ws://127.0.0.1:9222/devtools/page/<id>` | `{"id": 1, "method": "Page.navigate", "params": {"url": "<grafana url>"}}` |
| Grafana -> TimescaleDB | PostgreSQL datasource (`uid: timescaledb`) | SQL with `$__timeFilter(time)` and variables |
| replay / inference -> Grafana (optional) | HTTP `POST /api/annotations`, `/api/live/push/<stream>` | annotation JSON / line protocol |

Example `state/active` payload:

```json
{
  "v": 1, "ts": "2026-10-19T10:20:00.000Z", "session": "kiosk", "source": "control",
  "data": {
    "map": "sh3d-home",
    "sensors": ["kitchen-pir-01", "front-door-contact", "stand-pir-real"],
    "mode": "live",
    "overlays": { "analysis": false, "heatmap": false },
    "grafana": { "dashboard_uid": "shf-kiosk-overview" }
  }
}
```

### Godot changes

None for this idea. (Optionally `project.godot`: `display/window/size/initial_screen` and
fullscreen settings, only if the native build is ever used.)

### Web export versus desktop kiosk

* Web deployment: no second monitor. Show the same Grafana dashboards inside `index.html`
  (iframe, needs `GF_SECURITY_ALLOW_EMBEDDING=true`, or a link), or keep the Chart.js panel. The
  kiosk-controller does not exist there; state-driven queries (option C) still work.
* Kiosk: as above. If the game ever runs as a native build, the same kiosk-controller can
  launch it with `--screen`/`--position` instead of the first Chromium instance.

## 7. Dependencies

* Needs idea A for meaningful data (otherwise only the existing `sensor_sim` output).
* Provides the time-range control used by idea E, the map/sensor variables used by C and D, and
  the place where F's probabilities can be shown without touching the "no data in the game" rule.

## 8. Open questions

1. Which output carries the touchscreen, and what are the exact resolutions?
2. X11 (recommended) or Wayland on the thin client OS image? Which distribution is installed?
3. Is a CDP debugging port on localhost acceptable for the IT/security policy?
4. Which Grafana version to pin? (Kiosk/URL behaviour changed between 10, 11 and 12.)
5. Should the Grafana screen rotate between dashboards (playlist with `?kiosk`) when idle?
6. Is the thin client GPU fast enough for WebGL2 game + Grafana refreshing every second?
   (`chrome://gpu` check from `DEV_HW_PLAN.md` A3.)

## 9. Effort estimate (rough)

| Work package | PD |
|---|---|
| Provisioning fix, dashboard SQL updated to schema v2, kiosk overview dashboard | 1-2 |
| X11 session, two Chromium windows, touch mapping, systemd, cold-boot tests | 1-2 |
| kiosk-controller (MQTT + CDP + watchdog) | 1-2 |
| Floor plan Canvas dashboard | 1-2 |
| **Total** | **4-8** |

## 10. Sources

* Grafana dashboards, kiosk mode and time range URL parameters (`from`, `to`, `time`,
  `time.window`): <https://grafana.com/docs/grafana/latest/dashboards/use-dashboards/>
* `_dash.hideTimePicker` / `_dash.hideVariables` / `_dash.hideLinks`:
  <https://grafana.com/docs/grafana-cloud/whats-new/2024-06-25-scenes-powered-dashboards-is-generally-available>
* Dashboard URL variables (`var-<name>`): <https://grafana.com/docs/grafana/v12.4/dashboards/build-dashboards/create-dashboard-url-variables/>
* Kiosk parameter in practice (`&kiosk`, `&kiosk=tv`): <https://community.grafana.com/t/how-to-start-in-kiosk-mode-via-url-non-interactively/11170/2>,
  <https://community.grafana.com/t/disable-top-bar-in-kiosk-mode/136727>
* `grafana-kiosk`: <https://github.com/grafana/grafana-kiosk>
* Grafana MQTT datasource (live only, Grafana >= 11): <https://grafana.com/docs/plugins/grafana-mqtt-datasource/latest/>
* Grafana Live and HTTP push: <https://grafana.com/docs/grafana/latest/live/>,
  <https://grafana.com/docs/grafana/next/setup-grafana/set-up-grafana-live/>
* Grafana annotations HTTP API: <https://grafana.com/docs/grafana/v12.4/developer-resources/api-reference/http-api/annotations.md>
* Grafana embedding (`allow_embedding`): <https://last9.io/blog/how-to-get-grafana-iframe-embedding-right>
* Grafana Canvas panel: <https://grafana.com/blog/2023/05/11/use-canvas-panels-to-customize-visualizations-in-grafana>,
  <https://community.grafana.com/t/how-to-properly-scale-a-floor-plan-with-sensor-data-in-grafana/143256>
* Two browser windows on two screens (separate user data dirs): <https://docs.optrix.com.au/misc:multiscreen_kiosks>,
  <https://learn.microsoft.com/en-us/answers/questions/1162281/what-is-syntax-for-command-line-to-run-edge-in-kio>
* sway output rules: <https://github.com/swaywm/sway/blob/48d6eda3cb0f79d2190756af44f01d028696bf0e/sway/sway.5.scd>,
  <https://wiki.archlinux.org/title/User:Soyuz2012/Sway_(%D0%A0%D1%83%D1%81%D1%81%D0%BA%D0%B8%D0%B9)>
* labwc configuration: <https://manpages.opensuse.org/Tumbleweed/labwc/labwc-config.5.en.html>
* Chrome DevTools Protocol from Python (`Page.navigate`): <https://pypi.org/project/pychrome/>,
  <https://dataimpulse.com/blog/chrome-devtools-protocol/>
* Godot command line (`--screen`, `--fullscreen`, `--position`): <https://docs.godotengine.org/en/4.3/tutorials/editor/command_line_tutorial.html>;
  `--screen` issue report: <https://forum.godotengine.org/t/godot-4-3-exe-freezes-on-non-primary-screen-when-using-screen-command/95827>
