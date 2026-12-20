extends "res://ship_base.gd"

# ---------------------------------------------------------------------------
# AIShip — Honest Newtonian Zero-G AI Racer ("Consistently Inconsistent")
# Runs on 100% identical ship_base.gd physics (mass, CoM, inertia, RCS valves,
# fuel burn, HMS thermal solver, impact shear, and centripetal breakup).
#
# Core Guidance:
#   1. Scans track curvature ahead using Track.project_world_to_track() /
#      sample_centerline_at_arc() and solves a real flip-and-burn stopping
#      envelope using THIS ship's live thrust-to-weight and 180-deg flip time.
#   2. Computes desired velocity -> delta-v burn vector (v_desired - v_current)
#      which unifies acceleration, flip-and-burn retro-braking, and wall saves.
#   3. Applies human-scale Pilot Profile variance (skill, aggression,
#      consistency) + occasional real mistakes (late flips / wide apexes) so
#      rivals feel like fallible human pilots rather than identical robots.
# ---------------------------------------------------------------------------

signal ai_lap_completed(ai_ship: Node2D, lap_time_s: float)
signal ai_respawned(ai_ship: Node2D, from_world_pos: Vector2, hold_s: float)

enum MistakeKind {
	NONE = 0,
	LATE_FLIP = 1,
	WIDE_APEX = 2,
}

@export_group("AI Pilot Profile")
@export var pilot_name: String = "AI Rival"
## Overall driving competence (0.0 = Act 1 rookie, 1.0 = Sol Circuit pro).
@export_range(0.0, 1.0, 0.05) var ai_skill: float = 0.72
## Willingness to brake late, hug tight lines, and push Overburn heat (0.0..1.0).
@export_range(0.0, 1.0, 0.05) var ai_aggression: float = 0.52
## Corner-to-corner steadiness (0.0 = wild variance & frequent mistakes, 1.0 = very steady).
@export_range(0.0, 1.0, 0.05) var ai_consistency: float = 0.74
## Backup drone stocks for this AI (0 = Act 1 sudden-death DNF; 1..3 = Act 2/3 respawn).
@export var ai_backup_drones: int = 3
## Visual chassis tint distinguishing this AI rival from the player's neutral hull.
@export var ai_hull_tint: Color = Color(1.0, 0.74, 0.38, 1.0)
## Deterministic RNG seed for testing (0 = randomize per run).
@export var ai_rng_seed: int = 0

var track_node: Node = null
var race_elapsed_s: float = 0.0
var next_gate_index: int = 0
var total_checkpoints: int = 10
var lap_completed: bool = false
var lap_time_s: float = 0.0
var is_dnf: bool = false

# Telemetry / debug counters for tuning & automated tests
var mistake_count: int = 0
var wall_impact_count: int = 0
var respawn_count: int = 0
var current_arc_px: float = 0.0
var max_progress_arc_px: float = 0.0

var _ai_rng := RandomNumberGenerator.new()
var _last_arc_hint: float = -1.0
var _progress_check_arc: float = 0.0
var _stuck_timer: float = 0.0
var _recovery_timer: float = 0.0
var _wreck_respawn_timer: float = 0.0
var _awaiting_wreck_respawn: bool = false
var _respawn_queued: bool = false
var _respawn_hold_timer: float = 0.0
var _crippled_timer: float = 0.0
var _impact_cooldown: float = 0.0

# Slowly drifting human-scale imperfection (updated every ~1.2..2.5s, never 60 Hz jitter)
var _drift_timer: float = 0.0
var _lane_offset_frac: float = 0.0
var _brake_margin_noise: float = 1.0
var _aim_error_rad: float = 0.0
var _mistake_kind: MistakeKind = MistakeKind.NONE
var _mistake_timer: float = 0.0
var _mistake_cooldown: float = 2.0
var _overburn_latched: bool = false


func _ready() -> void:
	if ai_rng_seed != 0:
		_ai_rng.seed = ai_rng_seed
	else:
		_ai_rng.randomize()
	control_style_override = 0 # AI always uses Point-mode heading controller
	super._ready()
	_bind_track()
	if not module_detached.is_connected(_on_ai_module_detached):
		module_detached.connect(_on_ai_module_detached)
	if not ship_wrecked.is_connected(_on_ai_wrecked):
		ship_wrecked.connect(_on_ai_wrecked)
	_apply_ai_tint()


