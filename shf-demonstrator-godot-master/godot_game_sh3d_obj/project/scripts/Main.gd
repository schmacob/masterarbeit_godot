## Main — display a Sweet Home 3D scene exported to Wavefront OBJ.
##
## Sweet Home 3D has already made every rendering decision (wall corners,
## materials, glass, textures). The OBJ carries the finished geometry and the
## MTL the finished materials, so Godot's own importer produces the scene and
## this script only has to place, scale and light it — then add what the export
## lacks: doors and windows that open (OpeningsController), a navigation mesh,
## people steered by touch, and the MQTT bridge (GameBridge).

extends Node3D

const HOME_OBJ := "res://home/home.obj"

## Sweet Home 3D exports in centimetres, Y-up. Godot is metres, Y-up, so the
## axes already agree and only the scale differs.
const UNIT_SCALE := 0.01

# ── Camera ────────────────────────────────────────────────────────────────────
#
# Only the viewing angles and the padding are chosen. Where the camera sits, how
# big the orthographic box is (or how far back a perspective camera must stand),
# and the near/far planes are all derived from the model's bounding box and the
# real viewport aspect — so they stay correct for any house, any angle and any
# window size.

@export_range(-90.0, -5.0, 0.5)   var camera_pitch_deg   : float = -88.0
@export_range(-180.0, 180.0, 0.5) var camera_yaw_deg     : float = 0.0
## Empty space left around the model, as a fraction of its fitted size.
@export_range(0.0, 1.0, 0.01)     var camera_padding     : float = 0.06
@export                           var camera_perspective : bool  = true
@export_range(10.0, 90.0, 1.0)    var camera_fov         : float = 50.0

## TEMPORARY — mouse camera control for visual checking. Turn off to see the
## shipping view. Remove with scripts/DebugOrbit.gd and the block marked
## "DEBUG CAMERA" in _setup_camera().
@export var debug_free_camera: bool = false

var _camera : Camera3D = null


func _ready() -> void:
	_setup_environment()
	_setup_lights()

	var mesh := load(HOME_OBJ) as Mesh
	if mesh == null:
		_fail("Could not load %s\n\nGodot imports .obj at edit time — open the\nproject in the editor once so it is imported." % HOME_OBJ)
		return

	# The export is not centred on the origin, so shift it until its minimum
	# corner sits there. Matches how godot_game_sh3d places its plan, which
	# keeps the camera maths identical between the two projects.
	var aabb := mesh.get_aabb()
	var span := Vector2(aabb.size.x, aabb.size.z) * UNIT_SCALE

	var mi := MeshInstance3D.new()
	mi.name     = "Home"
	mi.mesh     = mesh
	mi.scale    = Vector3(UNIT_SCALE, UNIT_SCALE, UNIT_SCALE)
	mi.position = -aabb.position * UNIT_SCALE
	add_child(mi)

	# Doors and windows first: the navmesh bake needs to know where the doors
	# are. Their swinging parts were cut out of the house by prepare-obj.py and
	# share the house's transform.
	var openings := OpeningsController.new()
	openings.name = "OpeningsController"
	add_child(openings)
	openings.setup(HOME_OBJ, mi.global_position, UNIT_SCALE)

	# Everything the backend sees of the game, and may change in it, goes
	# through here over MQTT.
	var bridge := GameBridge.new()
	bridge.name = "GameBridge"
	add_child(bridge)
	bridge.setup(self, openings)

	# Bake walkable floor with every doorway shut, then spawn people on it once
	# the navigation map has picked it up (see _on_navigation_baked). An open
	# door or window is bridged at runtime by a link through it (see Opening), so
	# a door moving never needs a re-bake.
	_add_bake_blockers(mi, openings)
	_setup_navigation(mi)
	(get_node("Navigation") as NavigationRegion3D).bake_finished.connect(
		_free_bake_blockers, CONNECT_ONE_SHOT)

	print("[Main] %s" % HOME_OBJ)
	print("  surfaces      : %d" % mesh.get_surface_count())
	print("  footprint     : %.2f m x %.2f m" % [span.x, span.y])
	print("  height        : %.2f m" % (aabb.size.y * UNIT_SCALE))

	# The mesh is scaled and shifted, so hand the camera the AABB in world space.
	var world_aabb := AABB(Vector3.ZERO, aabb.size * UNIT_SCALE)
	var scene := _scene_info()
	_add_ground(world_aabb, scene)
	_setup_camera(world_aabb, _building_aabb(scene, aabb, world_aabb))
	_maybe_screenshot()


