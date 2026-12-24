extends Node2D

# ---------------------------------------------------------------------------
# Upright Diegetic Status Overlay for Weapons Test Range Target Drones
# Floats cleanly above its parent ShipBase (counter-rotated so text & bars
# stay horizontal even when bullets spin the target drone!).
# Displays:
#   - Live HMS Bus Heat bar (yellow -> orange -> red)
#   - Hottest Module Temperature & Structural HP summary
#   - Unmistakable "DRONE DISABLED" badge + charred crimson-grey hull tint
#     when wrecked or thermally crippled!
# ---------------------------------------------------------------------------

var _ship: RigidBody2D = null
var _disabled_reason: String = ""
var _status_label: Label = null
var _detail_label: Label = null
var _applied_disabled_tint: bool = false


func _ready() -> void:
	z_index = 30
	_ship = get_parent() as RigidBody2D
	_build_labels()
	if _ship != null:
		if _ship.has_signal("ship_wrecked") and not _ship.ship_wrecked.is_connected(_on_target_wrecked):
			_ship.ship_wrecked.connect(_on_target_wrecked)
		if _ship.has_signal("module_overheated") and not _ship.module_overheated.is_connected(_on_target_overheated):
			_ship.module_overheated.connect(_on_target_overheated)


func _build_labels() -> void:
	_status_label = Label.new()
	_status_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_status_label.position = Vector2(-110.0, -70.0)
	_status_label.size = Vector2(220.0, 20.0)
	_status_label.add_theme_font_size_override("font_size", 12)
	_status_label.add_theme_color_override("font_outline_color", Color(0.0, 0.0, 0.0, 0.92))
	_status_label.add_theme_constant_override("outline_size", 4)
	add_child(_status_label)

	_detail_label = Label.new()
	_detail_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_detail_label.position = Vector2(-110.0, -54.0)
	_detail_label.size = Vector2(220.0, 18.0)
	_detail_label.add_theme_font_size_override("font_size", 10)
	_detail_label.add_theme_color_override("font_outline_color", Color(0.0, 0.0, 0.0, 0.90))
	_detail_label.add_theme_constant_override("outline_size", 3)
	add_child(_detail_label)


func _on_target_wrecked(reason: String, _impact_g: float) -> void:
	_disabled_reason = reason if not reason.is_empty() else "DESTROYED"
	_apply_disabled_visuals()


func _on_target_overheated(mod_name: String, _temp_c: float) -> void:
	if _disabled_reason.is_empty() and mod_name.to_lower().contains("engine"):
		_disabled_reason = "ENGINE MELTED"
		_apply_disabled_visuals()


func _apply_disabled_visuals() -> void:
	if _applied_disabled_tint or _ship == null:
		return
	_applied_disabled_tint = true
	if "_active_hull_node" in _ship and _ship._active_hull_node != null and is_instance_valid(_ship._active_hull_node):
		# Distinct charred dark crimson-slate hull shift so disabled drones stand out immediately
		_ship._active_hull_node.modulate = Color(0.45, 0.20, 0.22, 0.92)


func _get_hull_offset_y() -> float:
	if _ship != null and "_active_size_index" in _ship:
		match int(_ship._active_size_index):
			1:
				return -38.0
			2:
				return -52.0
	return -24.0


func _compute_hp_fraction() -> float:
	if _ship == null or not ("_modular_parts" in _ship):
		return 1.0
	var parts: Array = _ship._modular_parts
	if parts.is_empty():
		return 0.0
	var cur := 0.0
	var mx := 0.0
	for p in parts:
		cur += maxf(float(p.get("hp", 0.0)), 0.0)
		mx += maxf(float(p.get("max_hp", 1.0)), 1.0)
	return clampf(cur / maxf(mx, 1.0), 0.0, 1.0)


func is_target_disabled() -> bool:
	if _ship == null:
		return true
	var wrecked: bool = ("is_wrecked" in _ship and bool(_ship.is_wrecked))
	var no_engine: bool = ("_has_main_engine" in _ship and not bool(_ship._has_main_engine))
	return wrecked or no_engine or not _disabled_reason.is_empty()


