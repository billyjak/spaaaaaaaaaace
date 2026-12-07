extends Control

# ---------------------------------------------------------------------------
# 1-Lap Time-Trial Race Manager & HUD
# Manages:
#   - Ordered checkpoint progression (CP 1..N -> Finish Gate)
#   - Trials-style starts: 3-2-1-GO! on initial track launch, snappy 1s
#     READY-GO! on restart (`restart` hotkey / Select button or Finish UI)
#   - Top-center live Race Timer & Checkpoint readout + split flash
#   - Session-only in-memory best times keyed by (seed, track_type, tech_tier)
#     shared across ship weight classes (recording winning class)
#   - Gamepad-navigable Finish Overlay (Restart / Main Menu)
# ---------------------------------------------------------------------------

enum RaceState {
	COUNTDOWN_INITIAL,
	COUNTDOWN_RESTART,
	COUNTDOWN_RESPAWN,
	RACING,
	WRECKED,
	WATCHING_GHOST,
	FINISHED,
}

const GhostDroneScript = preload("res://ghost_drone.gd")
const GHOST_SAMPLE_INTERVAL: float = 0.05 # 20 Hz snapshot recording
const SPLIT_DELTA_FLASH_DURATION: float = 2.6 # Hold 1.4s + smooth 1.2s fade-out
const SPLIT_DELTA_FADE_TAIL: float = 1.2
const SPLIT_DELTA_FULL_COLOR_S: float = 0.5 # Full green at -0.500s, full red at +0.500s

@export var initial_countdown_seconds: float = 3.0
@export var restart_countdown_seconds: float = 1.0
@export var checkpoint_respawn_countdown_seconds: float = 1.5
@export var go_banner_duration: float = 0.65
## Number of backup drones per race (3 backups + 1 active = 4 total drones).
@export var starting_backup_drones: int = 3

var state: RaceState = RaceState.COUNTDOWN_INITIAL
var race_time: float = 0.0
var countdown_remaining: float = 3.0
var next_gate_index: int = 0
var total_checkpoints: int = 10
var backup_drones: int = 3

# In-memory fallback best times when GameState autoload is absent
var session_best_times: Dictionary = {}

var _ship: RigidBody2D = null
var _track: Node = null
var _go_banner_timer: float = 0.0
var _split_flash_timer: float = 0.0
var _split_delta_timer: float = 0.0
var _split_delta_base_color: Color = Color(0.76, 0.80, 0.84, 1.0)
var _last_split_delta_s: float = 0.0
var _wreck_reason_text: String = ""
var _last_finish_is_best: bool = false
var _last_finish_rank: int = -1
var is_paused: bool = false

# Ghost recording, target splits & playback state
var _ghost_drone: Node2D = null
var _active_ghost_meta: Dictionary = {}
var _active_target_meta: Dictionary = {}
var _watch_ghost_mode: bool = false
var _recorded_frames: Array = []
var _recorded_splits: Array[float] = []
var _ghost_sample_accum: float = 0.0

# UI Nodes (built programmatically inside this full-rect Control so scene stays lightweight)
var _timer_panel: PanelContainer = null
var _timer_label: Label = null
var _status_label: Label = null
var _split_delta_label: Label = null
var _split_label: Label = null
var _countdown_label: Label = null
var _backup_drones_label: Label = null
var _pause_panel: PanelContainer = null
var _btn_pause_resume: Button = null
var _btn_pause_control_style: Button = null
var _btn_pause_telemetry: Button = null
var _btn_pause_restart: Button = null
var _btn_pause_menu: Button = null
var _finish_panel: PanelContainer = null
var _finish_title_label: Label = null
var _finish_time_label: Label = null
var _finish_details_label: Label = null
var _finish_note_label: Label = null
var _btn_restart: Button = null
var _btn_race_ghost: Button = null
var _btn_main_menu: Button = null


func _ready() -> void:
	process_mode = Node.PROCESS_MODE_ALWAYS
	set_anchors_preset(Control.PRESET_FULL_RECT)
	mouse_filter = Control.MOUSE_FILTER_IGNORE
	_build_ui()
	_bind_scene_nodes()
	# Defer initial race start one frame so Track._ready() has generated checkpoints first
	call_deferred("_start_initial_race")


func _bind_scene_nodes() -> void:
	var cur: Node = get_parent()
	while cur != null:
		if cur is RigidBody2D and cur.has_method("place_at_spawn"):
			_ship = cur as RigidBody2D
			break
		cur = cur.get_parent()

	if _ship != null and _ship.get_parent() != null:
		_track = _ship.get_parent().get_node_or_null("Track")

	if _ship != null:
		if _ship.has_signal("module_detached") and not _ship.module_detached.is_connected(_on_ship_module_detached):
			_ship.module_detached.connect(_on_ship_module_detached)
		if _ship.has_signal("module_overheated") and not _ship.module_overheated.is_connected(_on_ship_module_overheated):
			_ship.module_overheated.connect(_on_ship_module_overheated)
		if _ship.has_signal("ship_wrecked") and not _ship.ship_wrecked.is_connected(_on_ship_wrecked):
			_ship.ship_wrecked.connect(_on_ship_wrecked)

	if _track != null:
		if _track.has_signal("track_generated") and not _track.track_generated.is_connected(_on_track_generated):
			_track.track_generated.connect(_on_track_generated)
		if _track.has_signal("checkpoint_crossed") and not _track.checkpoint_crossed.is_connected(_on_checkpoint_crossed):
			_track.checkpoint_crossed.connect(_on_checkpoint_crossed)


func _start_initial_race() -> void:
	if _ship == null or _track == null:
		_bind_scene_nodes()
	begin_race(false)


func _on_track_generated(_seed_value: int, _spawn_pos: Vector2, _spawn_rot: float) -> void:
	# During initial Level._ready(), Track emits track_generated before Level finishes
	# setting up children; _start_initial_race() is already deferred to handle that safely.
	if _ship != null and _ship.get_parent() != null and not _ship.get_parent().is_node_ready():
		return
	begin_race(false)


func _clear_ghost_drone() -> void:
	if _ghost_drone != null and is_instance_valid(_ghost_drone):
		_ghost_drone.queue_free()
	_ghost_drone = null
	_active_ghost_meta = {}


