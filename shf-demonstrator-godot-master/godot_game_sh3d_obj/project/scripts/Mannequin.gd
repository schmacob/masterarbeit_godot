## Mannequin — a person on the floor plan that walks wherever it is told.
##
## There are two ways they can move, chosen by SMART_NAVIGATION below: through a
## NavigationAgent3D, which routes around walls and through doorways and keeps
## people from walking into each other, or straight at wherever they were sent,
## sliding along whatever is in the way. The rest of this file is the first way;
## the second is _straight_step() and _keep_on_floor(), and the door logic below
## does not apply to it.
##
## Who they look like is Appearance's business: it hands out one of the
## character models in people/, sized to this body's capsule and dressed around
## the colour they were given. Any model whose clip names contain "idle" and
## "walk" is animated here; the capsule in scenes/Mannequin.tscn stands in if
## none can be loaded.
##
## A closed door is not walkable. Someone sent into the next room through a
## shut door walks up to that door and waits there. Once it opens,
## OpeningsController calls repath() and they carry on to where they were sent.
##
## Once a person has started through a doorway, they walk straight to its far
## side and only then head for their latest goal. The navmesh leaves doorways
## out (an open door is a link across the gap — see Opening), and the agent
## copes badly with standing in that gap: a path planned from there starts on
## whichever side is nearer, and a goal just across the threshold counts as
## already reached. With a finger dragging them, both happened every frame and
## the person dithered back and forth in the doorway.

extends CharacterBody3D

## How people move. Flip it to compare the two by feel:
##
##   true  — the navigation mesh does the thinking. People route around walls
##           and furniture, and walk up to a shut door and wait for it.
##   false — no route is planned at all. People head straight for the finger and
##           slide along whatever is in the way, so they only reach the next
##           room if the finger leads them through an opening that is open.
##
## Everything else — who follows which finger, the door badges, the animation —
## is the same either way.
const SMART_NAVIGATION := false

@export var walk_speed := 1.4                     # m/s, normal walking pace

## Waiting at a shut door, stop this close to it — near enough that its badge is
## sure to show (OpeningsController.SHOW_RADIUS).
const DOOR_STOP_DISTANCE := 0.2                   # metres
## Head for a shut door only if going through it would get this much closer to
## the goal than going round. Guards against goals off the floor plan.
const DOOR_GAIN := 0.3                            # metres
## A doorway is crossed once this close to its far end, which lies just on the
## navmesh (Opening.LINK_REACH).
const CROSSING_DONE := 0.1                        # metres
## Give up on a crossing after this long — someone blocking the doorway, say —
## so a person never stops listening to new goals.
const CROSSING_TIMEOUT_MS := 3000
## Walking straight at a goal behind a wall gets nowhere. After this long without
## getting closer they stop, instead of walking on the spot for ever.
const STUCK_SECONDS := 0.5

@onready var agent : NavigationAgent3D = $NavigationAgent3D

## Stable id on the MQTT topics ("p1", "p2", …), set by Main. See GameBridge.
var person_id := ""

## The character model, once Appearance has picked one; null while the capsule
## placeholder is standing in for it.
var _model : Node3D = null
var anim   : AnimationPlayer = null

var _idle  := ""
var _walk  := ""
var _color := Color.WHITE
## Where this person was last sent — kept so a re-plan can aim at it again.
var _goal  := Vector3.ZERO
## The agent's own stop distance, used whenever not waiting at a door.
var _stop_distance := 0.4

## Crossing a doorway: the far end being walked to, or Vector3.INF when not
## crossing, and when the crossing began.
var _cross_to    := Vector3.INF
var _cross_since := 0

var _stuck_for := 0.0