var _bake_blockers : Array[Node] = []


## Temporary boxes filling each doorway, so the navmesh is baked with every door
## shut. prepare-obj.py cut the door leaves out of the house so they can swing,
## which would otherwise leave every doorway walkable whatever its state.
## Windows need none: the wall under the sill already shuts them.
##
## The boxes sit on no render layer, so no camera ever draws them, and they are
## freed as soon as the bake has finished.
func _add_bake_blockers(house: MeshInstance3D, openings: OpeningsController) -> void:
	for b in openings.door_blockers():
		var box := BoxMesh.new()
		box.size = b["size"]
		var blocker := MeshInstance3D.new()
		blocker.name        = "BakeBlocker"
		blocker.mesh        = box
		blocker.layers      = 0
		blocker.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		blocker.position    = b["position"]          # export units: the house mesh's own space
		blocker.rotation.y  = b["rotation_y"]
		house.add_child(blocker)
		_bake_blockers.append(blocker)


func _free_bake_blockers() -> void:
	for n in _bake_blockers:
		n.queue_free()
	_bake_blockers.clear()


# ── Camera ────────────────────────────────────────────────────────────────────

## Frame the model without any hand-tuned offsets.
##
## Two independent problems, both solved in closed form:
##
## 1. CENTRING. Placing the camera directly above the plan and then tilting it
##    makes the view drift, because a tilted camera's centre ray no longer lands
##    underneath it — hence the `span.y * 0.7` fudge this replaces. Instead the
##    camera is put on a sphere around the model's centre and aimed at it with
##    look_at(), so the model is centred *by construction* at any pitch or yaw.
##
## 2. FITTING. Rather than guessing a margin, the building's eight bounding-box
##    corners are transformed into camera space and their extents measured. That
##    gives exactly the orthographic size — or the perspective distance — needed
##    to contain it, plus whatever padding is asked for. It accounts for the
##    rotation and for the real viewport aspect automatically.
##
## The building is framed, not the whole model: a garden around it fills the
## screen as far as it reaches, and beyond it lies the ground (_add_ground). The
## near/far planes fall out of the same measurement, over the whole model.
func _setup_camera(world_aabb: AABB, focus: AABB) -> void:
	var target  := focus.get_center()
	var corners := _aabb_corners(focus)

	var cam := Camera3D.new()
	cam.name = "Camera3D"
	add_child(cam)

	var basis := Basis.from_euler(Vector3(
		deg_to_rad(camera_pitch_deg), deg_to_rad(camera_yaw_deg), 0.0))
	var back := basis * Vector3(0.0, 0.0, 1.0)   # camera looks down -Z, so stand on +Z

	# Provisional stand-off: the bounding sphere radius always clears the model.
	var radius := focus.size.length() * 0.5
	cam.global_position = target + back * radius
	cam.look_at(target, Vector3.UP)

	var aspect := _viewport_aspect()
	var ext    := _extents_in_camera_space(cam, corners)
	var pad    := 1.0 + camera_padding

	if camera_perspective:
		cam.projection = Camera3D.PROJECTION_PERSPECTIVE
		cam.fov        = camera_fov
		# Godot's `fov` is the vertical field of view, so the vertical half-extent
		# fits directly and the horizontal one is divided by the aspect ratio.
		var half_tan : float = tan(deg_to_rad(camera_fov) * 0.5)
		var need_v   : float = float(ext.half_h) / half_tan
		var need_h   : float = (float(ext.half_w) / aspect) / half_tan
		var distance : float = maxf(need_v, need_h) * pad + float(ext.half_depth)
		cam.global_position = target + back * distance
		cam.look_at(target, Vector3.UP)
		ext = _extents_in_camera_space(cam, corners)   # re-measure after moving
	else:
		cam.projection = Camera3D.PROJECTION_ORTHOGONAL
		# `size` is the vertical extent of the box, hence the doubling.
		cam.size = 2.0 * maxf(float(ext.half_h), float(ext.half_w) / aspect) * pad

	# Depth: the camera looks along -Z, so a visible point has negative local z
	# and its distance is -z. Pad by 1 m either side against rounding.
	ext = _extents_in_camera_space(cam, _aabb_corners(world_aabb))
	cam.near = maxf(float(ext.near) - 1.0, 0.05)
	cam.far  = float(ext.far) + 1.0

	cam.make_current()
	_camera = cam

	var lens := ("perspective fov %.0f°" % cam.fov) if camera_perspective \
		else ("orthographic size %.2f" % cam.size)
	print("  camera        : %s, pitch %.1f° yaw %.1f°, padding %.0f%%, aspect %.3f"
		% [lens, camera_pitch_deg, camera_yaw_deg, camera_padding * 100.0, aspect])
	print("                  framing %.1f m x %.1f m of building, distance %.2f, near %.2f, far %.2f (all derived)"
		% [focus.size.x, focus.size.z, cam.global_position.distance_to(target), cam.near, cam.far])
	# How much ground the screen shows, against how much the model has: a garden
	# at least this big fills the screen, anything smaller shows the ground past it.
	var shown := _ground_footprint(cam, aspect, world_aabb.position.y)
	print("                  screen shows %.1f m x %.1f m of ground, the model has %.1f m x %.1f m"
		% [shown.size.x, shown.size.y, world_aabb.size.x, world_aabb.size.z])

	# ── DEBUG CAMERA — TEMPORARY, delete this block and scripts/DebugOrbit.gd ──
	# Mouse control for visual checking. It attaches to the camera above rather
	# than replacing it, so the fixed framing stays exactly as printed until the
	# first drag, and F restores it.
	if debug_free_camera:
		var orbit := preload("res://scripts/DebugOrbit.gd").new()
		orbit.name = "DebugOrbit"
		add_child(orbit)
		orbit.setup(cam, target, cam.global_position.distance_to(target),
			Vector2(world_aabb.size.x, world_aabb.size.z))
	# ── end DEBUG CAMERA ──────────────────────────────────────────────────────


