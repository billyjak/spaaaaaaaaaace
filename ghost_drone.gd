extends Node2D

# ---------------------------------------------------------------------------
# Holographic Ghost Drone (Zero-Physics Snapshot Playback)
# Plays back compact 20 Hz state snapshots recorded during a Top-10 run:
#   Frame format (9-element Array):
#     [0] t: float (race_time seconds)
#     [1] x: float (global_position.x)
#     [2] y: float (global_position.y)
#     [3] rot: float (global_rotation radians)
#     [4] throttle: float (0.0 .. 1.0)
#     [5] overburn: int (0 or 1)
#     [6] rcs_mask: int (bitmask of active RCS nozzles)
#     [7] parts_mask: int (bitmask of intact standard modules)
#     [8] teleported: int (1 if this frame jumped to a checkpoint respawn)
# ---------------------------------------------------------------------------

const HULL_SCENES: Array[String] = [
	"res://ship_xframe_small.tscn",
	"res://ship_xframe_medium.tscn",
	"res://ship_xframe_large.tscn",
]

const MODULE_NAMES: PackedStringArray = [
	"FuelTank",
	"Transmitter",
	"MainEngine",
	"TrussNE",
	"TrussSE",
	"TrussSW",
	"TrussNW",
]

var frames: Array = []
var spectator_mode: bool = false
var weight_class: int = 0
var record_meta: Dictionary = {}

var _hull_node: Node2D = null
var _exhaust_sprite: Sprite2D = null
var _exhaust_base_scale: Vector2 = Vector2.ONE
var _rcs_nodes: Array[Node2D] = []
var _module_nodes: Array[Node2D] = []
var _cursor: int = 0


func setup(p_weight_class: int, p_frames: Array, p_spectator: bool = false, p_meta: Dictionary = {}) -> void:
	weight_class = clampi(p_weight_class, 0, 2)
	frames = p_frames
	spectator_mode = p_spectator
	record_meta = p_meta
	_cursor = 0

	if _hull_node != null and is_instance_valid(_hull_node):
		remove_child(_hull_node)
		_hull_node.queue_free()
		_hull_node = null

	_exhaust_sprite = null
	_exhaust_base_scale = Vector2.ONE
	_rcs_nodes.clear()
	_module_nodes.clear()

	var scene_res := load(HULL_SCENES[weight_class]) as PackedScene
	if scene_res != null:
		_hull_node = scene_res.instantiate() as Node2D
		add_child(_hull_node)

		_exhaust_sprite = _find_first_by_name(_hull_node, "ExhaustSprite") as Sprite2D
		if _exhaust_sprite != null:
			_exhaust_base_scale = _exhaust_sprite.scale
			_exhaust_sprite.visible = false

		_collect_rcs_nodes(_hull_node)
		for m_name in MODULE_NAMES:
			_module_nodes.append(_hull_node.get_node_or_null(NodePath(m_name)) as Node2D)

	# Sleek translucent cyan hologram in race mode; brighter solid-holo in Watch Replay mode
	if spectator_mode:
		modulate = Color(0.72, 0.96, 1.0, 0.92)
		z_index = 2
	else:
		modulate = Color(0.32, 0.90, 1.0, 0.44)
		z_index = -1

	visible = not frames.is_empty()
	if not frames.is_empty():
		sample_at_time(0.0)


func get_duration() -> float:
	if frames.is_empty():
		return 0.0
	var last_f: Array = frames[frames.size() - 1]
	return float(last_f[0]) if last_f.size() > 0 else 0.0


func reset_playback() -> void:
	_cursor = 0
	if not frames.is_empty():
		sample_at_time(0.0)


func sample_at_time(t: float) -> bool:
	if frames.is_empty():
		visible = false
		return true

	visible = true
	var count := frames.size()
	if count == 1 or t <= float(frames[0][0]):
		_apply_frame(frames[0], frames[0], 0.0)
		return count == 1 and t >= float(frames[0][0])

	var last_t := float(frames[count - 1][0])
	if t >= last_t:
		_apply_frame(frames[count - 1], frames[count - 1], 0.0)
		return true

	if _cursor >= count - 1 or float(frames[_cursor][0]) > t:
		_cursor = 0
	while _cursor < count - 2 and float(frames[_cursor + 1][0]) < t:
		_cursor += 1

	var f0: Array = frames[_cursor]
	var f1: Array = frames[_cursor + 1]
	var t0 := float(f0[0])
	var t1 := float(f1[0])
	var span := maxf(t1 - t0, 1e-5)
	var frac := clampf((t - t0) / span, 0.0, 1.0)
	_apply_frame(f0, f1, frac)
	return false


func _apply_frame(f0: Array, f1: Array, frac: float) -> void:
	if f0.size() < 9 or f1.size() < 9:
		return

	var jumped := int(f1[8]) != 0
	if jumped:
		# Clean jump across checkpoint respawns without streaking across the track
		var src := f1 if frac >= 0.5 else f0
		global_position = Vector2(float(src[1]), float(src[2]))
		global_rotation = float(src[3])
	else:
		var p0 := Vector2(float(f0[1]), float(f0[2]))
		var p1 := Vector2(float(f1[1]), float(f1[2]))
		global_position = p0.lerp(p1, frac)
		global_rotation = lerp_angle(float(f0[3]), float(f1[3]), frac)

	var src_fx := f1 if frac >= 0.5 else f0
	var throttle := float(src_fx[4])
	var overburning := int(src_fx[5]) != 0
	var rcs_mask := int(src_fx[6])
	var parts_mask := int(src_fx[7])

	if _exhaust_sprite != null and is_instance_valid(_exhaust_sprite):
		_exhaust_sprite.visible = throttle > 0.01
		if _exhaust_sprite.visible:
			var width_mult := 1.28 if overburning else 1.0
			var len_mult := lerpf(0.35, 1.25, throttle) * (1.55 if overburning else 1.0)
			_exhaust_sprite.scale = Vector2(
				_exhaust_base_scale.x * width_mult,
				_exhaust_base_scale.y * len_mult
			)
			_exhaust_sprite.modulate = Color(1.35, 1.45, 1.65, 1.0) if overburning else Color.WHITE

	for i in _rcs_nodes.size():
		var rcs_n := _rcs_nodes[i]
		if is_instance_valid(rcs_n):
			rcs_n.visible = (rcs_mask & (1 << i)) != 0

	for i in _module_nodes.size():
		var mod_n := _module_nodes[i]
		if is_instance_valid(mod_n):
			mod_n.visible = (parts_mask & (1 << i)) != 0


func _find_first_by_name(root: Node, target_name: String) -> Node:
	if root == null:
		return null
	for child in root.get_children():
		if child.name == target_name:
			return child
		var found := _find_first_by_name(child, target_name)
		if found != null:
			return found
	return null


func _collect_rcs_nodes(node: Node) -> void:
	if node == null:
		return
	for child in node.get_children():
		if child is Node2D and child.get_node_or_null("Plume") != null:
			var n2d := child as Node2D
			n2d.visible = false
			_rcs_nodes.append(n2d)
		else:
			_collect_rcs_nodes(child)