func _spawn_active_ghost() -> void:
	_clear_ghost_drone()
	_active_target_meta = {}
	if _ship == null or _ship.get_parent() == null:
		return
	var gs := get_node_or_null("/root/GameState")
	if gs == null:
		return

	var t_type: int = int(_track.active_track_type) if (_track != null and "active_track_type" in _track) else 1
	var seed_val: int = int(_track.active_seed) if (_track != null and "active_seed" in _track) else 0
	var league: String = str(_get_ship_build_stats().get("league", "D"))

	if gs.has_method("get_active_target_record"):
		_active_target_meta = gs.get_active_target_record(t_type, seed_val, league)

	if not gs.has_method("get_active_ghost_record"):
		return
	var rec: Dictionary = gs.get_active_ghost_record(t_type, seed_val, league)
	if rec.is_empty():
		return

	var ghost_file := str(rec.get("ghost_file", ""))
	if ghost_file.is_empty():
		return
	var payload: Dictionary = gs.load_ghost_file(ghost_file)
	var frames: Variant = payload.get("frames", [])
	if not (frames is Array) or (frames as Array).is_empty():
		return

	_active_ghost_meta = rec
	var ghost := Node2D.new()
	ghost.name = "GhostDrone"
	ghost.set_script(GhostDroneScript)
	var world_parent := _ship.get_parent()
	if world_parent.is_node_ready():
		world_parent.add_child(ghost)
	else:
		world_parent.add_child.call_deferred(ghost)
	var w_cls := int(rec.get("weight_class", payload.get("weight_class", 0)))
	ghost.setup(w_cls, frames as Array, _watch_ghost_mode, rec)
	_ghost_drone = ghost


func _set_player_hud_visibility(show_player_hud: bool) -> void:
	if _backup_drones_label != null:
		_backup_drones_label.visible = show_player_hud
	if _ship != null:
		var heat_panel := _ship.get_node_or_null("TelemetryLayer/HeatGaugePanel") as CanvasItem
		if heat_panel != null:
			heat_panel.visible = show_player_hud


func begin_race(is_restart: bool) -> void:
	if _track != null and "checkpoint_count" in _track:
		total_checkpoints = maxi(int(_track.checkpoint_count), 1)

	var gs := get_node_or_null("/root/GameState")
	_watch_ghost_mode = bool(gs.watch_ghost_mode) if (gs != null and "watch_ghost_mode" in gs) else false

	next_gate_index = 0
	race_time = 0.0
	backup_drones = maxi(starting_backup_drones, 0)
	_go_banner_timer = 0.0
	_split_flash_timer = 0.0
	_split_delta_timer = 0.0
	_last_split_delta_s = 0.0
	_wreck_reason_text = ""
	_last_finish_is_best = false
	_last_finish_rank = -1
	_recorded_frames.clear()
	_recorded_splits.clear()
	_ghost_sample_accum = 0.0

	if _track != null and _track.has_method("set_active_checkpoint"):
		_track.set_active_checkpoint(0)

	if _ship != null and _track != null:
		_ship.place_at_spawn(_track.get_spawn_position(), _track.get_spawn_rotation(), true)
		_ship.controls_locked = true
		_ship.hold_at_start = true

	_spawn_active_ghost()

	if _watch_ghost_mode and _ghost_drone != null:
		_set_player_hud_visibility(false)
		if _ship != null:
			if _ship.has_method("set_spectator_hidden"):
				_ship.set_spectator_hidden(true)
			_ship.global_position = _ghost_drone.global_position
			var cam := _ship.get_node_or_null("Camera2D")
			if cam != null and cam.has_method("reset_snap"):
				cam.reset_snap()
		state = RaceState.WATCHING_GHOST
		countdown_remaining = 0.0
	else:
		_watch_ghost_mode = false
		_set_player_hud_visibility(true)
		if _ship != null and _ship.has_method("set_spectator_hidden"):
			_ship.set_spectator_hidden(false)
		if is_restart:
			state = RaceState.COUNTDOWN_RESTART
			countdown_remaining = maxf(restart_countdown_seconds, 0.2)
		else:
			state = RaceState.COUNTDOWN_INITIAL
			countdown_remaining = maxf(initial_countdown_seconds, 0.5)

	if _finish_panel != null:
		_finish_panel.visible = false
	if _pause_panel != null:
		_pause_panel.visible = false
	is_paused = false
	get_tree().paused = false
	if _finish_note_label != null:
		_finish_note_label.text = ""
	if _split_label != null:
		_split_label.text = ""
	if _split_delta_label != null:
		_split_delta_label.text = ""
		_split_delta_label.visible = false
	_update_hud()


func set_paused(paused_state: bool) -> void:
	if state == RaceState.FINISHED:
		return
	is_paused = paused_state
	get_tree().paused = is_paused
	if _pause_panel != null:
		_pause_panel.visible = is_paused
	if is_paused:
		_refresh_pause_control_style_button()
		_refresh_pause_telemetry_button()
		if _btn_pause_resume != null:
			_btn_pause_resume.grab_focus()


func _refresh_pause_control_style_button() -> void:
	if _btn_pause_control_style == null:
		return
	var gs := get_node_or_null("/root/GameState")
	var style_name: String = str(gs.get_control_style_name()) if (gs != null and gs.has_method("get_control_style_name")) else "Point"
	_btn_pause_control_style.text = "Control Style: %s" % style_name


func _on_pause_control_style_pressed() -> void:
	var gs := get_node_or_null("/root/GameState")
	if gs != null and gs.has_method("cycle_control_style"):
		gs.cycle_control_style()
	_refresh_pause_control_style_button()


func _refresh_pause_telemetry_button() -> void:
	if _btn_pause_telemetry == null:
		return
	var gs := get_node_or_null("/root/GameState")
	var shown: bool = bool(gs.show_telemetry) if gs != null else false
	_btn_pause_telemetry.text = "Show Telemetry: %s" % ("ON" if shown else "OFF")


func _on_pause_telemetry_pressed() -> void:
	var gs := get_node_or_null("/root/GameState")
	if gs != null and gs.has_method("toggle_telemetry"):
		gs.toggle_telemetry()
	_refresh_pause_telemetry_button()


