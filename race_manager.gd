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

signal race_finished(result: Dictionary)

enum RaceState {
	COUNTDOWN_INITIAL,
	COUNTDOWN_RESTART,
	COUNTDOWN_RESPAWN,
	RACING,
	WRECKED,
	WATCHING_GHOST,
	SPECTATING_AI,
	TEST_RANGE,
	FINISHED,
}

const GhostDroneScript = preload("res://ghost_drone.gd")
const AIShipScript = preload("res://ai_ship.gd")
const ShipBaseScript = preload("res://ship_base.gd")
const TargetStatusOverlayScript = preload("res://target_status_overlay.gd")
const AI_PILOT_PROFILES: Array[Dictionary] = [
	{"name": "Vega",    "skill": 0.90, "aggression": 0.72, "consistency": 0.85, "tint": Color(1.0, 0.76, 0.28, 1.0)},
	{"name": "Kestrel", "skill": 0.82, "aggression": 0.84, "consistency": 0.65, "tint": Color(1.0, 0.42, 0.36, 1.0)},
	{"name": "Orion",   "skill": 0.74, "aggression": 0.52, "consistency": 0.82, "tint": Color(0.48, 1.0, 0.44, 1.0)},
	{"name": "Nyx",     "skill": 0.66, "aggression": 0.88, "consistency": 0.44, "tint": Color(0.84, 0.50, 1.0, 1.0)},
	{"name": "Draco",   "skill": 0.52, "aggression": 0.48, "consistency": 0.48, "tint": Color(0.45, 0.88, 1.0, 1.0)},
]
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
var _starting_stocks_this_race: int = 3
var _player_dnf: bool = false
var _dnf_overlay_timer: float = 0.0
var _last_race_result: Dictionary = {}
var is_paused: bool = false

# Ghost recording, target splits & playback state
var _ghost_drone: Node2D = null
var _active_ghost_meta: Dictionary = {}
var _active_target_meta: Dictionary = {}
var _watch_ghost_mode: bool = false
var _spectate_ai_mode: bool = false
var _test_range_mode: bool = false
var _spectate_ai_index: int = 0
var _spectate_auto_switch_timer: float = 0.0
var _recorded_frames: Array = []
var _recorded_splits: Array[float] = []
var _ghost_sample_accum: float = 0.0
var _ai_rivals: Array[RigidBody2D] = []
var _target_drones: Array[RigidBody2D] = []
var _target_spawn_counter: int = 0

# UI Nodes (built programmatically inside this full-rect Control so scene stays lightweight)
var _timer_panel: PanelContainer = null
var _timer_label: Label = null
var _status_label: Label = null
var _split_delta_label: Label = null
var _split_label: Label = null
var _countdown_label: Label = null
var _backup_drones_label: Label = null
var _standings_panel: PanelContainer = null
var _standings_label: Label = null
var _pause_panel: PanelContainer = null
var _btn_pause_resume: Button = null
var _btn_pause_control_style: Button = null
var _btn_pause_auto_fire: Button = null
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


func _clear_ai_rivals() -> void:
	for ai in _ai_rivals:
		if is_instance_valid(ai):
			if ai.has_method("clear_debris"):
				ai.clear_debris()
			ai.queue_free()
	_ai_rivals.clear()


func clear_target_drones() -> void:
	for td in _target_drones:
		if is_instance_valid(td):
			if td.has_method("clear_debris"):
				td.clear_debris()
			td.queue_free()
	_target_drones.clear()
	if _ship != null and _ship.has_method("clear_debris"):
		_ship.clear_debris()
	if _ship != null and _ship.get_parent() != null:
		var fx := _ship.get_parent().get_node_or_null("WeaponFXLayer")
		if fx != null and fx.has_method("clear_all"):
			fx.clear_all()


func spawn_target_drone(size_idx: int = -1, tier: int = -1, world_pos: Variant = null, drifting: bool = false) -> RigidBody2D:
	if _ship == null or _ship.get_parent() == null:
		return null
	var presets: Array[Vector2i] = [
		Vector2i(0, 1), # Small Dart T1
		Vector2i(1, 2), # Medium Vector T2
		Vector2i(2, 1), # Large Titan T1
		Vector2i(0, 3), # Small Dart T3
	]
	var preset: Vector2i = presets[_target_spawn_counter % presets.size()]
	var s_idx := clampi(size_idx if size_idx >= 0 else preset.x, 0, 2)
	var t_num := clampi(tier if tier >= 1 else preset.y, 1, 4)
	_target_spawn_counter += 1

	var spawn_p: Vector2
	if world_pos is Vector2:
		spawn_p = world_pos as Vector2
	else:
		var fwd := Vector2.UP.rotated(_ship.global_rotation)
		var jitter := Vector2.RIGHT.rotated(_ship.global_rotation) * randf_range(-28.0, 28.0)
		spawn_p = _ship.global_position + fwd * 260.0 + jitter

	var td := RigidBody2D.new()
	td.name = ("MovingTarget_%d" if drifting else "TargetDrone_%d") % _target_spawn_counter
	td.gravity_scale = 0.0
	td.linear_damp = 0.0
	td.angular_damp = 0.0
	td.continuous_cd = RigidBody2D.CCD_MODE_CAST_RAY
	td.set_script(ShipBaseScript)
	td.starting_ship = s_idx
	td.starting_tier = t_num
	td.add_to_group("target_drones")

	var world_parent := _ship.get_parent()
	if world_parent.is_node_ready():
		world_parent.add_child(td)
	else:
		world_parent.add_child.call_deferred(td)

	td.equip_size_and_tiers(s_idx, t_num, t_num, t_num, t_num)
	td.place_at_spawn(spawn_p, 0.0, true, true, false)
	if drifting:
		var perp := Vector2.RIGHT.rotated(_ship.global_rotation) * (1.0 if (_target_spawn_counter % 2 == 0) else -1.0)
		td.linear_velocity = perp * randf_range(160.0, 260.0)
		td.angular_velocity = randf_range(-0.6, 0.6)
	td.controls_locked = true
	td.hold_at_start = false
	if "_active_hull_node" in td and td._active_hull_node != null:
		td._active_hull_node.modulate = Color(1.0, 0.62, 0.44, 1.0)
	var overlay := Node2D.new()
	overlay.name = "TargetStatusOverlay"
	overlay.set_script(TargetStatusOverlayScript)
	td.add_child(overlay)
	if td.has_signal("module_overheated"):
		td.module_overheated.connect(_on_target_drone_module_overheated.bind(td))
	if td.has_signal("module_detached"):
		td.module_detached.connect(_on_target_drone_module_detached.bind(td))
	if td.has_signal("ship_wrecked"):
		td.ship_wrecked.connect(_on_target_drone_wrecked.bind(td))
	_target_drones.append(td)
	return td


