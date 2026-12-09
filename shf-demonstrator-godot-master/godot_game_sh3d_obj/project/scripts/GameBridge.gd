## GameBridge — what the game publishes and accepts over MQTT (via MqttLink).
##
## Positions are world metres on the floor (x right, z down on screen), origin at
## the minimum corner of the Sweet Home 3D model, rounded to cm. Ids are strings:
## people "p1", "p2", …, doors and windows their id from home_openings.json.
## Times are UTC ISO 8601 with milliseconds.
##
##   out  game/player_positions/pos      {"time", "players":[{"id","x","z","moving"}]}   retained,
##                                        at most every POS_INTERVAL_S, only on change
##   in   game/player_positions/set      {"id","x","z"}                walk there, like a touch
##   in   game/player_positions/reset    {"players":[{"id","x","z"}]}  place there at once
##   out  game/doors_windows/state       {"time", "openings":[{"id","name","kind","open"}]}
##                                        retained, when a door or window has finished moving
##   in   game/doors_windows/set         {"id","open"}                 like a tap on its badge
##   in   game/input_type/touch_enabled  true | false                  false: touches ignored,
##                                        no badges; MQTT commands still work
##
## Both state topics are also sent once after every (re)connect, so the retained
## values never describe an earlier run of the game.

class_name GameBridge
extends Node

const TOPIC_POS        := "game/player_positions/pos"
const TOPIC_POS_SET    := "game/player_positions/set"
const TOPIC_POS_RESET  := "game/player_positions/reset"
const TOPIC_DOORS      := "game/doors_windows/state"
const TOPIC_DOORS_SET  := "game/doors_windows/set"
const TOPIC_TOUCH      := "game/input_type/touch_enabled"

const POS_INTERVAL_S := 0.2                       # at most 5 position messages a second

var _main     : Node                              # Main.gd
var _openings : OpeningsController
var _last_players : Array = []
var _last_doors   : Array = []
var _since_pos := 0.0


func setup(main: Node, openings: OpeningsController) -> void:
	_main     = main
	_openings = openings
	for op in openings.openings:
		op.swing_finished.connect(func(_op): _publish_doors())
	MqttLink.subscribe(TOPIC_POS_SET,   _on_pos_set)
	MqttLink.subscribe(TOPIC_POS_RESET, _on_pos_reset)
	MqttLink.subscribe(TOPIC_DOORS_SET, _on_doors_set)
	MqttLink.subscribe(TOPIC_TOUCH,     _on_touch)
	MqttLink.connected.connect(_on_connected)


# ── Out ───────────────────────────────────────────────────────────────────────

func _process(delta: float) -> void:
	_since_pos += delta
	if _since_pos < POS_INTERVAL_S:
		return
	_since_pos = 0.0
	var players := []
	for p in get_tree().get_nodes_in_group("people"):
		players.append({
			"id":     p.person_id,
			"x":      snappedf(p.global_position.x, 0.01),
			"z":      snappedf(p.global_position.z, 0.01),
			"moving": p.is_moving(),
		})
	if players.is_empty() or players == _last_players:
		return
	if MqttLink.publish_json(TOPIC_POS, {"time": _now(), "players": players}, true):
		_last_players = players


func _publish_doors() -> void:
	var doors := []
	for op in _openings.openings:
		doors.append({"id": str(op.opening_id), "name": op.display_name,
			"kind": op.kind, "open": op.is_open})
	if doors.is_empty() or doors == _last_doors:
		return                                    # a swing that changed nothing
	if MqttLink.publish_json(TOPIC_DOORS, {"time": _now(), "openings": doors}, true):
		_last_doors = doors


func _on_connected() -> void:
	_last_players = []                            # next _process sends them
	_last_doors   = []
	_publish_doors()


# ── In ────────────────────────────────────────────────────────────────────────

func _on_pos_set(topic: String, data: Variant) -> void:
	var person := _person(data, topic)
	var at := _floor_point(data, topic)
	if person and at != Vector3.INF:
		_main.release(person)                     # a finger holding them lets go
		person.walk_to(at)


func _on_pos_reset(topic: String, data: Variant) -> void:
	if not (data is Dictionary and data.get("players") is Array):
		push_warning("%s: expected {\"players\": [...]}, got %s" % [topic, data])
		return
	for entry in data["players"]:
		var person := _person(entry, topic)
		var at := _floor_point(entry, topic)
		if person and at != Vector3.INF:
			_main.release(person)
			person.place_at(at)


func _on_doors_set(topic: String, data: Variant) -> void:
	if not (data is Dictionary and data.get("open") is bool):
		push_warning("%s: expected {\"id\", \"open\": true|false}, got %s" % [topic, data])
		return
	var id := str(data.get("id", ""))
	for op in _openings.openings:
		if str(op.opening_id) == id:
			op.set_open(data["open"])
			return
	push_warning("%s: no door or window with id %s" % [topic, id])


func _on_touch(topic: String, data: Variant) -> void:
	if data is bool:
		_main.set_touch_enabled(data)
	else:
		push_warning("%s: expected true or false, got %s" % [topic, data])


# ── Helpers ───────────────────────────────────────────────────────────────────

func _person(data: Variant, topic: String) -> Node:
	var id := ""
	if data is Dictionary:
		id = str(data.get("id", ""))
	for p in get_tree().get_nodes_in_group("people"):
		if p.person_id == id:
			return p
	push_warning("%s: no person with id \"%s\" in %s" % [topic, id, data])
	return null


## The floor point {"x", "z"} in `data`, or Vector3.INF if it is not there.
static func _floor_point(data: Variant, topic: String) -> Vector3:
	if data is Dictionary:
		var x: Variant = data.get("x")
		var z: Variant = data.get("z")
		if (x is float or x is int) and (z is float or z is int):
			return Vector3(float(x), 0.0, float(z))
	push_warning("%s: expected numbers \"x\" and \"z\" in %s" % [topic, data])
	return Vector3.INF


static func _now() -> String:
	var t := Time.get_unix_time_from_system()
	return "%s.%03dZ" % [Time.get_datetime_string_from_unix_time(int(t)), int(fmod(t, 1.0) * 1000.0)]