func configure_pilot(
	p_name: String,
	p_skill: float,
	p_aggression: float,
	p_consistency: float,
	p_backup_drones: int = 3,
	p_tint: Color = Color(1.0, 0.74, 0.38, 1.0),
	p_rng_seed: int = 0
) -> void:
	pilot_name = p_name
	ai_skill = clampf(p_skill, 0.0, 1.0)
	ai_aggression = clampf(p_aggression, 0.0, 1.0)
	ai_consistency = clampf(p_consistency, 0.0, 1.0)
	ai_backup_drones = maxi(p_backup_drones, 0)
	ai_hull_tint = p_tint
	ai_rng_seed = p_rng_seed
	if ai_rng_seed != 0:
		_ai_rng.seed = ai_rng_seed
	else:
		_ai_rng.randomize()
	_apply_ai_tint()


func _rebuild_hull_visuals(clear_existing_debris: bool = true) -> void:
	super._rebuild_hull_visuals(clear_existing_debris)
	_apply_ai_tint()


func _apply_ai_tint() -> void:
	if _active_hull_node != null and is_instance_valid(_active_hull_node):
		_active_hull_node.modulate = ai_hull_tint


func _bind_track() -> void:
	if track_node == null and get_parent() != null:
		track_node = get_parent().get_node_or_null("Track")
	if track_node != null:
		if "checkpoint_count" in track_node:
			total_checkpoints = maxi(int(track_node.checkpoint_count), 1)
		if track_node.has_signal("ship_checkpoint_crossed"):
			if not track_node.ship_checkpoint_crossed.is_connected(_on_track_ship_checkpoint_crossed):
				track_node.ship_checkpoint_crossed.connect(_on_track_ship_checkpoint_crossed)


func reset_ai_race_state(world_pos: Vector2, world_rot: float, backups: int = -1) -> void:
	if track_node == null:
		_bind_track()
	if backups >= 0:
		ai_backup_drones = backups
	if ai_rng_seed != 0:
		_ai_rng.seed = ai_rng_seed
	race_elapsed_s = 0.0
	next_gate_index = 0
	lap_completed = false
	lap_time_s = 0.0
	is_dnf = false
	mistake_count = 0
	wall_impact_count = 0
	respawn_count = 0
	current_arc_px = 0.0
	max_progress_arc_px = 0.0
	_last_arc_hint = 0.0
	_progress_check_arc = 0.0
	_stuck_timer = 0.0
	_recovery_timer = 0.0
	_wreck_respawn_timer = 0.0
	_awaiting_wreck_respawn = false
	_respawn_queued = false
	_respawn_hold_timer = 0.0
	_crippled_timer = 0.0
	_impact_cooldown = 0.0
	_drift_timer = 0.0
	_lane_offset_frac = _ai_rng.randf_range(-0.22, 0.22)
	_brake_margin_noise = 1.0
	_aim_error_rad = 0.0
	_mistake_kind = MistakeKind.NONE
	_mistake_timer = 0.0
	_mistake_cooldown = _ai_rng.randf_range(2.2, 4.5)
	_overburn_latched = false
	place_at_spawn(world_pos, world_rot, true, true, false)
	_apply_ai_tint()


func _on_track_ship_checkpoint_crossed(ship_body: Node2D, gate_idx: int) -> void:
	if ship_body != self or lap_completed or is_wrecked:
		return
	if gate_idx != next_gate_index:
		return
	if gate_idx < total_checkpoints:
		next_gate_index += 1
	else:
		lap_completed = true
		lap_time_s = race_elapsed_s
		controls_locked = true
		ai_lap_completed.emit(self, lap_time_s)


func _on_ai_module_detached(_module_name: String, _impact_g: float) -> void:
	if _impact_cooldown <= 0.0:
		wall_impact_count += 1
		_impact_cooldown = 0.5


func _on_ai_wrecked(_reason: String, _impact_g: float) -> void:
	wall_impact_count += 1
	if ai_backup_drones > 0:
		_awaiting_wreck_respawn = true
		_wreck_respawn_timer = 1.35
	else:
		_awaiting_wreck_respawn = false
		is_dnf = true