func _on_target_drone_module_overheated(mod_name: String, temp_c: float, td: RigidBody2D) -> void:
	if state != RaceState.TEST_RANGE or _split_label == null:
		return
	var label_name := td.name.to_upper() if is_instance_valid(td) else "TARGET"
	_split_label.text = "%s: %s MELTED! (%.0f°C)" % [label_name, mod_name.to_upper(), temp_c]
	_split_label.add_theme_color_override("font_color", Color(1.0, 0.44, 0.16, 1.0))
	_split_flash_timer = 2.0


func _on_target_drone_module_detached(mod_name: String, _impact_g: float, td: RigidBody2D) -> void:
	if state != RaceState.TEST_RANGE or _split_label == null:
		return
	var label_name := td.name.to_upper() if is_instance_valid(td) else "TARGET"
	_split_label.text = "%s: %s DESTROYED!" % [label_name, mod_name.to_upper()]
	_split_label.add_theme_color_override("font_color", Color(1.0, 0.78, 0.30, 1.0))
	_split_flash_timer = 1.6


func _on_target_drone_wrecked(reason: String, _impact_g: float, td: RigidBody2D) -> void:
	if state != RaceState.TEST_RANGE or _split_label == null:
		return
	var label_name := td.name.to_upper() if is_instance_valid(td) else "TARGET"
	_split_label.text = "%s DISABLED — %s!" % [label_name, reason.to_upper()]
	_split_label.add_theme_color_override("font_color", Color(1.0, 0.28, 0.22, 1.0))
	_split_flash_timer = 2.4


func _compute_grid_slot_transform(slot_index: int) -> Dictionary:
	var spawn_pos: Vector2 = _track.get_spawn_position()
	var spawn_rot: float = _track.get_spawn_rotation()
	var row: int = slot_index / 2
	var col: int = slot_index % 2
	var lat_sign: float = -1.0 if col == 0 else 1.0
	var lat_offset_px: float = 52.0
	if row == 0 or not _track.has_method("sample_centerline_at_arc"):
		var right_dir := Vector2.RIGHT.rotated(spawn_rot)
		var fwd_dir := Vector2.UP.rotated(spawn_rot)
		return {
			"pos": spawn_pos + right_dir * (lat_sign * lat_offset_px) - fwd_dir * (float(row) * 95.0),
			"rot": spawn_rot,
		}
	var start_arc := 0.0
	if _track.has_method("project_world_to_track"):
		var proj: Dictionary = _track.project_world_to_track(spawn_pos)
		if bool(proj.get("valid", false)):
			start_arc = float(proj["arc_px"])
	var samp: Dictionary = _track.sample_centerline_at_arc(start_arc - float(row) * 95.0)
	var c_pos: Vector2 = samp["pos_world"] as Vector2
	var c_tan: Vector2 = samp["tangent"] as Vector2
	var c_right: Vector2 = samp["right_normal"] as Vector2
	var half_w: float = float(samp.get("half_width_px", 180.0))
	var safe_lat := minf(lat_offset_px, maxf(half_w * 0.42, 34.0))
	return {
		"pos": c_pos + c_right * (lat_sign * safe_lat),
		"rot": c_tan.angle() + PI * 0.5,
	}


func _get_active_backup_stock_limit() -> int:
	var gs := get_node_or_null("/root/GameState")
	if gs != null and "selected_backup_drones" in gs:
		return maxi(int(gs.selected_backup_drones), 0)
	return maxi(starting_backup_drones, 0)


func _spawn_exhibition_ai_rival() -> void:
	_clear_ai_rivals()
	if _watch_ghost_mode or _ship == null or _ship.get_parent() == null or _track == null:
		return
	var gs := get_node_or_null("/root/GameState")
	if gs == null:
		return
	var ai_count := 0
	if gs.has_method("get_effective_ai_rival_count"):
		ai_count = int(gs.get_effective_ai_rival_count())
	elif "exhibition_ai_rival" in gs and bool(gs.exhibition_ai_rival):
		ai_count = 1
	if _spectate_ai_mode and ai_count <= 0:
		ai_count = 5
	ai_count = clampi(ai_count, 0, AI_PILOT_PROFILES.size())
	if ai_count <= 0:
		return

	var slot_offset := 0 if _spectate_ai_mode else 1
	if not _spectate_ai_mode:
		var p_slot := _compute_grid_slot_transform(0)
		_ship.place_at_spawn(p_slot["pos"] as Vector2, float(p_slot["rot"]), true)
		_ship.controls_locked = true
		_ship.hold_at_start = true

	var tiers: Dictionary = _ship.get_build_tiers() if _ship.has_method("get_build_tiers") else {
		"size_idx": 0, "hull_tier": 1, "engine_tier": 1, "rcs_tier": 1, "hms_tier": 1
	}
	var world_parent := _ship.get_parent()
	var seed_base: int = int(Time.get_ticks_usec() % 1000000)

	var active_stocks := _get_active_backup_stock_limit()
	for i in range(ai_count):
		var prof: Dictionary = AI_PILOT_PROFILES[i % AI_PILOT_PROFILES.size()]
		var grid_slot := _compute_grid_slot_transform(slot_offset + i)
		var ai := RigidBody2D.new()
		ai.name = "AIRival_%d" % (i + 1)
		ai.gravity_scale = 0.0
		ai.linear_damp = 0.0
		ai.angular_damp = 0.0
		ai.continuous_cd = RigidBody2D.CCD_MODE_CAST_RAY
		ai.set_script(AIShipScript)
		ai.add_to_group("ai_ships")

		ai.starting_ship = int(tiers["size_idx"])
		ai.starting_tier = int(tiers["hull_tier"])

		if world_parent.is_node_ready():
			world_parent.add_child(ai)
		else:
			world_parent.add_child.call_deferred(ai)

		ai.track_node = _track
		ai.configure_pilot(
			str(prof["name"]),
			float(prof["skill"]),
			float(prof["aggression"]),
			float(prof["consistency"]),
			active_stocks,
			prof["tint"] as Color,
			seed_base + (i + 1) * 7919
		)
		ai.equip_size_and_tiers(
			int(tiers["size_idx"]),
			int(tiers["hull_tier"]),
			int(tiers["engine_tier"]),
			int(tiers["rcs_tier"]),
			int(tiers["hms_tier"])
		)
		ai.reset_ai_race_state(grid_slot["pos"] as Vector2, float(grid_slot["rot"]), active_stocks)
		ai.controls_locked = true
		ai.hold_at_start = true
		if ai.has_signal("ai_respawned") and not ai.ai_respawned.is_connected(_on_ai_respawned):
			ai.ai_respawned.connect(_on_ai_respawned)
		_ai_rivals.append(ai)

	_spectate_ai_index = 0
	_spectate_auto_switch_timer = 0.0