func _ready() -> void:
	add_to_group("people")
	# A character of their own, dressed around the colour they were given. The
	# capsule stays only if no model could be loaded.
	_model = Appearance.dress(self, _color)
	var placeholder := get_node_or_null("Placeholder") as Node3D
	if placeholder != null:
		placeholder.visible = _model == null
	anim = find_child("AnimationPlayer", true, false) as AnimationPlayer

	# Walking straight at the finger uses the map only to stay on the floor, so
	# the agent plans and avoids nothing.
	agent.avoidance_enabled = SMART_NAVIGATION
	agent.navigation_layers = Opening.OPEN_LAYER  # never through a shut door
	agent.velocity_computed.connect(_on_safe_velocity)
	agent.link_reached.connect(_on_link_reached)
	_stop_distance = agent.target_desired_distance
	# Stand still until told otherwise. The agent's default target is the world
	# origin, which would march every new mannequin to the corner of the house.
	_goal = global_position
	agent.target_position = _goal

	if anim:
		# Clip names differ between packs, so find them rather than hardcoding.
		for n in anim.get_animation_list():
			var l := n.to_lower()
			if _idle == "" and l.contains("idle"): _idle = n
			if _walk == "" and l.contains("walk"): _walk = n
		# Godot imports glTF clips without looping, so walking would play once
		# and then stand still mid-stride.
		for clip in [_idle, _walk]:
			if clip != "":
				anim.get_animation(clip).loop_mode = Animation.LOOP_LINEAR
		if _idle != "":
			anim.play(_idle)


func walk_to(p: Vector3) -> void:
	_goal = p
	if SMART_NAVIGATION:
		_request_plan()


## Stand at `p` at once, on the nearest walkable floor, and stay there.
func place_at(p: Vector3) -> void:
	_cross_to = Vector3.INF
	var map := agent.get_navigation_map()
	var at := Vector3(p.x, global_position.y, p.z)
	if map.is_valid() and NavigationServer3D.map_get_iteration_id(map) != 0:
		at = NavigationServer3D.map_get_closest_point(map, at)
	global_position = at
	velocity = Vector3.ZERO
	_goal = at
	agent.target_position = at


func is_moving() -> bool:
	return Vector2(velocity.x, velocity.z).length() > 0.1


## Plan again toward the same goal — a door on the way opened or shut. Setting
## the target requests a new path even when the value is unchanged.
func repath() -> void:
	if SMART_NAVIGATION:
		_request_plan()


func _request_plan() -> void:
	if _cross_to == Vector3.INF:
		_plan()                                   # mid-doorway: planned on the far side


## The path has reached a doorway. Fires again at the far end, with entry and
## exit named the other way round — ignored, the crossing is under way.
func _on_link_reached(details: Dictionary) -> void:
	if _cross_to != Vector3.INF:
		return
	_cross_to    = details.get("link_exit_position", global_position)
	_cross_since = Time.get_ticks_msec()


## Where to walk while crossing a doorway, or Vector3.INF when not crossing. On
## reaching the far side (or giving up), plans for the latest goal.
func _crossing_step() -> Vector3:
	if _cross_to == Vector3.INF:
		return Vector3.INF
	if _flat_distance(global_position, _cross_to) > CROSSING_DONE \
			and Time.get_ticks_msec() - _cross_since < CROSSING_TIMEOUT_MS:
		return _cross_to
	_cross_to = Vector3.INF
	_plan()
	return Vector3.INF


## Head for the goal, or for the shut door that is in the way.
func _plan() -> void:
	var door := _shut_door_on_the_way()
	if door == Vector3.INF:
		agent.target_desired_distance = _stop_distance
		agent.target_position = _goal
	else:
		agent.target_desired_distance = DOOR_STOP_DISTANCE
		agent.target_position = door


## Where the way to the goal enters a shut door, if going through it gets there
## and going round does not; Vector3.INF otherwise. Without this, a shut door
## sends a person to whatever reachable spot lies closest to the goal, which may
## be round a corner nowhere near the door.
func _shut_door_on_the_way() -> Vector3:
	var map := agent.get_navigation_map()
	if not map.is_valid() or NavigationServer3D.map_get_iteration_id(map) == 0:
		return Vector3.INF                        # no navmesh yet
	var round_path := NavigationServer3D.map_get_path(map, global_position, _goal, true, Opening.OPEN_LAYER)

	var query := NavigationPathQueryParameters3D.new()
	query.map               = map
	query.start_position    = global_position
	query.target_position   = _goal
	query.navigation_layers = Opening.OPEN_LAYER | Opening.SHUT_LAYER
	var result := NavigationPathQueryResult3D.new()
	NavigationServer3D.query_path(query, result)
	var through_path := result.path

	if round_path.is_empty() or through_path.is_empty():
		return Vector3.INF
	if _flat_distance(through_path[-1], _goal) + DOOR_GAIN > _flat_distance(round_path[-1], _goal):
		return Vector3.INF                        # no shut door in the way
	var owners := result.path_owner_ids
	for i in through_path.size():
		var link := instance_from_id(owners[i]) as NavigationLink3D
		if link != null and (link.navigation_layers & Opening.SHUT_LAYER) != 0:
			return through_path[i]                # the first shut door on the way
	return Vector3.INF