## The eight corners of an AABB. Measuring all eight — rather than just the
## centre and size — is what makes the fit correct at an arbitrary camera angle:
## once rotated, the box's silhouette is not axis-aligned any more.
func _aabb_corners(box: AABB) -> PackedVector3Array:
	var p := box.position
	var s := box.size
	return PackedVector3Array([
		p,
		p + Vector3(s.x, 0.0, 0.0),
		p + Vector3(0.0, s.y, 0.0),
		p + Vector3(0.0, 0.0, s.z),
		p + Vector3(s.x, s.y, 0.0),
		p + Vector3(s.x, 0.0, s.z),
		p + Vector3(0.0, s.y, s.z),
		p + s,
	])


## Half-extents of the corners as seen by `cam`, in its own space, plus the
## depth range along the view direction.
func _extents_in_camera_space(cam: Camera3D, corners: PackedVector3Array) -> Dictionary:
	var inv := cam.global_transform.affine_inverse()
	var lo := Vector3(INF, INF, INF)
	var hi := -lo
	for c in corners:
		var l := inv * c
		lo = lo.min(l)
		hi = hi.max(l)
	return {
		"half_w":     maxf(absf(lo.x), absf(hi.x)),
		"half_h":     maxf(absf(lo.y), absf(hi.y)),
		"half_depth": (hi.z - lo.z) * 0.5,
		"near":       -hi.z,      # nearest point: least negative local z
		"far":        -lo.z,
	}


## What prepare-obj.py found in the .sh3d besides doors and windows — see
## <home>_scene.json. Empty if there is none.
func _scene_info() -> Dictionary:
	var path := HOME_OBJ.get_basename() + "_scene.json"
	if not FileAccess.file_exists(path):
		return {}
	var data = JSON.parse_string(FileAccess.get_file_as_string(path))
	if typeof(data) != TYPE_DICTIONARY:
		push_warning("%s is not valid JSON — framing the whole model on the default ground." % path)
		return {}
	return data as Dictionary