func get_spectated_ai() -> RigidBody2D:
	if not _spectate_ai_mode or _ai_rivals.is_empty():
		return null
	var idx := clampi(_spectate_ai_index, 0, _ai_rivals.size() - 1)
	var candidate := _ai_rivals[idx]
	if is_instance_valid(candidate):
		return candidate
	return null


func cycle_spectate_ai(step: int) -> RigidBody2D:
	if not _spectate_ai_mode or _ai_rivals.is_empty():
		return null
	var n := _ai_rivals.size()
	var dir := 1 if step >= 0 else -1
	for tries in range(n):
		var cand_idx := posmod(_spectate_ai_index + dir * (tries + 1), n)
		var cand := _ai_rivals[cand_idx]
		if is_instance_valid(cand):
			_spectate_ai_index = cand_idx
			_spectate_auto_switch_timer = 0.0
			_snap_camera_to_spectated_ai()
			_update_hud()
			return cand
	return get_spectated_ai()


func _snap_camera_to_spectated_ai() -> void:
	var target := get_spectated_ai()
	if target == null or _ship == null:
		return
	_ship.global_position = target.global_position
	var cam := _ship.get_node_or_null("Camera2D")
	if cam != null and cam.has_method("reset_snap"):
		cam.reset_snap()


func _on_ai_respawned(ai_ship: Node2D, _from_world_pos: Vector2, hold_s: float) -> void:
	if not _spectate_ai_mode or _ship == null or ai_ship != get_spectated_ai():
		return
	var cam := _ship.get_node_or_null("Camera2D")
	var cam_from_world := _ship.global_position
	var cam_from_zoom := 1.0
	if cam != null:
		if cam.has_method("get_camera_world_center"):
			cam_from_world = cam.get_camera_world_center()
		cam_from_zoom = cam.zoom.x
	_ship.global_position = ai_ship.global_position
	if cam != null and cam.has_method("start_respawn_swoop"):
		cam.start_respawn_swoop(cam_from_world, cam_from_zoom, maxf(hold_s, 0.35))


func _is_ai_dnf(ai: RigidBody2D) -> bool:
	if not is_instance_valid(ai):
		return true
	if "is_dnf" in ai and bool(ai.is_dnf):
		return true
	var wrecked: bool = ("is_wrecked" in ai and bool(ai.is_wrecked))
	var backups: int = int(ai.ai_backup_drones) if ("ai_backup_drones" in ai) else 0
	var done: bool = ("lap_completed" in ai and bool(ai.lap_completed))
	return wrecked and backups <= 0 and not done


func _compute_live_standings() -> Array[Dictionary]:
	var entries: Array[Dictionary] = []
	var track_len := 10000.0
	if _track != null and "centerline_total_length" in _track:
		track_len = maxf(float(_track.centerline_total_length), 1.0)

	if not _spectate_ai_mode and not _watch_ghost_mode and _ship != null:
		var p_arc := 0.0
		if _track != null and _track.has_method("project_world_to_track"):
			var p_proj: Dictionary = _track.project_world_to_track(_ship.global_position)
			if bool(p_proj.get("valid", false)):
				p_arc = float(p_proj["arc_px"])
		var p_done := (state == RaceState.FINISHED and not _player_dnf)
		var p_dnf := (_player_dnf or (state == RaceState.WRECKED and backup_drones <= 0))
		entries.append({
			"node": _ship,
			"is_player": true,
			"name": "YOU",
			"finished": p_done,
			"finish_time": race_time if p_done else INF,
			"dnf": p_dnf,
			"gate": next_gate_index,
			"progress": float(next_gate_index) * track_len + p_arc,
			"respawns": maxi(_starting_stocks_this_race - backup_drones, 0),
			"mistakes": 0,
		})

	for ai in _ai_rivals:
		if not is_instance_valid(ai):
			continue
		var a_done: bool = bool(ai.lap_completed) if ("lap_completed" in ai) else false
		var a_ft: float = float(ai.lap_time_s) if ("lap_time_s" in ai) else INF
		var a_gate: int = int(ai.next_gate_index) if ("next_gate_index" in ai) else 0
		var a_arc: float = float(ai.current_arc_px) if ("current_arc_px" in ai) else 0.0
		var a_dnf := _is_ai_dnf(ai)
		entries.append({
			"node": ai,
			"is_player": false,
			"name": str(ai.pilot_name) if ("pilot_name" in ai) else ai.name,
			"finished": a_done,
			"finish_time": a_ft if a_done else INF,
			"dnf": a_dnf,
			"gate": a_gate,
			"progress": float(a_gate) * track_len + a_arc,
			"respawns": int(ai.respawn_count) if ("respawn_count" in ai) else 0,
			"mistakes": int(ai.mistake_count) if ("mistake_count" in ai) else 0,
		})

	entries.sort_custom(func(a: Dictionary, b: Dictionary) -> bool:
		if bool(a["finished"]) != bool(b["finished"]):
			return bool(a["finished"])
		if bool(a["finished"]) and bool(b["finished"]):
			return float(a["finish_time"]) < float(b["finish_time"])
		if bool(a["dnf"]) != bool(b["dnf"]):
			return not bool(a["dnf"])
		if int(a["gate"]) != int(b["gate"]):
			return int(a["gate"]) > int(b["gate"])
		return float(a["progress"]) > float(b["progress"])
	)
	return entries


