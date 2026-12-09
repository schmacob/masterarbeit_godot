## MqttLink — the game's only connection to the backend (autoload).
##
## Wraps the godot-mqtt addon (addons/mqtt, goatchurchprime/godot-mqtt, commit
## 47eee87 of 2026-09-09, unmodified):
##   - connects to the broker and reconnects on its own when it is down or lost;
##   - keeps a retained `game/status` ("online"/"offline", the latter as last will),
##     so others can see whether the game is running;
##   - publishes JSON, and calls handlers for subscribed topics with the decoded
##     payload. Subscriptions are renewed after every reconnect.
##
## Broker: tcp://localhost:1883. Override with a user argument:
## `-- --broker=tcp://192.168.1.10:1883`.
##
## Usage:
##   MqttLink.subscribe("game/doors_windows/set", _on_set)   # _on_set(topic, data)
##   MqttLink.publish_json("game/doors_windows/state", {"id": "0", "open": true})
##   MqttLink.connected.connect(_publish_full_state)          # after each (re)connect

extends Node

signal connected
signal disconnected

const STATUS_TOPIC     := "game/status"
const RETRY_INTERVAL_S := 3.0
## A connection attempt that has not completed by then is dropped and retried
## (a TCP connect to an unreachable host can otherwise hang for minutes).
const CONNECT_TIMEOUT_S := 10.0

const MQTT := preload("res://addons/mqtt/mqtt.gd")

var is_connected_to_broker := false

var _client: Node
var _broker_url := ""
var _handlers := {}          # topic filter -> Array[Callable]
var _connecting_since := -1.0


func _ready() -> void:
	_broker_url = _broker_from_args()
	_client = MQTT.new()
	_client.client_id      = "shf-game-%d" % (randi() % 1000000)
	_client.binarymessages = true    # UTF-8 is done here; the addon only knows ASCII
	_client.verbose_level  = 0       # state changes are logged below, once each
	add_child(_client)
	_client.set_last_will(STATUS_TOPIC, "offline".to_utf8_buffer(), true)
	_client.broker_connected.connect(_on_connected)
	_client.broker_connection_failed.connect(_on_lost)
	_client.broker_disconnected.connect(_on_lost)
	_client.received_message.connect(_on_message)

	var timer := Timer.new()
	timer.wait_time = RETRY_INTERVAL_S
	timer.timeout.connect(_keep_connected)
	add_child(timer)
	timer.start()
	print("[MqttLink] broker %s" % _broker_url)
	_keep_connected()


## Calls `handler(topic: String, data: Variant)` for every message on `topic`.
## `data` is the parsed JSON (Dictionary, Array, bool, float, …), or the raw text
## if the payload is not JSON. MQTT wildcards `+` and `#` are allowed, but
## filters must not overlap (e.g. `a/#` and `a/+/b`): the broker then delivers
## a matching message once per filter, so every handler would run twice.
func subscribe(topic: String, handler: Callable) -> void:
	if not _handlers.has(topic):
		_handlers[topic] = []
		if is_connected_to_broker:
			_client.subscribe(topic)
	_handlers[topic].append(handler)


## Sends `data` as JSON. Returns false (and drops it) while not connected:
## state topics are republished on `connected`, so nothing goes stale.
func publish_json(topic: String, data: Variant, retain := false) -> bool:
	if not is_connected_to_broker:
		return false
	# Keys stay in the order they were written ("time" first), not sorted.
	_client.publish(topic, JSON.stringify(data, "", false).to_utf8_buffer(), retain)
	return true


# ── Connection ────────────────────────────────────────────────────────────────
#
# No explicit goodbye on exit: the game never sends an MQTT DISCONNECT, so when
# it quits or crashes the broker publishes the last will ("offline") itself.

func _keep_connected() -> void:
	var now := Time.get_ticks_msec() / 1000.0
	var mode: int = _client.brokerconnectmode
	if mode == MQTT.BCM_NOCONNECTION:
		_connecting_since = now
		if not _client.connect_to_broker(_broker_url):
			_connecting_since = -1.0
	elif mode == MQTT.BCM_CONNECTED:
		_connecting_since = -1.0
	elif _connecting_since >= 0.0 and now - _connecting_since > CONNECT_TIMEOUT_S:
		_client.cleanupsockets()


func _on_connected() -> void:
	is_connected_to_broker = true
	print("[MqttLink] connected")
	_client.publish(STATUS_TOPIC, "online".to_utf8_buffer(), true)
	for topic in _handlers:
		_client.subscribe(topic)
	connected.emit()


func _on_lost() -> void:
	if is_connected_to_broker:
		is_connected_to_broker = false
		print("[MqttLink] connection lost, retrying every %d s" % RETRY_INTERVAL_S)
		disconnected.emit()


func _broker_from_args() -> String:
	for arg in OS.get_cmdline_user_args():
		if arg.begins_with("--broker="):
			return arg.trim_prefix("--broker=")
	return "tcp://localhost:1883"


# ── Messages ──────────────────────────────────────────────────────────────────

func _on_message(topic: String, payload: PackedByteArray) -> void:
	var text := payload.get_string_from_utf8()
	var json := JSON.new()
	var data: Variant = text
	if json.parse(text) == OK:
		data = json.data
	for filter in _handlers:
		if _topic_matches(filter, topic):
			for handler: Callable in _handlers[filter]:
				handler.call(topic, data)


static func _topic_matches(filter: String, topic: String) -> bool:
	var f := filter.split("/")
	var t := topic.split("/")
	for i in f.size():
		if f[i] == "#":
			return true
		if i >= t.size() or (f[i] != "+" and f[i] != t[i]):
			return false
	return f.size() == t.size()
