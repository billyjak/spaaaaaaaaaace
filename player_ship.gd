extends "res://ship_base.gd"

# ---------------------------------------------------------------------------
# PlayerShip — Human Pilot Controller & Telemetry HUD
# Inherits 100% of Newtonian physics, modular thermal/HMS solver, breakapart
# crash physics, and unlimited socketed part architecture from `ship_base.gd`.
# ---------------------------------------------------------------------------

@onready var _telemetry_panel: Control = get_node_or_null("TelemetryLayer/TelemetryPanel")
@onready var _telemetry_label: Label = get_node_or_null("TelemetryLayer/TelemetryPanel/TelemetryLabel")
@onready var _controls_label: Label = get_node_or_null("TelemetryLayer/ControlsPanel/ControlsLabel")
@onready var _track: Node = get_parent().get_node_or_null("Track") if get_parent() != null else null


func _ready() -> void:
	var gs := get_node_or_null("/root/GameState")
	if _telemetry_panel != null:
		_telemetry_panel.visible = bool(gs.show_telemetry) if gs != null else false
	if gs != null and gs.has_signal("telemetry_visibility_changed"):
		if not gs.telemetry_visibility_changed.is_connected(_on_telemetry_visibility_changed):
			gs.telemetry_visibility_changed.connect(_on_telemetry_visibility_changed)
	if gs != null and gs.has_signal("control_style_changed"):
		if not gs.control_style_changed.is_connected(_on_control_style_changed):
			gs.control_style_changed.connect(_on_control_style_changed)
	super._ready()
	_refresh_controls_hint()


func _init_starting_loadout() -> void:
	var gs := get_node_or_null("/root/GameState")
	if gs != null and bool(gs.launched_from_menu):
		_active_size_index = clampi(int(gs.selected_weight_class), 0, 2)
		_hull_tier = clampi(int(gs.selected_hull_tier), 1, 4)
		_engine_tier = clampi(int(gs.selected_engine_tier), 1, 4)
		_rcs_tier = clampi(int(gs.selected_rcs_tier), 1, 4)
		_hms_tier = clampi(int(gs.selected_hms_tier), 0, 4)
		var tc_tier := clampi(int(gs.selected_targeting_tier), 0, 4) if "selected_targeting_tier" in gs else 0
		targeting_auto_fire = bool(gs.targeting_auto_fire) if "targeting_auto_fire" in gs else false
		var extra_parts: Array = gs.selected_attached_parts if "selected_attached_parts" in gs else []
		equip_size_and_tiers(_active_size_index, _hull_tier, _engine_tier, _rcs_tier, _hms_tier, extra_parts, tc_tier)
		return
	super._init_starting_loadout()


func _on_telemetry_visibility_changed(is_visible: bool) -> void:
	if _telemetry_panel != null:
		_telemetry_panel.visible = is_visible


func _on_control_style_changed(_style: int) -> void:
	_refresh_controls_hint()


func _refresh_controls_hint() -> void:
	if _controls_label == null:
		return
	var stick_line := "L-Stick: Aim"
	match get_active_control_style():
		1:
			stick_line = "L-Stick: Turn (CCW/CW)"
		2:
			stick_line = "L-Stick: Free Spin"
	var weapon_lines := ""
	if has_weapons():
		if has_targeting_computer():
			var af_tag := "AUTO-FIRE" if targeting_auto_fire else "Hold LT"
			weapon_lines = "LT / Space: Fire (%s)\n" % af_tag
			if has_turret_weapon():
				weapon_lines += "FCS T%d Lock (R-Stick Override)\n" % get_targeting_tier()
		else:
			weapon_lines = "LT / Space: Fire Weapons\n"
			if has_turret_weapon():
				weapon_lines += "R-Stick: Aim Turrets\n"
	_controls_label.text = (
		"%s\n"
		+ "RT: Main Thruster\n"
		+ "%s"
		+ "A: Overburn\n"
		+ "LB: Stabilize\n"
		+ "B: Respawn\n"
		+ "Select: Restart\n"
		+ "Start: Menu"
	) % [stick_line, weapon_lines]