func _set_player_hud_visibility(show_player_hud: bool) -> void:
	if _backup_drones_label != null:
		_backup_drones_label.visible = show_player_hud
	if _ship != null:
		var heat_panel := _ship.get_node_or_null("TelemetryLayer/HeatGaugePanel") as CanvasItem
		if heat_panel != null:
			heat_panel.visible = show_player_hud or _test_range_mode
		var mm_panel := _ship.get_node_or_null("TelemetryLayer/MinimapPanel") as CanvasItem
		if mm_panel != null:
			mm_panel.visible = not _test_range_mode
		var ctrl_lbl := _ship.get_node_or_null("TelemetryLayer/ControlsPanel/ControlsLabel") as Label
		if ctrl_lbl != null:
			if _test_range_mode:
				ctrl_lbl.text = (
					"L-Stick: Aim | RT: Thruster\n"
					+ "LT / Space: Fire Weapons\n"
					+ "R-Stick: Aim Turrets\n"
					+ "A: Overburn | LB: Stabilize\n"
					+ "Y / T: Spawn Target Drone\n"
					+ "X / C: Clear Targets & Debris\n"
					+ "Select: Refill & Reset\n"
					+ "Start: Pause / Menu"
				)
			elif _spectate_ai_mode:
				ctrl_lbl.text = (
					"LB / RB (or Q / E): Switch AI Cam\n"
					+ "D-Pad L/R or Tab: Switch AI Cam\n"
					+ "Select: Restart AI Race\n"
					+ "Start: Pause / Menu"
				)
			elif _watch_ghost_mode:
				ctrl_lbl.text = (
					"Select: Replay Ghost\n"
					+ "Start: Pause / Menu"
				)
			elif _ship.has_method("_refresh_controls_hint"):
				_ship._refresh_controls_hint()


func begin_race(is_restart: bool) -> void:
	if _track != null and "checkpoint_count" in _track:
		total_checkpoints = maxi(int(_track.checkpoint_count), 1)

	var gs := get_node_or_null("/root/GameState")
	_watch_ghost_mode = bool(gs.watch_ghost_mode) if (gs != null and "watch_ghost_mode" in gs) else false
	_test_range_mode = (
		not _watch_ghost_mode
		and gs != null
		and "test_range_mode" in gs
		and bool(gs.test_range_mode)
	)
	_spectate_ai_mode = (
		not _watch_ghost_mode
		and not _test_range_mode
		and gs != null
		and "spectate_ai_mode" in gs
		and bool(gs.spectate_ai_mode)
	)

	next_gate_index = 0
	race_time = 0.0
	_starting_stocks_this_race = _get_active_backup_stock_limit()
	backup_drones = _starting_stocks_this_race
	_player_dnf = false
	_dnf_overlay_timer = 0.0
	_last_race_result = {}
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

	if _test_range_mode:
		_clear_ghost_drone()
		_clear_ai_rivals()
		clear_target_drones()
		_target_spawn_counter = 0
		_set_player_hud_visibility(false)
		if _ship != null:
			if _ship.has_method("set_spectator_hidden"):
				_ship.set_spectator_hidden(false)
			_ship.place_at_spawn(Vector2.ZERO, 0.0, true, true, true)
			_ship.controls_locked = false
			_ship.hold_at_start = false
		# Spawn 3 stationary target drones ahead in open deep space (Small T1, Medium T2, Large T1)
		spawn_target_drone(0, 1, Vector2(-150.0, -250.0))
		spawn_target_drone(1, 2, Vector2(0.0, -280.0))
		spawn_target_drone(2, 1, Vector2(170.0, -250.0))
		state = RaceState.TEST_RANGE
		countdown_remaining = 0.0
		if _finish_panel != null:
			_finish_panel.visible = false
		if _pause_panel != null:
			_pause_panel.visible = false
		is_paused = false
		get_tree().paused = false
		if _split_label != null:
			_split_label.text = "WEAPONS TEST RANGE — PRESS Y / T TO SPAWN TARGETS"
			_split_label.add_theme_color_override("font_color", Color(1.0, 0.76, 0.34, 1.0))
			_split_flash_timer = 3.0
		if _split_delta_label != null:
			_split_delta_label.text = ""
			_split_delta_label.visible = false
		_update_hud()
		return

	if _track != null and _track.has_method("set_active_checkpoint"):
		_track.set_active_checkpoint(0)

	if _ship != null and _track != null:
		_ship.place_at_spawn(_track.get_spawn_position(), _track.get_spawn_rotation(), true)
		_ship.controls_locked = true
		_ship.hold_at_start = true

	_spawn_active_ghost()
	_spawn_exhibition_ai_rival()

	if _watch_ghost_mode and _ghost_drone != null:
		_spectate_ai_mode = false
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
	elif _spectate_ai_mode and not _ai_rivals.is_empty():
		_watch_ghost_mode = false
		_set_player_hud_visibility(false)
		if _ship != null:
			if _ship.has_method("set_spectator_hidden"):
				_ship.set_spectator_hidden(true)
			_snap_camera_to_spectated_ai()
		if is_restart:
			state = RaceState.COUNTDOWN_RESTART
			countdown_remaining = maxf(restart_countdown_seconds, 0.2)
		else:
			state = RaceState.COUNTDOWN_INITIAL
			countdown_remaining = maxf(initial_countdown_seconds, 0.5)
	else:
		_watch_ghost_mode = false
		_spectate_ai_mode = false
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
		_refresh_pause_auto_fire_button()
		_refresh_pause_telemetry_button()
		if _btn_pause_resume != null:
			_btn_pause_resume.grab_focus()


