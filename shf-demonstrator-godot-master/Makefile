GODOT_VERSION      := 4.3-stable
GODOT_BIN          := .tools/godot/Godot_v$(GODOT_VERSION)_linux.x86_64
GODOT_URL          := https://github.com/godotengine/godot/releases/download/$(GODOT_VERSION)/Godot_v$(GODOT_VERSION)_linux.x86_64.zip
GODOT_TEMPLATES_URL := https://github.com/godotengine/godot/releases/download/$(GODOT_VERSION)/Godot_v$(GODOT_VERSION)_export_templates.tpz
GODOT_TEMPLATES_DIR := .tools/godot/data/godot/export_templates/4.3.stable

# XDG_DATA_HOME tells Godot where to find export templates.
# Set to our local .tools folder so it never touches the system home directory.
GODOT_ENV := XDG_DATA_HOME=$(CURDIR)/.tools/godot/data

.PHONY: up down godot build-native prepare-obj shot-obj

# ── Godot ────────────────────────────────────────────────────────────────────
#
# godot_game_sh3d_obj/ shows a Sweet Home 3D scene exported to OBJ. Sweet Home
# 3D makes the rendering decisions; Godot's own importer reads the OBJ and MTL.
# The game talks to everything else over MQTT only (scripts/MqttLink.gd).

godot: $(GODOT_BIN) $(GODOT_TEMPLATES_DIR)
	$(GODOT_ENV) $(GODOT_BIN) --editor godot_game_sh3d_obj/project/project.godot

# Native Linux build, started by the hardware kiosk (demonstrator-setup/session.sh).
# The .pck is embedded, so this one file is all the kiosk needs.
build-native: $(GODOT_BIN) $(GODOT_TEMPLATES_DIR)
	@$(call export_godot,godot_game_sh3d_obj,Linux/X11,build/sh3d-viewer.x86_64)

# Generate godot_game_sh3d_obj/project/home/ from a Sweet Home 3D export.
#
# In Sweet Home 3D: "3D view -> Export to OBJ format" into sweet_home_3d/.
# Then run this. It copies the OBJ's MTL and every texture the MTL names, and
# rewrites the OBJ so Godot 4.3 can import it (missing UVs crash the importer;
# too many material switches silently drop geometry).
#
# The export folder is never modified, so re-running is always safe.
#   make prepare-obj SRC=sweet_home_3d/other.obj
SRC ?= sweet_home_3d/home.obj
prepare-obj:
	@python3 godot_game_sh3d_obj/prepare-obj.py $(SRC) godot_game_sh3d_obj/project/home

# Render a still without sitting and watching the window. Needs a display.
#   make shot-obj SHOT=/tmp/view.png
shot-obj: $(GODOT_BIN)
	@$(GODOT_ENV) $(GODOT_BIN) --path godot_game_sh3d_obj/project \
		--resolution 1600x900 -- --shot "$(or $(SHOT),/tmp/sh3d_obj_view.png)" 2>&1 \
		| grep -E "screenshot|footprint|camera|surfaces"

# ── Shared export recipe ─────────────────────────────────────────────────────
# $(1) project directory, $(2) export preset name, $(3) output file (repo-relative)
# The import step fills the git-ignored .godot/ cache first, so a fresh checkout
# (e.g. on the thin client) builds in one go; with a warm cache it is quick.
define export_godot
	mkdir -p $(CURDIR)/$(dir $(3)); \
	LOG=/tmp/godot_build_$(1).log; \
	$(GODOT_ENV) $(GODOT_BIN) --headless --import --path $(1)/project > $$LOG 2>&1 && \
	$(GODOT_ENV) $(GODOT_BIN) --headless --export-release "$(2)" \
		$(CURDIR)/$(3) --path $(1)/project >> $$LOG 2>&1; \
	STATUS=$$?; \
	grep -E "^(ERROR|WARNING)" $$LOG || true; \
	if [ $$STATUS -ne 0 ]; then \
		echo "--- full build log ---"; \
		cat $$LOG; \
		echo "Build FAILED (exit $$STATUS)"; \
		exit $$STATUS; \
	fi; \
	echo "Build complete → $(3)"
endef

# ── Auto-download rules ───────────────────────────────────────────────────────

$(GODOT_BIN):
	@mkdir -p .tools/godot
	@echo "Downloading Godot $(GODOT_VERSION)..."
	@curl -L $(GODOT_URL) -o .tools/godot/godot.zip
	@unzip -o .tools/godot/godot.zip -d .tools/godot/
	@chmod +x $(GODOT_BIN)
	@rm .tools/godot/godot.zip
	@echo "Godot ready."

$(GODOT_TEMPLATES_DIR):
	@mkdir -p $(GODOT_TEMPLATES_DIR)
	@echo "Downloading Godot export templates (~600MB)..."
	@curl -L $(GODOT_TEMPLATES_URL) -o .tools/godot/templates.tpz
	@unzip -o .tools/godot/templates.tpz -d .tools/godot/templates_tmp/
	@mv .tools/godot/templates_tmp/templates/* $(GODOT_TEMPLATES_DIR)/
	@rm -rf .tools/godot/templates.tpz .tools/godot/templates_tmp/
	@echo "Export templates ready."

# ── Docker ───────────────────────────────────────────────────────────────────

up:
	docker compose up --build

down:
	docker compose down --remove-orphans

# ── Kiosk ────────────────────────────────────────────────────────────────────
# The hardware kiosk is started by demonstrator-setup/kiosk.service, which runs
# demonstrator-setup/session.sh (X11 session: native game + optional Grafana).
# Install it with demonstrator-setup/install_kiosk_files.sh after `make build-native`.
