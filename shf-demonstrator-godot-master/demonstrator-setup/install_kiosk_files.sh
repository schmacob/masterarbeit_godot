#!/bin/bash
# Installs the kiosk session (native Godot game in a minimal X11 session).
# Run from anywhere as the kiosk user (it uses sudo where needed):
#   ./demonstrator-setup/install_kiosk_files.sh
set -e

SETUP_DIR=$(cd "$(dirname "$0")" && pwd)
REPO_DIR=$(dirname "$SETUP_DIR")
KIOSK_USER=$(id -un)
KIOSK_UID=$(id -u)

# X server, minimal window manager, xrandr/xset/xinput; chromium only for Grafana.
sudo apt install -y xserver-xorg xinit openbox x11-xserver-utils xinput chromium-browser

chmod +x "$SETUP_DIR/session.sh"

sed -e "s|@KIOSK_USER@|$KIOSK_USER|g" \
    -e "s|@KIOSK_UID@|$KIOSK_UID|g" \
    -e "s|@REPO_DIR@|$REPO_DIR|g" \
    "$SETUP_DIR/kiosk.service" | sudo tee /etc/systemd/system/kiosk.service > /dev/null

[ -x "$REPO_DIR/build/sh3d-viewer.x86_64" ] || \
  echo "WARNING: $REPO_DIR/build/sh3d-viewer.x86_64 is missing, run 'make build-native' first."

sudo systemctl daemon-reload
sudo systemctl enable --now kiosk.service
sudo systemctl status kiosk.service --no-pager
