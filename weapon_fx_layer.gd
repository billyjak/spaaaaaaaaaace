extends Node2D

# ---------------------------------------------------------------------------
# Lightweight World-Space Ballistic Projectile & Weapon FX Layer
# Manages high-velocity swept-raycast kinetic rounds (zero tunneling at
# 900+ m/s = 14,400+ px/s!), 1-in-5 incandescent tracer streaks, impact
# sparks, and glowing thermal laser beams.
# ---------------------------------------------------------------------------

var _projectiles: Array[Dictionary] = []
var _sparks: Array[Dictionary] = []
var _beams: Array[Dictionary] = []
var _locks: Array[Dictionary] = []


func _ready() -> void:
	z_index = 20


func clear_all() -> void:
	_projectiles.clear()
	_sparks.clear()
	_beams.clear()
	_locks.clear()
	queue_redraw()


func spawn_bullet(
	shooter: RigidBody2D,
	start_pos: Vector2,
	vel_px: Vector2,
	bullet_mass_kg: float,
	damage: float,
	is_tracer: bool,
	tracer_color: Color,
	max_lifetime_s: float = 0.85
) -> void:
	_projectiles.append({
		"shooter_id": shooter.get_instance_id() if shooter != null else 0,
		"shooter_rid": shooter.get_rid() if shooter != null else RID(),
		"pos": start_pos,
		"prev_pos": start_pos,
		"vel": vel_px,
		"mass_kg": bullet_mass_kg,
		"damage": damage,
		"is_tracer": is_tracer,
		"color": tracer_color,
		"age": 0.0,
		"max_life": max_lifetime_s,
	})


func register_laser_beam(
	start_pos: Vector2,
	end_pos: Vector2,
	beam_color: Color,
	hit_something: bool
) -> void:
	_beams.append({
		"start": start_pos,
		"end": end_pos,
		"color": beam_color,
		"hit": hit_something,
		"ttl": 0.035,
	})


func register_target_lock(
	aim_world_pos: Vector2,
	target_center_world: Vector2,
	tier: int,
	sub_module_name: String,
	reticle_color: Color
) -> void:
	_locks.append({
		"aim": aim_world_pos,
		"center": target_center_world,
		"tier": tier,
		"module": sub_module_name,
		"color": reticle_color,
		"ttl": 0.04,
	})


func spawn_impact_sparks(world_pos: Vector2, normal_dir: Vector2, base_color: Color, count: int = 5) -> void:
	var n_dir := normal_dir.normalized() if normal_dir.length_squared() > 0.01 else Vector2.UP
	for i in range(count):
		var spread := randf_range(-1.15, 1.15)
		var spd := randf_range(90.0, 290.0)
		_sparks.append({
			"pos": world_pos,
			"vel": n_dir.rotated(spread) * spd,
			"color": base_color,
			"ttl": randf_range(0.08, 0.22),
			"max_ttl": 0.22,
		})


func get_active_projectile_count() -> int:
	return _projectiles.size()


func _physics_process(delta: float) -> void:
	var space_state := get_world_2d().direct_space_state if get_world_2d() != null else null
	var needs_redraw := not _projectiles.is_empty() or not _sparks.is_empty() or not _beams.is_empty() or not _locks.is_empty()

	# 1) Step high-velocity kinetic rounds via swept raycast (zero tunneling at 14,400+ px/s!)
	for i in range(_projectiles.size() - 1, -1, -1):
		var p: Dictionary = _projectiles[i]
		var prev_pos: Vector2 = p["pos"] as Vector2
		var vel: Vector2 = p["vel"] as Vector2
		var next_pos := prev_pos + vel * delta
		p["prev_pos"] = prev_pos
		p["age"] = float(p["age"]) + delta

		var hit_done := false
		if space_state != null:
			var query := PhysicsRayQueryParameters2D.create(prev_pos, next_pos)
			query.collide_with_areas = false
			query.collide_with_bodies = true
			var s_rid: RID = p["shooter_rid"] as RID
			if s_rid.is_valid():
				query.exclude = [s_rid]
			var hit := space_state.intersect_ray(query)
			if not hit.is_empty():
				hit_done = true
				var hit_pos: Vector2 = hit["position"] as Vector2
				var hit_norm: Vector2 = hit["normal"] as Vector2
				var collider_obj: Object = hit.get("collider", null)
				var shape_idx: int = int(hit.get("shape", 0))
				if collider_obj is RigidBody2D and collider_obj.has_method("apply_ballistic_hit"):
					collider_obj.apply_ballistic_hit(
						shape_idx,
						hit_pos,
						vel,
						float(p["mass_kg"]),
						float(p["damage"])
					)
				elif collider_obj is RigidBody2D:
					var rb := collider_obj as RigidBody2D
					var rel_v := vel - rb.linear_velocity
					rb.apply_impulse(rel_v * float(p["mass_kg"]), hit_pos - rb.global_position)
				spawn_impact_sparks(hit_pos, hit_norm, Color(1.0, 0.88, 0.45, 1.0), 6 if bool(p["is_tracer"]) else 4)

		if hit_done or float(p["age"]) >= float(p["max_life"]):
			_projectiles.remove_at(i)
		else:
			p["pos"] = next_pos

	# 2) Step impact sparks
	for i in range(_sparks.size() - 1, -1, -1):
		var sp: Dictionary = _sparks[i]
		sp["ttl"] = float(sp["ttl"]) - delta
		if float(sp["ttl"]) <= 0.0:
			_sparks.remove_at(i)
		else:
			sp["pos"] = (sp["pos"] as Vector2) + (sp["vel"] as Vector2) * delta

	# 3) Decay transient laser beam frames
	for i in range(_beams.size() - 1, -1, -1):
		var b: Dictionary = _beams[i]
		b["ttl"] = float(b["ttl"]) - delta
		if float(b["ttl"]) <= 0.0:
			_beams.remove_at(i)

	# 4) Decay transient targeting lock reticles
	for i in range(_locks.size() - 1, -1, -1):
		var lk: Dictionary = _locks[i]
		lk["ttl"] = float(lk["ttl"]) - delta
		if float(lk["ttl"]) <= 0.0:
			_locks.remove_at(i)

	if needs_redraw or not _projectiles.is_empty() or not _sparks.is_empty() or not _beams.is_empty() or not _locks.is_empty():
		queue_redraw()