## The building's box in world space: the indoor rooms and their walls, full
## model height. Without that information, the whole model.
func _building_aabb(scene: Dictionary, export_aabb: AABB, world_aabb: AABB) -> AABB:
	var building := scene.get("building", {}) as Dictionary
	var lo := building.get("min", []) as Array
	var hi := building.get("max", []) as Array
	if lo.size() != 2 or hi.size() != 2:
		return world_aabb
	# Export units → world, exactly as the house mesh is placed in _ready().
	var origin := Vector2(export_aabb.position.x, export_aabb.position.z)
	var a := (Vector2(float(lo[0]), float(lo[1])) - origin) * UNIT_SCALE
	var b := (Vector2(float(hi[0]), float(hi[1])) - origin) * UNIT_SCALE
	return AABB(Vector3(a.x, world_aabb.position.y, a.y), Vector3(b.x - a.x, world_aabb.size.y, b.y - a.y))


## Ground stretching past the model in every direction, in the ground colour set
## in Sweet Home 3D (3D view > Modify 3D view), as its own view shows it. So the
## screen never shows empty background, however far the garden reaches.
##
## It sits just below the model's floor so the two never fight over the same
## pixels, and outside the navigation region, so nobody walks off the property.
func _add_ground(world_aabb: AABB, scene: Dictionary) -> void:
	var plane := PlaneMesh.new()
	plane.size = Vector2.ONE * world_aabb.size.length() * 10.0
	var mat := StandardMaterial3D.new()
	mat.albedo_color      = Color.html(str(scene.get("ground_color", "#a8a8a8")))
	mat.roughness         = 1.0
	mat.metallic_specular = 0.0
	var ground := MeshInstance3D.new()
	ground.name              = "Ground"
	ground.mesh              = plane
	ground.material_override = mat
	ground.cast_shadow       = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	ground.position = Vector3(world_aabb.get_center().x, world_aabb.position.y - 0.01, world_aabb.get_center().z)
	add_child(ground)


## Where the corners of the view meet the ground plane, as a rectangle in x/z.
## Infinite if a corner looks at or above the horizon.
func _ground_footprint(cam: Camera3D, aspect: float, ground_y: float) -> Rect2:
	var basis := cam.global_transform.basis
	var lo := Vector2(INF, INF)
	var hi := -lo
	for sx: float in [-1.0, 1.0]:
		for sy: float in [-1.0, 1.0]:
			var origin := cam.global_position
			var dir := -basis.z
			if cam.projection == Camera3D.PROJECTION_PERSPECTIVE:
				var t := tan(deg_to_rad(cam.fov) * 0.5)   # fov is vertical (keep_aspect height)
				dir = basis * Vector3(sx * t * aspect, sy * t, -1.0)
			else:
				origin += basis * Vector3(sx * cam.size * 0.5 * aspect, sy * cam.size * 0.5, 0.0)
			if dir.y > -0.0001:
				return Rect2(Vector2.ZERO, Vector2(INF, INF))
			var p := origin + dir * ((ground_y - origin.y) / dir.y)
			lo = lo.min(Vector2(p.x, p.z))
			hi = hi.max(Vector2(p.x, p.z))
	return Rect2(lo, hi - lo)


## The real aspect ratio, not an assumed one. The project window is 1600x900
## (1.778) while the old constant said 1280/800 (1.6), so the previous framing
## was fitting to a viewport that did not exist.
func _viewport_aspect() -> float:
	var size := get_viewport().get_visible_rect().size
	if size.y <= 0.0:
		return 16.0 / 9.0
	return size.x / size.y


# ── Lighting ──────────────────────────────────────────────────────────────────

static func has_rendering_device() -> bool:
	return RenderingServer.get_rendering_device() != null


