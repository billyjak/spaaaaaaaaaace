extends Control

# ---------------------------------------------------------------------------
# SPAAAAAAAAAACE — Gamepad + Mouse Main Menu & Forza-Style Drone Garage
# Flows:
#   1) Quick Race (Standard Drones):
#      Title -> Mode -> Track -> Weight Class -> Tech Tier (T1-T4) -> Launch
#   2) Custom Garage (Build-a-Drone):
#      Title -> Mode -> Track -> Chassis (Dart/Vector/Titan) ->
#      Part Builder (Hull / Thruster / RCS / Coolant incl. None) with live
#      Forza League + PI badge (D/C/B/A/S/X) & 4 global visual stat bars -> Launch
# ---------------------------------------------------------------------------

enum Screen {
	TITLE,
	MODE,
	TRACK,
	WEIGHT,
	TIER,
	GARAGE,
	LEADERBOARD,
}

const StatBarScript = preload("res://stat_bar.gd")
const LB_PAGE_SIZE: int = 10

var _current_screen: Screen = Screen.TITLE
var _preview_cache: Dictionary = {} # "<type>_<seed>" -> preview dict
var _preview_track: Node = null
var _pulse_time: float = 0.0
var _show_hard_stats: bool = false

# Screen containers
var _title_box: Control = null
var _press_start_label: Label = null
var _mode_box: Control = null
var _track_box: Control = null
var _weight_box: Control = null
var _tier_box: Control = null
var _garage_box: Control = null
var _leaderboard_box: Control = null
var _footer_label: Label = null

# Mode buttons
var _btn_quick_race: Button = null
var _btn_custom_garage: Button = null
var _btn_test_range: Button = null
var _btn_control_style: Button = null
var _control_style_desc_label: Label = null
var _btn_telemetry_toggle: Button = null
var _btn_ai_rival_toggle: Button = null
var _btn_spectate_ai_toggle: Button = null
var _btn_backup_stocks_toggle: Button = null
var _btn_quit: Button = null

# Track screen widgets
var _track_buttons: Array[Button] = []
var _track_preview: Control = null
var _track_name_label: Label = null
var _track_meta_label: Label = null
var _track_blurb_label: Label = null
var _btn_track_leaderboards: Button = null
var _btn_reroll: Button = null
var _focused_track_idx: int = 0

# Weight / Chassis select widgets
var _weight_hdr_label: Label = null
var _weight_challenge_banner: Label = null
var _weight_buttons: Array[Button] = []
var _weight_title_label: Label = null
var _weight_blurb_label: Label = null
var _weight_bars: Dictionary = {}
var _focused_weight_idx: int = 0

# Standard Tech Tier widgets
var _tier_buttons: Array[Button] = []
var _tier_header_label: Label = null
var _tier_challenge_banner: Label = null
var _tier_badge: Dictionary = {}
var _tier_bars: Dictionary = {}
var _tier_blurb_label: Label = null
var _focused_tier_num: int = 1

# Custom Garage (Build-a-Drone) widgets
var _garage_header_label: Label = null
var _garage_challenge_banner: Label = null
var _garage_slot_buttons: Array[Button] = [] # 0=Hull, 1=Thruster, 2=RCS, 3=Coolant, 4=Targeting, 5=Auto-Fire, 6..11=Hardpoints
var _garage_hardpoint_rows: Array[Control] = []
var _garage_facing_buttons: Array[Button] = []
var _garage_launch_btn: Button = null
var _garage_test_range_btn: Button = null
var _garage_badge: Dictionary = {}
var _garage_bars: Dictionary = {}
var _garage_note_label: Label = null

# Dedicated 6-Column Paged Track Leaderboards widgets
var _lb_col_entries: Array = [] # Array of 6 Array[Dictionary] (D..X)
var _lb_pages: Array[int] = [0, 0, 0, 0, 0, 0]
var _lb_sel_col: int = 0
var _lb_sel_row: int = 0
var _lb_col_headers: Array[Label] = []
var _lb_cells: Array = [] # 6 arrays of 10 Buttons
var _leaderboard_header_label: Label = null
var _leaderboard_status_label: Label = null
var _leaderboard_btn_prev_page: Button = null
var _leaderboard_btn_next_page: Button = null
var _leaderboard_btn_race_ghost: Button = null
var _leaderboard_btn_race_time: Button = null
var _leaderboard_btn_watch_ghost: Button = null


func _ready() -> void:
	get_tree().paused = false
	set_anchors_preset(Control.PRESET_FULL_RECT)

	# Lightweight hidden Track helper strictly for fast pure-geometry minimap previews
	var track_script := load("res://track.gd") as Script
	_preview_track = StaticBody2D.new()
	_preview_track.name = "PreviewTrackHelper"
	_preview_track.visible = false
	_preview_track.set_script(track_script)

	_build_ui()

	_focused_track_idx = GameState.selected_track_index
	_focused_weight_idx = GameState.selected_weight_class
	_focused_tier_num = GameState.selected_tech_tier

	if GameState.skip_title_screen:
		_show_screen(Screen.MODE)
	else:
		_show_screen(Screen.TITLE)


func _exit_tree() -> void:
	if _preview_track != null and is_instance_valid(_preview_track):
		_preview_track.free()
		_preview_track = null


func _process(delta: float) -> void:
	_pulse_time += delta
	if _current_screen == Screen.TITLE and _press_start_label != null:
		var alpha := 0.55 + 0.45 * sin(_pulse_time * 4.0)
		_press_start_label.modulate = Color(1.0, 1.0, 1.0, alpha)


func _input(event: InputEvent) -> void:
	# Intercept X toggle (Visual Bars <-> Full Hard Stats) and Garage D-pad/Stick Left/Right
	# BEFORE Godot's built-in Control focus system consumes ui_left / ui_right.
	if _current_screen == Screen.WEIGHT or _current_screen == Screen.TIER or _current_screen == Screen.GARAGE:
		var toggle_pressed := false
		if event is InputEventJoypadButton:
			var jb := event as InputEventJoypadButton
			toggle_pressed = jb.pressed and jb.button_index == JOY_BUTTON_X
		elif event is InputEventKey:
			var ke := event as InputEventKey
			toggle_pressed = ke.pressed and not ke.echo and (ke.keycode == KEY_X or ke.keycode == KEY_TAB)
		if toggle_pressed:
			_toggle_stats_view()
			get_viewport().set_input_as_handled()
			return

	# Intercept Y / Triangle (Open Track Leaderboards) on Track Select screen
	if _current_screen == Screen.TRACK:
		var open_lb := false
		if event is InputEventJoypadButton:
			var jb_y := event as InputEventJoypadButton
			open_lb = jb_y.pressed and jb_y.button_index == JOY_BUTTON_Y
		elif event is InputEventKey:
			var ke_y := event as InputEventKey
			open_lb = ke_y.pressed and not ke_y.echo and (ke_y.keycode == KEY_Y or ke_y.keycode == KEY_L)
		if open_lb:
			get_viewport().set_input_as_handled()
			_open_leaderboard_picker()
			return

	# Intercept Xbox A/X/Y + LB/RB on the 6-Column Leaderboards screen
	if _current_screen == Screen.LEADERBOARD:
		var act_race_ghost := false
		var act_race_time := false
		var act_view_ghost := false
		var act_prev_page := false
		var act_next_page := false
		if event is InputEventJoypadButton:
			var jb_lb := event as InputEventJoypadButton
			if jb_lb.pressed:
				match jb_lb.button_index:
					JOY_BUTTON_A:
						act_race_ghost = true
					JOY_BUTTON_X:
						act_race_time = true
					JOY_BUTTON_Y:
						act_view_ghost = true
					JOY_BUTTON_LEFT_SHOULDER:
						act_prev_page = true
					JOY_BUTTON_RIGHT_SHOULDER:
						act_next_page = true
		elif event is InputEventKey:
			var ke_lb := event as InputEventKey
			if ke_lb.pressed and not ke_lb.echo:
				match ke_lb.keycode:
					KEY_ENTER, KEY_KP_ENTER:
						act_race_ghost = true
					KEY_X:
						act_race_time = true
					KEY_Y, KEY_W:
						act_view_ghost = true
					KEY_Q, KEY_PAGEUP:
						act_prev_page = true
					KEY_E, KEY_PAGEDOWN:
						act_next_page = true
		if act_race_ghost:
			get_viewport().set_input_as_handled()
			_on_leaderboard_race_ghost()
			return
		if act_race_time:
			get_viewport().set_input_as_handled()
			_on_leaderboard_race_time()
			return
		if act_view_ghost:
			get_viewport().set_input_as_handled()
			_on_leaderboard_watch_ghost()
			return
		if act_prev_page:
			get_viewport().set_input_as_handled()
			if _lb_can_prev_page():
				_step_lb_page(-1)
			return
		if act_next_page:
			get_viewport().set_input_as_handled()
			if _lb_can_next_page():
				_step_lb_page(1)
			return

	if _current_screen == Screen.GARAGE:
		var focused_slot := _get_focused_garage_slot_index()
		if focused_slot >= 0:
			if event.is_action_pressed("ui_left"):
				_step_garage_slot(focused_slot, -1)
				get_viewport().set_input_as_handled()
				return
			elif event.is_action_pressed("ui_right"):
				_step_garage_slot(focused_slot, 1)
				get_viewport().set_input_as_handled()
				return


func _unhandled_input(event: InputEvent) -> void:
	if _current_screen == Screen.TITLE:
		if (
			(InputMap.has_action("pause") and event.is_action_pressed("pause"))
			or event.is_action_pressed("ui_accept")
			or (event is InputEventMouseButton and event.pressed and event.button_index == MOUSE_BUTTON_LEFT)
		):
			GameState.skip_title_screen = true
			_show_screen(Screen.MODE)
			get_viewport().set_input_as_handled()
		return

	if event.is_action_pressed("ui_cancel"):
		_go_back()
		get_viewport().set_input_as_handled()
		return

	if _current_screen == Screen.TRACK and _focused_track_idx == GameState.RANDOM_TRACK_INDEX:
		if InputMap.has_action("ui_reroll") and event.is_action_pressed("ui_reroll"):
			_on_reroll_pressed()
			get_viewport().set_input_as_handled()
		return

	if _current_screen == Screen.GARAGE:
		if InputMap.has_action("pause") and event.is_action_pressed("pause"):
			get_viewport().set_input_as_handled()
			if GameState.test_range_mode:
				_launch_weapons_test_range()
			else:
				_launch_custom_garage_race()
			return


func _toggle_stats_view() -> void:
	_show_hard_stats = not _show_hard_stats
	match _current_screen:
		Screen.WEIGHT:
			_refresh_weight_details(_focused_weight_idx, true)
		Screen.TIER:
			_refresh_tier_details(_focused_tier_num, true)
		Screen.GARAGE:
			_refresh_garage_ui(true)


func _get_focused_garage_slot_index() -> int:
	var owner := get_viewport().gui_get_focus_owner() if get_viewport() != null else null
	if owner == null:
		return -1
	for i in _garage_slot_buttons.size():
		if _garage_slot_buttons[i] == owner:
			return i
	return -1