func _on_before_physics_step(delta: float) -> void:
	if track_node == null:
		_bind_track()
	if _impact_cooldown > 0.0:
		_impact_cooldown = maxf(_impact_cooldown - delta, 0.0)

	# Keep race clock running during checkpoint respawns (matching player clock rules)
	if not lap_completed and not is_dnf and (not hold_at_start or _respawn_hold_timer > 0.0):
		race_elapsed_s += delta

	# Brief READY->GO hold after checkpoint respawn so physics & spectator camera settle cleanly
	if _respawn_hold_timer > 0.0:
		_respawn_hold_timer -= delta
		if _respawn_hold_timer <= 0.0:
			_respawn_hold_timer = 0.0
			if not lap_completed and not is_wrecked and not is_dnf:
				hold_at_start = false
				controls_locked = false
		return

	# Handle AI checkpoint respawn when wrecked OR crippled/out-of-fuel with backup stocks
	if not is_dnf and not lap_completed and not _respawn_queued:
		if is_wrecked:
			if _awaiting_wreck_respawn:
				if ai_backup_drones > 0:
					_wreck_respawn_timer -= delta
					if _wreck_respawn_timer <= 0.0:
						_awaiting_wreck_respawn = false
						_respawn_queued = true
						call_deferred("_respawn_ai_at_checkpoint")
				else:
					_awaiting_wreck_respawn = false
					is_dnf = true
		else:
			var is_crippled: bool = (
				fuel_mass <= 0.01
				or not _has_main_engine
				or _rcs_nozzles.size() <= 2
				or _current_rcs_torque <= 0.5
			)
			if is_crippled and ai_backup_drones > 0 and not hold_at_start:
				_crippled_timer += delta
				if _crippled_timer >= 1.25:
					_crippled_timer = 0.0
					_respawn_queued = true
					call_deferred("_respawn_ai_at_checkpoint")
			else:
				_crippled_timer = 0.0


func _find_clear_respawn_pos(base_pos: Vector2, base_rot: float) -> Vector2:
	if get_tree() == null:
		return base_pos
	var right_dir := Vector2.RIGHT.rotated(base_rot)
	var offsets := PackedFloat32Array([0.0, -56.0, 56.0, -104.0, 104.0])
	for lat in offsets:
		var cand := base_pos + right_dir * lat
		var clear := true
		for other in get_tree().get_nodes_in_group("ships"):
			if other == self or not (other is Node2D) or not is_instance_valid(other):
				continue
			if "_spectator_hidden" in other and bool(other._spectator_hidden):
				continue
			if (other as Node2D).global_position.distance_to(cand) < 76.0:
				clear = false
				break
		if clear:
			return cand
	return base_pos


func _respawn_ai_at_checkpoint() -> void:
	_respawn_queued = false
	_awaiting_wreck_respawn = false
	if track_node == null or ai_backup_drones <= 0 or lap_completed or is_dnf:
		return
	var from_world := global_position
	ai_backup_drones -= 1
	respawn_count += 1
	var spawn_info: Dictionary = (
		track_node.get_checkpoint_spawn(next_gate_index)
		if track_node.has_method("get_checkpoint_spawn")
		else {"position": track_node.get_spawn_position(), "rotation": track_node.get_spawn_rotation()}
	)
	var base_pos: Vector2 = spawn_info["position"] as Vector2
	var spawn_rot: float = float(spawn_info["rotation"])
	var spawn_pos: Vector2 = _find_clear_respawn_pos(base_pos, spawn_rot)

	abandon_current_drone_as_derelict()
	place_at_spawn(spawn_pos, spawn_rot, true, false, false)
	_apply_ai_tint()

	var hold_s := 0.85
	_respawn_hold_timer = hold_s
	controls_locked = true
	hold_at_start = true
	_stuck_timer = 0.0
	_recovery_timer = 0.0
	_crippled_timer = 0.0
	_mistake_kind = MistakeKind.NONE
	_mistake_timer = 0.0
	_last_arc_hint = -1.0
	_progress_check_arc = -1.0
	ai_respawned.emit(self, from_world, hold_s)