func _refresh_pause_auto_fire_button() -> void:
	if _btn_pause_auto_fire == null:
		return
	var gs := get_node_or_null("/root/GameState")
	var af_on := bool(gs.targeting_auto_fire) if (gs != null and "targeting_auto_fire" in gs) else false
	_btn_pause_auto_fire.text = "Targeting Auto-Fire: %s" % ("ON" if af_on else "OFF")


func _on_pause_auto_fire_pressed() -> void:
	var gs := get_node_or_null("/root/GameState")
	if gs != null and gs.has_method("toggle_targeting_auto_fire"):
		gs.toggle_targeting_auto_fire()
	_refresh_pause_auto_fire_button()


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


func _input(event: InputEvent) -> void:
	if is_paused or state == RaceState.FINISHED:
		return
	if state == RaceState.TEST_RANGE:
		var do_spawn := false
		var do_spawn_moving := false
		var do_clear := false
		var do_toggle_af := false
		if event is InputEventJoypadButton:
			var jbt := event as InputEventJoypadButton
			if jbt.pressed:
				if jbt.button_index == JOY_BUTTON_Y:
					do_spawn = true
				elif jbt.button_index == JOY_BUTTON_RIGHT_SHOULDER:
					do_spawn_moving = true
				elif jbt.button_index == JOY_BUTTON_X:
					do_clear = true
				elif jbt.button_index == JOY_BUTTON_DPAD_UP:
					do_toggle_af = true
		elif event is InputEventKey:
			var ket := event as InputEventKey
			if ket.pressed and not ket.echo:
				if ket.keycode == KEY_T:
					do_spawn = true
				elif ket.keycode == KEY_M:
					do_spawn_moving = true
				elif ket.keycode == KEY_C:
					do_clear = true
				elif ket.keycode == KEY_F:
					do_toggle_af = true
		if do_spawn or do_spawn_moving:
			get_viewport().set_input_as_handled()
			var td := spawn_target_drone(-1, -1, null, do_spawn_moving)
			if _split_label != null and td != null:
				_split_label.text = "SPAWNED %s" % td.name.to_upper()
				_split_label.add_theme_color_override("font_color", Color(1.0, 0.80, 0.36, 1.0))
				_split_flash_timer = 1.4
			_update_hud()
			return
		if do_toggle_af:
			get_viewport().set_input_as_handled()
			var gs_af := get_node_or_null("/root/GameState")
			if gs_af != null and gs_af.has_method("toggle_targeting_auto_fire"):
				var now_on: bool = bool(gs_af.toggle_targeting_auto_fire())
				if _split_label != null:
					_split_label.text = "TARGETING AUTO-FIRE: %s" % ("ON" if now_on else "OFF (HOLD LT)")
					_split_label.add_theme_color_override("font_color", Color(0.40, 1.0, 0.72, 1.0) if now_on else Color(0.75, 0.88, 1.0, 1.0))
					_split_flash_timer = 1.6
			_update_hud()
			return
		if do_clear:
			get_viewport().set_input_as_handled()
			clear_target_drones()
			if _split_label != null:
				_split_label.text = "CLEARED TARGETS & DEBRIS"
				_split_label.add_theme_color_override("font_color", Color(0.55, 0.90, 1.0, 1.0))
				_split_flash_timer = 1.4
			_update_hud()
			return
		return
	if not _spectate_ai_mode or _ai_rivals.is_empty():
		return
	var step := 0
	if event is InputEventJoypadButton:
		var jb := event as InputEventJoypadButton
		if jb.pressed:
			if jb.button_index == JOY_BUTTON_LEFT_SHOULDER or jb.button_index == JOY_BUTTON_DPAD_LEFT:
				step = -1
			elif jb.button_index == JOY_BUTTON_RIGHT_SHOULDER or jb.button_index == JOY_BUTTON_DPAD_RIGHT:
				step = 1
	elif event is InputEventKey:
		var ke := event as InputEventKey
		if ke.pressed and not ke.echo:
			if ke.keycode == KEY_Q or ke.keycode == KEY_LEFT:
				step = -1
			elif ke.keycode == KEY_E or ke.keycode == KEY_RIGHT or ke.keycode == KEY_TAB:
				step = 1
	if step != 0:
		get_viewport().set_input_as_handled()
		cycle_spectate_ai(step)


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
			if _spectate_ai_mode:
				var watch_ai := get_spectated_ai()
				if watch_ai != null and _ship != null:
					_ship.global_position = watch_ai.global_position
			countdown_remaining -= delta
			if countdown_remaining <= 0.0:
				countdown_remaining = 0.0
				_go_banner_timer = go_banner_duration
				if _spectate_ai_mode:
					state = RaceState.SPECTATING_AI
				else:
					state = RaceState.RACING
					if _ship != null:
						_ship.controls_locked = false
						_ship.hold_at_start = false
						if _ship.has_method("get_ghost_snapshot"):
							_recorded_frames.append(_ship.get_ghost_snapshot(0.0, true))
				for ai in _ai_rivals:
					if is_instance_valid(ai):
						ai.controls_locked = false
						ai.hold_at_start = false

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
			# Never auto-respawn; race timer continues running until player manually respawns, restarts, or DNFs (0 stocks)
			race_time += delta
			_step_ghost_and_recorder(delta)
			if _player_dnf:
				_dnf_overlay_timer -= delta
				if _dnf_overlay_timer <= 0.0:
					_complete_player_dnf()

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

		RaceState.SPECTATING_AI:
			race_time += delta
			var watched := get_spectated_ai()
			if watched != null and _ship != null:
				_ship.global_position = watched.global_position
			# Check if all AI ships have finished or DNF'd
			var all_done := not _ai_rivals.is_empty()
			for ai in _ai_rivals:
				if is_instance_valid(ai):
					var a_done: bool = ("lap_completed" in ai and bool(ai.lap_completed))
					if not a_done and not _is_ai_dnf(ai):
						all_done = false
						break
			if all_done:
				state = RaceState.FINISHED
				_finalize_race_result()
				_show_finish_overlay("")
			elif watched == null or _is_ai_dnf(watched):
				_spectate_auto_switch_timer += delta
				if _spectate_auto_switch_timer >= 1.5:
					_spectate_auto_switch_timer = 0.0
					var st := _compute_live_standings()
					for row in st:
						var n: RigidBody2D = row["node"] as RigidBody2D
						if not bool(row["dnf"]) and not bool(row["finished"]):
							var found_idx := _ai_rivals.find(n)
							if found_idx >= 0:
								_spectate_ai_index = found_idx
								_snap_camera_to_spectated_ai()
								break

		RaceState.TEST_RANGE:
			race_time += delta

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
	if backup_drones <= 0:
		_player_dnf = true
		_dnf_overlay_timer = 1.6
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

	_finalize_race_result()
	_show_finish_overlay(delta_str)


