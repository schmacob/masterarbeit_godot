## DoorIcon — a small looping animation of a door or window swinging open or
## shut, drawn in code so no image assets are needed.
##
## Front view with a little perspective: the leaf pivots on its left edge, its
## free edge moves toward the hinge and grows slightly taller as it swings
## toward the viewer, and it darkens as it turns away from the light. When a
## door opens, warm light spills through; when a window opens, the sky brightens.

class_name DoorIcon
extends Control

## "door" or "window".
var kind := "door"
## true: show it opening (it is shut now). false: show it closing.
var opening := true
## Faded while the real door is still moving and a tap would do nothing.
var dimmed := false

const CYCLE_SECONDS := 1.8                        # one loop, including the pause
const MOVE_SECONDS  := 1.0                        # the swing itself
const OPEN_DEGREES  := 70.0

const FRAME_COLOR := Color(0.86, 0.87, 0.90)
const WOOD        := Color(0.80, 0.60, 0.38)
const BRASS       := Color(0.95, 0.82, 0.35)
const GLASS       := Color(0.80, 0.90, 1.00, 0.85)

var _t := 0.0


func _init() -> void:
	custom_minimum_size = Vector2(84, 100)
	mouse_filter = Control.MOUSE_FILTER_IGNORE


## Start the loop from the beginning — after the direction has flipped.
func restart() -> void:
	_t = 0.0
	queue_redraw()


func _process(delta: float) -> void:
	_t = fmod(_t + delta, CYCLE_SECONDS)
	modulate.a = 0.35 if dimmed else 1.0
	queue_redraw()


## 0 = shut, 1 = open, moving in the direction this icon shows.
func _openness() -> float:
	var u := clampf(_t / MOVE_SECONDS, 0.0, 1.0)
	u = u * u * (3.0 - 2.0 * u)                   # ease in and out
	return u if opening else 1.0 - u


func _draw() -> void:
	if kind == "window":
		_draw_window()
	else:
		_draw_door()


func _draw_door() -> void:
	var s := size
	var frame := Rect2(s.x * 0.18, s.y * 0.08, s.x * 0.64, s.y * 0.84)
	var inner := frame.grow(-3.0)
	var a := _openness()
	draw_line(Vector2(2.0, frame.end.y), Vector2(s.x - 2.0, frame.end.y), Color(1, 1, 1, 0.35), 2.0)
	draw_rect(inner, Color(0.03, 0.03, 0.04))                       # the room beyond
	draw_rect(inner, Color(1.0, 0.86, 0.55, 0.30 * a))               # light spilling through
	draw_rect(frame, FRAME_COLOR, false, 3.0)
	_draw_leaf(inner, a, WOOD, true)


func _draw_window() -> void:
	var s := size
	var frame := Rect2(s.x * 0.12, s.y * 0.14, s.x * 0.76, s.y * 0.62)
	var inner := frame.grow(-3.0)
	var a := _openness()
	draw_rect(inner, Color(0.50, 0.70, 0.93).lerp(Color(0.74, 0.88, 1.0), a))   # sky
	draw_rect(frame, FRAME_COLOR, false, 3.0)
	draw_rect(Rect2(frame.position.x - 4.0, frame.end.y, frame.size.x + 8.0, 4.0), FRAME_COLOR)   # sill
	var sash := _draw_leaf(inner, a, GLASS, false)
	var bars := Color(0.92, 0.94, 0.98)
	draw_line((sash[0] + sash[1]) * 0.5, (sash[3] + sash[2]) * 0.5, bars, 2.0, true)
	draw_line((sash[0] + sash[3]) * 0.5, (sash[1] + sash[2]) * 0.5, bars, 2.0, true)


## Draw the leaf or sash hinged on the left of `inner`, swung by `a` (0..1).
## Returns its four corners: hinge-top, free-top, free-bottom, hinge-bottom.
func _draw_leaf(inner: Rect2, a: float, colour: Color, knob: bool) -> PackedVector2Array:
	var theta  := deg_to_rad(OPEN_DEGREES) * a
	var hinge  := inner.position.x
	var width  := inner.size.x
	var top    := inner.position.y
	var bottom := inner.end.y
	var free   := hinge + width * cos(theta)
	var grow   := (bottom - top) * 0.10 * sin(theta)   # nearer edge looks taller
	var leaf := PackedVector2Array([
		Vector2(hinge, top), Vector2(free, top - grow),
		Vector2(free, bottom + grow), Vector2(hinge, bottom),
	])
	var shade := colour.darkened(0.35 * sin(theta))      # turning away from the light
	draw_colored_polygon(leaf, shade)
	var outline := leaf.duplicate()
	outline.append(leaf[0])
	draw_polyline(outline, Color(shade.darkened(0.45), 1.0), 1.5, true)
	if knob:
		draw_circle(Vector2(hinge + width * cos(theta) * 0.82, (top + bottom) * 0.55), 2.6, BRASS)
	return leaf