func _process(delta: float) -> void:
	if _ship == null or _track == null:
		_bind_scene_nodes()

	# Pause toggle (`pause` -> Controller Start / Plus or Escape)
	if state != RaceState.FINISHED:
		if InputMap.has_action("pause") and Input.is_action_just_pressed("pause"):
			set_paused(not is_paused)
			return
		if is_paused and Input.is_action_just_pressed("ui_cancel"):
			set_paused(false)
			return

	if is_paused:
		return

	# Quick restart hotkey (`restart` -> Controller Select / Back / Minus, button 4)
	if InputMap.has_action("restart") and Input.is_action_just_pressed("restart"):
		begin_race(true)
		return

	# Manual checkpoint respawn (`respawn` -> Controller B, button 1):
	# Player may abandon current drone anytime while racing or wrecked if backups remain.
	if state == RaceState.RACING or state == RaceState.WRECKED:
		if InputMap.has_action("respawn") and Input.is_action_just_pressed("respawn"):
			respawn_at_last_checkpoint()

	if _go_banner_timer > 0.0:
		_go_banner_timer = maxf(_go_banner_timer - delta, 0.0)
	if _split_flash_timer > 0.0:
		_split_flash_timer = maxf(_split_flash_timer - delta, 0.0)
		if _split_flash_timer <= 0.0 and _split_label != null:
			_split_label.text = ""
	if _split_delta_timer > 0.0:
		_split_delta_timer = maxf(_split_delta_timer - delta, 0.0)
		if _split_delta_label != null:
			if _split_delta_timer <= 0.0:
				_split_delta_label.text = ""
				_split_delta_label.visible = false
			else:
				var alpha := clampf(_split_delta_timer / maxf(SPLIT_DELTA_FADE_TAIL, 0.05), 0.0, 1.0)
				var c := _split_delta_base_color
				c.a = alpha
				_split_delta_label.add_theme_color_override("font_color", c)
				_split_delta_label.visible = true

	match state:
		RaceState.COUNTDOWN_INITIAL, RaceState.COUNTDOWN_RESTART:
			countdown_remaining -= delta
			if countdown_remaining <= 0.0:
				countdown_remaining = 0.0
				state = RaceState.RACING
				_go_banner_timer = go_banner_duration
				if _ship != null:
					_ship.controls_locked = false
					_ship.hold_at_start = false
					if _ship.has_method("get_ghost_snapshot"):
						_recorded_frames.append(_ship.get_ghost_snapshot(0.0, true))

		RaceState.COUNTDOWN_RESPAWN:
			# Race clock keeps running continuously through checkpoint respawns & camera swoop
			race_time += delta
			_step_ghost_and_recorder(delta)
			countdown_remaining -= delta
			if countdown_remaining <= 0.0:
				countdown_remaining = 0.0
				state = RaceState.RACING
				_go_banner_timer = go_banner_duration
				if _ship != null:
					_ship.controls_locked = false
					_ship.hold_at_start = false

		RaceState.RACING:
			race_time += delta
			_step_ghost_and_recorder(delta)

		RaceState.WRECKED:
			# Never auto-respawn; race timer continues running until player manually respawns or restarts
			race_time += delta
			_step_ghost_and_recorder(delta)

		RaceState.WATCHING_GHOST:
			race_time += delta
			if _ghost_drone != null and is_instance_valid(_ghost_drone):
				var finished_replay: bool = bool(_ghost_drone.sample_at_time(race_time))
				if _ship != null:
					_ship.global_position = _ghost_drone.global_position
				if finished_replay:
					_complete_ghost_replay()
			else:
				_complete_ghost_replay()

		RaceState.FINISHED:
			pass

	_update_hud()


func _step_ghost_and_recorder(delta: float) -> void:
	if _ghost_drone != null and is_instance_valid(_ghost_drone):
		_ghost_drone.sample_at_time(race_time)
	if _ship != null and _ship.has_method("get_ghost_snapshot"):
		_ghost_sample_accum += delta
		if _ghost_sample_accum >= GHOST_SAMPLE_INTERVAL:
			_ghost_sample_accum = fmod(_ghost_sample_accum, GHOST_SAMPLE_INTERVAL)
			_recorded_frames.append(_ship.get_ghost_snapshot(race_time, false))


func _complete_ghost_replay() -> void:
	state = RaceState.FINISHED
	_show_finish_overlay("")


func respawn_at_last_checkpoint() -> bool:
	if backup_drones <= 0 or _ship == null or _track == null:
		return false
	if state != RaceState.RACING and state != RaceState.WRECKED:
		return false

	backup_drones -= 1
	var swoop_s := maxf(checkpoint_respawn_countdown_seconds, 0.2)
	var spawn_info: Dictionary = (
		_track.get_checkpoint_spawn(next_gate_index)
		if _track.has_method("get_checkpoint_spawn")
		else {"position": _track.get_spawn_position(), "rotation": _track.get_spawn_rotation()}
	)
	var spawn_pos: Vector2 = spawn_info["position"]
	var spawn_rot: float = float(spawn_info["rotation"])

	if _ship.has_method("respawn_at_checkpoint"):
		_ship.respawn_at_checkpoint(spawn_pos, spawn_rot, swoop_s)
	else:
		_ship.place_at_spawn(spawn_pos, spawn_rot, true, false, false)

	_ship.controls_locked = true
	_ship.hold_at_start = true
	if _ship.has_method("get_ghost_snapshot"):
		_recorded_frames.append(_ship.get_ghost_snapshot(race_time, true))
	_wreck_reason_text = ""
	_go_banner_timer = 0.0
	_split_flash_timer = 0.0
	if _split_label != null:
		_split_label.text = ""
	state = RaceState.COUNTDOWN_RESPAWN
	countdown_remaining = swoop_s
	_update_hud()
	return true


func _on_ship_module_detached(module_name: String, impact_g: float) -> void:
	if state != RaceState.RACING or _split_label == null:
		return
	var pretty := module_name.to_upper()
	_split_label.text = "%s SHEARED! (%.0f G)" % [pretty, impact_g]
	_split_label.add_theme_color_override("font_color", Color(1.0, 0.62, 0.18, 1.0))
	_split_flash_timer = 1.6