func _go_back() -> void:
	match _current_screen:
		Screen.MODE:
			GameState.skip_title_screen = false
			_show_screen(Screen.TITLE)
		Screen.TRACK:
			GameState.clear_challenge()
			_show_screen(Screen.MODE)
		Screen.WEIGHT:
			if GameState.test_range_mode:
				GameState.test_range_mode = false
				_show_screen(Screen.MODE)
			elif (
				GameState.challenge_mode == GameState.ChallengeMode.RACE_GHOST
				or GameState.challenge_mode == GameState.ChallengeMode.RACE_TIME
			):
				_show_screen(Screen.LEADERBOARD)
			else:
				_show_screen(Screen.TRACK)
		Screen.TIER, Screen.GARAGE:
			_show_screen(Screen.WEIGHT)
		Screen.LEADERBOARD:
			GameState.clear_challenge()
			_show_screen(Screen.TRACK)


func _refresh_challenge_banners() -> void:
	var txt := GameState.get_challenge_summary_text()
	var show_banner := not txt.is_empty() and (
		GameState.challenge_mode == GameState.ChallengeMode.RACE_GHOST
		or GameState.challenge_mode == GameState.ChallengeMode.RACE_TIME
	)
	var col := Color(0.38, 0.94, 1.0, 1.0) if GameState.challenge_mode == GameState.ChallengeMode.RACE_GHOST else Color(1.0, 0.84, 0.32, 1.0)
	if not show_banner and GameState.test_range_mode:
		show_banner = true
		txt = "WEAPONS TEST RANGE: Open Deep Space — Spawn & Shoot Stationary Target Drones"
		col = Color(1.0, 0.62, 0.28, 1.0)
	elif not show_banner and GameState.spectate_ai_mode:
		show_banner = true
		txt = "SPECTATE AI RACE: Watching %d AI Drones Race This Build  (LB/RB to Switch Camera)" % GameState.get_effective_ai_rival_count()
		col = Color(1.0, 0.78, 0.30, 1.0)
	for lbl in [_weight_challenge_banner, _tier_challenge_banner, _garage_challenge_banner]:
		if lbl != null:
			(lbl as Label).visible = show_banner
			(lbl as Label).text = txt
			(lbl as Label).add_theme_color_override("font_color", col)


func _show_screen(screen: Screen) -> void:
	_current_screen = screen
	_title_box.visible = (screen == Screen.TITLE)
	_mode_box.visible = (screen == Screen.MODE)
	_track_box.visible = (screen == Screen.TRACK)
	_weight_box.visible = (screen == Screen.WEIGHT)
	_tier_box.visible = (screen == Screen.TIER)
	_garage_box.visible = (screen == Screen.GARAGE)
	_leaderboard_box.visible = (screen == Screen.LEADERBOARD)

	match screen:
		Screen.TITLE:
			_footer_label.text = "START / A / CLICK: Begin"
		Screen.MODE:
			GameState.clear_challenge()
			_footer_label.text = "D-Pad / Stick: Navigate   |   A: Select   |   B: Back"
			_refresh_control_style_ui()
			_refresh_telemetry_button()
			_refresh_ai_rival_button()
			if GameState.custom_build_mode and _btn_custom_garage != null:
				_btn_custom_garage.grab_focus()
			else:
				_btn_quick_race.grab_focus()
		Screen.TRACK:
			_footer_label.text = "D-Pad / Stick: Select Track   |   A: Confirm   |   Y / L: Leaderboards   |   X / R: Re-roll Random   |   B: Back"
			_refresh_track_preview(_focused_track_idx)
			var idx := clampi(_focused_track_idx, 0, _track_buttons.size() - 1)
			_track_buttons[idx].grab_focus()
		Screen.WEIGHT:
			_weight_hdr_label.text = "SELECT CHASSIS" if GameState.custom_build_mode else "SELECT WEIGHT CLASS"
			_refresh_challenge_banners()
			_footer_label.text = "D-Pad / Stick: Choose Chassis   |   A: Confirm   |   X: Toggle Stats   |   B: Back"
			_refresh_weight_details(_focused_weight_idx, true)
			var idx := clampi(_focused_weight_idx, 0, _weight_buttons.size() - 1)
			_weight_buttons[idx].grab_focus()
		Screen.TIER:
			_refresh_challenge_banners()
			_footer_label.text = "D-Pad / Stick: Tech Tier   |   A: Launch   |   X: Toggle Stats   |   B: Back"
			_refresh_tier_button_badges()
			_refresh_tier_details(_focused_tier_num, true)
			var idx := clampi(_focused_tier_num - 1, 0, _tier_buttons.size() - 1)
			_tier_buttons[idx].grab_focus()
		Screen.GARAGE:
			_refresh_challenge_banners()
			_footer_label.text = "Up/Down: Slot   |   Left/Right: Tier   |   X: Toggle Stats   |   Start: Launch   |   B: Back"
			_refresh_garage_ui(true)
			if not _garage_slot_buttons.is_empty():
				_garage_slot_buttons[0].grab_focus()
		Screen.LEADERBOARD:
			_refresh_leaderboard_screen()


# ---------------------------------------------------------------------------
# Track Screen Logic
# ---------------------------------------------------------------------------
func _refresh_track_preview(track_idx: int) -> void:
	_focused_track_idx = clampi(track_idx, 0, GameState.get_track_option_count() - 1)
	var info: Dictionary = GameState.get_track_info(_focused_track_idx)
	var t_type: int = int(info["track_type"])
	var seed_val: int = int(info["seed"])
	var is_random: bool = bool(info.get("is_random", false))

	_track_name_label.text = str(info["name"])
	_track_blurb_label.text = str(info["blurb"])
	_btn_reroll.visible = is_random

	var cache_key := "%d_%d" % [t_type, seed_val]
	var geom: Dictionary
	if _preview_cache.has(cache_key):
		geom = _preview_cache[cache_key]
	else:
		geom = _preview_track.build_preview_geometry(seed_val, t_type)
		_preview_cache[cache_key] = geom

	var outer_pts: PackedVector2Array = geom.get("outer", PackedVector2Array())
	var inner_pts: PackedVector2Array = geom.get("inner", PackedVector2Array())
	var start_pt: Vector2 = geom.get("start", Vector2.ZERO)
	var length_km: float = float(geom.get("length_px", 0.0)) / (16.0 * 1000.0)
	var turn_deg: float = float(geom.get("total_turn_deg", 0.0))
	var type_label: String = _preview_track.get_track_type_label(t_type)

	_track_meta_label.text = "%s   |   Seed #%d   |   %.2f km   |   %.0f° Total Turn" % [
		type_label, seed_val, length_km, turn_deg
	]
	if _track_preview != null and _track_preview.has_method("set_preview_geometry"):
		_track_preview.set_preview_geometry(outer_pts, inner_pts, start_pt)


func _refresh_telemetry_button() -> void:
	if _btn_telemetry_toggle != null:
		_btn_telemetry_toggle.text = "Show Telemetry: %s" % ("ON" if GameState.show_telemetry else "OFF")


func _refresh_ai_rival_button() -> void:
	var count := GameState.get_effective_ai_rival_count()
	if _btn_ai_rival_toggle != null:
		if count <= 0:
			_btn_ai_rival_toggle.text = "AI Rivals (Live): OFF"
		else:
			_btn_ai_rival_toggle.text = "AI Rivals (Live): %d" % count
	if _btn_spectate_ai_toggle != null:
		if GameState.spectate_ai_mode:
			_btn_spectate_ai_toggle.text = "Spectate AI Race: ON (%d AI)" % maxi(count, 1)
			_btn_spectate_ai_toggle.add_theme_color_override("font_color", Color(1.0, 0.84, 0.32, 1.0))
		else:
			_btn_spectate_ai_toggle.text = "Spectate AI Race: OFF"
			_btn_spectate_ai_toggle.remove_theme_color_override("font_color")
	if _btn_backup_stocks_toggle != null:
		var stocks := GameState.selected_backup_drones
		if stocks == 0:
			_btn_backup_stocks_toggle.text = "Backup Stocks: 0 (Act 1 Sudden-Death)"
			_btn_backup_stocks_toggle.add_theme_color_override("font_color", Color(1.0, 0.45, 0.35, 1.0))
		else:
			_btn_backup_stocks_toggle.text = "Backup Stocks: %d" % stocks
			_btn_backup_stocks_toggle.remove_theme_color_override("font_color")


func _refresh_control_style_ui() -> void:
	if _btn_control_style != null:
		_btn_control_style.text = "Control Style: %s" % GameState.get_control_style_name()
	if _control_style_desc_label != null:
		_control_style_desc_label.text = GameState.get_control_style_description()


func _on_reroll_pressed() -> void:
	GameState.reroll_random_track()
	_refresh_track_preview(GameState.RANDOM_TRACK_INDEX)


func _on_track_selected(track_idx: int) -> void:
	GameState.selected_track_index = clampi(track_idx, 0, GameState.get_track_option_count() - 1)
	_focused_track_idx = GameState.selected_track_index
	GameState.clear_challenge()
	_show_screen(Screen.WEIGHT)


# ---------------------------------------------------------------------------
# Weight / Chassis Select Logic
# ---------------------------------------------------------------------------
func _refresh_weight_details(weight_idx: int, instant: bool = false) -> void:
	_focused_weight_idx = clampi(weight_idx, 0, 2)
	var preview_tier := GameState.selected_tech_tier if not GameState.custom_build_mode else 1
	var stats: Dictionary = GameState.compute_ship_stats(_focused_weight_idx, preview_tier)
	_weight_title_label.text = GameState.SIZE_DISPLAY_NAMES[_focused_weight_idx]
	_weight_blurb_label.text = GameState.SIZE_BLURBS[_focused_weight_idx]
	if not stats.is_empty():
		_apply_stat_bars(_weight_bars, stats, instant)


func _on_weight_selected(weight_idx: int) -> void:
	GameState.selected_weight_class = clampi(weight_idx, 0, 2)
	_focused_weight_idx = GameState.selected_weight_class
	if GameState.custom_build_mode:
		_show_screen(Screen.GARAGE)
	else:
		_show_screen(Screen.TIER)


# ---------------------------------------------------------------------------
# Standard Quick-Pick Tech Tier Logic
# ---------------------------------------------------------------------------
func _refresh_tier_button_badges() -> void:
	for t_idx in range(4):
		var tier_num := t_idx + 1
		var stats: Dictionary = GameState.compute_ship_stats(GameState.selected_weight_class, tier_num)
		var badge_txt := ""
		if not stats.is_empty():
			badge_txt = "   [%s %d]" % [str(stats["league"]), int(stats["pi"])]
		_tier_buttons[t_idx].text = "%s%s" % [GameState.TIER_NAMES[t_idx], badge_txt]


func _refresh_tier_details(tier_num: int, instant: bool = false) -> void:
	_focused_tier_num = clampi(tier_num, 1, 4)
	var track_info: Dictionary = GameState.get_active_track_info()
	var weight_name := GameState.SIZE_DISPLAY_NAMES[GameState.selected_weight_class]
	var stats: Dictionary = GameState.compute_ship_stats(GameState.selected_weight_class, _focused_tier_num)

	_tier_header_label.text = "%s   •   %s   •   %s" % [
		str(track_info["name"]),
		weight_name,
		GameState.TIER_NAMES[_focused_tier_num - 1],
	]
	_tier_blurb_label.text = GameState.TIER_BLURBS[_focused_tier_num - 1]

	if not stats.is_empty():
		_apply_league_badge(_tier_badge, stats)
		_apply_stat_bars(_tier_bars, stats, instant)


