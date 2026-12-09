## DoorPrompt — the badge that appears beside a door or window when someone is
## near it. It holds a single animated icon and nothing else: the door swinging
## open while it is shut, swinging shut while it is open. Tapping the badge does
## exactly what the icon shows, after which the icon flips to the other action.
##
## It does not get in the way:
##   * It takes only touches that begin on it. Every other touch — including a
##     finger steering someone across it — reaches the floor plan.
##   * Nobody is paused. The badge fades away on its own once everyone has
##     walked off (OpeningsController decides when).
##   * It sits beside the door, along the wall, joined to it by a leader line in
##     the nearest person's colour. The side is picked once, clear of the other
##     doors and windows, so it never jumps across the doorway and people
##     walking through never pass under it.
##
## Touches are hit-tested here in _input rather than through the GUI. The GUI
## hands a drag to whichever Control is under the finger — even a drag that
## began elsewhere — and swallows it, so a finger steering a person lost them
## the moment it crossed the badge. A touch that begins on the badge is claimed
## together with its drag and release. The project turns off
## emulate_mouse_from_touch so several fingers can steer several people at once;
## a desktop mouse still produces touch (emulate_touch_from_mouse is on), so one
## activation per tap on the kiosk and per click on the dev machine.

class_name DoorPrompt
extends PanelContainer

signal activated(prompt: DoorPrompt)

const GAP_FROM_DOOR := 40.0                        # px between the door's edge and the badge
const EDGE_MARGIN   := 8.0
const FOLLOW        := 0.25                        # position smoothing per frame

var opening : Opening = null
## While the real door is still moving, taps are ignored and the icon dims.
var busy := false:
	set(value):
		busy = value
		if _icon:
			_icon.dimmed = value

var _icon    : DoorIcon
var _style   : StyleBoxFlat
var _accent  := Color.WHITE
var _door_px := Vector2.ZERO
var _placed  := false
var _leaving := false
## Which way along the wall the badge sits, +1 or -1; 0 until chosen.
var _side    := 0
## Other openings' centres, for picking a side clear of them.
var _others  : Array[Vector3] = []
## The touch pressed on the badge, or -1.
var _finger  := -1


func setup(op: Opening, person: Node3D, others: Array[Vector3]) -> void:
	opening = op
	_others = others
	mouse_filter = Control.MOUSE_FILTER_IGNORE    # see the header: input comes via _input

	_style = StyleBoxFlat.new()
	_style.bg_color      = Color(0.09, 0.10, 0.12, 0.92)
	_style.set_border_width_all(3)
	_style.set_corner_radius_all(20)
	_style.set_content_margin_all(10)
	_style.shadow_color  = Color(0, 0, 0, 0.35)
	_style.shadow_size   = 10
	_style.shadow_offset = Vector2(0, 4)
	add_theme_stylebox_override("panel", _style)

	_icon = DoorIcon.new()
	_icon.kind    = op.kind
	_icon.opening = not op.is_open
	add_child(_icon)
	track(person)

	# Place it now. It was added while other nodes are being processed, so its
	# own _process first runs next frame — too late for the frame it is first
	# drawn in, which would show it in the top-left corner. Its size is only
	# worked out later as well, so take the one its contents need.
	reset_size()
	_place()


## Take on the colour of a (possibly different) person: the nearest one.
func track(person: Node3D) -> void:
	var colour := Color.WHITE
	if person != null and person.has_method("get_color"):
		colour = person.get_color()
	if colour != _accent:
		_accent = colour
		_style.border_color = colour


## The opening changed state: show the other action from the start.
func refresh() -> void:
	_icon.opening = not opening.is_open
	_icon.restart()


## Fade out and remove itself. Taps after this are ignored.
func dismiss() -> void:
	if _leaving:
		return
	_leaving = true
	var t := create_tween().set_parallel(true)
	t.tween_property(self, "modulate:a", 0.0, 0.15)
	t.tween_property(self, "scale", Vector2(0.9, 0.9), 0.15)
	t.chain().tween_callback(queue_free)


func _ready() -> void:
	modulate.a = 0.0
	scale = Vector2(0.85, 0.85)
	var t := create_tween().set_parallel(true).set_trans(Tween.TRANS_BACK).set_ease(Tween.EASE_OUT)
	t.tween_property(self, "modulate:a", 1.0, 0.18)
	t.tween_property(self, "scale", Vector2.ONE, 0.22)