func _on_ship_module_overheated(module_name: String, temp_c: float) -> void:
	if state != RaceState.RACING or _split_label == null:
		return
	var pretty := module_name.to_upper()
	_split_label.text = "%s MELTED! (%.0f°C)" % [pretty, temp_c]
	_split_label.add_theme_color_override("font_color", Color(1.0, 0.32, 0.14, 1.0))
	_split_flash_timer = 2.0


func _on_ship_wrecked(reason: String, impact_g: float) -> void:
	if state != RaceState.RACING:
		return
	state = RaceState.WRECKED
	_wreck_reason_text = reason
	if _split_label != null:
		if impact_g > 0.01:
			_split_label.text = "%s (%.0f G)" % [reason, impact_g]
		elif reason == "PROPULSION LOST":
			_split_label.text = "ALL PROPULSION DESTROYED"
		else:
			_split_label.text = "%s — THERMAL MELTDOWN" % reason
		_split_label.add_theme_color_override("font_color", Color(1.0, 0.35, 0.28, 1.0))
		_split_flash_timer = 2.4
	_update_hud()


func _flash_checkpoint_split_delta(split_index: int, current_time: float) -> void:
	if _active_target_meta.is_empty() or _split_delta_label == null:
		return
	var target_splits: Variant = _active_target_meta.get("checkpoint_splits", [])
	var target_t := -1.0
	if target_splits is Array and split_index >= 0 and split_index < (target_splits as Array).size():
		target_t = float((target_splits as Array)[split_index])
	elif split_index == total_checkpoints and _active_target_meta.has("time"):
		target_t = float(_active_target_meta["time"])
	if target_t < 0.0:
		return

	var delta_s := current_time - target_t
	_last_split_delta_s = delta_s
	var gs := get_node_or_null("/root/GameState")
	var txt := ""
	var col := Color(0.76, 0.80, 0.84, 1.0)
	if gs != null:
		txt = gs.format_split_delta(delta_s)
		col = gs.get_split_delta_color(delta_s, SPLIT_DELTA_FULL_COLOR_S)
	else:
		var sign_s := "+" if delta_s > 0.0 else "-"
		txt = "%s%.3fs" % [sign_s, absf(delta_s)]
	_split_delta_base_color = col
	_split_delta_timer = SPLIT_DELTA_FLASH_DURATION
	_split_delta_label.text = txt
	_split_delta_label.add_theme_color_override("font_color", col)
	_split_delta_label.visible = true


func _on_checkpoint_crossed(gate_index: int) -> void:
	if state != RaceState.RACING:
		return
	if _ship != null and bool(_ship.is_wrecked):
		return
	if gate_index != next_gate_index:
		return

	if gate_index < total_checkpoints:
		_recorded_splits.append(race_time)
		_flash_checkpoint_split_delta(gate_index, race_time)
		next_gate_index += 1
		if _track != null and _track.has_method("set_active_checkpoint"):
			_track.set_active_checkpoint(next_gate_index)
		if _split_label != null:
			if next_gate_index == total_checkpoints:
				_split_label.text = "ALL CHECKPOINTS CLEARED — HEAD FOR FINISH! (%s)" % format_time(race_time)
				_split_label.add_theme_color_override("font_color", Color(0.35, 1.0, 0.68, 1.0))
			else:
				_split_label.text = "CP %d / %d   %s" % [next_gate_index, total_checkpoints, format_time(race_time)]
				_split_label.add_theme_color_override("font_color", Color(0.55, 0.95, 1.0, 0.95))
		_split_flash_timer = 1.6
	else:
		# Crossed Finish Gate after clearing all ordered checkpoints
		_recorded_splits.append(race_time)
		_flash_checkpoint_split_delta(total_checkpoints, race_time)
		_complete_race()


func _complete_race() -> void:
	state = RaceState.FINISHED
	if _ship != null:
		_ship.controls_locked = true
		_ship.hold_at_start = false
	if _track != null and _track.has_method("set_active_checkpoint"):
		_track.set_active_checkpoint(total_checkpoints + 1)

	var t_type: int = int(_track.active_track_type) if (_track != null and "active_track_type" in _track) else 1
	var seed_val: int = int(_track.active_seed) if (_track != null and "active_seed" in _track) else 0
	var build_stats := _get_ship_build_stats()
	var league: String = str(build_stats.get("league", "D"))
	var pi: int = int(build_stats.get("pi", 100))
	var build_code: String = str(build_stats.get("build_code", ""))
	var weight_idx := _get_ship_weight_class_index()
	var ship_class := _get_ship_weight_class_label()
	var delta_str := ""

	if _ship != null and _ship.has_method("get_ghost_snapshot"):
		_recorded_frames.append(_ship.get_ghost_snapshot(race_time, false))

	var gs := get_node_or_null("/root/GameState")
	if gs != null and gs.has_method("record_run_time_for_league"):
		var res: Dictionary = gs.record_run_time_for_league(
			t_type, seed_val, league, pi, weight_idx, build_code, race_time, _recorded_frames, _recorded_splits
		)
		_last_finish_is_best = bool(res["is_new_best"])
		_last_finish_rank = int(res.get("rank", -1))
		var compare_time: float = float(res["prev_time"])
		if not _active_target_meta.is_empty():
			compare_time = float(_active_target_meta.get("time", compare_time))
		if compare_time < INF:
			delta_str = " (%s)" % gs.format_split_delta(race_time - compare_time)
		session_best_times[_current_record_key()] = res["best"]
	else:
		var key := _current_record_key()
		var prev_record: Dictionary = session_best_times.get(key, {})
		var prev_time: float = float(prev_record.get("time", INF))
		if race_time < prev_time:
			_last_finish_is_best = true
			_last_finish_rank = 1
			if prev_time < INF:
				delta_str = " (-%s)" % format_time(prev_time - race_time)
			session_best_times[key] = {
				"time": race_time,
				"ship_class": ship_class,
				"build_code": build_code,
				"pi": pi,
				"league": league,
			}
		else:
			_last_finish_is_best = false
			_last_finish_rank = -1
			delta_str = " (+%s)" % format_time(race_time - prev_time)

	_show_finish_overlay(delta_str)


