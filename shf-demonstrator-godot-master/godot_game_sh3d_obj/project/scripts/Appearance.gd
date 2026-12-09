## Appearance — who a person looks like: which character model, how tall, and
## the colour of everything they wear.
##
## The models in people/ carry no textures at all: every garment is its own
## material with one flat colour (see people/CREDITS.md). Dressing someone is
## therefore a matter of tinting materials by name — the shirt in the colour
## that tells them apart on screen, hair, skin and trousers picked at random, so
## three people never look like the same person three times.
##
## Two things about tinting an imported model:
##   * Its materials belong to the imported file and are shared by every
##     instance, so each one is duplicated before it is changed. Tinting the
##     original would dress everybody wearing that model.
##   * Nothing here hardcodes a size. The model is measured and scaled to the
##     height of the collision capsule it walks around in, so a replacement
##     model of any size fits without a number being touched.

class_name Appearance
extends RefCounted

## The character models to choose from. Order does not matter; people are handed
## one at a time from a shuffled bag, so with three or fewer of them on screen
## everybody looks different.
const MODELS : Array[String] = [
	"res://people/man_1.glb",
	"res://people/man_2.glb",
	"res://people/woman_1.glb",
]

## How much taller or shorter than the capsule a person may turn out, either way.
const HEIGHT_VARIATION := 0.04

## Everything but the shirt is picked from these. The shirt is not in the list:
## it wears the colour that identifies the person (Main.PEOPLE_COLORS), so a
## finger and its badge stay easy to match to a body seen from above.
const HAIR : Array[Color] = [
	Color(0.15, 0.12, 0.10), Color(0.33, 0.21, 0.12), Color(0.55, 0.40, 0.22),
	Color(0.76, 0.66, 0.44), Color(0.45, 0.20, 0.12), Color(0.62, 0.62, 0.64),
]
const SKIN : Array[Color] = [
	Color(0.96, 0.80, 0.69), Color(0.90, 0.72, 0.58), Color(0.78, 0.58, 0.44),
	Color(0.58, 0.40, 0.29), Color(0.40, 0.27, 0.20), Color(0.28, 0.19, 0.15),
]
const TROUSERS : Array[Color] = [
	Color(0.20, 0.24, 0.34), Color(0.16, 0.17, 0.19), Color(0.35, 0.33, 0.30),
	Color(0.26, 0.30, 0.26), Color(0.45, 0.42, 0.38), Color(0.22, 0.28, 0.40),
]

## Materials carrying the person's own colour, so it can be changed later:
## Array of { "material": StandardMaterial3D, "shade": float }.
const ACCENT_META := "accent_materials"

static var _rng := RandomNumberGenerator.new()
## Models not handed out yet. Refilled, shuffled, once empty.
static var _bag : Array[String] = []


## Give `body` a character to look like: a model of its own, scaled to its
## collision capsule and dressed around `accent`. Returns the model, or null if
## none could be loaded — the caller then keeps its placeholder.
static func dress(body: CharacterBody3D, accent: Color) -> Node3D:
	var scene := _next_model()
	if scene == null:
		return null
	var model := scene.instantiate() as Node3D
	if model == null:
		push_warning("A model in Appearance.MODELS is not a 3D scene.")
		return null
	model.name = "Character"
	body.add_child(model)

	_fit(model, _capsule_height(body) * _rng.randf_range(
		1.0 - HEIGHT_VARIATION, 1.0 + HEIGHT_VARIATION))
	_dress_up(model, accent)
	return model


## Change the person's own colour on a model already dressed.
static func set_accent(model: Node3D, accent: Color) -> void:
	for entry in model.get_meta(ACCENT_META, []) as Array:
		var e := entry as Dictionary
		var mat := e["material"] as StandardMaterial3D
		mat.albedo_color = accent.darkened(float(e["shade"]))


