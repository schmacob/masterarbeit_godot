## DebugOrbit — TEMPORARY mouse camera control, for visual checking only.
##
## ┌──────────────────────────────────────────────────────────────────────────┐
## │ TO REMOVE:                                                               │
## │   1. delete this file                                                    │
## │   2. delete the block marked "DEBUG CAMERA" in scripts/Main.gd           │
## │ Nothing else refers to it. The fixed camera in Main.gd is untouched by   │
## │ this script until the first mouse input, so removing it restores exactly │
## │ the shipping view.                                                       │
## └──────────────────────────────────────────────────────────────────────────┘
##
## Controls:
##   left-drag           orbit
##   right/middle-drag   pan
##   wheel               zoom (changes the orthographic size, not the distance)
##   F                   back to the fixed view
##   P                   toggle perspective / orthographic
##
## Attaches to an existing Camera3D rather than replacing it, so the camera keeps
## whatever Main.gd set up and this only drives it.

extends Node

const ZOOM_STEP := 1.12
const MIN_PITCH := -1.55        # radians (-88.8°), just short of straight down
const MAX_PITCH := -0.05

## Must match CAM_VP_ASPECT in Main.gd, so the reported margin factor is
## comparable with the constant it would replace.
const VP_ASPECT := 1280.0 / 800.0

var camera : Camera3D = null

var _target   : Vector3 = Vector3.ZERO
var _distance : float   = 20.0
var _yaw      : float   = 0.0
var _pitch    : float   = 0.0
var _span     : Vector2 = Vector2.ONE   # plan footprint in metres

var _orbiting := false
var _panning  := false
var _engaged  := false          # stays false until the user actually drags

# Remembered so F can restore Main.gd's framing exactly.
var _home_xform : Transform3D
var _home_size  : float
var _home_proj  : int


## `target` is the point to orbit around, `distance` the camera's height above
## it, and `span` the plan footprint — needed only to report the margin factor.
func setup(cam: Camera3D, target: Vector3, distance: float, span: Vector2) -> void:
	camera    = cam
	_target   = target
	_distance = distance
	_span     = span

	_home_xform = cam.transform
	_home_size  = cam.size
	_home_proj  = cam.projection

	# Derive orbit angles from whatever pose Main.gd chose, so the first drag
	# continues from the fixed view instead of jumping.
	_pitch = deg_to_rad(cam.rotation_degrees.x)
	_yaw   = deg_to_rad(cam.rotation_degrees.y)

	print("[DebugOrbit] TEMPORARY mouse camera active — "
		+ "left-drag orbit, right-drag pan, wheel zoom, F reset, P projection")
	print("[DebugOrbit] one line is printed per completed change; the 'paste' line")
	print("             holds the constants to copy into Main.gd.")
	_report("initial")


func _unhandled_input(event: InputEvent) -> void:
	if camera == null:
		return

	if event is InputEventKey and event.pressed and not event.echo:
		match event.keycode:
			KEY_F:
				_reset()
			KEY_P:
				_toggle_projection()
				_report("projection")
		return

	if event is InputEventMouseButton:
		match event.button_index:
			MOUSE_BUTTON_LEFT:
				_orbiting = event.pressed
				if not event.pressed:
					_report("orbit")        # on release, not during the drag
			MOUSE_BUTTON_RIGHT, MOUSE_BUTTON_MIDDLE:
				_panning = event.pressed
				if not event.pressed:
					_report("pan")
			MOUSE_BUTTON_WHEEL_UP:
				if event.pressed:
					_zoom(1.0 / ZOOM_STEP)
					_report("zoom")
			MOUSE_BUTTON_WHEEL_DOWN:
				if event.pressed:
					_zoom(ZOOM_STEP)
					_report("zoom")
		return

	if event is InputEventMouseMotion:
		if _orbiting:
			_engaged = true
			_yaw   -= event.relative.x * 0.006
			_pitch  = clampf(_pitch - event.relative.y * 0.006, MIN_PITCH, MAX_PITCH)
			_apply()
		elif _panning:
			_engaged = true
			# Scale by the visible extent so a drag feels the same at any zoom —
			# that is `size` for an orthographic camera, not the distance.
			var extent: float = camera.size if camera.projection == Camera3D.PROJECTION_ORTHOGONAL else _distance
			var speed := extent * 0.0015
			_target -= camera.global_transform.basis.x * event.relative.x * speed
			_target += camera.global_transform.basis.y * event.relative.y * speed
			_apply()


func _zoom(factor: float) -> void:
	_engaged = true
	if camera.projection == Camera3D.PROJECTION_ORTHOGONAL:
		camera.size = clampf(camera.size * factor, 0.5, 500.0)
		_distance   = camera.size * 1.5
	else:
		_distance = clampf(_distance * factor, 0.5, 5000.0)
	camera.near = maxf(_distance * 0.05, 0.05)
	camera.far  = _distance * 4.0
	_apply()


func _toggle_projection() -> void:
	_engaged = true
	if camera.projection == Camera3D.PROJECTION_ORTHOGONAL:
		camera.projection = Camera3D.PROJECTION_PERSPECTIVE
		camera.fov        = 50.0
	else:
		camera.projection = Camera3D.PROJECTION_ORTHOGONAL
		camera.size       = _distance / 1.5
	_apply()


func _reset() -> void:
	camera.transform  = _home_xform
	camera.size       = _home_size
	camera.projection = _home_proj as Camera3D.ProjectionType
	_pitch = deg_to_rad(camera.rotation_degrees.x)
	_yaw   = deg_to_rad(camera.rotation_degrees.y)
	_engaged = false
	_report("reset")


## One line per completed change. Printing on every mouse-motion event would be
## hundreds of lines a second, so orbit and pan report on button release.
##
## The second line gives the numbers as Main.gd's constants rather than as raw
## transform values, because those constants are what actually needs editing —
## the margin and height factors are derived back out of the current pose.
func _report(what: String) -> void:
	var pos  := camera.global_position
	var rot  := camera.global_rotation_degrees
	var orth := camera.projection == Camera3D.PROJECTION_ORTHOGONAL

	var lens := "ortho size %6.2f" % camera.size if orth else "fov %6.2f°" % camera.fov
	print("[Camera:%-10s] pos=(%7.2f,%7.2f,%7.2f)  rot=(%7.2f,%7.2f,%7.2f)  %s  near=%.2f far=%.2f"
		% [what, pos.x, pos.y, pos.z, rot.x, rot.y, rot.z, lens, camera.near, camera.far])

	if orth:
		# size   = max(depth, width / aspect) * CAM_MARGIN
		# height = size * CAM_HEIGHT
		var fit := maxf(_span.y, _span.x / VP_ASPECT)
		var margin := camera.size / maxf(fit, 0.001)
		var height := pos.y / maxf(camera.size, 0.001)
		print("             paste → CAM_PITCH_DEG := %.1f   CAM_YAW_DEG := %.1f   CAM_MARGIN := %.2f   CAM_HEIGHT := %.2f"
			% [rot.x, rot.y, margin, height])
	else:
		print("             paste → CAM_PITCH_DEG := %.1f   CAM_YAW_DEG := %.1f   fov := %.1f  (perspective)"
			% [rot.x, rot.y, camera.fov])


func _apply() -> void:
	if not _engaged:
		return
	var offset := Vector3(
		cos(_pitch) * sin(_yaw),
		-sin(_pitch),
		cos(_pitch) * cos(_yaw)
	) * _distance
	camera.global_position = _target + offset
	camera.look_at(_target, Vector3.UP)