func _setup_lights() -> void:
	# Flat, like Sweet Home 3D's own renderer: ambient dominates so surfaces
	# read as their albedo whichever way they face.
	var sun := DirectionalLight3D.new()
	sun.name             = "Sun"
	sun.rotation_degrees = Vector3(-62.0, 35.0, 0.0)
	sun.light_energy     = 0.95
	sun.light_color      = Color(1.0, 0.99, 0.97)
	sun.shadow_enabled   = true
	sun.shadow_opacity   = 0.55
	# One shadow pass instead of four cascades: the camera looks straight down
	# from a fixed height, so splits buy nothing, and the whole house mesh is
	# drawn again for every split (the kiosk GPU is the bottleneck).
	sun.directional_shadow_mode         = DirectionalLight3D.SHADOW_ORTHOGONAL
	sun.directional_shadow_max_distance = 40.0
	add_child(sun)

	var fill := DirectionalLight3D.new()
	fill.name             = "Fill"
	fill.rotation_degrees = Vector3(-40.0, -140.0, 0.0)
	fill.light_energy     = 0.84
	fill.light_color      = Color(0.94, 0.96, 1.0)
	fill.shadow_enabled   = false
	add_child(fill)


func _setup_environment() -> void:
	var env := Environment.new()
	env.background_mode  = Environment.BG_COLOR
	env.background_color = Color(0.87, 0.88, 0.89)

	# The MTL leaves most surfaces at Kd 1,1,1 and Sweet Home 3D's own view is
	# bright, so ambient carries the scene. From straight above the visible area
	# is mostly dark parquet and black wall tops, which soak up a lot of light.
	env.ambient_light_source = Environment.AMBIENT_SOURCE_COLOR
	env.ambient_light_color  = Color(1.0, 1.0, 1.0)
	env.ambient_light_energy = 1.15 if has_rendering_device() else 0.85

	env.tonemap_mode     = Environment.TONE_MAPPER_LINEAR
	env.tonemap_exposure = 1.0

	if has_rendering_device():
		env.ssao_enabled      = true
		env.ssao_radius       = 0.4
		env.ssao_intensity    = 0.6
		env.ssao_light_affect = 0.0

	var we := WorldEnvironment.new()
	we.name        = "WorldEnvironment"
	we.environment = env
	add_child(we)


# ── Utilities ─────────────────────────────────────────────────────────────────

## `-- --shot <path>` renders a few frames then writes a PNG and quits. Used to
## capture a still without needing someone to sit and watch the window.
func _maybe_screenshot() -> void:
	var args := OS.get_cmdline_user_args()
	var path := ""
	for i in args.size():
		if args[i] == "--shot" and i + 1 < args.size():
			path = args[i + 1]
	if path.is_empty():
		return

	await get_tree().process_frame
	await get_tree().process_frame
	await get_tree().process_frame
	await RenderingServer.frame_post_draw

	var img := get_viewport().get_texture().get_image()
	var err := img.save_png(path)
	print("[Main] screenshot -> %s (%s)" % [path, "ok" if err == OK else error_string(err)])
	get_tree().quit()


func _fail(message: String) -> void:
	push_error(message)
	var label := Label.new()
	label.text = message
	label.add_theme_font_size_override("font_size", 18)
	label.set_anchors_preset(Control.PRESET_CENTER)
	var layer := CanvasLayer.new()
	layer.add_child(label)
	add_child(layer)

const GRAB_RADIUS := 2.0                          # metres on the floor

var _fingers : Dictionary = {}                    # touch index → Mannequin
var _people  : Array = []

# ── People ────────────────────────────────────────────────────────────────────

const MANNEQUIN_SCENE  := preload("res://scenes/Mannequin.tscn")
## Only to report which way people move — the switch itself lives there.
const MANNEQUIN_SCRIPT := preload("res://scripts/Mannequin.gd")

## How many people are on the floor plan at start.
@export_range(0, 12, 1) var people_count : int = 3

## Smallest gap between two spawn points, so nobody starts inside someone else.
const PEOPLE_MIN_SPACING := 1.0                   # metres

## A tint per person, so each finger's mannequin is easy to follow.
const PEOPLE_COLORS := [
	Color(0.85, 0.35, 0.25), Color(0.25, 0.50, 0.85), Color(0.30, 0.70, 0.35),
	Color(0.90, 0.70, 0.20), Color(0.60, 0.35, 0.75), Color(0.20, 0.70, 0.70),
]