func _on_tier_selected(tier_num: int) -> void:
	GameState.set_standard_loadout(GameState.selected_weight_class, tier_num)
	GameState.test_range_mode = false
	GameState.watch_ghost_mode = false
	GameState.launched_from_menu = true
	GameState.skip_title_screen = true
	get_tree().change_scene_to_file("res://level.tscn")


# ---------------------------------------------------------------------------
# Custom Garage (Build-a-Drone) Logic — Core Parts + Per-Hull Hardpoints
# ---------------------------------------------------------------------------
func _step_garage_slot(slot_idx: int, delta_dir: int) -> void:
	match slot_idx:
		0: # Hull (1..4)
			GameState.selected_hull_tier = ((GameState.selected_hull_tier - 1 + delta_dir + 4) % 4) + 1
		1: # Main Thruster (1..4)
			GameState.selected_engine_tier = ((GameState.selected_engine_tier - 1 + delta_dir + 4) % 4) + 1
		2: # RCS (1..4)
			GameState.selected_rcs_tier = ((GameState.selected_rcs_tier - 1 + delta_dir + 4) % 4) + 1
		3: # Coolant / HMS (0=None .. 4)
			GameState.selected_hms_tier = (GameState.selected_hms_tier + delta_dir + 5) % 5
		4: # Targeting Computer (0=None .. 4)
			GameState.selected_targeting_tier = (GameState.selected_targeting_tier + delta_dir + 5) % 5
		5: # Targeting Auto-Fire Toggle
			GameState.toggle_targeting_auto_fire()
		_:
			var hp_idx := slot_idx - 6
			var sockets: Array = GameState.get_hardpoint_sockets_for_size(GameState.selected_weight_class)
			if hp_idx >= 0 and hp_idx < sockets.size():
				var s_name := str((sockets[hp_idx] as Dictionary)["socket"])
				GameState.step_garage_hardpoint_option(s_name, delta_dir, GameState.selected_weight_class)
	_refresh_garage_ui(false)


func _cycle_garage_hardpoint_facing(hp_idx: int) -> void:
	var sockets: Array = GameState.get_hardpoint_sockets_for_size(GameState.selected_weight_class)
	if hp_idx >= 0 and hp_idx < sockets.size():
		var s_name := str((sockets[hp_idx] as Dictionary)["socket"])
		GameState.cycle_garage_hardpoint_facing(s_name, 1, GameState.selected_weight_class)
		_refresh_garage_ui(false)


func _wire_garage_focus_neighbors(active_hp_count: int) -> void:
	var active_slots: Array[Button] = []
	for i in range(6):
		if i < _garage_slot_buttons.size():
			active_slots.append(_garage_slot_buttons[i])
	for h in range(active_hp_count):
		var idx := 6 + h
		if idx < _garage_slot_buttons.size():
			active_slots.append(_garage_slot_buttons[idx])

	var primary_btn: Button = _garage_test_range_btn if (GameState.test_range_mode and _garage_test_range_btn != null) else _garage_launch_btn
	for i in range(active_slots.size()):
		var b := active_slots[i]
		b.focus_neighbor_top = active_slots[i - 1].get_path() if i > 0 else primary_btn.get_path()
		b.focus_neighbor_bottom = active_slots[i + 1].get_path() if i < active_slots.size() - 1 else primary_btn.get_path()
		b.focus_neighbor_left = b.get_path()
		b.focus_neighbor_right = b.get_path()

	var last_slot := active_slots[active_slots.size() - 1] if not active_slots.is_empty() else null
	var first_slot := active_slots[0] if not active_slots.is_empty() else null
	if _garage_launch_btn != null and last_slot != null and first_slot != null:
		_garage_launch_btn.focus_neighbor_top = last_slot.get_path()
		_garage_launch_btn.focus_neighbor_bottom = first_slot.get_path()
		if _garage_test_range_btn != null:
			_garage_launch_btn.focus_neighbor_right = _garage_test_range_btn.get_path()
			_garage_launch_btn.focus_neighbor_left = _garage_test_range_btn.get_path()
	if _garage_test_range_btn != null and last_slot != null and first_slot != null:
		_garage_test_range_btn.focus_neighbor_top = last_slot.get_path()
		_garage_test_range_btn.focus_neighbor_bottom = first_slot.get_path()
		if _garage_launch_btn != null:
			_garage_test_range_btn.focus_neighbor_left = _garage_launch_btn.get_path()
			_garage_test_range_btn.focus_neighbor_right = _garage_launch_btn.get_path()


func _refresh_garage_ui(instant: bool = false) -> void:
	var s := GameState.selected_weight_class
	var ht := clampi(GameState.selected_hull_tier, 1, 4)
	var et := clampi(GameState.selected_engine_tier, 1, 4)
	var rt := clampi(GameState.selected_rcs_tier, 1, 4)
	var ct := clampi(GameState.selected_hms_tier, 0, 4)
	var tt := clampi(GameState.selected_targeting_tier, 0, 4)

	GameState.sync_attached_parts_from_garage(s)
	var sockets: Array = GameState.get_hardpoint_sockets_for_size(s)

	var track_info: Dictionary = GameState.get_active_track_info()
	if GameState.test_range_mode:
		_garage_header_label.text = "WEAPONS TEST RANGE   •   %s (%d Hardpoints)" % [GameState.SIZE_DISPLAY_NAMES[s], sockets.size()]
	else:
		_garage_header_label.text = "%s   •   %s (%d Hardpoints)" % [str(track_info["name"]), GameState.SIZE_DISPLAY_NAMES[s], sockets.size()]

	var stats: Dictionary = GameState.compute_custom_ship_stats(s, ht, et, rt, ct, GameState.selected_attached_parts, tt)
	if stats.is_empty():
		return

	_garage_slot_buttons[0].text = "HULL          [T%d] %s" % [ht, str(stats["hull_name"])]
	_garage_slot_buttons[1].text = "THRUSTER      [T%d] %s" % [et, str(stats["engine_name"])]
	_garage_slot_buttons[2].text = "RCS           [T%d] %s" % [rt, str(stats["rcs_name"])]
	if ct == 0:
		_garage_slot_buttons[3].text = "COOLANT       None (Uncooled)"
	else:
		_garage_slot_buttons[3].text = "COOLANT       [T%d] %s" % [ct, str(stats["hms_name"])]

	if tt == 0:
		_garage_slot_buttons[4].text = "TARGETING     None (Manual R-Stick)"
	else:
		var tc_part := GameState.get_targeting_part(tt)
		var tc_lbl := "%s (%s, %.0fkg)" % [
			tc_part.part_name,
			str(tc_part.get("accuracy_label")),
			tc_part.mass_kg
		] if tc_part != null else ("Tier %d" % tt)
		_garage_slot_buttons[4].text = "TARGETING     [T%d] %s" % [tt, tc_lbl]

	var af_on := bool(GameState.targeting_auto_fire)
	_garage_slot_buttons[5].text = "AUTO-FIRE     %s" % ("ON (Fires on Lock)" if af_on else "OFF (Hold LT to Fire)")

	for h in range(_garage_hardpoint_rows.size()):
		var row_ctrl := _garage_hardpoint_rows[h]
		if h < sockets.size():
			row_ctrl.visible = true
			var s_dict := sockets[h] as Dictionary
			var s_name := str(s_dict["socket"])
			var s_lbl := str(s_dict["label"])
			var opt_idx: int = GameState.get_garage_hardpoint_option(s_name)
			var opt_lbl: String = str(GameState.GARAGE_HARDPOINT_OPTIONS[opt_idx]["label"])
			var is_fixed := GameState.is_garage_option_fixed_weapon(opt_idx)
			var f_lbl := GameState.FIXED_MOUNT_FACING_LABELS[GameState.get_garage_hardpoint_facing(s_name)]
			if is_fixed:
				_garage_slot_buttons[6 + h].text = "%-11s [%s] %s" % [s_lbl, f_lbl, opt_lbl]
			else:
				_garage_slot_buttons[6 + h].text = "%-11s %s" % [s_lbl, opt_lbl]
			if h < _garage_facing_buttons.size():
				_garage_facing_buttons[h].visible = is_fixed
				_garage_facing_buttons[h].text = f_lbl
		else:
			row_ctrl.visible = false

	_wire_garage_focus_neighbors(sockets.size())

	if _garage_launch_btn != null:
		_garage_launch_btn.visible = not GameState.test_range_mode
	if _garage_test_range_btn != null:
		_garage_test_range_btn.text = "ENTER TEST RANGE" if GameState.test_range_mode else "TEST RANGE"

	_apply_league_badge(_garage_badge, stats)
	_apply_stat_bars(_garage_bars, stats, instant)

	var com_x: float = GameState.get_garage_com_offset_x_m(s)
	if ct == 0:
		_garage_note_label.text = "Uncooled build: Main Engine melts in %.1f s of Overburn (and Lasers overheat fast!)." % float(stats["engine_melt_time_s"])
		_garage_note_label.add_theme_color_override("font_color", Color(1.0, 0.58, 0.24, 0.95))
	elif absf(com_x) > 0.015:
		var heavy_side := "PORT" if com_x < 0.0 else "STARBOARD"
		var counter_side := "STARBOARD" if com_x < 0.0 else "PORT"
		_garage_note_label.text = "Asymmetric Load (CoM %.2f m %s) — burn will pull off-axis! Add Counter-Ballast on %s." % [absf(com_x), heavy_side, counter_side]
		_garage_note_label.add_theme_color_override("font_color", Color(1.0, 0.78, 0.28, 0.96))
	elif not GameState.selected_attached_parts.is_empty():
		var tc_hint := ("FCS T%d auto-aims turrets (Press A on Fixed guns to rotate FWD/REAR/PORT/STBD)." % tt) if tt > 0 else "LT/Space fires, R-Stick aims turrets (Press A on Fixed guns to rotate facing)."
		_garage_note_label.text = "Hardpoints balanced — %s" % tc_hint
		_garage_note_label.add_theme_color_override("font_color", Color(0.42, 1.0, 0.70, 0.92))
	else:
		_garage_note_label.text = "D-Pad Left/Right swaps parts, Targeting FCS & weapons — Press A on Fixed guns to rotate facing."
		_garage_note_label.add_theme_color_override("font_color", Color(0.70, 0.86, 0.98, 0.85))


func _on_garage_slot_activated(slot_idx: int) -> void:
	if slot_idx == 5:
		GameState.toggle_targeting_auto_fire()
		_refresh_garage_ui(false)
		return
	if slot_idx >= 6:
		var hp_idx := slot_idx - 6
		var sockets_fix: Array = GameState.get_hardpoint_sockets_for_size(GameState.selected_weight_class)
		if hp_idx >= 0 and hp_idx < sockets_fix.size():
			var s_name := str((sockets_fix[hp_idx] as Dictionary)["socket"])
			if GameState.is_garage_option_fixed_weapon(GameState.get_garage_hardpoint_option(s_name)):
				_cycle_garage_hardpoint_facing(hp_idx)
				return
	var sockets: Array = GameState.get_hardpoint_sockets_for_size(GameState.selected_weight_class)
	var last_idx := 5 + sockets.size()
	if slot_idx < last_idx and slot_idx + 1 < _garage_slot_buttons.size():
		_garage_slot_buttons[slot_idx + 1].grab_focus()
	elif GameState.test_range_mode and _garage_test_range_btn != null:
		_garage_test_range_btn.grab_focus()
	elif _garage_launch_btn != null:
		_garage_launch_btn.grab_focus()