func _complete_player_dnf() -> void:
	if state == RaceState.FINISHED:
		return
	_player_dnf = true
	state = RaceState.FINISHED
	if _ship != null:
		_ship.controls_locked = true
		_ship.hold_at_start = false
	_finalize_race_result()
	_show_finish_overlay("")


func get_last_race_result() -> Dictionary:
	return _last_race_result


func _finalize_race_result() -> Dictionary:
	var gs := get_node_or_null("/root/GameState")
	var standings: Array[Dictionary] = []
	if not _ai_rivals.is_empty():
		standings = _compute_live_standings()

	var enriched: Array[Dictionary] = []
	var player_rank := 1
	var player_pts := 0
	for i in range(standings.size()):
		var row: Dictionary = (standings[i] as Dictionary).duplicate()
		var rank_1 := i + 1
		var is_dnf_row := bool(row.get("dnf", false))
		var pts: int = 0
		if gs != null and gs.has_method("get_points_for_placement"):
			pts = int(gs.get_points_for_placement(rank_1, is_dnf_row))
		else:
			var fallback_pts: PackedInt32Array = [10, 6, 4, 3, 2, 1]
			pts = int(fallback_pts[i]) if (not is_dnf_row and i < fallback_pts.size()) else 0
		row["rank"] = rank_1
		row["points"] = pts
		enriched.append(row)
		if bool(row.get("is_player", false)):
			player_rank = rank_1
			player_pts = pts

	if enriched.is_empty():
		player_rank = 0 if _player_dnf else 1
		player_pts = 0 if _player_dnf else 10

	_last_race_result = {
		"is_ai_race": not _ai_rivals.is_empty(),
		"is_spectate": _spectate_ai_mode,
		"player_dnf": _player_dnf,
		"player_placement": player_rank,
		"player_points": player_pts,
		"player_time": race_time,
		"total_racers": maxi(enriched.size(), 1),
		"standings": enriched,
	}
	race_finished.emit(_last_race_result)
	return _last_race_result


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

	if _spectate_ai_mode:
		var standings: Array = _last_race_result.get("standings", _compute_live_standings())
		var winner_time := race_time
		var winner_name := "AI"
		if not standings.is_empty():
			var top_row: Dictionary = standings[0] as Dictionary
			winner_name = str(top_row["name"])
			if bool(top_row["finished"]):
				winner_time = float(top_row["finish_time"])
		_finish_title_label.text = "AI RACE COMPLETE — %s WINS!" % winner_name.to_upper()
		_finish_title_label.add_theme_color_override("font_color", Color(1.0, 0.82, 0.30, 1.0))
		_finish_time_label.text = str(gs.format_time_ms(winner_time)) if gs != null else format_time(winner_time)
		var lines: PackedStringArray = PackedStringArray()
		lines.append("%s  #%d  (%s)" % [track_label, seed_val, _get_ship_weight_class_label()])
		for i in range(standings.size()):
			var row: Dictionary = standings[i] as Dictionary
			var pname := str(row["name"])
			var pts: int = int(row.get("points", 0))
			if bool(row["finished"]):
				var ft_str: String = str(gs.format_time_ms(float(row["finish_time"]))) if gs != null else format_time(float(row["finish_time"]))
				lines.append("P%d  %-8s  %s   +%d pts" % [i + 1, pname, ft_str, pts])
			else:
				lines.append("P%d  %-8s  DNF (CP %d/%d)   0 pts" % [i + 1, pname, int(row["gate"]), total_checkpoints])
		_finish_details_label.text = "\n".join(lines)
		if _btn_restart != null:
			_btn_restart.text = "Run Again"
		if _btn_race_ghost != null:
			_btn_race_ghost.visible = false
		_finish_note_label.text = ""
		_finish_panel.visible = true
		if _btn_restart != null:
			_btn_restart.grab_focus()
		return

	if _btn_restart != null:
		_btn_restart.text = "Restart"
	if _btn_race_ghost != null:
		_btn_race_ghost.visible = false

	# Player DNF (wrecked with 0 backup drones left — Act 1 sudden-death or exhausted stocks)
	if _player_dnf:
		var reason_txt := _wreck_reason_text if not _wreck_reason_text.is_empty() else "DRONE LOST"
		var is_ai_race := not _ai_rivals.is_empty()
		_finish_title_label.text = "DNF — OUT OF DRONES (0 PTS)" if is_ai_race else "DNF — OUT OF DRONES"
		_finish_title_label.add_theme_color_override("font_color", Color(1.0, 0.34, 0.28, 1.0))
		var t_disp: String = str(gs.format_time_ms(race_time)) if gs != null else format_time(race_time)
		_finish_time_label.text = "%s  (%s)" % [reason_txt, t_disp]
		if is_ai_race:
			var standings: Array = _last_race_result.get("standings", _compute_live_standings())
			var dnf_lines: PackedStringArray = PackedStringArray()
			dnf_lines.append("%s  #%d  —  Reached CP %d / %d" % [track_label, seed_val, next_gate_index, total_checkpoints])
			for i in range(standings.size()):
				var row: Dictionary = standings[i] as Dictionary
				var marker := "▶ " if bool(row.get("is_player", false)) else "  "
				var pname := str(row["name"])
				var pts: int = int(row.get("points", 0))
				if bool(row["finished"]):
					var ft_str: String = str(gs.format_time_ms(float(row["finish_time"]))) if gs != null else format_time(float(row["finish_time"]))
					dnf_lines.append("%sP%d  %-8s  %s   +%d pts" % [marker, i + 1, pname, ft_str, pts])
				elif bool(row["dnf"]):
					dnf_lines.append("%sP%d  %-8s  DNF (CP %d/%d)   0 pts" % [marker, i + 1, pname, int(row["gate"]), total_checkpoints])
				else:
					dnf_lines.append("%sP%d  %-8s  CP %d/%d (Racing)   +%d pts" % [marker, i + 1, pname, int(row["gate"]), total_checkpoints, pts])
			_finish_details_label.text = "\n".join(dnf_lines)
		else:
			_finish_details_label.text = "%s  #%d\nDrone: %s  —  Reached CP %d / %d" % [
				track_label, seed_val, _get_ship_weight_class_label(), next_gate_index, total_checkpoints
			]
		_finish_note_label.text = "0 backup drones remaining — rebuild or restart."
		_finish_panel.visible = true
		if _btn_restart != null:
			_btn_restart.grab_focus()
		return

	# Player finished a Live Multi-Ship AI Pack Race -> show Placement, Championship Points & Standings!
	if not _ai_rivals.is_empty():
		var build_stats_ai := _get_ship_build_stats()
		var lg_ai: String = str(build_stats_ai.get("league", "D"))
		var pi_ai: int = int(build_stats_ai.get("pi", 100))
		var p_rank: int = int(_last_race_result.get("player_placement", 1))
		var p_pts: int = int(_last_race_result.get("player_points", 0))
		var ord_str: String = str(gs.format_ordinal(p_rank)) if (gs != null and gs.has_method("format_ordinal")) else ("#%d" % p_rank)
		_finish_title_label.text = "%s PLACE!  (+%d PTS)" % [ord_str, p_pts]
		if p_rank == 1:
			_finish_title_label.add_theme_color_override("font_color", Color(1.0, 0.84, 0.28, 1.0))
		elif p_rank <= 3:
			_finish_title_label.add_theme_color_override("font_color", Color(0.42, 0.94, 1.0, 1.0))
		else:
			_finish_title_label.add_theme_color_override("font_color", Color(0.85, 0.92, 0.98, 1.0))

		var t_disp_ai: String = str(gs.format_time_ms(race_time)) if gs != null else format_time(race_time)
		_finish_time_label.text = "%s%s" % [t_disp_ai, delta_str]

		var standings_ai: Array = _last_race_result.get("standings", _compute_live_standings())
		var ai_lines: PackedStringArray = PackedStringArray()
		ai_lines.append("%s  #%d  —  %s (%s %d)" % [track_label, seed_val, _get_ship_weight_class_label(), lg_ai, pi_ai])
		for i in range(standings_ai.size()):
			var row: Dictionary = standings_ai[i] as Dictionary
			var marker := "▶ " if bool(row.get("is_player", false)) else "  "
			var pname := str(row["name"])
			var pts: int = int(row.get("points", 0))
			if bool(row["finished"]):
				var ft_str: String = str(gs.format_time_ms(float(row["finish_time"]))) if gs != null else format_time(float(row["finish_time"]))
				ai_lines.append("%sP%d  %-8s  %s   +%d pts" % [marker, i + 1, pname, ft_str, pts])
			elif bool(row["dnf"]):
				ai_lines.append("%sP%d  %-8s  DNF (CP %d/%d)   0 pts" % [marker, i + 1, pname, int(row["gate"]), total_checkpoints])
			else:
				ai_lines.append("%sP%d  %-8s  CP %d/%d (On Track)   +%d pts" % [marker, i + 1, pname, int(row["gate"]), total_checkpoints, pts])
		_finish_details_label.text = "\n".join(ai_lines)

		if _last_finish_is_best:
			_finish_note_label.text = "NEW #1 %s LEAGUE RECORD!" % lg_ai
		elif _last_finish_rank > 1 and _last_finish_rank <= 10:
			_finish_note_label.text = "NEW TOP 10 (#%d) IN %s LEAGUE!" % [_last_finish_rank, lg_ai]
		else:
			_finish_note_label.text = "Lap saved to %s League" % lg_ai
		_finish_panel.visible = true
		if _btn_restart != null:
			_btn_restart.grab_focus()
		return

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
		gs.test_range_mode = false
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
		if state == RaceState.TEST_RANGE:
			_timer_label.text = "TEST RANGE"
		else:
			_timer_label.text = format_time(race_time)

	var standings: Array[Dictionary] = []
	if not _ai_rivals.is_empty():
		standings = _compute_live_standings()
	var watched_ai := get_spectated_ai()

	if _status_label != null:
		if state == RaceState.TEST_RANGE:
			var alive_targets := 0
			for td in _target_drones:
				if is_instance_valid(td):
					var ov := td.get_node_or_null("TargetStatusOverlay")
					var is_dis := (bool(ov.is_target_disabled()) if (ov != null and ov.has_method("is_target_disabled")) else bool(td.is_wrecked))
					if not is_dis:
						alive_targets += 1
			var ammo_txt := "LASER / UNARMED"
			if _ship != null and _ship.has_method("get_total_ammo_max") and int(_ship.get_total_ammo_max()) > 0:
				ammo_txt = "AMMO %d / %d" % [int(_ship.get_total_ammo_remaining()), int(_ship.get_total_ammo_max())]
			var fcs_txt := "MANUAL"
			if _ship != null and _ship.has_method("has_targeting_computer") and bool(_ship.has_targeting_computer()):
				var af_tag := "AUTO" if bool(_ship.targeting_auto_fire) else "LT"
				fcs_txt = "FCS T%d [%s]" % [int(_ship.get_targeting_tier()), af_tag]
			_status_label.text = "TARGETS: %d (%d intact) | %s | %s | [Y/T] Static [RB/M] Moving [Up/F] AutoFire [X/C] Clear" % [
				_target_drones.size(), alive_targets, ammo_txt, fcs_txt
			]
		elif _watch_ghost_mode:
			var g_cls := str(_active_ghost_meta.get("ship_class", "Ghost"))
			var g_code := str(_active_ghost_meta.get("build_code", ""))
			var g_lg := str(_active_ghost_meta.get("league", "D"))
			var g_time := float(_active_ghost_meta.get("time", 0.0))
			_status_label.text = "GHOST REPLAY  |  %s [%s] (%s)  |  TARGET %s" % [g_cls, g_code, g_lg, format_time(g_time)]
		elif _spectate_ai_mode and watched_ai != null:
			var w_name: String = str(watched_ai.pilot_name) if ("pilot_name" in watched_ai) else watched_ai.name
			var w_pos_rank := 1
			for idx in range(standings.size()):
				if standings[idx]["node"] == watched_ai:
					w_pos_rank = idx + 1
					break
			var w_speed_ms: float = watched_ai.linear_velocity.length() / maxf(float(watched_ai.pixels_per_meter), 1.0)
			var w_heat_pct: int = int(round(watched_ai.get_heat_fraction() * 100.0)) if watched_ai.has_method("get_heat_fraction") else 0
			var w_gate: int = int(watched_ai.next_gate_index) if ("next_gate_index" in watched_ai) else 0
			_status_label.text = "CAM: %s (P%d/%d)  |  CP %d/%d  |  %.0f m/s  |  Heat %d%%  |  [LB/RB] Switch" % [
				w_name, w_pos_rank, _ai_rivals.size(), mini(w_gate, total_checkpoints), total_checkpoints, w_speed_ms, w_heat_pct
			]
		else:
			var cp_text := (
				"FINISH ARMED"
				if next_gate_index >= total_checkpoints
				else "CP %d / %d" % [next_gate_index, total_checkpoints]
			)
			var pos_prefix := ""
			if not standings.is_empty():
				for idx in range(standings.size()):
					if bool(standings[idx]["is_player"]):
						pos_prefix = "P%d/%d   |   " % [idx + 1, standings.size()]
						break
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
				_status_label.text = "%s%s   |   %s %d   |   VS %s (%s): %s" % [pos_prefix, cp_text, league, pi, mode_tag, t_lg, t_str]
			else:
				_status_label.text = "%s%s   |   %s %d" % [pos_prefix, cp_text, league, pi]

	if _standings_panel != null and _standings_label != null:
		var show_standings := not standings.is_empty() and not _watch_ghost_mode
		_standings_panel.visible = show_standings
		if show_standings:
			# Shift below TelemetryPanel if telemetry is currently visible
			var tele_vis := false
			if _ship != null:
				var tp := _ship.get_node_or_null("TelemetryLayer/TelemetryPanel") as CanvasItem
				if tp != null and tp.visible:
					tele_vis = true
			var top_y := 220.0 if tele_vis else 20.0
			_standings_panel.offset_top = top_y
			_standings_panel.offset_bottom = top_y + 20.0
			var st_lines: PackedStringArray = PackedStringArray()
			st_lines.append("RACE STANDINGS")
			for i in range(standings.size()):
				var row: Dictionary = standings[i]
				var marker := "▶ " if (row["node"] == watched_ai or bool(row["is_player"])) else "  "
				var pname := str(row["name"])
				var prog_txt := ""
				if bool(row["finished"]):
					prog_txt = format_time(float(row["finish_time"]))
				elif bool(row["dnf"]):
					prog_txt = "DNF"
				else:
					prog_txt = "CP %d/%d" % [mini(int(row["gate"]), total_checkpoints), total_checkpoints]
				st_lines.append("%sP%d  %-8s  %s" % [marker, i + 1, pname, prog_txt])
			_standings_label.text = "\n".join(st_lines)

	if _backup_drones_label != null:
		if _starting_stocks_this_race <= 0:
			_backup_drones_label.text = "Sudden Death — No Backup Drones"
			_backup_drones_label.add_theme_color_override("font_color", Color(1.0, 0.46, 0.36, 0.95))
		else:
			_backup_drones_label.text = "Backup Drones: %d" % backup_drones
			if backup_drones > 0:
				_backup_drones_label.add_theme_color_override("font_color", Color(0.84, 0.94, 1.0, 0.95))
			else:
				_backup_drones_label.add_theme_color_override("font_color", Color(1.0, 0.42, 0.32, 0.90))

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

	# 3c. Top-Left Live Pack Standings Panel (shown whenever AI rivals are racing)
	_standings_panel = PanelContainer.new()
	_standings_panel.name = "StandingsPanel"
	_standings_panel.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_standings_panel.anchor_left = 0.0
	_standings_panel.anchor_right = 0.0
	_standings_panel.anchor_top = 0.0
	_standings_panel.anchor_bottom = 0.0
	_standings_panel.offset_left = 20.0
	_standings_panel.offset_top = 20.0
	_standings_panel.offset_right = 270.0
	_standings_panel.offset_bottom = 200.0
	_standings_panel.grow_vertical = Control.GROW_DIRECTION_END
	_standings_panel.add_theme_stylebox_override("panel", _make_panel_style(Color(1.0, 0.76, 0.30, 0.50)))
	_standings_panel.visible = false
	add_child(_standings_panel)

	_standings_label = Label.new()
	_standings_label.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_standings_label.add_theme_font_size_override("font_size", 14)
	_standings_label.add_theme_color_override("font_color", Color(0.92, 0.96, 1.0, 0.96))
	_standings_label.text = ""
	_standings_panel.add_child(_standings_label)

	# 4. Centered Pause Menu Overlay (Gamepad + Mouse navigable; active while SceneTree is paused)
	_pause_panel = PanelContainer.new()
	_pause_panel.name = "PausePanel"
	_pause_panel.anchor_left = 0.5
	_pause_panel.anchor_right = 0.5
	_pause_panel.anchor_top = 0.5
	_pause_panel.anchor_bottom = 0.5
	_pause_panel.offset_left = -210.0
	_pause_panel.offset_right = 210.0
	_pause_panel.offset_top = -225.0
	_pause_panel.offset_bottom = 225.0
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

	_btn_pause_auto_fire = Button.new()
	_btn_pause_auto_fire.text = "Targeting Auto-Fire: OFF"
	_btn_pause_auto_fire.custom_minimum_size = Vector2(260.0, 44.0)
	_btn_pause_auto_fire.pressed.connect(_on_pause_auto_fire_pressed)
	pause_vbox.add_child(_btn_pause_auto_fire)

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