func _get_active_best_record() -> Dictionary:
	var gs := get_node_or_null("/root/GameState")
	var league: String = str(_get_ship_build_stats().get("league", "D"))
	if gs != null and gs.has_method("get_best_for_active_league"):
		var t_type: int = int(_track.active_track_type) if (_track != null and "active_track_type" in _track) else 1
		var seed_val: int = int(_track.active_seed) if (_track != null and "active_seed" in _track) else 0
		return gs.get_best_for_active_league(t_type, seed_val, league)
	return session_best_times.get(_current_record_key(), {})


func _show_finish_overlay(delta_str: String) -> void:
	if _finish_panel == null:
		return

	var gs := get_node_or_null("/root/GameState")
	var track_label := ""
	if gs != null and bool(gs.launched_from_menu):
		track_label = str(gs.get_active_track_info()["name"])
	elif _track != null and _track.has_method("get_track_type_label"):
		track_label = _track.get_track_type_label()
	else:
		track_label = "Track"
	var seed_val: int = int(_track.active_seed) if (_track != null and "active_seed" in _track) else 0

	if _watch_ghost_mode:
		var g_time := float(_active_ghost_meta.get("time", race_time))
		var g_cls := str(_active_ghost_meta.get("ship_class", "Ghost"))
		var g_code := str(_active_ghost_meta.get("build_code", ""))
		var g_lg := str(_active_ghost_meta.get("league", "D"))
		var g_pi := int(_active_ghost_meta.get("pi", 100))
		_finish_title_label.text = "GHOST REPLAY COMPLETE"
		_finish_title_label.add_theme_color_override("font_color", Color(0.40, 0.92, 1.0, 1.0))
		_finish_time_label.text = format_time(g_time)
		_finish_details_label.text = (
			"%s  #%d\n"
			+ "Ghost: %s [%s]  —  %s %d"
		) % [track_label, seed_val, g_cls, g_code, g_lg, g_pi]
		if _btn_restart != null:
			_btn_restart.text = "Replay Ghost"
		if _btn_race_ghost != null:
			_btn_race_ghost.visible = true
		_finish_note_label.text = ""
		_finish_panel.visible = true
		if _btn_restart != null:
			_btn_restart.grab_focus()
		return

	if _btn_restart != null:
		_btn_restart.text = "Restart"
	if _btn_race_ghost != null:
		_btn_race_ghost.visible = false

	var build_stats := _get_ship_build_stats()
	var league: String = str(build_stats.get("league", "D"))
	var pi: int = int(build_stats.get("pi", 100))
	var code: String = str(build_stats.get("build_code", ""))
	var best_rec: Dictionary = _get_active_best_record()
	var best_t: float = float(best_rec.get("time", race_time))
	var best_cls: String = str(best_rec.get("ship_class", _get_ship_weight_class_label()))
	var best_code: String = str(best_rec.get("build_code", code))
	var best_suffix := (" [%s]" % best_code) if not best_code.is_empty() else ""

	if _last_finish_is_best:
		_finish_title_label.text = "FINISH — NEW #1 %s LEAGUE BEST!" % league
		_finish_title_label.add_theme_color_override("font_color", Color(0.35, 1.0, 0.65, 1.0))
	elif _last_finish_rank > 1 and _last_finish_rank <= 10:
		_finish_title_label.text = "FINISH — NEW TOP 10 (#%d)!" % _last_finish_rank
		_finish_title_label.add_theme_color_override("font_color", Color(0.55, 0.92, 1.0, 1.0))
	else:
		_finish_title_label.text = "FINISH!"
		_finish_title_label.add_theme_color_override("font_color", Color(0.85, 0.96, 1.0, 1.0))

	var time_display: String = str(gs.format_time_ms(race_time)) if gs != null else format_time(race_time)
	_finish_time_label.text = "%s%s" % [time_display, delta_str]
	var code_tag := (" [%s]" % code) if not code.is_empty() else ""
	var best_display: String = str(gs.format_time_ms(best_t)) if gs != null else format_time(best_t)
	var target_line := ""
	if (
		gs != null
		and "challenge_mode" in gs
		and (int(gs.challenge_mode) == int(gs.ChallengeMode.RACE_GHOST) or int(gs.challenge_mode) == int(gs.ChallengeMode.RACE_TIME))
		and not _active_target_meta.is_empty()
	):
		var t_lg := str(_active_target_meta.get("league", "?"))
		var t_code := str(_active_target_meta.get("build_code", ""))
		var t_str: String = str(gs.format_time_ms(float(_active_target_meta.get("time", 0.0))))
		target_line = "\nTarget (%s League): %s [%s]" % [t_lg, t_str, t_code]

	_finish_details_label.text = (
		"%s  #%d\n"
		+ "Drone: %s%s  —  %s %d (Saved to %s League)\n"
		+ "Best (%s League): %s (%s%s)%s"
	) % [
		track_label,
		seed_val,
		_get_ship_weight_class_label(),
		code_tag,
		league,
		pi,
		league,
		league,
		best_display,
		best_cls,
		best_suffix,
		target_line,
	]

	_finish_note_label.text = ""
	_finish_panel.visible = true
	if _btn_restart != null:
		_btn_restart.grab_focus()


func _on_race_ghost_pressed() -> void:
	var gs := get_node_or_null("/root/GameState")
	if gs != null:
		gs.watch_ghost_mode = false
		gs.ghost_enabled = true
		if "challenge_mode" in gs:
			gs.challenge_mode = gs.ChallengeMode.RACE_GHOST
	begin_race(true)


func _on_restart_pressed() -> void:
	begin_race(true)


func _on_main_menu_pressed() -> void:
	is_paused = false
	get_tree().paused = false
	var gs := get_node_or_null("/root/GameState")
	if gs != null:
		gs.watch_ghost_mode = false
		gs.skip_title_screen = true
	if ResourceLoader.exists("res://main_menu.tscn"):
		get_tree().change_scene_to_file("res://main_menu.tscn")
	elif _finish_note_label != null:
		_finish_note_label.text = "Main Menu scene not found."