static func _flat_distance(a: Vector3, b: Vector3) -> float:
	return Vector2(a.x - b.x, a.z - b.z).length()


## The colour that tells this person apart: their shirt, and the badge and
## leader line at any door they stand next to. Set it before they enter the
## tree and Appearance dresses them in it from the start.
func set_color(c: Color) -> void:
	_color = c
	if _model != null:
		Appearance.set_accent(_model, c)
		return
	var body := get_node_or_null("Placeholder/Body") as MeshInstance3D
	if body:
		var m := StandardMaterial3D.new()
		m.albedo_color = c
		m.roughness    = 0.7
		body.material_override = m


func get_color() -> Color:
	return _color


## Which character model this person was given, for the startup log.
func looks_like() -> String:
	if _model == null:
		return "capsule"
	return _model.scene_file_path.get_file().get_basename()


func _physics_process(dt: float) -> void:
	if not SMART_NAVIGATION:
		_straight_step(dt)
		return
	var next := _crossing_step()
	if next == Vector3.INF:
		if agent.is_navigation_finished():
			agent.velocity = Vector3.ZERO
			return
		next = agent.get_next_path_position()
	var dir := (next - global_position) * Vector3(1, 0, 1)
	agent.velocity = dir.normalized() * walk_speed   # avoidance adjusts, then calls back


## Straight at the goal, with nothing planned and nothing avoided. What stops
## them is the floor itself (_keep_on_floor).
func _straight_step(dt: float) -> void:
	var to_goal := (_goal - global_position) * Vector3(1, 0, 1)
	var walking := to_goal.length() > _stop_distance
	_move(to_goal.normalized() * walk_speed if walking else Vector3.ZERO)
	_keep_on_floor()
	var progress := to_goal.length() - _flat_distance(_goal, global_position)
	if walking and progress < walk_speed * dt * 0.1:
		_stuck_for += dt
		if _stuck_for > STUCK_SECONDS:
			_goal = global_position               # give up: stand where they are
	else:
		_stuck_for = 0.0


## Put them back on the walkable floor if that step left it, which turns a
## straight line into a slide along the wall that is in the way. An opening that
## is open is the exception: the floor has a gap at every doorway (see Opening),
## and that gap is exactly what people are meant to walk through.
func _keep_on_floor() -> void:
	var map := agent.get_navigation_map()
	if not map.is_valid() or NavigationServer3D.map_get_iteration_id(map) == 0:
		return
	for n in get_tree().get_nodes_in_group("openings"):
		var op := n as Opening
		if op != null and op.is_open and op.spans(global_position):
			return
	var floor_point := NavigationServer3D.map_get_closest_point(map, global_position)
	global_position = Vector3(floor_point.x, global_position.y, floor_point.z)


func _on_safe_velocity(v: Vector3) -> void:
	_move(v)


## Take one step at velocity `v`, face the way it goes, and animate it.
func _move(v: Vector3) -> void:
	velocity = v
	move_and_slide()
	var moving := Vector2(v.x, v.z).length() > 0.1
	if moving:
		look_at(global_position + Vector3(v.x, 0, v.z), Vector3.UP, true)  # glTF faces +Z
	if anim == null:
		return
	var clip := _walk if moving else _idle
	if clip != "" and anim.current_animation != clip:
		anim.play(clip, 0.25)                      # 0.25 s cross-fade
	# The walk was drawn for one pace. Playing it at the pace actually being
	# walked keeps the feet on the ground instead of skating over it.
	anim.speed_scale = clampf(Vector2(v.x, v.z).length() / walk_speed, 0.5, 1.5) if moving else 1.0