func _launch_custom_garage_race() -> void:
	GameState.sync_attached_parts_from_garage(GameState.selected_weight_class)
	GameState.test_range_mode = false
	GameState.watch_ghost_mode = false
	GameState.launched_from_menu = true
	GameState.skip_title_screen = true
	get_tree().change_scene_to_file("res://level.tscn")


func _launch_weapons_test_range() -> void:
	GameState.sync_attached_parts_from_garage(GameState.selected_weight_class)
	GameState.test_range_mode = true
	GameState.watch_ghost_mode = false
	GameState.clear_challenge()
	GameState.launched_from_menu = true
	GameState.skip_title_screen = true
	get_tree().change_scene_to_file("res://level.tscn")


# ---------------------------------------------------------------------------
# Dedicated 6-Column Paged Track Leaderboards (D / C / B / A / S / X)
#   - Opened via Xbox Y / Triangle from Track Select
#   - 6 side-by-side League columns, 10 times per page (LB/RB pages active col)
#   - Xbox A: Race vs. Ghost -> Chassis -> Tier/Garage (any vehicle!)
#   - Xbox X: Race vs. Time  -> Chassis -> Tier/Garage (any vehicle!)
#   - Xbox Y: View Ghost     -> Immediate spectator replay
# ---------------------------------------------------------------------------
func _open_leaderboard_picker() -> void:
	GameState.selected_track_index = clampi(_focused_track_idx, 0, GameState.get_track_option_count() - 1)
	_lb_pages = [0, 0, 0, 0, 0, 0]
	_lb_sel_col = 0
	_lb_sel_row = 0
	# Auto-focus the first league column that has at least one recorded time
	for c in range(GameState.LEAGUE_ORDER.size()):
		var recs: Array[Dictionary] = GameState.get_top_records_for_league(
			GameState.selected_track_index, GameState.LEAGUE_ORDER[c]
		)
		if not recs.is_empty():
			_lb_sel_col = c
			break
	_show_screen(Screen.LEADERBOARD)


func _refresh_leaderboard_screen() -> void:
	var track_info: Dictionary = GameState.get_active_track_info()
	_leaderboard_header_label.text = "%s  —  LEADERBOARDS" % str(track_info["name"]).to_upper()

	_lb_col_entries.clear()
	for c in range(GameState.LEAGUE_ORDER.size()):
		var lg: String = GameState.LEAGUE_ORDER[c]
		var recs: Array[Dictionary] = GameState.get_top_records_for_league(GameState.selected_track_index, lg)
		_lb_col_entries.append(recs)
		var max_page := maxi((recs.size() - 1) / LB_PAGE_SIZE, 0) if not recs.is_empty() else 0
		_lb_pages[c] = clampi(_lb_pages[c], 0, max_page)
		_refresh_lb_column(c)

	_wire_lb_focus_neighbors()
	_lb_sel_col = clampi(_lb_sel_col, 0, GameState.LEAGUE_ORDER.size() - 1)
	var active_count := _lb_page_item_count(_lb_sel_col)
	_lb_sel_row = clampi(_lb_sel_row, 0, maxi(active_count - 1, 0))
	var cell: Button = (_lb_cells[_lb_sel_col] as Array)[_lb_sel_row] as Button
	cell.grab_focus()
	_select_lb_cell(_lb_sel_col, _lb_sel_row)


func _lb_page_item_count(col: int) -> int:
	if col < 0 or col >= _lb_col_entries.size():
		return 0
	var recs: Array = _lb_col_entries[col]
	var start_idx: int = _lb_pages[col] * LB_PAGE_SIZE
	return clampi(recs.size() - start_idx, 0, LB_PAGE_SIZE)


func _refresh_lb_column(col: int) -> void:
	var lg: String = GameState.LEAGUE_ORDER[col]
	var lg_col: Color = GameState.get_league_color(lg)
	var recs: Array = _lb_col_entries[col]
	var total_pages := maxi((recs.size() + LB_PAGE_SIZE - 1) / LB_PAGE_SIZE, 1)
	var cur_page: int = _lb_pages[col]
	var hdr: Label = _lb_col_headers[col]
	if total_pages > 1:
		hdr.text = "%s LEAGUE  (%d/%d)" % [lg, cur_page + 1, total_pages]
	else:
		hdr.text = "%s LEAGUE" % lg
	hdr.add_theme_color_override("font_color", lg_col)

	var start_idx := cur_page * LB_PAGE_SIZE
	var cells: Array = _lb_cells[col]
	for r in range(LB_PAGE_SIZE):
		var btn: Button = cells[r] as Button
		var global_idx := start_idx + r
		if global_idx < recs.size():
			var rec: Dictionary = recs[global_idx]
			var t_str := GameState.format_time_ms(float(rec["time"]))
			var code := str(rec.get("build_code", "----"))
			btn.text = "#%-2d %s %s" % [global_idx + 1, t_str, code]
			btn.disabled = false
			btn.focus_mode = Control.FOCUS_ALL
			btn.modulate = Color(1.0, 1.0, 1.0, 1.0)
		elif r == 0:
			# Row 0 stays focusable on empty columns so Left/Right sweeps cleanly across all 6 leagues
			btn.text = "— No Times —"
			btn.disabled = false
			btn.focus_mode = Control.FOCUS_ALL
			btn.modulate = Color(0.65, 0.72, 0.80, 0.72)
		else:
			btn.text = ""
			btn.disabled = true
			btn.focus_mode = Control.FOCUS_NONE
			btn.modulate = Color(0.50, 0.56, 0.64, 0.28)


func _wire_lb_focus_neighbors() -> void:
	var num_cols := GameState.LEAGUE_ORDER.size()
	for c in range(num_cols):
		var count_c := maxi(_lb_page_item_count(c), 1)
		var cells_c: Array = _lb_cells[c]
		for r in range(count_c):
			var btn: Button = cells_c[r] as Button
			btn.focus_neighbor_top = (cells_c[maxi(r - 1, 0)] as Button).get_path()
			btn.focus_neighbor_bottom = (cells_c[mini(r + 1, count_c - 1)] as Button).get_path()
			if c > 0:
				var prev_max := maxi(_lb_page_item_count(c - 1), 1) - 1
				btn.focus_neighbor_left = ((_lb_cells[c - 1] as Array)[mini(r, prev_max)] as Button).get_path()
			else:
				btn.focus_neighbor_left = btn.get_path()
			if c < num_cols - 1:
				var next_max := maxi(_lb_page_item_count(c + 1), 1) - 1
				btn.focus_neighbor_right = ((_lb_cells[c + 1] as Array)[mini(r, next_max)] as Button).get_path()
			else:
				btn.focus_neighbor_right = btn.get_path()


func _on_lb_cell_gui_input(event: InputEvent, col: int, row: int) -> void:
	if event is InputEventMouseButton:
		var mb := event as InputEventMouseButton
		if mb.pressed and mb.button_index == MOUSE_BUTTON_LEFT:
			var cell: Button = (_lb_cells[col] as Array)[row] as Button
			if cell.focus_mode != Control.FOCUS_NONE:
				cell.grab_focus()
				_select_lb_cell(col, row)
				if mb.double_click:
					_on_leaderboard_race_ghost()


func _select_lb_cell(col: int, row: int) -> void:
	_lb_sel_col = clampi(col, 0, GameState.LEAGUE_ORDER.size() - 1)
	_lb_sel_row = clampi(row, 0, LB_PAGE_SIZE - 1)
	_refresh_lb_controls()


func _get_selected_lb_record() -> Dictionary:
	if _lb_sel_col < 0 or _lb_sel_col >= _lb_col_entries.size():
		return {}
	var recs: Array = _lb_col_entries[_lb_sel_col]
	var idx: int = _lb_pages[_lb_sel_col] * LB_PAGE_SIZE + _lb_sel_row
	if idx >= 0 and idx < recs.size():
		return recs[idx] as Dictionary
	return {}


func _lb_can_prev_page() -> bool:
	if _lb_sel_col < 0 or _lb_sel_col >= _lb_pages.size():
		return false
	return _lb_pages[_lb_sel_col] > 0


func _lb_can_next_page() -> bool:
	if _lb_sel_col < 0 or _lb_sel_col >= _lb_col_entries.size():
		return false
	var recs: Array = _lb_col_entries[_lb_sel_col]
	return (_lb_pages[_lb_sel_col] + 1) * LB_PAGE_SIZE < recs.size()


func _step_lb_page(delta_page: int) -> void:
	if _lb_sel_col < 0 or _lb_sel_col >= _lb_col_entries.size():
		return
	var recs: Array = _lb_col_entries[_lb_sel_col]
	var max_page := maxi((recs.size() - 1) / LB_PAGE_SIZE, 0) if not recs.is_empty() else 0
	var new_page := clampi(_lb_pages[_lb_sel_col] + delta_page, 0, max_page)
	if new_page == _lb_pages[_lb_sel_col]:
		return
	_lb_pages[_lb_sel_col] = new_page
	_refresh_lb_column(_lb_sel_col)
	_wire_lb_focus_neighbors()
	var cnt := _lb_page_item_count(_lb_sel_col)
	_lb_sel_row = clampi(_lb_sel_row, 0, maxi(cnt - 1, 0))
	var cell: Button = (_lb_cells[_lb_sel_col] as Array)[_lb_sel_row] as Button
	cell.grab_focus()
	_select_lb_cell(_lb_sel_col, _lb_sel_row)


func _refresh_lb_controls() -> void:
	var lg: String = GameState.LEAGUE_ORDER[_lb_sel_col]
	var rec := _get_selected_lb_record()
	var has_rec := not rec.is_empty()
	var has_ghost := has_rec and not str(rec.get("ghost_file", "")).is_empty()

	_leaderboard_btn_race_ghost.disabled = not has_ghost
	_leaderboard_btn_race_time.disabled = not has_rec
	_leaderboard_btn_watch_ghost.disabled = not has_ghost

	var can_prev := _lb_can_prev_page()
	var can_next := _lb_can_next_page()
	_leaderboard_btn_prev_page.visible = can_prev
	_leaderboard_btn_prev_page.disabled = not can_prev
	_leaderboard_btn_next_page.visible = can_next
	_leaderboard_btn_next_page.disabled = not can_next

	if has_rec:
		var rank_num: int = _lb_pages[_lb_sel_col] * LB_PAGE_SIZE + _lb_sel_row + 1
		var g_note := "Ghost Ready" if has_ghost else "No Ghost"
		_leaderboard_status_label.text = "%s LEAGUE  #%d   —   %s   |   %s [%s]   %s %d   |   %s" % [
			lg,
			rank_num,
			GameState.format_time_ms(float(rec["time"])),
			str(rec.get("ship_class", "")),
			str(rec.get("build_code", "----")),
			str(rec.get("league", lg)),
			int(rec.get("pi", 100)),
			g_note,
		]
		_leaderboard_status_label.add_theme_color_override("font_color", GameState.get_league_color(lg).lightened(0.25))
	else:
		_leaderboard_status_label.text = "%s LEAGUE  —  No compatible times recorded on this track yet." % lg
		_leaderboard_status_label.add_theme_color_override("font_color", Color(0.68, 0.78, 0.88, 0.85))

	# Dynamic edge/footer hints: strictly hide LB / RB whenever no previous/next page exists!
	var parts := PackedStringArray(["D-Pad / Stick: Select Time"])
	if has_ghost:
		parts.append("A: Race vs. Ghost")
	if has_rec:
		parts.append("X: Race vs. Time")
	if has_ghost:
		parts.append("Y: View Ghost")
	if can_prev:
		parts.append("LB: Prev %d" % LB_PAGE_SIZE)
	if can_next:
		parts.append("RB: Next %d" % LB_PAGE_SIZE)
	parts.append("B: Back")
	_footer_label.text = "   |   ".join(parts)