## Scale the model to `height` metres and stand it on the floor. Both come from
## measuring it, so no model needs a hand-set scale or offset.
static func _fit(model: Node3D, height: float) -> void:
	var box := _visual_aabb(model, Transform3D.IDENTITY)
	if box.size.y <= 0.0:
		return
	var factor := height / box.size.y
	model.scale = Vector3.ONE * factor
	model.position.y = -box.position.y * factor


## The model's bounding box in its own space, over every mesh below it.
static func _visual_aabb(node: Node3D, local: Transform3D) -> AABB:
	var box := AABB()
	var mesh := node as MeshInstance3D
	if mesh != null and mesh.mesh != null:
		box = local * mesh.get_aabb()
	for child in node.get_children():
		var n := child as Node3D
		if n == null:
			continue
		var sub := _visual_aabb(n, local * n.transform)
		box = sub if box.size == Vector3.ZERO else (box.merge(sub) if sub.size != Vector3.ZERO else box)
	return box


## How tall the person is meant to be: the height of the capsule they collide
## with. 1.75 m if there is none.
static func _capsule_height(body: CharacterBody3D) -> float:
	for child in body.get_children():
		var shape := child as CollisionShape3D
		if shape == null:
			continue
		var capsule := shape.shape as CapsuleShape3D
		if capsule != null:
			return capsule.height
	return 1.75


## Tint every garment. Which material is what comes from its name in the glTF
## file — "Shirt", "Pants", "Hair", "Skin" and so on — so a new model joins in
## as long as its materials are named after what they cover.
static func _dress_up(model: Node3D, accent: Color) -> void:
	var hair     := HAIR[_rng.randi() % HAIR.size()] as Color
	var skin     := SKIN[_rng.randi() % SKIN.size()] as Color
	var trousers := TROUSERS[_rng.randi() % TROUSERS.size()] as Color
	var accents : Array = []

	for mesh in _meshes(model):
		for i in mesh.mesh.get_surface_count():
			var source := mesh.get_active_material(i) as StandardMaterial3D
			if source == null:
				continue
			var part := source.resource_name.to_lower()
			var shade := _accent_shade(part)
			var colour := Color.TRANSPARENT
			if shade >= 0.0:
				colour = accent.darkened(shade)
			elif part.contains("hair") or part.contains("eyebrow"):
				colour = hair if part.contains("hair") else hair.darkened(0.2)
			elif part.contains("skin"):
				colour = skin
			elif part.contains("pants"):
				colour = trousers
			elif part.contains("shoe") or part.contains("boot"):
				colour = trousers.darkened(0.45)
			if colour.a == 0.0:
				continue                              # eyes, details: left as they are
			var mat := source.duplicate() as StandardMaterial3D
			mat.albedo_color = colour
			mesh.set_surface_override_material(i, mat)
			if shade >= 0.0:
				accents.append({"material": mat, "shade": shade})

	model.set_meta(ACCENT_META, accents)


## How much darker than the person's own colour a garment is, or -1 if it is not
## one that carries that colour. Outer layers are darker so they stay readable
## against the shirt underneath.
static func _accent_shade(part: String) -> float:
	if part.contains("shirt") or part.contains("dress"):
		return 0.0
	if part.contains("jacket"):
		return 0.3
	return -1.0


static func _meshes(node: Node) -> Array[MeshInstance3D]:
	var out : Array[MeshInstance3D] = []
	var mesh := node as MeshInstance3D
	if mesh != null and mesh.mesh != null:
		out.append(mesh)
	for child in node.get_children():
		out.append_array(_meshes(child))
	return out


## The next model, from a bag that is refilled and shuffled once empty.
static func _next_model() -> PackedScene:
	for _try in MODELS.size():
		if _bag.is_empty():
			_bag = MODELS.duplicate()
			_bag.shuffle()
		var scene := load(_bag.pop_back()) as PackedScene
		if scene != null:
			return scene
		push_warning("Could not load a model from Appearance.MODELS — "
			+ "run Godot once so people/ is imported.")
	return null