func _get_ship_build_stats() -> Dictionary:
	var gs := get_node_or_null("/root/GameState")
	if gs != null and gs.has_method("compute_custom_ship_stats"):
		if _ship != null and _ship.has_method("get_build_tiers"):
			var t: Dictionary = _ship.get_build_tiers()
			return gs.compute_custom_ship_stats(
				int(t["size_idx"]),
				int(t["hull_tier"]),
				int(t["engine_tier"]),
				int(t["rcs_tier"]),
				int(t["hms_tier"])
			)
		return gs.compute_custom_ship_stats(
			int(gs.selected_weight_class),
			int(gs.selected_hull_tier),
			int(gs.selected_engine_tier),
			int(gs.selected_rcs_tier),
			int(gs.selected_hms_tier)
		)
	return {"league": "D", "pi": 100, "build_code": ""}


func _get_ship_weight_class_index() -> int:
	if _ship != null and "installed_hull" in _ship and _ship.installed_hull != null:
		return clampi(int(_ship.installed_hull.size_class), 0, 2)
	return 0


func _current_record_key() -> String:
	var t_type: int = int(_track.active_track_type) if (_track != null and "active_track_type" in _track) else 1
	var seed_val: int = int(_track.active_seed) if (_track != null and "active_seed" in _track) else 0
	var league: String = str(_get_ship_build_stats().get("league", "D"))
	return "%d_%d_L%s" % [t_type, seed_val, league]


func _get_ship_tier() -> int:
	if _ship != null and "installed_thruster" in _ship and _ship.installed_thruster != null:
		return clampi(int(_ship.installed_thruster.tech_tier), 1, 4)
	return 1


func _get_ship_weight_class_label() -> String:
	if _ship != null and "installed_hull" in _ship and _ship.installed_hull != null:
		match int(_ship.installed_hull.size_class):
			0:
				return "Small (Dart)"
			1:
				return "Medium (Vector)"
			2:
				return "Large (Titan)"
	return "Custom"


func _update_hud() -> void:
	if _timer_label != null:
		_timer_label.text = format_time(race_time)

	if _status_label != null:
		if _watch_ghost_mode:
			var g_cls := str(_active_ghost_meta.get("ship_class", "Ghost"))
			var g_code := str(_active_ghost_meta.get("build_code", ""))
			var g_lg := str(_active_ghost_meta.get("league", "D"))
			var g_time := float(_active_ghost_meta.get("time", 0.0))
			_status_label.text = "GHOST REPLAY  |  %s [%s] (%s)  |  TARGET %s" % [g_cls, g_code, g_lg, format_time(g_time)]
		else:
			var cp_text := (
				"FINISH ARMED"
				if next_gate_index >= total_checkpoints
				else "CP %d / %d" % [next_gate_index, total_checkpoints]
			)
			var build_stats := _get_ship_build_stats()
			var league: String = str(build_stats.get("league", "D"))
			var pi: int = int(build_stats.get("pi", 100))
			var gs := get_node_or_null("/root/GameState")
			var is_explicit_target := (
				gs != null
				and "challenge_mode" in gs
				and (int(gs.challenge_mode) == int(gs.ChallengeMode.RACE_GHOST) or int(gs.challenge_mode) == int(gs.ChallengeMode.RACE_TIME))
				and not _active_target_meta.is_empty()
			)
			if is_explicit_target:
				var t_lg := str(_active_target_meta.get("league", league))
				var t_val := float(_active_target_meta.get("time", 0.0))
				var mode_tag := "GHOST" if int(gs.challenge_mode) == int(gs.ChallengeMode.RACE_GHOST) else "TIME"
				var t_str: String = str(gs.format_time_ms(t_val))
				_status_label.text = "%s   |   %s %d   |   VS %s (%s): %s" % [cp_text, league, pi, mode_tag, t_lg, t_str]
			else:
				_status_label.text = "%s   |   %s %d" % [cp_text, league, pi]

	if _backup_drones_label != null:
		_backup_drones_label.text = "Backup Drones: %d" % backup_drones
		if backup_drones > 0:
			_backup_drones_label.add_theme_color_override("font_color", Color(0.84, 0.94, 1.0, 0.95))
		else:
			_backup_drones_label.add_theme_color_override("font_color", Color(0.55, 0.60, 0.66, 0.78))

	if _countdown_label != null:
		if state == RaceState.COUNTDOWN_INITIAL:
			var digit := maxi(int(ceil(countdown_remaining)), 1)
			_countdown_label.visible = true
			_countdown_label.text = str(digit)
			_countdown_label.add_theme_color_override("font_color", Color(1.0, 0.85, 0.25, 1.0))
		elif state == RaceState.COUNTDOWN_RESTART or state == RaceState.COUNTDOWN_RESPAWN:
			_countdown_label.visible = true
			_countdown_label.text = "READY"
			_countdown_label.add_theme_color_override("font_color", Color(1.0, 0.85, 0.25, 1.0))
		elif state == RaceState.WRECKED:
			_countdown_label.visible = true
			_countdown_label.text = _wreck_reason_text if not _wreck_reason_text.is_empty() else "SIGNAL LOST"
			_countdown_label.add_theme_color_override("font_color", Color(1.0, 0.25, 0.22, 1.0))
		elif _go_banner_timer > 0.0:
			var alpha := clampf(_go_banner_timer / maxf(go_banner_duration, 0.01), 0.0, 1.0)
			_countdown_label.visible = true
			_countdown_label.text = "GO!"
			_countdown_label.add_theme_color_override("font_color", Color(0.32, 1.0, 0.65, alpha))
		else:
			_countdown_label.visible = false


static func format_time(seconds: float) -> String:
	var clamped := maxf(seconds, 0.0)
	var mins := int(floor(clamped / 60.0))
	var secs := int(floor(fmod(clamped, 60.0)))
	var hundredths := int(floor(fmod(clamped * 100.0, 100.0)))
	return "%02d:%02d.%02d" % [mins, secs, hundredths]


func _make_panel_style(border_col: Color = Color(0.25, 0.75, 1.0, 0.45)) -> StyleBoxFlat:
	var sb := StyleBoxFlat.new()
	sb.bg_color = Color(0.04, 0.06, 0.10, 0.78)
	sb.border_width_left = 1
	sb.border_width_top = 1
	sb.border_width_right = 1
	sb.border_width_bottom = 1
	sb.border_color = border_col
	sb.corner_radius_top_left = 6
	sb.corner_radius_top_right = 6
	sb.corner_radius_bottom_right = 6
	sb.corner_radius_bottom_left = 6
	sb.content_margin_left = 16.0
	sb.content_margin_top = 10.0
	sb.content_margin_right = 16.0
	sb.content_margin_bottom = 10.0
	return sb