## A mouse arrives as touch too — see the header.
func _input(e: InputEvent) -> void:
	if e is InputEventScreenTouch:
		var t := e as InputEventScreenTouch
		if t.pressed:
			if _finger == -1 and not _leaving and get_global_rect().has_point(t.position):
				_finger = t.index
				_pressed_look(true)
				get_viewport().set_input_as_handled()
		elif t.index == _finger:
			_finger = -1
			_pressed_look(false)
			get_viewport().set_input_as_handled()
			# Act on release, and only if still on the badge — sliding off cancels.
			if get_global_rect().has_point(t.position) and not busy and not _leaving:
				activated.emit(self)
	elif e is InputEventScreenDrag and (e as InputEventScreenDrag).index == _finger:
		get_viewport().set_input_as_handled()


func _pressed_look(down: bool) -> void:
	if _leaving:
		return
	scale = Vector2(0.93, 0.93) if down else Vector2.ONE
	_style.bg_color = Color(0.16, 0.17, 0.20, 0.95) if down else Color(0.09, 0.10, 0.12, 0.92)


func _process(_delta: float) -> void:
	_place()


## Move beside the door as the camera sees it: straight there the first time,
## smoothly after that.
func _place() -> void:
	var cam := get_viewport().get_camera_3d()
	if cam == null or opening == null:
		return
	var door_world := opening.center + Vector3(0.0, 1.0, 0.0)
	if cam.is_position_behind(door_world):
		return
	_door_px = cam.unproject_position(door_world)
	if _side == 0 and size != Vector2.ZERO:
		_side = _pick_side(cam)

	var target := _spot(cam, _side if _side != 0 else 1)
	var view := get_viewport().get_visible_rect().size
	target.x = clampf(target.x, EDGE_MARGIN, maxf(view.x - size.x - EDGE_MARGIN, EDGE_MARGIN))
	target.y = clampf(target.y, EDGE_MARGIN, maxf(view.y - size.y - EDGE_MARGIN, EDGE_MARGIN))
	position = target if not _placed else position.lerp(target, FOLLOW)
	_placed = size != Vector2.ZERO
	pivot_offset = size * 0.5
	queue_redraw()


## Top-left corner for the badge just past the door's edge on `side`, along the wall.
func _spot(cam: Camera3D, side: int) -> Vector2:
	var along := Vector3(opening.normal.z, 0.0, -opening.normal.x)
	var edge_px := cam.unproject_position(opening.center + along * (opening.width * 0.5 * side)
		+ Vector3(0.0, 1.0, 0.0))
	var dir := edge_px - _door_px
	dir = dir.normalized() if dir.length() > 1.0 else Vector2(side, 0.0)
	var half := size * 0.5
	return edge_px + dir * (_edge_distance(half, dir) + GAP_FROM_DOOR) - half


## The side that stays on screen and farthest from the other doors and windows.
func _pick_side(cam: Camera3D) -> int:
	var view := Rect2(Vector2.ZERO, get_viewport().get_visible_rect().size)
	var best_side := 1
	var best_score := -INF
	for side: int in [1, -1]:
		var badge := Rect2(_spot(cam, side), size)
		var score := 1.0e6
		for c in _others:
			var p := c + Vector3(0.0, 1.0, 0.0)
			if not cam.is_position_behind(p):
				score = minf(score, badge.get_center().distance_to(cam.unproject_position(p)))
		if not view.encloses(badge):
			score -= 1.0e7                        # off screen is worse than crowded
		if score > best_score:
			best_score = score
			best_side = side
	return best_side


## Distance from a box's centre to its edge along `dir`.
static func _edge_distance(half: Vector2, dir: Vector2) -> float:
	var tx := half.x / absf(dir.x) if absf(dir.x) > 0.0001 else INF
	var ty := half.y / absf(dir.y) if absf(dir.y) > 0.0001 else INF
	return minf(tx, ty)


## Leader line from the badge's edge to the door, in the person's colour.
func _draw() -> void:
	if not _placed:
		return
	var door_local := get_global_transform().affine_inverse() * _door_px
	var centre := size * 0.5
	var to_door := door_local - centre
	if to_door.length() < 1.0:
		return
	var dir := to_door.normalized()
	var start := centre + dir * _edge_distance(size * 0.5, dir)
	if start.distance_to(door_local) < 4.0:
		return
	draw_line(start, door_local, _accent, 3.0, true)
	draw_circle(door_local, 6.0, _accent)
	draw_circle(door_local, 3.0, Color(0.09, 0.10, 0.12))