func _on_before_physics_step(_delta: float) -> void:
	var gs := get_node_or_null("/root/GameState")
	if gs != null and "targeting_auto_fire" in gs:
		var want_af := bool(gs.targeting_auto_fire)
		if targeting_auto_fire != want_af:
			targeting_auto_fire = want_af
			_refresh_controls_hint()
	if not dev_hotkeys_enabled:
		return
	if InputMap.has_action("cycle_ship_size") and Input.is_action_just_pressed("cycle_ship_size"):
		cycle_ship_size()
	if InputMap.has_action("cycle_hull") and Input.is_action_just_pressed("cycle_hull"):
		cycle_hull_tier()
	if InputMap.has_action("cycle_engine") and Input.is_action_just_pressed("cycle_engine"):
		cycle_engine_tier()
	if InputMap.has_action("cycle_rcs") and Input.is_action_just_pressed("cycle_rcs"):
		cycle_rcs_tier()

	if InputMap.has_action("swap_ship_small") and Input.is_action_just_pressed("swap_ship_small"):
		equip_size_and_tiers(0, _hull_tier, _engine_tier, _rcs_tier, _hms_tier)
	elif InputMap.has_action("swap_ship_medium") and Input.is_action_just_pressed("swap_ship_medium"):
		equip_size_and_tiers(1, _hull_tier, _engine_tier, _rcs_tier, _hms_tier)
	elif InputMap.has_action("swap_ship_large") and Input.is_action_just_pressed("swap_ship_large"):
		equip_size_and_tiers(2, _hull_tier, _engine_tier, _rcs_tier, _hms_tier)

	if InputMap.has_action("reset_fuel") and Input.is_action_just_pressed("reset_fuel"):
		fuel_mass = _initial_fuel_mass
		current_heat_kj = 0.0
		overburn_locked_out = false
		is_overburning = false
		_reset_module_thermals()


func _get_raw_stick_vector(neg_x: StringName, pos_x: StringName, neg_y: StringName, pos_y: StringName) -> Vector2:
	# Read raw per-axis strengths (bypassing Godot's axial InputMap deadzones) so ShipBase
	# applies a single true circular (radial) deadzone with full continuous 360° precision
	# and zero snapping to the 4 cardinal directions (Up/Down/Left/Right).
	if not (InputMap.has_action(neg_x) and InputMap.has_action(pos_x) and InputMap.has_action(neg_y) and InputMap.has_action(pos_y)):
		return Vector2.ZERO
	return Vector2(
		Input.get_action_raw_strength(pos_x) - Input.get_action_raw_strength(neg_x),
		Input.get_action_raw_strength(pos_y) - Input.get_action_raw_strength(neg_y)
	)


func _get_pilot_command(_delta: float) -> Dictionary:
	var trigger := Input.get_action_strength("boost")
	var overburn_pressed := (
		(InputMap.has_action("overburn") and Input.is_action_pressed("overburn"))
		or (InputMap.has_action(" overburn") and Input.is_action_pressed(" overburn"))
	)
	var stick := _get_raw_stick_vector(&"look_left", &"look_right", &"look_up", &"look_down")
	var stabilize_pressed := Input.is_action_pressed("stabilize_momentum")
	var fire_weapons_pressed := (
		InputMap.has_action("fire_weapons")
		and (Input.get_action_strength("fire_weapons") > 0.25 or Input.is_action_pressed("fire_weapons"))
	)
	var aim_stick := _get_raw_stick_vector(&"aim_left", &"aim_right", &"aim_up", &"aim_down")
	return {
		"throttle": trigger,
		"overburn": overburn_pressed,
		"stick": stick,
		"stabilize": stabilize_pressed,
		"fire_weapons": fire_weapons_pressed,
		"aim_stick": aim_stick,
	}