func _build_ui() -> void:
	# 1. Top-Center Race Timer & Checkpoint Panel
	_timer_panel = PanelContainer.new()
	_timer_panel.name = "RaceTimerPanel"
	_timer_panel.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_timer_panel.anchor_left = 0.5
	_timer_panel.anchor_right = 0.5
	_timer_panel.anchor_top = 0.0
	_timer_panel.anchor_bottom = 0.0
	_timer_panel.offset_left = -180.0
	_timer_panel.offset_right = 180.0
	_timer_panel.offset_top = 20.0
	_timer_panel.offset_bottom = 92.0
	_timer_panel.grow_horizontal = Control.GROW_DIRECTION_BOTH
	_timer_panel.add_theme_stylebox_override("panel", _make_panel_style())
	add_child(_timer_panel)

	var timer_vbox := VBoxContainer.new()
	timer_vbox.alignment = BoxContainer.ALIGNMENT_CENTER
	timer_vbox.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_timer_panel.add_child(timer_vbox)

	_timer_label = Label.new()
	_timer_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_timer_label.add_theme_font_size_override("font_size", 32)
	_timer_label.add_theme_color_override("font_color", Color(0.92, 0.98, 1.0, 1.0))
	_timer_label.text = "00:00.00"
	timer_vbox.add_child(_timer_label)

	_status_label = Label.new()
	_status_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_status_label.add_theme_font_size_override("font_size", 14)
	_status_label.add_theme_color_override("font_color", Color(0.62, 0.86, 1.0, 0.92))
	_status_label.text = "CP 0 / 10   |   BEST: --:--.--"
	timer_vbox.add_child(_status_label)

	# 2. Top-Middle Millisecond Checkpoint Split Delta (continuous grey -> green / red)
	_split_delta_label = Label.new()
	_split_delta_label.name = "SplitDeltaLabel"
	_split_delta_label.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_split_delta_label.anchor_left = 0.5
	_split_delta_label.anchor_right = 0.5
	_split_delta_label.anchor_top = 0.0
	_split_delta_label.anchor_bottom = 0.0
	_split_delta_label.offset_left = -220.0
	_split_delta_label.offset_right = 220.0
	_split_delta_label.offset_top = 98.0
	_split_delta_label.offset_bottom = 136.0
	_split_delta_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_split_delta_label.add_theme_font_size_override("font_size", 28)
	_split_delta_label.add_theme_color_override("font_outline_color", Color(0.02, 0.03, 0.06, 0.90))
	_split_delta_label.add_theme_constant_override("outline_size", 5)
	_split_delta_label.text = ""
	_split_delta_label.visible = false
	add_child(_split_delta_label)

	# 3. Secondary Status / Damage / Checkpoint Info Flash Label
	_split_label = Label.new()
	_split_label.name = "SplitFlashLabel"
	_split_label.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_split_label.anchor_left = 0.5
	_split_label.anchor_right = 0.5
	_split_label.anchor_top = 0.0
	_split_label.anchor_bottom = 0.0
	_split_label.offset_left = -260.0
	_split_label.offset_right = 260.0
	_split_label.offset_top = 138.0
	_split_label.offset_bottom = 166.0
	_split_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_split_label.add_theme_font_size_override("font_size", 17)
	_split_label.text = ""
	add_child(_split_label)

	# 3. Center Countdown Banner ("3", "2", "1", "READY", "GO!")
	_countdown_label = Label.new()
	_countdown_label.name = "CountdownLabel"
	_countdown_label.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_countdown_label.anchor_left = 0.5
	_countdown_label.anchor_right = 0.5
	_countdown_label.anchor_top = 0.36
	_countdown_label.anchor_bottom = 0.36
	_countdown_label.offset_left = -220.0
	_countdown_label.offset_right = 220.0
	_countdown_label.offset_top = -50.0
	_countdown_label.offset_bottom = 50.0
	_countdown_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_countdown_label.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	_countdown_label.add_theme_font_size_override("font_size", 76)
	_countdown_label.add_theme_color_override("font_outline_color", Color(0.0, 0.0, 0.0, 0.85))
	_countdown_label.add_theme_constant_override("outline_size", 8)
	_countdown_label.visible = false
	add_child(_countdown_label)

	# 3b. Bottom-Center Backup Drone Stock Readout directly above HeatGaugePanel
	_backup_drones_label = Label.new()
	_backup_drones_label.name = "BackupDronesLabel"
	_backup_drones_label.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_backup_drones_label.anchor_left = 0.5
	_backup_drones_label.anchor_right = 0.5
	_backup_drones_label.anchor_top = 1.0
	_backup_drones_label.anchor_bottom = 1.0
	_backup_drones_label.offset_left = -200.0
	_backup_drones_label.offset_right = 200.0
	_backup_drones_label.offset_top = -96.0
	_backup_drones_label.offset_bottom = -72.0
	_backup_drones_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_backup_drones_label.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	_backup_drones_label.add_theme_font_size_override("font_size", 16)
	_backup_drones_label.add_theme_color_override("font_color", Color(0.84, 0.94, 1.0, 0.95))
	_backup_drones_label.add_theme_color_override("font_outline_color", Color(0.0, 0.0, 0.0, 0.85))
	_backup_drones_label.add_theme_constant_override("outline_size", 4)
	_backup_drones_label.text = "Backup Drones: %d" % starting_backup_drones
	add_child(_backup_drones_label)

	# 4. Centered Pause Menu Overlay (Gamepad + Mouse navigable; active while SceneTree is paused)
	_pause_panel = PanelContainer.new()
	_pause_panel.name = "PausePanel"
	_pause_panel.anchor_left = 0.5
	_pause_panel.anchor_right = 0.5
	_pause_panel.anchor_top = 0.5
	_pause_panel.anchor_bottom = 0.5
	_pause_panel.offset_left = -210.0
	_pause_panel.offset_right = 210.0
	_pause_panel.offset_top = -195.0
	_pause_panel.offset_bottom = 195.0
	_pause_panel.grow_horizontal = Control.GROW_DIRECTION_BOTH
	_pause_panel.grow_vertical = Control.GROW_DIRECTION_BOTH
	_pause_panel.add_theme_stylebox_override("panel", _make_panel_style(Color(0.35, 0.82, 1.0, 0.78)))
	_pause_panel.visible = false
	add_child(_pause_panel)

	var pause_vbox := VBoxContainer.new()
	pause_vbox.alignment = BoxContainer.ALIGNMENT_CENTER
	pause_vbox.add_theme_constant_override("separation", 12)
	_pause_panel.add_child(pause_vbox)

	var pause_title := Label.new()
	pause_title.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	pause_title.add_theme_font_size_override("font_size", 32)
	pause_title.add_theme_color_override("font_color", Color(0.90, 0.97, 1.0, 1.0))
	pause_title.text = "PAUSED"
	pause_vbox.add_child(pause_title)

	_btn_pause_resume = Button.new()
	_btn_pause_resume.text = "Resume"
	_btn_pause_resume.custom_minimum_size = Vector2(260.0, 44.0)
	_btn_pause_resume.pressed.connect(func() -> void: set_paused(false))
	pause_vbox.add_child(_btn_pause_resume)

	_btn_pause_control_style = Button.new()
	_btn_pause_control_style.text = "Control Style: Point"
	_btn_pause_control_style.custom_minimum_size = Vector2(260.0, 44.0)
	_btn_pause_control_style.pressed.connect(_on_pause_control_style_pressed)
	pause_vbox.add_child(_btn_pause_control_style)

	_btn_pause_telemetry = Button.new()
	_btn_pause_telemetry.text = "Show Telemetry: OFF"
	_btn_pause_telemetry.custom_minimum_size = Vector2(260.0, 44.0)
	_btn_pause_telemetry.pressed.connect(_on_pause_telemetry_pressed)
	pause_vbox.add_child(_btn_pause_telemetry)

	_btn_pause_restart = Button.new()
	_btn_pause_restart.text = "Restart"
	_btn_pause_restart.custom_minimum_size = Vector2(260.0, 44.0)
	_btn_pause_restart.pressed.connect(_on_restart_pressed)
	pause_vbox.add_child(_btn_pause_restart)

	_btn_pause_menu = Button.new()
	_btn_pause_menu.text = "Main Menu"
	_btn_pause_menu.custom_minimum_size = Vector2(260.0, 44.0)
	_btn_pause_menu.pressed.connect(_on_main_menu_pressed)
	pause_vbox.add_child(_btn_pause_menu)

	# 5. Centered Race Finish Overlay (Gamepad + Mouse navigable)
	_finish_panel = PanelContainer.new()
	_finish_panel.name = "FinishPanel"
	_finish_panel.anchor_left = 0.5
	_finish_panel.anchor_right = 0.5
	_finish_panel.anchor_top = 0.5
	_finish_panel.anchor_bottom = 0.5
	_finish_panel.offset_left = -240.0
	_finish_panel.offset_right = 240.0
	_finish_panel.offset_top = -145.0
	_finish_panel.offset_bottom = 145.0
	_finish_panel.grow_horizontal = Control.GROW_DIRECTION_BOTH
	_finish_panel.grow_vertical = Control.GROW_DIRECTION_BOTH
	_finish_panel.add_theme_stylebox_override("panel", _make_panel_style(Color(0.32, 1.0, 0.72, 0.75)))
	_finish_panel.visible = false
	add_child(_finish_panel)

	var fin_vbox := VBoxContainer.new()
	fin_vbox.alignment = BoxContainer.ALIGNMENT_CENTER
	fin_vbox.add_theme_constant_override("separation", 12)
	_finish_panel.add_child(fin_vbox)

	_finish_title_label = Label.new()
	_finish_title_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_finish_title_label.add_theme_font_size_override("font_size", 26)
	_finish_title_label.text = "FINISH!"
	fin_vbox.add_child(_finish_title_label)

	_finish_time_label = Label.new()
	_finish_time_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_finish_time_label.add_theme_font_size_override("font_size", 42)
	_finish_time_label.add_theme_color_override("font_color", Color(0.95, 0.99, 1.0, 1.0))
	_finish_time_label.text = "00:00.00"
	fin_vbox.add_child(_finish_time_label)

	_finish_details_label = Label.new()
	_finish_details_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_finish_details_label.add_theme_font_size_override("font_size", 16)
	_finish_details_label.add_theme_color_override("font_color", Color(0.76, 0.90, 1.0, 0.95))
	fin_vbox.add_child(_finish_details_label)

	var btn_row := HBoxContainer.new()
	btn_row.alignment = BoxContainer.ALIGNMENT_CENTER
	btn_row.add_theme_constant_override("separation", 16)
	fin_vbox.add_child(btn_row)

	_btn_restart = Button.new()
	_btn_restart.text = "Restart"
	_btn_restart.custom_minimum_size = Vector2(140.0, 42.0)
	_btn_restart.pressed.connect(_on_restart_pressed)
	btn_row.add_child(_btn_restart)

	_btn_race_ghost = Button.new()
	_btn_race_ghost.text = "Race vs. Ghost"
	_btn_race_ghost.custom_minimum_size = Vector2(150.0, 42.0)
	_btn_race_ghost.visible = false
	_btn_race_ghost.pressed.connect(_on_race_ghost_pressed)
	btn_row.add_child(_btn_race_ghost)

	_btn_main_menu = Button.new()
	_btn_main_menu.text = "Main Menu"
	_btn_main_menu.custom_minimum_size = Vector2(140.0, 42.0)
	_btn_main_menu.pressed.connect(_on_main_menu_pressed)
	btn_row.add_child(_btn_main_menu)

	_finish_note_label = Label.new()
	_finish_note_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_finish_note_label.add_theme_font_size_override("font_size", 13)
	_finish_note_label.add_theme_color_override("font_color", Color(1.0, 0.82, 0.35, 0.9))
	_finish_note_label.text = ""
	fin_vbox.add_child(_finish_note_label)