## Voxel resolution for the navmesh bake.
##
## Sweet Home 3D exports rooms WITH ceilings — floor at 0.00 m, ceiling at 2.00 m
## in the default home — so headroom is exactly the ceiling height. Recast works
## in voxels and rounds agent_height UP to whole voxels: at Godot's default 0.25 m
## a 1.8 m agent becomes 2.0 m, the floor's top rounds up too, and every room is
## judged too low to stand in. The only walkable surfaces left are the ceiling-
## free terrace outside and the tops of the ceilings themselves.
##
## 0.05 m fits 1.8 m exactly (36 voxels), leaving real clearance. Every agent
## value below is a whole multiple of its cell size, so nothing gets rounded.
const NAV_CELL_SIZE   := 0.1
const NAV_CELL_HEIGHT := 0.05

var _nav_iteration_before := 0


func _setup_navigation(house: MeshInstance3D) -> void:
	# The navigation map must use the same cells as the navmesh, or Godot refuses
	# to merge them. The world map is created with the 0.25 m defaults.
	var map := get_world_3d().navigation_map
	NavigationServer3D.map_set_cell_size(map, NAV_CELL_SIZE)
	NavigationServer3D.map_set_cell_height(map, NAV_CELL_HEIGHT)

	var region := NavigationRegion3D.new()
	region.name = "Navigation"
	var nm := NavigationMesh.new()
	nm.cell_size       = NAV_CELL_SIZE
	nm.cell_height     = NAV_CELL_HEIGHT
	nm.agent_radius    = 0.3                      # 3 cells; matches the agent in Mannequin.tscn
	nm.agent_height    = 1.8                      # 36 cells
	nm.agent_max_climb = 0.2                      # door thresholds yes, 0.5 m sofa seats and beds no
	region.navigation_mesh = nm
	add_child(region)
	house.reparent(region)                        # baking parses the region's children

	# Remember the map's revision BEFORE baking. The new navmesh is only usable
	# once the map has been rebuilt past this point; checking "does the map
	# answer at all" instead would accept a stale, previously baked mesh.
	_nav_iteration_before = NavigationServer3D.map_get_iteration_id(map)
	region.bake_finished.connect(_on_navigation_baked.bind(region), CONNECT_ONE_SHOT)
	region.bake_navigation_mesh()                 # threaded; emits bake_finished


## bake_finished fires before the navigation map has picked the result up — that
## happens on a later physics sync. Wait for the map's revision to move past the
## one recorded before baking, bounded so a failed bake cannot hang the game.
func _on_navigation_baked(region: NavigationRegion3D) -> void:
	var map := region.get_navigation_map()
	for _i in 180:                                # ~3 s at 60 physics ticks
		await get_tree().physics_frame
		if NavigationServer3D.map_get_iteration_id(map) > _nav_iteration_before \
				and NavigationServer3D.map_get_random_point(map, 1, true) != Vector3.ZERO:
			_spawn_people(map, region.navigation_mesh)
			return
	push_error("Navigation mesh never became available — no people spawned. "
		+ "Check that the house has walkable floor and no door blocks every room.")