func _draw() -> void:
	# 1) Draw active Thermal Laser beams (outer glow + scorching white-hot core)
	for b in _beams:
		var p0: Vector2 = to_local(b["start"] as Vector2)
		var p1: Vector2 = to_local(b["end"] as Vector2)
		var col: Color = b["color"] as Color
		draw_line(p0, p1, Color(col.r, col.g, col.b, 0.30), 7.0, true)
		draw_line(p0, p1, Color(col.r, col.g, col.b, 0.85), 2.6, true)
		draw_line(p0, p1, Color(1.0, 0.94, 0.85, 0.96), 1.1, true)
		if bool(b["hit"]):
			draw_circle(p1, 6.5, Color(col.r, col.g, col.b, 0.45))
			draw_circle(p1, 2.8, Color(1.0, 0.96, 0.88, 0.98))

	# 2) Draw kinetic rounds (bright incandescent streaks for 1-in-5 tracers; faint metallic glints for ball rounds)
	for p in _projectiles:
		var head: Vector2 = to_local(p["pos"] as Vector2)
		var vel: Vector2 = p["vel"] as Vector2
		var dir := vel.normalized() if vel.length_squared() > 1.0 else Vector2.UP
		if bool(p["is_tracer"]):
			var col: Color = p["color"] as Color
			var tail := head - dir * clampf(vel.length() * 0.014, 34.0, 140.0)
			draw_line(tail, head, Color(col.r, col.g, col.b, 0.35), 4.5, true)
			draw_line(tail.lerp(head, 0.25), head, Color(col.r, col.g, col.b, 0.95), 2.0, true)
			draw_line(tail.lerp(head, 0.72), head, Color(1.0, 0.98, 0.92, 1.0), 1.2, true)
		else:
			# Non-tracer ball rounds stay nearly invisible in vacuum — just a tiny 6px dark-silver glint
			var tail_b := head - dir * 8.0
			draw_line(tail_b, head, Color(0.85, 0.88, 0.92, 0.22), 1.0, true)

	# 3) Draw metallic impact sparks
	for sp in _sparks:
		var pos: Vector2 = to_local(sp["pos"] as Vector2)
		var vel: Vector2 = sp["vel"] as Vector2
		var alpha := clampf(float(sp["ttl"]) / maxf(float(sp["max_ttl"]), 0.01), 0.0, 1.0)
		var c: Color = sp["color"] as Color
		c.a = alpha
		draw_line(pos - vel * 0.018, pos, c, 1.8, true)

	# 4) Draw diegetic Targeting Computer lock brackets & lead/aim pip
	var default_font := ThemeDB.fallback_font
	for lk in _locks:
		var aim_p: Vector2 = to_local(lk["aim"] as Vector2)
		var ctr_p: Vector2 = to_local(lk["center"] as Vector2)
		var col: Color = lk["color"] as Color
		var tier: int = int(lk["tier"])
		var mod_name: String = str(lk["module"])

		# Corner target bracket around locked craft
		var r := 24.0
		var corner := 7.0
		var bcol := Color(col.r, col.g, col.b, 0.55)
		for sx in [-1.0, 1.0]:
			for sy in [-1.0, 1.0]:
				var c_pt := ctr_p + Vector2(sx * r, sy * r)
				draw_line(c_pt, c_pt + Vector2(-sx * corner, 0.0), bcol, 1.6, true)
				draw_line(c_pt, c_pt + Vector2(0.0, -sy * corner), bcol, 1.6, true)

		# Live computed aim / lead pip (shows T1 wander vs T4 surgical sub-module lock!)
		var pip_r := 5.5 if tier >= 4 else 4.5
		draw_arc(aim_p, pip_r, 0.0, TAU, 16, col, 1.5, true)
		draw_line(aim_p + Vector2(-pip_r - 3.0, 0.0), aim_p + Vector2(-pip_r + 1.0, 0.0), col, 1.3, true)
		draw_line(aim_p + Vector2(pip_r - 1.0, 0.0), aim_p + Vector2(pip_r + 3.0, 0.0), col, 1.3, true)
		draw_line(aim_p + Vector2(0.0, -pip_r - 3.0), aim_p + Vector2(0.0, -pip_r + 1.0), col, 1.3, true)
		draw_line(aim_p + Vector2(0.0, pip_r - 1.0), aim_p + Vector2(0.0, pip_r + 3.0), col, 1.3, true)
		if aim_p.distance_to(ctr_p) > 6.0:
			draw_line(ctr_p, aim_p, Color(col.r, col.g, col.b, 0.30), 1.0, true)

		if default_font != null:
			var tag := ("T%d:%s" % [tier, mod_name.to_upper()]) if not mod_name.is_empty() else ("FCS T%d" % tier)
			draw_string(default_font, ctr_p + Vector2(-24.0, r + 13.0), tag, HORIZONTAL_ALIGNMENT_LEFT, -1, 10, col)