func _on_leaderboard_race_ghost() -> void:
	var rec := _get_selected_lb_record()
	if rec.is_empty() or str(rec.get("ghost_file", "")).is_empty():
		return
	GameState.set_challenge_race_ghost(rec)
	_show_screen(Screen.WEIGHT)


func _on_leaderboard_race_time() -> void:
	var rec := _get_selected_lb_record()
	if rec.is_empty():
		return
	GameState.set_challenge_race_time(rec)
	_show_screen(Screen.WEIGHT)


func _on_leaderboard_watch_ghost() -> void:
	var rec := _get_selected_lb_record()
	if rec.is_empty() or str(rec.get("ghost_file", "")).is_empty():
		return
	GameState.set_challenge_watch_ghost(rec)
	GameState.launched_from_menu = true
	GameState.skip_title_screen = true
	get_tree().change_scene_to_file("res://level.tscn")


# ---------------------------------------------------------------------------
# Shared Forza Badge, Stat Bars & Per-League Record Helpers
# ---------------------------------------------------------------------------
func _apply_league_badge(badge: Dictionary, stats: Dictionary) -> void:
	var league: String = str(stats["league"])
	var pi: int = int(stats["pi"])
	var col: Color = stats["league_color"] as Color
	var code: String = str(stats["build_code"])

	var box_panel: PanelContainer = badge["letter_panel"]
	var sb := StyleBoxFlat.new()
	sb.bg_color = col
	sb.corner_radius_top_left = 6
	sb.corner_radius_top_right = 6
	sb.corner_radius_bottom_right = 6
	sb.corner_radius_bottom_left = 6
	sb.content_margin_left = 14.0
	sb.content_margin_right = 14.0
	sb.content_margin_top = 4.0
	sb.content_margin_bottom = 4.0
	box_panel.add_theme_stylebox_override("panel", sb)

	var letter_lbl: Label = badge["letter_label"]
	letter_lbl.text = league

	var pi_lbl: Label = badge["pi_label"]
	pi_lbl.text = "%d" % pi
	pi_lbl.add_theme_color_override("font_color", col.lightened(0.25))

	var title_lbl: Label = badge["title_label"]
	title_lbl.text = "UNLIMITED CLASS" if league == "X" else "%s LEAGUE" % league

	var code_lbl: Label = badge["code_label"]
	code_lbl.text = "BUILD %s" % code


func _format_hard_stats_text(stats: Dictionary) -> String:
	var hms_tier := int(stats.get("hms_tier", 1))
	var thermal_block := ""
	if hms_tier <= 0:
		thermal_block = (
			"THERMAL:    NONE (Uncooled — 0 kW Rad / 0 kW Xfer)\n"
			+ "OVERBURN:   %.0f kW   |   MELT TIME: %.2f s"
		) % [float(stats["overburn_heat_kw"]), float(stats["engine_melt_time_s"])]
	else:
		thermal_block = (
			"THERMAL:    %.0f kW OB  |  %.1f kW Rad  |  %.0f kW Xfer\n"
			+ "HEAT BUS:   %.0f kJ Capacity"
		) % [
			float(stats["overburn_heat_kw"]),
			float(stats["max_cool_kw"]),
			float(stats["transfer_rate_kw"]),
			float(stats["heat_cap_kj"]),
		]

	return (
		"MASS:       %.1f kg Wet  /  %.1f kg Dry\n"
		+ "FUEL:       %.0f kg  (%.1f s Full Burn @ %.0f s Isp)\n"
		+ "THRUST:     %.2f kN   |   OB: %.2f kN\n"
		+ "ACCEL:      %.2f → %.2f G   |   OB: %.2f → %.2f G  (Wet→Dry)\n"
		+ "ATTITUDE:   %.1f rad/s²  |  %.2f kN·m  |  180°: %.2f s\n"
		+ "DURABILITY: %.2f× Hull  (Shear %.0f G / Axial %.0f G)\n"
		+ "%s"
	) % [
		float(stats["wet_mass"]),
		float(stats["dry_mass"]),
		float(stats["fuel_cap"]),
		float(stats["burn_time_s"]),
		float(stats["isp"]),
		float(stats["max_thrust_kn"]),
		float(stats["overburn_thrust_kn"]),
		float(stats["accel_wet_g"]),
		float(stats["accel_dry_g"]),
		float(stats["overburn_accel_wet_g"]),
		float(stats["overburn_accel_dry_g"]),
		float(stats["turn_wet_rad_s2"]),
		float(stats["rcs_torque_nm"]) / 1000.0,
		float(stats["flip_180_s"]),
		float(stats["hull_strength_mult"]),
		float(stats["truss_shear_g"]),
		float(stats["truss_axial_g"]),
		thermal_block,
	]


func _apply_stat_bars(bars: Dictionary, stats: Dictionary, instant: bool) -> void:
	if bars.has("accel"):
		bars["accel"].set_value(float(stats["accel_bar"]), instant)
	if bars.has("turn"):
		bars["turn"].set_value(float(stats["turn_bar"]), instant)
	if bars.has("thermal"):
		bars["thermal"].set_value(float(stats["thermal_bar"]), instant)
	if bars.has("durability"):
		bars["durability"].set_value(float(stats["durability_bar"]), instant)
	if bars.has("hard_label"):
		(bars["hard_label"] as Label).text = _format_hard_stats_text(stats)
	if bars.has("bars_box"):
		(bars["bars_box"] as Control).visible = not _show_hard_stats
	if bars.has("hard_panel"):
		(bars["hard_panel"] as Control).visible = _show_hard_stats
	if bars.has("toggle_btn"):
		(bars["toggle_btn"] as Button).text = "[X] Show Stat Bars" if _show_hard_stats else "[X] Show Hard Stats"


# ---------------------------------------------------------------------------
# UI Construction Helpers
# ---------------------------------------------------------------------------
func _make_panel_style(border_col: Color = Color(0.25, 0.75, 1.0, 0.45)) -> StyleBoxFlat:
	var sb := StyleBoxFlat.new()
	sb.bg_color = Color(0.04, 0.06, 0.10, 0.84)
	sb.border_width_left = 1
	sb.border_width_top = 1
	sb.border_width_right = 1
	sb.border_width_bottom = 1
	sb.border_color = border_col
	sb.corner_radius_top_left = 8
	sb.corner_radius_top_right = 8
	sb.corner_radius_bottom_right = 8
	sb.corner_radius_bottom_left = 8
	sb.content_margin_left = 24.0
	sb.content_margin_top = 20.0
	sb.content_margin_right = 24.0
	sb.content_margin_bottom = 20.0
	return sb


func _make_menu_button(text: String, min_size: Vector2 = Vector2(280.0, 48.0)) -> Button:
	var btn := Button.new()
	btn.text = text
	btn.custom_minimum_size = min_size
	btn.add_theme_font_size_override("font_size", 20)
	return btn


func _create_league_badge_widget(parent: Node) -> Dictionary:
	var container := PanelContainer.new()
	var panel_sb := _make_panel_style(Color(0.30, 0.62, 0.90, 0.50))
	panel_sb.content_margin_left = 14.0
	panel_sb.content_margin_right = 14.0
	panel_sb.content_margin_top = 10.0
	panel_sb.content_margin_bottom = 10.0
	container.add_theme_stylebox_override("panel", panel_sb)
	parent.add_child(container)

	var hbox := HBoxContainer.new()
	hbox.alignment = BoxContainer.ALIGNMENT_BEGIN
	hbox.add_theme_constant_override("separation", 16)
	container.add_child(hbox)

	var letter_panel := PanelContainer.new()
	letter_panel.custom_minimum_size = Vector2(56.0, 52.0)
	hbox.add_child(letter_panel)

	var letter_label := Label.new()
	letter_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	letter_label.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	letter_label.add_theme_font_size_override("font_size", 32)
	letter_label.add_theme_color_override("font_color", Color(0.04, 0.06, 0.10, 1.0))
	letter_label.text = "D"
	letter_panel.add_child(letter_label)

	var pi_label := Label.new()
	pi_label.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	pi_label.add_theme_font_size_override("font_size", 34)
	pi_label.text = "100"
	hbox.add_child(pi_label)

	var meta_v := VBoxContainer.new()
	meta_v.alignment = BoxContainer.ALIGNMENT_CENTER
	meta_v.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	meta_v.add_theme_constant_override("separation", 2)
	hbox.add_child(meta_v)

	var title_label := Label.new()
	title_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	title_label.add_theme_font_size_override("font_size", 18)
	title_label.add_theme_color_override("font_color", Color(0.92, 0.97, 1.0, 0.96))
	title_label.text = "D LEAGUE"
	meta_v.add_child(title_label)

	var code_label := Label.new()
	code_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	code_label.add_theme_font_size_override("font_size", 13)
	code_label.add_theme_color_override("font_color", Color(0.62, 0.78, 0.92, 0.85))
	code_label.text = "BUILD S-1111"
	meta_v.add_child(code_label)

	return {
		"root": container,
		"letter_panel": letter_panel,
		"letter_label": letter_label,
		"pi_label": pi_label,
		"title_label": title_label,
		"code_label": code_label,
	}


func _create_stat_bars_block(parent: Node) -> Dictionary:
	var outer := VBoxContainer.new()
	outer.add_theme_constant_override("separation", 8)
	parent.add_child(outer)

	var bars_box := VBoxContainer.new()
	bars_box.add_theme_constant_override("separation", 10)
	outer.add_child(bars_box)

	var specs := [
		{"key": "accel", "label": "ACCEL", "color": Color(0.24, 0.80, 1.00, 1.0)},
		{"key": "turn", "label": "TURN", "color": Color(0.28, 0.94, 0.62, 1.0)},
		{"key": "thermal", "label": "THERMAL", "color": Color(1.00, 0.58, 0.18, 1.0)},
		{"key": "durability", "label": "DURABILITY", "color": Color(0.72, 0.62, 1.00, 1.0)},
	]

	var result := {"bars_box": bars_box}
	for spec in specs:
		var bar := Control.new()
		bar.set_script(StatBarScript)
		bar.stat_label = str(spec["label"])
		bar.bar_color = spec["color"] as Color
		bar.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		bars_box.add_child(bar)
		result[str(spec["key"])] = bar

	var hard_panel := PanelContainer.new()
	var hard_sb := _make_panel_style(Color(0.26, 0.50, 0.72, 0.55))
	hard_sb.bg_color = Color(0.03, 0.05, 0.09, 0.90)
	hard_sb.content_margin_left = 14.0
	hard_sb.content_margin_right = 14.0
	hard_sb.content_margin_top = 10.0
	hard_sb.content_margin_bottom = 10.0
	hard_panel.add_theme_stylebox_override("panel", hard_sb)
	hard_panel.visible = false
	outer.add_child(hard_panel)

	var hard_label := Label.new()
	hard_label.add_theme_font_size_override("font_size", 14)
	hard_label.add_theme_color_override("font_color", Color(0.88, 0.96, 1.0, 0.96))
	hard_panel.add_child(hard_label)

	var toggle_row := HBoxContainer.new()
	toggle_row.alignment = BoxContainer.ALIGNMENT_END
	outer.add_child(toggle_row)

	var toggle_btn := Button.new()
	toggle_btn.text = "[X] Show Hard Stats"
	toggle_btn.focus_mode = Control.FOCUS_NONE
	toggle_btn.custom_minimum_size = Vector2(180.0, 30.0)
	toggle_btn.add_theme_font_size_override("font_size", 13)
	toggle_btn.pressed.connect(_toggle_stats_view)
	toggle_row.add_child(toggle_btn)

	result["hard_panel"] = hard_panel
	result["hard_label"] = hard_label
	result["toggle_btn"] = toggle_btn
	return result