## Place people on random points of the walkable floor that the camera shows.
## Nothing about the house is hardcoded, so this works for any Sweet Home 3D
## export.
##
## The garden can reach past the edges of the screen and is walkable there too,
## so a point only counts if a whole person standing on it is in view.
func _spawn_people(map: RID, nm: NavigationMesh) -> void:
	# The navmesh also covers the tops of beds, tables and counters — flat,
	# disconnected islands. Sample widely, treat the lowest height found as the
	# floor, and only accept points near it.
	var samples : Array[Vector3] = []
	for _i in 120:
		samples.append(NavigationServer3D.map_get_random_point(map, 1, true))
	var floor_y := INF
	for s in samples:
		floor_y = minf(floor_y, s.y)

	var chosen : Array[Vector3] = []
	for s in samples:
		if chosen.size() >= people_count:
			break
		if s.y > floor_y + 0.4:
			continue                              # furniture top, not floor
		if not _fully_visible(s, nm.agent_radius, nm.agent_height):
			continue                              # off screen, or cut by its edge
		var clear := true
		for c in chosen:
			if Vector2(c.x - s.x, c.z - s.z).length() < PEOPLE_MIN_SPACING:
				clear = false
				break
		if clear:
			chosen.append(s)

	for i in chosen.size():
		var m := MANNEQUIN_SCENE.instantiate() as CharacterBody3D
		m.name     = "Person%d" % (i + 1)
		m.person_id = "p%d" % (i + 1)
		# Both set before add_child: _ready reads the position, and Appearance
		# dresses them in their colour as they are built.
		m.position = chosen[i]
		m.set_color(PEOPLE_COLORS[i % PEOPLE_COLORS.size()])
		add_child(m)
		_people.append(m)

	var looks : Array[String] = []
	for p in _people:
		looks.append(str(p.call("looks_like")))
	print("  people        : %d spawned on the visible walkable floor (asked for %d), as %s"
		% [chosen.size(), people_count, ", ".join(looks)])
	print("  movement      : %s" % ("routed over the navigation mesh" \
		if MANNEQUIN_SCRIPT.SMART_NAVIGATION else "straight at the touch point"))
	if chosen.size() < people_count:
		push_warning("Only %d of %d people fit with %.1f m spacing on the visible floor."
			% [chosen.size(), people_count, PEOPLE_MIN_SPACING])


## Whether someone standing at `p` is entirely on screen: the box their body
## fills, `radius` around them and `height` tall, lies inside the view.
func _fully_visible(p: Vector3, radius: float, height: float) -> bool:
	if _camera == null:
		return true
	for y: float in [0.0, height]:
		for dx: float in [-radius, radius]:
			for dz: float in [-radius, radius]:
				if not _camera.is_position_in_frustum(p + Vector3(dx, y, dz)):
					return false
	return true

## Switched over MQTT (game/input_type/touch_enabled, see GameBridge). While off,
## touches move nobody and no door badges appear.
var touch_enabled := true


func set_touch_enabled(on: bool) -> void:
	touch_enabled = on
	_fingers.clear()                              # fingers on the screen now let go
	(get_node("OpeningsController") as OpeningsController).prompts_enabled = on
	print("[Main] touch input %s" % ("on" if on else "off"))


## Whatever finger is steering `person` lets go of them, so an MQTT command is
## not overwritten by the next drag.
func release(person: Node) -> void:
	for index in _fingers.keys():
		if _fingers[index] == person:
			_fingers.erase(index)


func _unhandled_input(e: InputEvent) -> void:
	if not touch_enabled:
		return
	if e is InputEventScreenTouch:
		if e.pressed:
			var hit := _floor_hit(e.position)
			if hit != Vector3.INF:
				var p := _nearest_free(hit)
				if p:
					_fingers[e.index] = p
					_fingers[e.index].walk_to(hit)
		else:
			_fingers.erase(e.index)               # it keeps walking to the last target
	elif e is InputEventScreenDrag and _fingers.has(e.index):
		var hit := _floor_hit(e.position)
		if hit != Vector3.INF:
			_fingers[e.index].walk_to(hit)

## Where a screen point lands on the floor plane, or Vector3.INF if the ray
## misses (pointing at or above the horizon). Returning a concrete Vector3 with
## a sentinel — rather than Plane.intersects_ray's Variant-or-null — keeps
## callers statically typed.
func _floor_hit(screen: Vector2) -> Vector3:
	var cam := get_viewport().get_camera_3d()
	if cam == null:
		return Vector3.INF
	var hit: Variant = Plane(Vector3.UP, 0.0).intersects_ray(
		cam.project_ray_origin(screen), cam.project_ray_normal(screen))
	if hit == null:
		return Vector3.INF
	return hit as Vector3

func _nearest_free(at: Vector3) -> Node3D:
	var taken := _fingers.values()
	var best : Node3D = null
	var best_d := GRAB_RADIUS
	for p in _people:
		var d := Vector2(p.global_position.x - at.x, p.global_position.z - at.z).length()
		if d < best_d and not p in taken:
			best = p; best_d = d
	return best