func _step_human_variance(delta: float, speed_px: float, upcoming_sharpness: float) -> void:
	# Smooth corner-to-corner human imperfection (every ~1.2..2.5 seconds)
	_drift_timer -= delta
	if _drift_timer <= 0.0:
		_drift_timer = _ai_rng.randf_range(1.2, 2.5)
		var inconsistency := 1.0 - ai_consistency
		var lane_span := lerpf(0.14, 0.44, inconsistency)
		_lane_offset_frac = clampf(_lane_offset_frac * 0.45 + _ai_rng.randf_range(-lane_span, lane_span), -0.52, 0.52)
		var brake_jitter := lerpf(0.05, 0.28, inconsistency)
		_brake_margin_noise = clampf(1.0 + _ai_rng.randf_range(-brake_jitter, brake_jitter), 0.65, 1.38)
		var max_aim_err := lerpf(0.16, 0.025, ai_skill) * (0.75 + 0.5 * inconsistency)
		_aim_error_rad = _ai_rng.randf_range(-max_aim_err, max_aim_err)

	# Active mistake timer
	if _mistake_timer > 0.0:
		_mistake_timer -= delta
		if _mistake_timer <= 0.0:
			_mistake_kind = MistakeKind.NONE
		return

	if _mistake_cooldown > 0.0:
		_mistake_cooldown -= delta
		return

	# Roll occasional real human mistakes when charging toward a corner!
	if speed_px > 260.0 and upcoming_sharpness > 0.00055:
		_mistake_cooldown = _ai_rng.randf_range(2.2, 4.6)
		var inconsistency := 1.0 - ai_consistency
		var mistake_chance := clampf(
			(0.04 + 0.42 * inconsistency) * (0.55 + 0.70 * ai_aggression) * lerpf(1.25, 0.55, ai_skill),
			0.02,
			0.55
		)
		if _ai_rng.randf() < mistake_chance:
			mistake_count += 1
			if _ai_rng.randf() < (0.45 + 0.35 * ai_aggression):
				_mistake_kind = MistakeKind.LATE_FLIP
				_mistake_timer = _ai_rng.randf_range(0.38, 0.82)
			else:
				_mistake_kind = MistakeKind.WIDE_APEX
				_mistake_timer = _ai_rng.randf_range(0.70, 1.35)


