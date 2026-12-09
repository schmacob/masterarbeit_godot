## Opening — one door or window from the Sweet Home 3D export.
##
## Holds the parts that swing (cut out per hinge by prepare-obj.py, each with
## its hinge axis at the mesh origin), whether it is open, and the navigation
## link that lets people through only while it is open.
##
## Walkability comes in two halves. The house navmesh is baked with every
## doorway shut — Main adds a temporary blocker per door from bake_blocker(),
## and windows are already shut by the wall under the sill. A NavigationLink3D
## straight through the opening then joins the two sides. People only walk on
## OPEN_LAYER, which the link is on while the opening is open; once shut it
## moves to SHUT_LAYER. There it still shows a person that this door is what
## stands between them and their goal, so they walk up to it and wait instead of
## wandering off (see Mannequin). Moving a link takes effect on the next map
## sync, so a door moving never needs a re-bake.

class_name Opening
extends Node3D

signal swing_finished(opening: Opening)
## The way through this opening was switched on or off.
signal navigation_changed(opening: Opening)

## Navigation layer bits of the walk-through link — see the header.
const OPEN_LAYER := 1
const SHUT_LAYER := 2

const SWING_SECONDS := 0.6
## How far past the wall face each end of the walk-through link reaches. The
## navmesh stops an agent radius short of walls; this lands both ends on it.
const LINK_REACH := 0.45                          # metres

var opening_id   := -1
var display_name := ""
var kind         := "door"                        # "door" or "window"
var is_open      := false

## Floor-level centre of the opening, in world metres.
var center := Vector3.ZERO
## Horizontal direction straight through the wall.
var normal := Vector3.BACK
## Width of the opening, in world metres.
var width := 0.9
## How far the way through reaches to either side of `center`: half the wall's
## depth plus LINK_REACH. Also how deep the doorway is for spans().
var reach := 0.55

var _data        : Dictionary = {}
var _hinges      : Array[Node3D] = []
var _open_angles : PackedFloat32Array = PackedFloat32Array()
var _tween       : Tween
var _link        : NavigationLink3D


## `data` is one entry of <home>_openings.json. `house_offset` and `unit_scale`
## are the transform Main applies to the house mesh.
func setup(data: Dictionary, mesh_dir: String, house_offset: Vector3, unit_scale: float) -> void:
	_data        = data
	opening_id   = int(data.get("id", -1))
	display_name = str(data.get("name", "Opening"))
	kind         = str(data.get("kind", "door"))
	name         = "Opening%d" % opening_id

	# Swinging parts, under the house's own transform so they land in place.
	var geometry := Node3D.new()
	geometry.name     = "Geometry"
	geometry.position = house_offset
	geometry.scale    = Vector3.ONE * unit_scale
	add_child(geometry)

	for s in data.get("sashes", []):
		var sash := s as Dictionary
		var mesh_path := mesh_dir.path_join(str(sash.get("mesh", "")))
		var mesh := load(mesh_path) as Mesh
		if mesh == null:
			push_warning("Opening %s: could not load %s — run `make prepare-obj`." % [display_name, mesh_path])
			continue
		var pivot := sash.get("pivot", [0.0, 0.0]) as Array
		var hinge := Node3D.new()
		hinge.name     = "Hinge%d" % int(sash.get("hinge", 1))
		hinge.position = Vector3(float(pivot[0]), 0.0, float(pivot[1]))   # export units
		geometry.add_child(hinge)
		var mi := MeshInstance3D.new()
		mi.mesh = mesh
		hinge.add_child(mi)
		_hinges.append(hinge)
		_open_angles.append(float(sash.get("open_angle", 0.0)))

	var c := data.get("center", [0.0, 0.0, 0.0]) as Array
	center = house_offset + Vector3(float(c[0]), 0.0, float(c[2])) * unit_scale
	# The opening's local depth axis in the export: prepare-obj.py maps a point
	# into the opening's frame with lz = -dx*sin(a) + dz*cos(a).
	var angle := float(data.get("angle", 0.0))
	normal = Vector3(-sin(angle), 0.0, cos(angle))
	width  = float(data.get("width", 90.0)) * unit_scale

	reach = float(data.get("depth", 20.0)) * unit_scale * 0.5 + LINK_REACH
	add_to_group("openings")
	_link = NavigationLink3D.new()
	_link.name           = "WalkThrough"
	_link.start_position = center - normal * reach
	_link.end_position   = center + normal * reach
	_link.bidirectional  = true
	_link.navigation_layers = OPEN_LAYER if is_open else SHUT_LAYER
	add_child(_link)


## Whether `point` is in the doorway itself: within this opening's width and no
## further through the wall than the way through reaches. Used by people who
## walk without planning a route, to tell the gap in the floor at a doorway from
## a wall they should slide along (see Mannequin).
func spans(point: Vector3) -> bool:
	var local := point - center
	var along := Vector3(normal.z, 0.0, -normal.x)
	return absf(local.dot(along)) <= width * 0.5 and absf(local.dot(normal)) <= reach


## A box filling the doorway, in export units (the house mesh's own space), for
## baking the navmesh with this door shut. Windows return an empty dictionary:
## the wall under the sill already shuts them.
##
## The box stops at 1.8 m. A blocker poking up through the 2.0 m ceiling would
## leave a walkable little island on its top.
func bake_blocker() -> Dictionary:
	if kind != "door":
		return {}
	var c := _data.get("center", [0.0, 0.0, 0.0]) as Array
	var height := minf(float(_data.get("height", 208.0)), 180.0)
	return {
		"position":   Vector3(float(c[0]), height * 0.5, float(c[2])),
		"size":       Vector3(float(_data.get("width", 90.0)) + 6.0, height,
		                      float(_data.get("depth", 20.0)) + 8.0),
		"rotation_y": -float(_data.get("angle", 0.0)),
	}


## Swing to `open`. Closing shuts the way through immediately; opening makes it
## walkable once the swing has finished. Emits swing_finished when done — also
## when nothing had to move, so a caller waiting on it is never left hanging.
func set_open(open: bool) -> void:
	if _tween and _tween.is_valid():
		_tween.kill()
	if open == is_open:
		swing_finished.emit.call_deferred(self)
		return
	is_open = open
	if not open:
		_set_walkable(false)
	if _hinges.is_empty():
		_on_swing_done()
		return
	_tween = create_tween().set_parallel(true) \
		.set_trans(Tween.TRANS_CUBIC).set_ease(Tween.EASE_IN_OUT)
	for i in _hinges.size():
		_tween.tween_property(_hinges[i], "rotation:y", _open_angles[i] if open else 0.0, SWING_SECONDS)
	_tween.chain().tween_callback(_on_swing_done)


func _on_swing_done() -> void:
	if is_open:
		_set_walkable(true)
	swing_finished.emit(self)


func _set_walkable(on: bool) -> void:
	var layers := OPEN_LAYER if on else SHUT_LAYER
	if _link.navigation_layers == layers:
		return
	_link.navigation_layers = layers
	navigation_changed.emit(self)