func _update_telemetry() -> void:
	if _telemetry_label == null:
		return

	var fuel_pct := (fuel_mass / _initial_fuel_mass * 100.0) if _initial_fuel_mass > 0.0 else 0.0
	var max_accel_m_s2 := _current_max_thrust_n / mass
	var max_accel_g := max_accel_m_s2 / STANDARD_GRAVITY
	var max_turn_accel := _current_rcs_torque / _inertia_si if _inertia_si > 0.0 else 0.0
	var active_accel_m_s2 := _current_applied_thrust_n / mass
	var active_accel_g := active_accel_m_s2 / STANDARD_GRAVITY
	var speed_m_s := linear_velocity.length() / maxf(pixels_per_meter, 0.001)

	var hull_label := (
		"[T%d] %s" % [installed_hull.tech_tier, installed_hull.part_name]
		if installed_hull != null
		else "None"
	)
	var eng_label := (
		"[T%d] %s (%.0fs)" % [installed_thruster.tech_tier, installed_thruster.part_name, installed_thruster.specific_impulse]
		if installed_thruster != null
		else "None"
	)
	var rcs_label := (
		"[T%d] %s (%.0fs)" % [installed_rcs.tech_tier, installed_rcs.part_name, installed_rcs.specific_impulse]
		if installed_rcs != null
		else "None"
	)
	var hms_label := (
		"[T%d] %s (%.0f kW xfer)" % [installed_hms.tech_tier, installed_hms.part_name, _current_transfer_rate_kw]
		if has_hms()
		else "NONE (UNCOOLED)"
	)
	var attach_line := ""
	if has_targeting_computer():
		var tc_name := installed_targeting_computer.part_name
		var af_s := "AUTO" if targeting_auto_fire else "MANUAL LT"
		attach_line += "\nFCS: [T%d] %s (%s)" % [get_targeting_tier(), tc_name, af_s]
	if not attached_parts.is_empty():
		attach_line += "\nMOUNTS: %d attached | CoM: (%.2f, %.2f) m" % [
			attached_parts.size(), _center_of_mass_m.x, _center_of_mass_m.y
		]
		if get_total_ammo_max() > 0:
			attach_line += " | AMMO: %d / %d" % [get_total_ammo_remaining(), get_total_ammo_max()]
	var warning_line := ""
	if not _size_warnings.is_empty():
		warning_line = "\n[!] SIZE MISMATCH: %s" % ", ".join(_size_warnings)

	var track_line := ""
	if _track != null and "active_seed" in _track:
		var status: String = _track.save_status_text if "save_status_text" in _track else ""
		var suffix := (" %s" % status) if not status.is_empty() else ""
		var type_str: String = _track.get_track_type_label() if _track.has_method("get_track_type_label") else ""
		var type_prefix := ("[%s] " % type_str) if not type_str.is_empty() else ""
		track_line = "\nTRACK: %s#%d%s" % [type_prefix, int(_track.active_seed), suffix]

	var heat_pct := get_heat_fraction() * 100.0
	var hull_temp_k := get_hull_temp_k()
	var hottest := get_hottest_module_info()
	var hottest_str := (
		"%s %.0f/%.0f°C" % [str(hottest["name"]), float(hottest["temp_c"]), float(hottest["max_temp_c"])]
		if not str(hottest["name"]).is_empty()
		else "N/A"
	)
	var heat_tag := ""
	if not has_hms():
		heat_tag = " [NO HMS]"
	elif overburn_locked_out:
		heat_tag = " [OVERHEAT LOCKOUT]"
	elif is_overburning:
		heat_tag = " [OVERBURN]"

	_telemetry_label.text = (
		"SHIP: %s\n"
		+ "HULL: %s\n"
		+ "ENG: %s | RCS: %s\n"
		+ "HMS: %s%s\n"
		+ "FUEL: %.1f / %.1f kg (%.0f%%)\n"
		+ "HEAT: %.0f%% (%.0f K) | RAD: %.1f/%.0f kW | MAX: %s%s\n"
		+ "MASS: %.1f kg (Dry: %.1f kg)\n"
		+ "INERTIA: %.1f kg·m² | TURN: %.1f rad/s²\n"
		+ "RCS (%d noz): %.2f kN/noz | %.2f kN·m\n"
		+ "MAX THRUST: %.2f kN (%.2f G max)\n"
		+ "BURN: %.2f main / %.2f rcs kg/s | ACCEL: %.2f G\n"
		+ "SPEED: %.1f m/s%s%s"
	) % [
		_active_ship_name,
		hull_label,
		eng_label,
		rcs_label,
		hms_label,
		attach_line,
		fuel_mass,
		_initial_fuel_mass,
		fuel_pct,
		heat_pct,
		hull_temp_k,
		_current_cooling_kw,
		_current_max_cooling_kw,
		hottest_str,
		heat_tag,
		mass,
		_dry_mass,
		_inertia_si,
		max_turn_accel,
		_rcs_nozzles.size(),
		_current_rcs_nozzle_thrust_n / 1000.0,
		_current_rcs_torque / 1000.0,
		_current_max_thrust_n / 1000.0,
		max_accel_g,
		_current_fuel_burn_rate,
		_current_rcs_burn_rate,
		active_accel_g,
		speed_m_s,
		track_line,
		warning_line,
	]