func _get_pilot_command(delta: float) -> Dictionary:
	if track_node == null or not track_node.has_method("project_world_to_track") or lap_completed or is_wrecked:
		return {"throttle": 0.0, "overburn": false, "stick": Vector2.ZERO, "stabilize": true, "control_style": 0}

	var proj: Dictionary = track_node.project_world_to_track(global_position, _last_arc_hint)
	var cur_arc: float = float(proj["arc"])
	var track_len: float = float(proj["track_length_px"])
	if track_len <= 1.0:
		return {"throttle": 0.0, "overburn": false, "stick": Vector2.ZERO, "stabilize": false, "control_style": 0}

	_last_arc_hint = cur_arc
	current_arc_px = cur_arc
	max_progress_arc_px = maxf(max_progress_arc_px, cur_arc)

	var tangent: Vector2 = proj["tangent"] as Vector2
	var right_normal: Vector2 = proj["right_normal"] as Vector2
	var lat_offset: float = float(proj["lateral_offset_px"])
	var half_w: float = maxf(float(proj["half_width_px"]), 60.0)
	var speed_px: float = linear_velocity.length()

	# Live physical capabilities of THIS ship (automatically adapts to size, tier, damage, ballast!)
	var ppm := maxf(pixels_per_meter, 0.001)
	var a_max_px := (_current_max_thrust_n / maxf(mass, 1.0)) * ppm
	var has_main := _has_main_engine and a_max_px > 5.0 and fuel_mass > 0.0
	var a_eff_px := a_max_px if has_main else maxf((_current_rcs_linear_force / maxf(mass, 1.0)) * ppm, 40.0)
	var alpha_rcs := (_current_rcs_torque / maxf(_inertia_si, 0.01)) if _current_rcs_torque > 0.0 else 4.0
	var t_flip_180 := sqrt(2.0 * PI * (1.0 / maxf(alpha_rcs, 0.5) + maxf(brake_multiplier, 1.0) / maxf(alpha_rcs, 0.5)))

	# Stuck / hairpin-oscillation detection & recovery
	if _progress_check_arc < 0.0:
		_progress_check_arc = cur_arc
	var arc_advance := fposmod(cur_arc - _progress_check_arc, track_len)
	if arc_advance > track_len * 0.5:
		arc_advance = 0.0
	if arc_advance > 90.0:
		_progress_check_arc = cur_arc
		_stuck_timer = 0.0
	elif not hold_at_start:
		_stuck_timer += delta * (2.0 if speed_px < 55.0 else 0.75)
		if _stuck_timer > 2.4:
			_recovery_timer = 1.25
			_stuck_timer = 0.0
			_progress_check_arc = cur_arc
			_mistake_kind = MistakeKind.NONE
			_mistake_timer = 0.0

	if _recovery_timer > 0.0:
		_recovery_timer -= delta
		var rec_sample: Dictionary = track_node.sample_centerline_at_arc(cur_arc + 160.0)
		var rec_dir: Vector2 = ((rec_sample["pos_world"] as Vector2) - global_position).normalized()
		var fwd_rec := Vector2.UP.rotated(rotation)
		var rec_align := fwd_rec.dot(rec_dir)
		return {
			"throttle": 0.65 if (has_main and rec_align > 0.72 and speed_px < 260.0) else 0.0,
			"overburn": false,
			"stick": rec_dir,
			"stabilize": false,
			"linear_rcs_world": rec_dir,
			"linear_rcs_n": _current_rcs_linear_force if (not has_main or rec_align <= 0.72) else 0.0,
			"control_style": 0,
		}

	# 1) Forward Curvature Scan + Honest Flip-and-Burn Stopping Envelope (Fast on Straights, Honest on Hairpins!)
	var max_scan_px := clampf(speed_px * (t_flip_180 + 2.5) + 1200.0, 1100.0, minf(4800.0, track_len * 0.48))
	var step_count := 18
	var corner_accel_util := lerpf(0.55, 0.90, ai_skill) * lerpf(0.94, 1.08, ai_aggression)
	var brake_accel_px := a_eff_px * lerpf(0.68, 0.96, ai_skill) * _brake_margin_noise
	var t_flip_margin := t_flip_180 * lerpf(1.18, 0.92, ai_skill) * lerpf(1.06, 0.92, ai_aggression)

	# Late-Flip Mistake: temporarily underestimates braking need -> flips ~0.45s too late!
	if _mistake_kind == MistakeKind.LATE_FLIP:
		brake_accel_px *= 1.95
		t_flip_margin *= 0.35

	var v_straight_cap := clampf(sqrt(a_eff_px * 8800.0) * lerpf(0.88, 1.35, ai_skill), 650.0, 4500.0)
	var v_target := v_straight_cap
	var max_upcoming_curv := 0.0
	var signed_near_curv := 0.0

	for i in range(1, step_count + 1):
		var frac := float(i) / float(step_count)
		# Denser samples close ahead, wider further down the straight
		var d_ahead := max_scan_px * (frac * frac * 0.72 + frac * 0.28)
		var samp: Dictionary = track_node.sample_centerline_at_arc(cur_arc + d_ahead)
		var abs_k: float = float(samp["abs_curvature"])
		if d_ahead < 950.0:
			max_upcoming_curv = maxf(max_upcoming_curv, abs_k)
			if i <= 4:
				signed_near_curv += float(samp["curvature_rad_per_px"])

		# Effective racing-line radius: skilled pilots widen sweepers while respecting hairpin walls
		var base_r := 1.0 / maxf(abs_k, 0.00005)
		var sweeper_factor := clampf((base_r - 520.0) / 700.0, 0.0, 1.0)
		var apex_widening := half_w * lerpf(0.20, 0.68 + 0.55 * sweeper_factor, ai_skill)
		var r_px := base_r + apex_widening
		var v_corner := clampf(sqrt(maxf(a_eff_px * corner_accel_util * r_px, 1.0)), 185.0, v_straight_cap)

		# Charge flip time proportional to braking severity (sweepers need partial tilt, hairpins need full 180 flip)
		var ref_v := maxf(speed_px, v_straight_cap * 0.43)
		var brake_need := clampf((ref_v - v_corner) / maxf(ref_v, 140.0), 0.22, 1.0)
		var t_flip_eff := t_flip_margin * brake_need

		# Exact quadratic flip-and-burn envelope:
		#   v * t_flip_eff + (v^2 - v_corner^2) / (2 * a_brake) <= d_ahead
		var at := brake_accel_px * t_flip_eff
		var v_allow := -at + sqrt(at * at + v_corner * v_corner + 2.0 * brake_accel_px * d_ahead)
		if v_allow < v_target:
			v_target = v_allow

	# Update human imperfection & occasional mistakes
	_step_human_variance(delta, speed_px, max_upcoming_curv)

	# 2) Pick Forward Corridor Aim Point — shorten lookahead in tight hairpins so carrot NEVER cuts through inner wall!
	var near_radius := 1.0 / maxf(max_upcoming_curv, 0.00022)
	var look_px := clampf(minf(speed_px * 0.48 + 230.0, near_radius * 0.72), 160.0, 780.0)
	var carrot_samp: Dictionary = track_node.sample_centerline_at_arc(cur_arc + look_px)
	var carrot_center: Vector2 = carrot_samp["pos_world"] as Vector2
	var carrot_right: Vector2 = carrot_samp["right_normal"] as Vector2

	# Skilled drivers aggressively hug the inside apex of upcoming corners
	var apex_bias := clampf(signed_near_curv * 340.0, -0.52, 0.52) * lerpf(0.20, 1.0, ai_skill)
	var lane_frac := clampf(_lane_offset_frac * lerpf(1.0, 0.55, ai_skill) + apex_bias, -0.62, 0.62)
	if _mistake_kind == MistakeKind.WIDE_APEX:
		# Drift wide toward outside of the turn
		lane_frac = clampf(-signf(signed_near_curv) * 0.66 if absf(signed_near_curv) > 0.0002 else 0.58, -0.70, 0.70)

	# Multi-Ship Overtaking & Pack Separation (pass slower ships cleanly on the open side!)
	var sep_push := Vector2.ZERO
	if get_tree() != null:
		var pass_bias := 0.0
		for other in get_tree().get_nodes_in_group("ships"):
			if other == self or not (other is RigidBody2D) or not is_instance_valid(other):
				continue
			var o_ship := other as RigidBody2D
			if ("is_wrecked" in o_ship and bool(o_ship.is_wrecked)) or ("_spectator_hidden" in o_ship and bool(o_ship._spectator_hidden)):
				continue
			var rel := o_ship.global_position - global_position
			var dist := rel.length()
			if dist < 1.0 or dist > 320.0:
				continue
			var fwd_dist := rel.dot(tangent)
			var side_dist := rel.dot(right_normal)
			# If a slower ship is ahead within passing range, steer around the side with more room
			if fwd_dist > 15.0 and fwd_dist < 280.0 and absf(side_dist) < 110.0:
				var o_fwd_speed := o_ship.linear_velocity.dot(tangent)
				var my_fwd_speed := linear_velocity.dot(tangent)
				if my_fwd_speed >= o_fwd_speed - 40.0:
					var other_lat := lat_offset + side_dist
					var pass_sign := -1.0 if other_lat > 0.0 else 1.0
					pass_bias += pass_sign * clampf((280.0 - fwd_dist) / 220.0, 0.0, 0.60)
			# Immediate close-range separation cushion so packs fan out instead of clumping
			if dist < 96.0:
				sep_push -= (rel / dist) * clampf((96.0 - dist) / 72.0, 0.0, 1.0)
		lane_frac = clampf(lane_frac + clampf(pass_bias, -0.55, 0.55), -0.68, 0.68)

	var carrot_world := carrot_center + carrot_right * (lane_frac * half_w)
	var to_carrot := carrot_world - global_position
	var desired_dir := to_carrot.normalized() if to_carrot.length_squared() > 1.0 else tangent
	if sep_push.length_squared() > 0.001:
		desired_dir = (desired_dir + sep_push * 0.42).normalized()

	# 3) Predictive Wall Margin Buffer (pushes away from rails before scraping, softened during Late Flip)
	var lat_vel := linear_velocity.dot(right_normal)
	var proj_lat := lat_offset + lat_vel * 0.36
	var wall_guard_gain := 0.24 if _mistake_kind == MistakeKind.LATE_FLIP else 1.0
	var wall_push := Vector2.ZERO
	var wall_urgency := 0.0
	var safe_band := half_w * 0.66
	if absf(proj_lat) > safe_band:
		wall_urgency = clampf((absf(proj_lat) - safe_band) / maxf(half_w * 0.34, 20.0), 0.0, 1.6)
		wall_push = -signf(proj_lat) * right_normal * (wall_urgency * wall_guard_gain)
		desired_dir = (desired_dir + wall_push * 0.78).normalized()

	# Gently trim speed only when genuinely about to slam the rail
	if absf(lat_offset) > half_w * 0.78 and lat_offset * lat_vel > 0.0 and _mistake_kind != MistakeKind.LATE_FLIP:
		v_target *= 0.80

	# 4) Delta-V Burn Vector (Full-Throttle Commitment + Smart Overburn Hysteresis!)
	var v_desired := desired_dir * v_target
	var dv := v_desired - linear_velocity
	var dv_mag := dv.length()

	var cmd_stick := tangent
	var cmd_throttle := 0.0
	var cmd_overburn := false
	var cmd_lin_dir := Vector2.ZERO
	var cmd_lin_n := 0.0

	if dv_mag > 28.0:
		var burn_dir := dv / dv_mag
		cmd_stick = burn_dir.rotated(_aim_error_rad)
		var nose_dir := Vector2.UP.rotated(rotation)
		var align := nose_dir.dot(burn_dir)

		if has_main:
			# Gate main thruster while flipping, then commit hard (100% throttle!) once aligned
			var is_braking_burn := dv.dot(tangent) < -0.15
			var align_gate := 0.72 if (wall_urgency > 0.55 or is_braking_burn) else 0.52
			if align > align_gate:
				var mag_scale := clampf(dv_mag / maxf(a_max_px * 0.20, 28.0), 0.0, 1.0)
				var align_scale := clampf((align - align_gate) / maxf(0.86 - align_gate, 0.08), 0.35, 1.0)
				cmd_throttle = clampf(mag_scale * align_scale, 0.0, 1.0)

				# Fuel-smart Overburn: burst on genuinely open straights (when fuel > 35%) or emergency retro-brakes!
				var ob_hi := lerpf(0.74, 0.92, ai_aggression)
				var ob_lo := ob_hi - 0.14
				var h_frac := get_heat_fraction()
				var fuel_frac := (fuel_mass / _initial_fuel_mass) if _initial_fuel_mass > 0.0 else 0.0
				if h_frac >= ob_hi or overburn_locked_out or not has_hms() or fuel_frac < 0.28:
					_overburn_latched = false
				elif h_frac <= ob_lo and fuel_frac >= 0.35:
					_overburn_latched = true

				if _overburn_latched and align > 0.87 and cmd_throttle > 0.87:
					var ob_curv_limit := 0.00072 if t_flip_180 < 0.85 else 0.00055
					var is_open_straight := max_upcoming_curv < ob_curv_limit and dv_mag > 180.0 and burn_dir.dot(tangent) > 0.66 and v_target > speed_px + 115.0
					var is_hard_brake := speed_px > v_target * 1.18 and dv_mag > 150.0 and burn_dir.dot(linear_velocity.normalized()) < -0.50
					if (is_open_straight and (ai_aggression > 0.22 or ai_skill > 0.50)) or is_hard_brake:
						cmd_overburn = true
			elif wall_urgency > 0.35 and _current_rcs_linear_force > 0.0:
				# While mid-flip near a wall, use linear RCS to cushion sideways drift
				cmd_lin_dir = wall_push.normalized() if wall_push.length_squared() > 0.0001 else burn_dir
				cmd_lin_n = _current_rcs_linear_force * clampf(wall_urgency, 0.25, 1.0)
		elif _current_rcs_linear_force > 0.0:
			# Main engine destroyed/melted: limp forward using linear RCS!
			cmd_lin_dir = burn_dir
			cmd_lin_n = _current_rcs_linear_force
	else:
		# Cruising right at desired velocity: pre-aim nose down-track for the next burn
		cmd_stick = desired_dir.rotated(_aim_error_rad)

	return {
		"throttle": cmd_throttle,
		"overburn": cmd_overburn,
		"stick": cmd_stick,
		"stabilize": false,
		"linear_rcs_world": cmd_lin_dir,
		"linear_rcs_n": cmd_lin_n,
		"control_style": 0,
	}
