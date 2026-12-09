## OpeningsController — doors and windows that people can open and close.
##
## Loads the openings prepare-obj.py extracted from the Sweet Home 3D export.
## While anyone is near one, a badge beside it shows an animation of what a tap
## will do — open it if it is shut, close it if it is open. The badge never
## blocks: nobody is paused and only the badge itself takes touches. It
## disappears on its own once everyone has walked away.
##
## One badge per opening, following whoever is nearest.

class_name OpeningsController
extends Node

## Someone closer than this to an opening's centre brings up its badge...
const SHOW_RADIUS := 1.0                          # metres
## ...and it goes away once nobody is within this. The gap between the two
## keeps it from flickering for someone standing right at the boundary.
const HIDE_RADIUS := 1.7

var openings : Array[Opening] = []

## Off while touch input is switched off (Main.set_touch_enabled): no badges.
var prompts_enabled := true:
	set(on):
		prompts_enabled = on
		if not on:
			for op in _cards.keys():
				_dismiss(op)

var _layer : CanvasLayer
var _cards : Dictionary = {}                      # Opening → DoorPrompt on screen


## `home_obj_path` is the house OBJ; its openings file sits beside it as
## <name>_openings.json. `house_offset` and `unit_scale` are the transform
## applied to the house mesh.
func setup(home_obj_path: String, house_offset: Vector3, unit_scale: float) -> void:
	_layer = CanvasLayer.new()
	_layer.name  = "Prompts"
	_layer.layer = 10
	add_child(_layer)

	var json_path := home_obj_path.get_basename() + "_openings.json"
	if not FileAccess.file_exists(json_path):
		push_warning("No %s — run `make prepare-obj`. Doors and windows will not open." % json_path)
		return
	var data = JSON.parse_string(FileAccess.get_file_as_string(json_path))
	if typeof(data) != TYPE_DICTIONARY:
		push_error("%s is not valid JSON." % json_path)
		return

	var root := Node3D.new()
	root.name = "Openings"
	add_child(root)
	var doors := 0
	for d in (data as Dictionary).get("openings", []):
		var op := Opening.new()
		root.add_child(op)
		op.setup(d as Dictionary, home_obj_path.get_base_dir(), house_offset, unit_scale)
		op.navigation_changed.connect(_on_navigation_changed)
		op.swing_finished.connect(_on_swing_finished)
		openings.append(op)
		if op.kind == "door":
			doors += 1
	print("  openings      : %d (%d doors, %d windows)" % [openings.size(), doors, openings.size() - doors])


## Doorway blockers for baking the navmesh with every door shut. See
## Opening.bake_blocker().
func door_blockers() -> Array[Dictionary]:
	var out : Array[Dictionary] = []
	for op in openings:
		var b := op.bake_blocker()
		if not b.is_empty():
			out.append(b)
	return out


func _process(_delta: float) -> void:
	if openings.is_empty():
		return
	var people := get_tree().get_nodes_in_group("people")
	for op in openings:
		var nearest : Node3D = null
		var best := INF
		for n in people:
			var p := n as Node3D
			var d := Vector2(p.global_position.x - op.center.x, p.global_position.z - op.center.z).length()
			if d < best:
				best = d
				nearest = p

		var card : DoorPrompt = _cards.get(op)
		if card != null:
			if best > HIDE_RADIUS:
				_dismiss(op)                      # everyone walked away
			else:
				card.track(nearest)
		elif best < SHOW_RADIUS and prompts_enabled:
			_show(op, nearest)


func _show(op: Opening, person: Node3D) -> void:
	var card := DoorPrompt.new()
	card.name = "Prompt_%s" % op.name
	_layer.add_child(card)
	var others : Array[Vector3] = []
	for o in openings:
		if o != op:
			others.append(o.center)
	card.setup(op, person, others)
	card.busy = false
	card.activated.connect(_on_activated)
	_cards[op] = card


func _dismiss(op: Opening) -> void:
	var card : DoorPrompt = _cards.get(op)
	_cards.erase(op)
	if card != null:
		card.dismiss()


## Tapped: do what the icon shows. Taps are ignored until the swing finishes.
func _on_activated(card: DoorPrompt) -> void:
	card.busy = true
	card.opening.set_open(not card.opening.is_open)


## The swing is done: the badge (if still shown) now offers the other action.
func _on_swing_finished(op: Opening) -> void:
	var card : DoorPrompt = _cards.get(op)
	if card != null:
		card.busy = false
		card.refresh()


## A way through was opened or shut. The navigation map picks that up on its
## next sync; after that, everyone plans again toward the same goal — someone
## waiting at a door that just opened walks on, and a path through a door that
## just shut now ends at that door.
func _on_navigation_changed(_op: Opening) -> void:
	await get_tree().physics_frame
	await get_tree().physics_frame
	for n in get_tree().get_nodes_in_group("people"):
		if n.has_method("repath"):
			n.repath()
