#!/bin/sh
# X11 session of the hardware kiosk, started by kiosk.service through xinit.
#
# Runs the native export of godot_game_sh3d_obj fullscreen on the touch monitor
# and, if GRAFANA_URL is set, Grafana in a browser on the other monitor.
# Every setting comes from kiosk.env (loaded by kiosk.service); the defaults
# below are enough for a single monitor.
#
# The game is the session: when it exits or crashes, X ends and systemd
# restarts the whole session.

REPO_DIR=$(cd "$(dirname "$0")/.." && pwd)
GAME_BIN=${GAME_BIN:-$REPO_DIR/build/sh3d-viewer.x86_64}
GAME_SCREEN=${GAME_SCREEN:-0}
GRAFANA_SCREEN=${GRAFANA_SCREEN:-0}
BROWSER=${BROWSER:-chromium-browser}

# Never blank, never sleep.
xset s off -dpms

# Monitor layout, e.g. "--output HDMI-1 --auto --pos 0,0 --output HDMI-2 --auto --pos 1920,0".
[ -n "$XRANDR_ARGS" ] && xrandr $XRANDR_ARGS

# The touchscreen must only cover the game monitor, or touches land on the wrong screen.
[ -n "$TOUCH_DEVICE" ] && [ -n "$GAME_OUTPUT" ] && xinput map-to-output "$TOUCH_DEVICE" "$GAME_OUTPUT"

# Minimal window manager, so fullscreen requests and window positions are honoured.
openbox &

if [ -n "$GRAFANA_URL" ]; then
  $BROWSER --app="$GRAFANA_URL" --screen "$GRAFANA_SCREEN" --user-data-dir=/tmp/kiosk-grafana \
    --start-fullscreen \
    --no-first-run --no-default-browser-check --password-store=basic \
    --noerrdialogs --disable-infobars --disable-session-crashed-bubble &
fi

if [ ! -x "$GAME_BIN" ]; then
  echo "session.sh: $GAME_BIN not found, run 'make build-native'" >&2
  exit 1
fi

# GAME_ARGS can pass extra engine options, e.g. "--rendering-method gl_compatibility".
exec "$GAME_BIN" --fullscreen --screen "$GAME_SCREEN" $GAME_ARGS