func _make_challenge_banner(parent: Node) -> Label:
	var lbl := Label.new()
	lbl.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	lbl.add_theme_font_size_override("font_size", 15)
	lbl.visible = false
	parent.add_child(lbl)
	return lbl


func _make_lb_cell_style(border_col: Color, bg_col: Color) -> StyleBoxFlat:
	var sb := StyleBoxFlat.new()
	sb.bg_color = bg_col
	sb.border_width_left = 1
	sb.border_width_top = 1
	sb.border_width_right = 1
	sb.border_width_bottom = 1
	sb.border_color = border_col
	sb.corner_radius_top_left = 4
	sb.corner_radius_top_right = 4
	sb.corner_radius_bottom_right = 4
	sb.corner_radius_bottom_left = 4
	sb.content_margin_left = 6.0
	sb.content_margin_right = 6.0
	sb.content_margin_top = 2.0
	sb.content_margin_bottom = 2.0
	return sb


func _build_ui() -> void:
	# Background Milky Way + subtle dark scrim so menu text pops crisply
	var bg := TextureRect.new()
	bg.set_anchors_preset(Control.PRESET_FULL_RECT)
	bg.texture = load("res://resources/milky_way/milky-way-3.jpg") as Texture2D
	bg.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	bg.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_COVERED
	bg.modulate = Color(0.55, 0.62, 0.75, 1.0)
	add_child(bg)

	var scrim := ColorRect.new()
	scrim.set_anchors_preset(Control.PRESET_FULL_RECT)
	scrim.color = Color(0.02, 0.04, 0.08, 0.45)
	add_child(scrim)

	# --- 1. TITLE SCREEN ---
	_title_box = VBoxContainer.new()
	_title_box.set_anchors_preset(Control.PRESET_CENTER)
	_title_box.offset_left = -420.0
	_title_box.offset_right = 420.0
	_title_box.offset_top = -140.0
	_title_box.offset_bottom = 140.0
	_title_box.alignment = BoxContainer.ALIGNMENT_CENTER
	_title_box.add_theme_constant_override("separation", 24)
	add_child(_title_box)

	var title_lbl := Label.new()
	title_lbl.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	title_lbl.add_theme_font_size_override("font_size", 78)
	title_lbl.add_theme_color_override("font_color", Color(0.86, 0.96, 1.0, 1.0))
	title_lbl.add_theme_color_override("font_outline_color", Color(0.05, 0.35, 0.70, 0.9))
	title_lbl.add_theme_constant_override("outline_size", 8)
	title_lbl.text = "SPAAAAAAAAAACE"
	_title_box.add_child(title_lbl)

	var sub_lbl := Label.new()
	sub_lbl.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	sub_lbl.add_theme_font_size_override("font_size", 22)
	sub_lbl.add_theme_color_override("font_color", Color(0.58, 0.85, 1.0, 0.92))
	sub_lbl.text = "Zero-G Newtonian Orbital Racing"
	_title_box.add_child(sub_lbl)

	_press_start_label = Label.new()
	_press_start_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_press_start_label.add_theme_font_size_override("font_size", 30)
	_press_start_label.add_theme_color_override("font_color", Color(0.35, 1.0, 0.72, 1.0))
	_press_start_label.text = "PRESS START"
	_title_box.add_child(_press_start_label)

	# --- 2. MODE SELECT (Standard Quick-Pick vs Custom Build-a-Drone Garage) ---
	_mode_box = PanelContainer.new()
	_mode_box.set_anchors_preset(Control.PRESET_CENTER)
	_mode_box.offset_left = -270.0
	_mode_box.offset_right = 270.0
	_mode_box.offset_top = -375.0
	_mode_box.offset_bottom = 375.0
	_mode_box.add_theme_stylebox_override("panel", _make_panel_style())
	add_child(_mode_box)

	var mode_v := VBoxContainer.new()
	mode_v.alignment = BoxContainer.ALIGNMENT_CENTER
	mode_v.add_theme_constant_override("separation", 8)
	_mode_box.add_child(mode_v)

	var mode_title := Label.new()
	mode_title.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	mode_title.add_theme_font_size_override("font_size", 30)
	mode_title.add_theme_color_override("font_color", Color(0.86, 0.96, 1.0, 1.0))
	mode_title.text = "SELECT MODE"
	mode_v.add_child(mode_title)

	_btn_quick_race = _make_menu_button("Quick Race (Standard Drones)", Vector2(410.0, 48.0))
	_btn_quick_race.pressed.connect(func() -> void:
		GameState.custom_build_mode = false
		GameState.test_range_mode = false
		_show_screen(Screen.TRACK)
	)
	mode_v.add_child(_btn_quick_race)

	_btn_custom_garage = _make_menu_button("Custom Garage (Build-a-Drone)", Vector2(410.0, 48.0))
	_btn_custom_garage.pressed.connect(func() -> void:
		GameState.custom_build_mode = true
		GameState.test_range_mode = false
		_show_screen(Screen.TRACK)
	)
	mode_v.add_child(_btn_custom_garage)

	_btn_test_range = _make_menu_button("Weapons Test Range (Free Roam)", Vector2(410.0, 46.0))
	_btn_test_range.add_theme_color_override("font_color", Color(1.0, 0.72, 0.34, 1.0))
	_btn_test_range.pressed.connect(func() -> void:
		GameState.custom_build_mode = true
		GameState.test_range_mode = true
		GameState.clear_challenge()
		_show_screen(Screen.WEIGHT)
	)
	mode_v.add_child(_btn_test_range)

	_btn_control_style = _make_menu_button("Control Style: Point", Vector2(410.0, 48.0))
	_btn_control_style.pressed.connect(func() -> void:
		GameState.cycle_control_style()
		_refresh_control_style_ui()
	)
	mode_v.add_child(_btn_control_style)

	_control_style_desc_label = Label.new()
	_control_style_desc_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_control_style_desc_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_control_style_desc_label.custom_minimum_size = Vector2(410.0, 38.0)
	_control_style_desc_label.add_theme_font_size_override("font_size", 14)
	_control_style_desc_label.add_theme_color_override("font_color", Color(0.66, 0.86, 1.0, 0.92))
	mode_v.add_child(_control_style_desc_label)

	_btn_telemetry_toggle = _make_menu_button("Show Telemetry: OFF", Vector2(410.0, 46.0))
	_btn_telemetry_toggle.pressed.connect(func() -> void:
		GameState.toggle_telemetry()
		_refresh_telemetry_button()
	)
	mode_v.add_child(_btn_telemetry_toggle)

	_btn_ai_rival_toggle = _make_menu_button("AI Rivals (Live): OFF", Vector2(410.0, 44.0))
	_btn_ai_rival_toggle.pressed.connect(func() -> void:
		GameState.cycle_ai_rival_count()
		_refresh_ai_rival_button()
	)
	mode_v.add_child(_btn_ai_rival_toggle)

	_btn_spectate_ai_toggle = _make_menu_button("Spectate AI Race: OFF", Vector2(410.0, 42.0))
	_btn_spectate_ai_toggle.pressed.connect(func() -> void:
		GameState.toggle_spectate_ai_mode()
		_refresh_ai_rival_button()
	)
	mode_v.add_child(_btn_spectate_ai_toggle)

	_btn_backup_stocks_toggle = _make_menu_button("Backup Stocks: 3", Vector2(410.0, 42.0))
	_btn_backup_stocks_toggle.pressed.connect(func() -> void:
		GameState.cycle_backup_drones()
		_refresh_ai_rival_button()
	)
	mode_v.add_child(_btn_backup_stocks_toggle)

	_btn_quit = _make_menu_button("Quit", Vector2(410.0, 42.0))
	_btn_quit.pressed.connect(func() -> void: get_tree().quit())
	mode_v.add_child(_btn_quit)

	# --- 3. TRACK SELECT ---
	_track_box = PanelContainer.new()
	_track_box.set_anchors_preset(Control.PRESET_CENTER)
	_track_box.offset_left = -520.0
	_track_box.offset_right = 520.0
	_track_box.offset_top = -290.0
	_track_box.offset_bottom = 290.0
	_track_box.add_theme_stylebox_override("panel", _make_panel_style())
	add_child(_track_box)

	var track_outer := VBoxContainer.new()
	track_outer.add_theme_constant_override("separation", 16)
	_track_box.add_child(track_outer)

	var track_hdr := Label.new()
	track_hdr.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	track_hdr.add_theme_font_size_override("font_size", 30)
	track_hdr.text = "SELECT TRACK"
	track_outer.add_child(track_hdr)

	var track_cols := HBoxContainer.new()
	track_cols.size_flags_vertical = Control.SIZE_EXPAND_FILL
	track_cols.add_theme_constant_override("separation", 24)
	track_outer.add_child(track_cols)

	var track_list := VBoxContainer.new()
	track_list.custom_minimum_size = Vector2(330.0, 0.0)
	track_list.add_theme_constant_override("separation", 10)
	track_cols.add_child(track_list)

	_track_buttons.clear()
	for i in range(GameState.get_track_option_count()):
		var info := GameState.get_track_info(i)
		var btn_label := "%d. %s" % [i + 1, str(info["name"])]
		var btn := _make_menu_button(btn_label, Vector2(320.0, 52.0))
		btn.alignment = HORIZONTAL_ALIGNMENT_LEFT
		btn.focus_entered.connect(_refresh_track_preview.bind(i))
		btn.mouse_entered.connect(_refresh_track_preview.bind(i))
		btn.pressed.connect(_on_track_selected.bind(i))
		track_list.add_child(btn)
		_track_buttons.append(btn)

	var track_right := VBoxContainer.new()
	track_right.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	track_right.size_flags_vertical = Control.SIZE_EXPAND_FILL
	track_right.add_theme_constant_override("separation", 10)
	track_cols.add_child(track_right)

	_track_name_label = Label.new()
	_track_name_label.add_theme_font_size_override("font_size", 26)
	_track_name_label.add_theme_color_override("font_color", Color(0.85, 0.96, 1.0, 1.0))
	track_right.add_child(_track_name_label)

	_track_meta_label = Label.new()
	_track_meta_label.add_theme_font_size_override("font_size", 15)
	_track_meta_label.add_theme_color_override("font_color", Color(0.50, 0.85, 1.0, 0.95))
	track_right.add_child(_track_meta_label)

	var preview_script := load("res://track_preview.gd") as Script
	_track_preview = Control.new()
	_track_preview.name = "TrackPreview"
	_track_preview.set_script(preview_script)
	_track_preview.custom_minimum_size = Vector2(400.0, 290.0)
	_track_preview.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_track_preview.size_flags_vertical = Control.SIZE_EXPAND_FILL
	track_right.add_child(_track_preview)

	_track_blurb_label = Label.new()
	_track_blurb_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_track_blurb_label.add_theme_font_size_override("font_size", 15)
	_track_blurb_label.add_theme_color_override("font_color", Color(0.80, 0.90, 0.98, 0.92))
	track_right.add_child(_track_blurb_label)

	var track_btn_row := HBoxContainer.new()
	track_btn_row.add_theme_constant_override("separation", 12)
	track_right.add_child(track_btn_row)

	_btn_track_leaderboards = _make_menu_button("Leaderboards  [Y / L]", Vector2(240.0, 42.0))
	_btn_track_leaderboards.focus_mode = Control.FOCUS_NONE
	_btn_track_leaderboards.add_theme_font_size_override("font_size", 16)
	_btn_track_leaderboards.add_theme_color_override("font_color", Color(0.45, 0.92, 1.0, 1.0))
	_btn_track_leaderboards.pressed.connect(_open_leaderboard_picker)
	track_btn_row.add_child(_btn_track_leaderboards)

	_btn_reroll = _make_menu_button("Re-roll Random Track  [X / R]", Vector2(260.0, 42.0))
	_btn_reroll.focus_mode = Control.FOCUS_NONE
	_btn_reroll.add_theme_font_size_override("font_size", 16)
	_btn_reroll.pressed.connect(_on_reroll_pressed)
	_btn_reroll.visible = false
	track_btn_row.add_child(_btn_reroll)

	# --- 4. CHASSIS / WEIGHT CLASS SELECT (Visual Bars, 3 Chassis Options) ---
	_weight_box = PanelContainer.new()
	_weight_box.set_anchors_preset(Control.PRESET_CENTER)
	_weight_box.offset_left = -480.0
	_weight_box.offset_right = 480.0
	_weight_box.offset_top = -245.0
	_weight_box.offset_bottom = 245.0
	_weight_box.add_theme_stylebox_override("panel", _make_panel_style())
	add_child(_weight_box)

	var w_outer := VBoxContainer.new()
	w_outer.add_theme_constant_override("separation", 14)
	_weight_box.add_child(w_outer)

	_weight_hdr_label = Label.new()
	_weight_hdr_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_weight_hdr_label.add_theme_font_size_override("font_size", 30)
	_weight_hdr_label.text = "SELECT CHASSIS"
	w_outer.add_child(_weight_hdr_label)

	_weight_challenge_banner = _make_challenge_banner(w_outer)

	var w_cols := HBoxContainer.new()
	w_cols.size_flags_vertical = Control.SIZE_EXPAND_FILL
	w_cols.add_theme_constant_override("separation", 28)
	w_outer.add_child(w_cols)

	var w_list := VBoxContainer.new()
	w_list.custom_minimum_size = Vector2(300.0, 0.0)
	w_list.alignment = BoxContainer.ALIGNMENT_CENTER
	w_list.add_theme_constant_override("separation", 14)
	w_cols.add_child(w_list)

	_weight_buttons.clear()
	for i in range(3):
		var btn := _make_menu_button(GameState.SIZE_DISPLAY_NAMES[i], Vector2(290.0, 62.0))
		btn.focus_entered.connect(_refresh_weight_details.bind(i, false))
		btn.mouse_entered.connect(_refresh_weight_details.bind(i, false))
		btn.pressed.connect(_on_weight_selected.bind(i))
		w_list.add_child(btn)
		_weight_buttons.append(btn)

	var w_right := VBoxContainer.new()
	w_right.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	w_right.alignment = BoxContainer.ALIGNMENT_CENTER
	w_right.add_theme_constant_override("separation", 16)
	w_cols.add_child(w_right)

	_weight_title_label = Label.new()
	_weight_title_label.add_theme_font_size_override("font_size", 26)
	_weight_title_label.add_theme_color_override("font_color", Color(0.85, 0.96, 1.0, 1.0))
	w_right.add_child(_weight_title_label)

	_weight_blurb_label = Label.new()
	_weight_blurb_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_weight_blurb_label.add_theme_font_size_override("font_size", 16)
	_weight_blurb_label.add_theme_color_override("font_color", Color(0.75, 0.90, 1.0, 0.95))
	w_right.add_child(_weight_blurb_label)

	_weight_bars = _create_stat_bars_block(w_right)

	# --- 5. STANDARD TECH TIER SELECT (Quick-Pick T1-T4 w/ Forza Badge & 4 Bars) ---
	_tier_box = PanelContainer.new()
	_tier_box.set_anchors_preset(Control.PRESET_CENTER)
	_tier_box.offset_left = -490.0
	_tier_box.offset_right = 490.0
	_tier_box.offset_top = -275.0
	_tier_box.offset_bottom = 275.0
	_tier_box.add_theme_stylebox_override("panel", _make_panel_style())
	add_child(_tier_box)

	var t_outer := VBoxContainer.new()
	t_outer.add_theme_constant_override("separation", 12)
	_tier_box.add_child(t_outer)

	var t_hdr := Label.new()
	t_hdr.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	t_hdr.add_theme_font_size_override("font_size", 30)
	t_hdr.text = "STANDARD DRONE — SELECT TIER"
	t_outer.add_child(t_hdr)

	_tier_header_label = Label.new()
	_tier_header_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_tier_header_label.add_theme_font_size_override("font_size", 16)
	_tier_header_label.add_theme_color_override("font_color", Color(0.55, 0.85, 1.0, 0.95))
	t_outer.add_child(_tier_header_label)

	_tier_challenge_banner = _make_challenge_banner(t_outer)

	var t_cols := HBoxContainer.new()
	t_cols.size_flags_vertical = Control.SIZE_EXPAND_FILL
	t_cols.add_theme_constant_override("separation", 24)
	t_outer.add_child(t_cols)

	var t_list := VBoxContainer.new()
	t_list.custom_minimum_size = Vector2(360.0, 0.0)
	t_list.alignment = BoxContainer.ALIGNMENT_CENTER
	t_list.add_theme_constant_override("separation", 12)
	t_cols.add_child(t_list)

	_tier_buttons.clear()
	for t_idx in range(4):
		var tier_num := t_idx + 1
		var btn := _make_menu_button(GameState.TIER_NAMES[t_idx], Vector2(350.0, 58.0))
		btn.alignment = HORIZONTAL_ALIGNMENT_LEFT
		btn.add_theme_font_size_override("font_size", 17)
		btn.focus_entered.connect(_refresh_tier_details.bind(tier_num, false))
		btn.mouse_entered.connect(_refresh_tier_details.bind(tier_num, false))
		btn.pressed.connect(_on_tier_selected.bind(tier_num))
		t_list.add_child(btn)
		_tier_buttons.append(btn)

	var t_right := VBoxContainer.new()
	t_right.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	t_right.alignment = BoxContainer.ALIGNMENT_CENTER
	t_right.add_theme_constant_override("separation", 14)
	t_cols.add_child(t_right)

	_tier_badge = _create_league_badge_widget(t_right)
	_tier_bars = _create_stat_bars_block(t_right)

	_tier_blurb_label = Label.new()
	_tier_blurb_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_tier_blurb_label.add_theme_font_size_override("font_size", 14)
	_tier_blurb_label.add_theme_color_override("font_color", Color(0.75, 0.90, 1.0, 0.92))
	t_right.add_child(_tier_blurb_label)

	# --- 6. CUSTOM GARAGE (BUILD-A-DRONE SCREEN) ---
	_garage_box = PanelContainer.new()
	_garage_box.set_anchors_preset(Control.PRESET_CENTER)
	_garage_box.offset_left = -560.0
	_garage_box.offset_right = 560.0
	_garage_box.offset_top = -388.0
	_garage_box.offset_bottom = 388.0
	_garage_box.add_theme_stylebox_override("panel", _make_panel_style(Color(0.32, 0.84, 1.0, 0.65)))
	add_child(_garage_box)

	var g_outer := VBoxContainer.new()
	g_outer.add_theme_constant_override("separation", 8)
	_garage_box.add_child(g_outer)

	var g_hdr := Label.new()
	g_hdr.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	g_hdr.add_theme_font_size_override("font_size", 26)
	g_hdr.text = "CUSTOM GARAGE — BUILD-A-DRONE"
	g_outer.add_child(g_hdr)

	_garage_header_label = Label.new()
	_garage_header_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_garage_header_label.add_theme_font_size_override("font_size", 15)
	_garage_header_label.add_theme_color_override("font_color", Color(0.55, 0.85, 1.0, 0.95))
	g_outer.add_child(_garage_header_label)

	_garage_challenge_banner = _make_challenge_banner(g_outer)

	var g_cols := HBoxContainer.new()
	g_cols.size_flags_vertical = Control.SIZE_EXPAND_FILL
	g_cols.add_theme_constant_override("separation", 22)
	g_outer.add_child(g_cols)

	var g_left := VBoxContainer.new()
	g_left.custom_minimum_size = Vector2(545.0, 0.0)
	g_left.alignment = BoxContainer.ALIGNMENT_CENTER
	g_left.add_theme_constant_override("separation", 4)
	g_cols.add_child(g_left)

	_garage_slot_buttons.clear()
	_garage_hardpoint_rows.clear()
	_garage_facing_buttons.clear()
	for slot_idx in range(12): # 0..3 Core Parts, 4=Targeting FCS, 5=Auto-Fire, 6..11 Hardpoints (up to 6 on Large)
		if slot_idx == 6:
			var hp_hdr := Label.new()
			hp_hdr.text = "HARDPOINT MOUNTS (WEAPONS, 4-WAY FIXED FACING & BALLAST)"
			hp_hdr.add_theme_font_size_override("font_size", 11)
			hp_hdr.add_theme_color_override("font_color", Color(1.0, 0.78, 0.36, 0.92))
			g_left.add_child(hp_hdr)

		var row := HBoxContainer.new()
		row.add_theme_constant_override("separation", 4)
		g_left.add_child(row)
		if slot_idx >= 6:
			_garage_hardpoint_rows.append(row)

		var row_h := 33.0 if slot_idx >= 6 else 35.0
		var prev_btn := Button.new()
		prev_btn.text = "◀"
		prev_btn.custom_minimum_size = Vector2(30.0, row_h)
		prev_btn.focus_mode = Control.FOCUS_NONE
		prev_btn.add_theme_font_size_override("font_size", 13)
		prev_btn.pressed.connect(_step_garage_slot.bind(slot_idx, -1))
		row.add_child(prev_btn)

		var slot_btn := Button.new()
		slot_btn.custom_minimum_size = Vector2(390.0, row_h)
		slot_btn.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		slot_btn.alignment = HORIZONTAL_ALIGNMENT_LEFT
		slot_btn.add_theme_font_size_override("font_size", 12 if slot_idx >= 6 else 13)
		slot_btn.pressed.connect(_on_garage_slot_activated.bind(slot_idx))
		row.add_child(slot_btn)
		_garage_slot_buttons.append(slot_btn)

		if slot_idx >= 6:
			var face_btn := Button.new()
			face_btn.text = "FWD"
			face_btn.tooltip_text = "Cycle fixed mount facing (FWD / REAR / PORT / STBD)"
			face_btn.custom_minimum_size = Vector2(54.0, row_h)
			face_btn.focus_mode = Control.FOCUS_NONE
			face_btn.visible = false
			face_btn.add_theme_font_size_override("font_size", 11)
			face_btn.add_theme_color_override("font_color", Color(1.0, 0.86, 0.42, 1.0))
			face_btn.pressed.connect(_cycle_garage_hardpoint_facing.bind(slot_idx - 6))
			row.add_child(face_btn)
			_garage_facing_buttons.append(face_btn)

		var next_btn := Button.new()
		next_btn.text = "▶"
		next_btn.custom_minimum_size = Vector2(30.0, row_h)
		next_btn.focus_mode = Control.FOCUS_NONE
		next_btn.add_theme_font_size_override("font_size", 13)
		next_btn.pressed.connect(_step_garage_slot.bind(slot_idx, 1))
		row.add_child(next_btn)

	var launch_row := HBoxContainer.new()
	launch_row.add_theme_constant_override("separation", 10)
	g_left.add_child(launch_row)

	_garage_launch_btn = _make_menu_button("LAUNCH RACE", Vector2(245.0, 46.0))
	_garage_launch_btn.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_garage_launch_btn.add_theme_color_override("font_color", Color(0.40, 1.0, 0.72, 1.0))
	_garage_launch_btn.pressed.connect(_launch_custom_garage_race)
	launch_row.add_child(_garage_launch_btn)

	_garage_test_range_btn = _make_menu_button("TEST RANGE", Vector2(245.0, 46.0))
	_garage_test_range_btn.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_garage_test_range_btn.add_theme_color_override("font_color", Color(1.0, 0.72, 0.34, 1.0))
	_garage_test_range_btn.pressed.connect(_launch_weapons_test_range)
	launch_row.add_child(_garage_test_range_btn)

	_wire_garage_focus_neighbors(2)

	var g_right := VBoxContainer.new()
	g_right.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	g_right.alignment = BoxContainer.ALIGNMENT_CENTER
	g_right.add_theme_constant_override("separation", 14)
	g_cols.add_child(g_right)

	_garage_badge = _create_league_badge_widget(g_right)
	_garage_bars = _create_stat_bars_block(g_right)

	_garage_note_label = Label.new()
	_garage_note_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_garage_note_label.add_theme_font_size_override("font_size", 13)
	g_right.add_child(_garage_note_label)

	# --- 7. DEDICATED 6-COLUMN PAGED TRACK LEADERBOARDS (D / C / B / A / S / X) ---
	_leaderboard_box = PanelContainer.new()
	_leaderboard_box.set_anchors_preset(Control.PRESET_CENTER)
	_leaderboard_box.offset_left = -618.0
	_leaderboard_box.offset_right = 618.0
	_leaderboard_box.offset_top = -316.0
	_leaderboard_box.offset_bottom = 304.0
	var lb_panel_sb := _make_panel_style(Color(0.35, 0.90, 1.0, 0.72))
	lb_panel_sb.content_margin_left = 16.0
	lb_panel_sb.content_margin_right = 16.0
	lb_panel_sb.content_margin_top = 14.0
	lb_panel_sb.content_margin_bottom = 14.0
	_leaderboard_box.add_theme_stylebox_override("panel", lb_panel_sb)
	add_child(_leaderboard_box)

	var lb_outer := VBoxContainer.new()
	lb_outer.add_theme_constant_override("separation", 10)
	_leaderboard_box.add_child(lb_outer)

	var lb_top_bar := HBoxContainer.new()
	lb_top_bar.alignment = BoxContainer.ALIGNMENT_CENTER
	lb_top_bar.add_theme_constant_override("separation", 12)
	lb_outer.add_child(lb_top_bar)

	_leaderboard_btn_prev_page = _make_menu_button("[LB] Prev %d" % LB_PAGE_SIZE, Vector2(138.0, 34.0))
	_leaderboard_btn_prev_page.focus_mode = Control.FOCUS_NONE
	_leaderboard_btn_prev_page.add_theme_font_size_override("font_size", 14)
	_leaderboard_btn_prev_page.pressed.connect(_step_lb_page.bind(-1))
	_leaderboard_btn_prev_page.visible = false
	lb_top_bar.add_child(_leaderboard_btn_prev_page)

	_leaderboard_header_label = Label.new()
	_leaderboard_header_label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_leaderboard_header_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_leaderboard_header_label.add_theme_font_size_override("font_size", 26)
	_leaderboard_header_label.text = "TRACK LEADERBOARDS"
	lb_top_bar.add_child(_leaderboard_header_label)

	_leaderboard_btn_next_page = _make_menu_button("Next %d [RB]" % LB_PAGE_SIZE, Vector2(138.0, 34.0))
	_leaderboard_btn_next_page.focus_mode = Control.FOCUS_NONE
	_leaderboard_btn_next_page.add_theme_font_size_override("font_size", 14)
	_leaderboard_btn_next_page.pressed.connect(_step_lb_page.bind(1))
	_leaderboard_btn_next_page.visible = false
	lb_top_bar.add_child(_leaderboard_btn_next_page)

	_leaderboard_status_label = Label.new()
	_leaderboard_status_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_leaderboard_status_label.add_theme_font_size_override("font_size", 15)
	_leaderboard_status_label.add_theme_color_override("font_color", Color(0.76, 0.90, 1.0, 0.95))
	lb_outer.add_child(_leaderboard_status_label)

	# 6 Side-by-Side League Columns (D, C, B, A, S, X) x 10 selectable rows each
	var lb_grid := HBoxContainer.new()
	lb_grid.size_flags_vertical = Control.SIZE_EXPAND_FILL
	lb_grid.add_theme_constant_override("separation", 8)
	lb_outer.add_child(lb_grid)

	_lb_col_headers.clear()
	_lb_cells.clear()
	for c in range(GameState.LEAGUE_ORDER.size()):
		var lg: String = GameState.LEAGUE_ORDER[c]
		var lg_col: Color = GameState.get_league_color(lg)

		var col_panel := PanelContainer.new()
		col_panel.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		col_panel.size_flags_vertical = Control.SIZE_EXPAND_FILL
		var col_sb := _make_panel_style(Color(lg_col.r, lg_col.g, lg_col.b, 0.42))
		col_sb.bg_color = Color(0.03, 0.05, 0.09, 0.86)
		col_sb.content_margin_left = 6.0
		col_sb.content_margin_right = 6.0
		col_sb.content_margin_top = 8.0
		col_sb.content_margin_bottom = 8.0
		col_panel.add_theme_stylebox_override("panel", col_sb)
		lb_grid.add_child(col_panel)

		var col_v := VBoxContainer.new()
		col_v.add_theme_constant_override("separation", 4)
		col_panel.add_child(col_v)

		var col_hdr := Label.new()
		col_hdr.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
		col_hdr.add_theme_font_size_override("font_size", 15)
		col_hdr.add_theme_color_override("font_color", lg_col)
		col_hdr.text = "%s LEAGUE" % lg
		col_v.add_child(col_hdr)
		_lb_col_headers.append(col_hdr)

		var normal_sb := _make_lb_cell_style(Color(0.24, 0.34, 0.46, 0.35), Color(0.05, 0.08, 0.13, 0.72))
		var hover_sb := _make_lb_cell_style(Color(lg_col.r, lg_col.g, lg_col.b, 0.70), Color(0.09, 0.14, 0.22, 0.88))
		var focus_sb := _make_lb_cell_style(lg_col.lightened(0.20), Color(lg_col.r * 0.24, lg_col.g * 0.24, lg_col.b * 0.24, 0.95))
		var disabled_sb := _make_lb_cell_style(Color(0.16, 0.20, 0.26, 0.16), Color(0.03, 0.05, 0.08, 0.35))

		var col_cells: Array[Button] = []
		for r in range(LB_PAGE_SIZE):
			var cell := Button.new()
			cell.custom_minimum_size = Vector2(0.0, 35.0)
			cell.size_flags_horizontal = Control.SIZE_EXPAND_FILL
			cell.size_flags_vertical = Control.SIZE_EXPAND_FILL
			cell.alignment = HORIZONTAL_ALIGNMENT_LEFT
			cell.clip_text = true
			cell.add_theme_font_size_override("font_size", 12)
			cell.add_theme_stylebox_override("normal", normal_sb)
			cell.add_theme_stylebox_override("hover", hover_sb)
			cell.add_theme_stylebox_override("pressed", focus_sb)
			cell.add_theme_stylebox_override("focus", focus_sb)
			cell.add_theme_stylebox_override("disabled", disabled_sb)
			cell.focus_entered.connect(_select_lb_cell.bind(c, r))
			cell.gui_input.connect(_on_lb_cell_gui_input.bind(c, r))
			col_v.add_child(cell)
			col_cells.append(cell)
		_lb_cells.append(col_cells)

	var lb_actions := HBoxContainer.new()
	lb_actions.alignment = BoxContainer.ALIGNMENT_CENTER
	lb_actions.add_theme_constant_override("separation", 18)
	lb_outer.add_child(lb_actions)

	_leaderboard_btn_race_ghost = _make_menu_button("[A] Race vs. Ghost", Vector2(230.0, 42.0))
	_leaderboard_btn_race_ghost.focus_mode = Control.FOCUS_NONE
	_leaderboard_btn_race_ghost.add_theme_font_size_override("font_size", 16)
	_leaderboard_btn_race_ghost.add_theme_color_override("font_color", Color(0.36, 1.0, 0.68, 1.0))
	_leaderboard_btn_race_ghost.pressed.connect(_on_leaderboard_race_ghost)
	lb_actions.add_child(_leaderboard_btn_race_ghost)

	_leaderboard_btn_race_time = _make_menu_button("[X] Race vs. Time", Vector2(230.0, 42.0))
	_leaderboard_btn_race_time.focus_mode = Control.FOCUS_NONE
	_leaderboard_btn_race_time.add_theme_font_size_override("font_size", 16)
	_leaderboard_btn_race_time.add_theme_color_override("font_color", Color(1.0, 0.84, 0.30, 1.0))
	_leaderboard_btn_race_time.pressed.connect(_on_leaderboard_race_time)
	lb_actions.add_child(_leaderboard_btn_race_time)

	_leaderboard_btn_watch_ghost = _make_menu_button("[Y] View Ghost", Vector2(230.0, 42.0))
	_leaderboard_btn_watch_ghost.focus_mode = Control.FOCUS_NONE
	_leaderboard_btn_watch_ghost.add_theme_font_size_override("font_size", 16)
	_leaderboard_btn_watch_ghost.add_theme_color_override("font_color", Color(0.42, 0.90, 1.0, 1.0))
	_leaderboard_btn_watch_ghost.pressed.connect(_on_leaderboard_watch_ghost)
	lb_actions.add_child(_leaderboard_btn_watch_ghost)

	# Bottom Footer Hint Bar
	_footer_label = Label.new()
	_footer_label.anchor_left = 0.0
	_footer_label.anchor_right = 1.0
	_footer_label.anchor_top = 1.0
	_footer_label.anchor_bottom = 1.0
	_footer_label.offset_top = -46.0
	_footer_label.offset_bottom = -14.0
	_footer_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_footer_label.add_theme_font_size_override("font_size", 16)
	_footer_label.add_theme_color_override("font_color", Color(0.70, 0.86, 1.0, 0.85))
	add_child(_footer_label)