func _process(_delta: float) -> void:
	if _ship == null or not is_instance_valid(_ship):
		return
	# Keep overlay perfectly upright above the spinning ship
	global_rotation = 0.0
	var y_off := _get_hull_offset_y()
	if _status_label != null:
		_status_label.position.y = y_off - 42.0
	if _detail_label != null:
		_detail_label.position.y = y_off - 28.0

	var disabled := is_target_disabled()
	if disabled and not _applied_disabled_tint:
		if _disabled_reason.is_empty():
			_disabled_reason = "ENGINE LOST" if ("_has_main_engine" in _ship and not bool(_ship._has_main_engine)) else "DISABLED"
		_apply_disabled_visuals()

	var heat_frac: float = float(_ship.get_heat_fraction()) if _ship.has_method("get_heat_fraction") else 0.0
	var hottest: Dictionary = _ship.get_hottest_module_info() if _ship.has_method("get_hottest_module_info") else {}
	var hot_name: String = str(hottest.get("name", ""))
	var hot_temp: float = float(hottest.get("temp_c", 20.0))
	var hot_max: float = float(hottest.get("max_temp_c", 400.0))
	var hp_pct: int = int(round(_compute_hp_fraction() * 100.0))

	if _status_label != null:
		if disabled:
			var pulse := 0.72 + 0.28 * sin(Time.get_ticks_msec() * 0.012)
			_status_label.text = "DRONE DISABLED (%s)" % _disabled_reason
			_status_label.add_theme_color_override("font_color", Color(1.0, 0.28, 0.22, pulse))
		elif heat_frac >= 0.98 or (hot_max > 0.0 and hot_temp / hot_max >= 0.75):
			_status_label.text = "OVERHEATING!"
			_status_label.add_theme_color_override("font_color", Color(1.0, 0.45, 0.14, 1.0))
		else:
			var cls_name := "TARGET"
			if "_active_ship_name" in _ship and not str(_ship._active_ship_name).is_empty():
				cls_name = str(_ship._active_ship_name)
			_status_label.text = cls_name
			_status_label.add_theme_color_override("font_color", Color(0.88, 0.94, 1.0, 0.88))

	if _detail_label != null:
		if disabled:
			_detail_label.text = "HMS %d%% | HP %d%%" % [int(round(heat_frac * 100.0)), hp_pct]
			_detail_label.add_theme_color_override("font_color", Color(0.85, 0.55, 0.55, 0.88))
		else:
			var temp_txt := ("%s %.0f/%.0f°C" % [hot_name, hot_temp, hot_max]) if (not hot_name.is_empty() and hot_temp > 26.0) else ("HP %d%%" % hp_pct)
			_detail_label.text = "HEAT %d%%  |  %s" % [int(round(heat_frac * 100.0)), temp_txt]
			_detail_label.add_theme_color_override("font_color", Color(1.0, 0.84, 0.48, 0.92) if hot_temp > 45.0 else Color(0.76, 0.88, 0.98, 0.85))

	queue_redraw()


func _draw() -> void:
	if _ship == null or not is_instance_valid(_ship):
		return
	var y_bar := _get_hull_offset_y() - 10.0
	var bar_w := 76.0
	var bar_h := 5.0
	var x0 := -bar_w * 0.5

	# 1) Top bar: HMS Bus Heat (0..100%)
	var heat_frac: float = clampf(float(_ship.get_heat_fraction()) if _ship.has_method("get_heat_fraction") else 0.0, 0.0, 1.0)
	var hottest: Dictionary = _ship.get_hottest_module_info() if _ship.has_method("get_hottest_module_info") else {}
	var mod_heat_frac: float = clampf(
		(float(hottest.get("temp_c", 20.0)) - 20.0) / maxf(float(hottest.get("max_temp_c", 400.0)) - 20.0, 1.0),
		0.0,
		1.0
	)
	var shown_heat := maxf(heat_frac, mod_heat_frac)

	draw_rect(Rect2(x0 - 1.0, y_bar - 1.0, bar_w + 2.0, bar_h + 2.0), Color(0.03, 0.05, 0.08, 0.85))
	var heat_col := Color(0.98, 0.84, 0.22, 0.96)
	if shown_heat > 0.72:
		heat_col = Color(1.0, 0.22, 0.14, 1.0)
	elif shown_heat > 0.40:
		heat_col = Color(1.0, 0.54, 0.16, 0.98)
	if shown_heat > 0.01:
		draw_rect(Rect2(x0, y_bar, bar_w * shown_heat, bar_h), heat_col)

	# 2) Second thin bar: Structural HP (green -> amber -> red)
	var hp_frac := _compute_hp_fraction()
	var y_hp := y_bar + bar_h + 2.0
	draw_rect(Rect2(x0 - 1.0, y_hp - 1.0, bar_w + 2.0, 4.0), Color(0.03, 0.05, 0.08, 0.85))
	var hp_col := Color(0.32, 0.92, 0.56, 0.92)
	if is_target_disabled() or hp_frac <= 0.30:
		hp_col = Color(1.0, 0.28, 0.24, 0.95)
	elif hp_frac <= 0.65:
		hp_col = Color(1.0, 0.76, 0.24, 0.95)
	if hp_frac > 0.01:
		draw_rect(Rect2(x0, y_hp, bar_w * hp_frac, 2.5), hp_col)
