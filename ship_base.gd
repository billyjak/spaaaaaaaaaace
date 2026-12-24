extends RigidBody2D

signal module_detached(module_name: String, impact_g: float)
signal module_overheated(module_name: String, temp_c: float)
signal ship_wrecked(reason: String, impact_g: float)

# Standard Earth gravity (m/s^2), used to convert Specific Impulse (I_sp in seconds)
# into effective exhaust velocity: v_e = I_sp * STANDARD_GRAVITY (m/s).
const STANDARD_GRAVITY := 9.80665

# Safety floors so Godot's RigidBody2D physics never divides by zero if every
# part mass or radius is manually set to 0 in the Inspector.
const MIN_TOTAL_MASS := 0.01
const MIN_INERTIA := 0.01
const ShipModuleScript = preload("res://ship_module.gd")
const HeatManagementPartScript = preload("res://parts/hms_part.gd")
const WeaponPartScript = preload("res://parts/weapon_part.gd")
const TargetingComputerPartScript = preload("res://parts/targeting_computer_part.gd")
const WeaponFXLayerScript = preload("res://weapon_fx_layer.gd")
const DebrisBodyScript = preload("res://debris_body.gd")

# ---------------------------------------------------------------------------
# Ship Loadout Presets (Small / Medium / Large)
# Each ShipData .tres is a collection of ShipPart pointers (hull, thruster,
# rcs, aux_parts). Swapping ships installs that loadout's parts onto the ship.
# ---------------------------------------------------------------------------
@export_group("Ship Presets")
@export var ship_small: ShipData = preload("res://ship_small.tres")
@export var ship_medium: ShipData = preload("res://ship_medium.tres")
@export var ship_large: ShipData = preload("res://ship_large.tres")
@export_enum("Small", "Medium", "Large") var starting_ship: int = 0
## Starting tech tier (1-4) for Hull, Engine, and RCS on launch.
@export_range(1, 4) var starting_tier: int = 1
## Optional hull scene override (e.g. ship_attempt.tscn) for testing modular blueprints
## while keeping the selected ship class and tech tier stats.
@export var test_hull_scene_override: PackedScene = null

# ---------------------------------------------------------------------------
# Installed Parts (Drag-and-drop .tres parts from res://parts/ to test!)
# If left empty before Play, _ready() equips `starting_ship`.
# If you assign custom parts in the Inspector (or swap them live in Remote
# Inspector), PlayerShip immediately recomputes mass, inertia, thrust, and I_sp.
# ---------------------------------------------------------------------------
@export_group("Installed Parts")
@export var installed_hull: HullPart
@export var installed_thruster: ThrusterPart
@export var installed_rcs: RCSPart
@export var installed_hms: ShipPart
@export var installed_targeting_computer: ShipPart
@export var installed_aux_parts: Array[ShipPart] = []
## When true and a TargetingComputerPart is installed, turrets automatically fire on locked targets.
@export var targeting_auto_fire: bool = false
## Unlimited socket-keyed or internal attachments (guns, ballast, targeting computers, etc.).
## Each entry: { "id": String, "part": ShipPart, "socket": String, "local_offset_m": Vector2 }
@export var attached_parts: Array[Dictionary] = []
## Shared propellant currently in the tank (kg), initialized from installed_hull.fuel_capacity_kg.
@export var fuel_mass: float = 250.0

# ---------------------------------------------------------------------------
# Global Physics Baselines (SI Units)
# Every ThrusterPart and RCSPart scales off these square-cube (L^2 / L^3)
# reference baselines multiplied by each part's own tech_thrust_multiplier:
#   F_main   = reference_thrust_newtons * (thruster.mass_kg / reference_thruster_mass)^(2/3) * tech_mult
#   F_nozzle = reference_rcs_nozzle_thrust_n * (rcs.mass_kg / reference_rcs_mass)^(2/3) * tech_mult
#   tau_rcs  = 2 * F_nozzle * hull.rcs_lever_arm_m
#   F_lin    = 2 * F_nozzle
# ---------------------------------------------------------------------------
@export_group("Global Propulsion Baselines (SI)")
## Baseline NASA-era main engine mass (kg) corresponding to reference_thrust_newtons.
@export var reference_thruster_mass: float = 35.0
## Baseline NASA-era main thrust (N) at reference_thruster_mass (9 kN -> ~2.0-4.6 G on Medium).
@export var reference_thrust_newtons: float = 9000.0
## Square-cube scaling exponent for main engines (2/3 -> L^2 nozzle area / L^3 engine mass).
@export var thrust_mass_exponent: float = 2.0 / 3.0
## Baseline 6-nozzle RCS system mass (kg) corresponding to reference_rcs_nozzle_thrust_n.
@export var reference_rcs_mass: float = 20.0
## Baseline thrust per individual RCS nozzle (N) at reference_rcs_mass (300 N real-world hydrazine jets).
@export var reference_rcs_nozzle_thrust_n: float = 300.0
## Square-cube scaling exponent for RCS nozzles (2/3 -> L^2 area / L^3 volume).
@export var rcs_mass_exponent: float = 2.0 / 3.0
## World scale connecting SI meters to Godot 2D pixels (16 px/m -> 39 px Medium ship = ~2.4 m drone).
@export var pixels_per_meter: float = 16.0

# ---------------------------------------------------------------------------
# Flight Computer & RCS Valve Timing
# ---------------------------------------------------------------------------
@export_group("Flight Computer & RCS Visuals")
## Safety margin multiplier on angular stopping distance when stick-aiming.
@export var brake_multiplier: float = 1.5
## Angular deadband (radians) around stick-aim target (~0.025 rad = ~1.4 deg) to prevent
## microscopic analog stick jitter from constantly firing RCS and wasting propellant.
@export var aim_deadband_rad: float = 0.025
## Minimum time (s) an RCS nozzle stays ON once fired (Space Shuttle PRCS min pulse = 0.08 s).
@export var rcs_min_on_time: float = 0.08
## Minimum cooldown (s) after shutting OFF before an RCS nozzle can fire again (~6 Hz max cycle).
@export var rcs_min_off_time: float = 0.08
## Fraction of derived RCS torque required to trigger a visual puff (filters stick micro-jitter).
@export var rcs_visual_torque_threshold: float = 0.05
## Maximum target angular speed (rad/s) at full stick deflection in Turn (fly-by-wire) mode (4*PI = 2 rev/s).
@export var turn_mode_max_speed_rad_s: float = 4.0 * PI
## Analog stick response curve exponent in Turn mode (>1.0 gives finer precision near center).
@export_range(1.0, 3.0, 0.1) var turn_mode_stick_curve: float = 1.6
## Horizontal left-stick deadband used in Turn and Free Spin modes.
@export_range(0.02, 0.4, 0.01) var turn_stick_deadband: float = 0.12
## Optional control style override (-1 = use GameState.control_style, 0=Point, 1=Turn, 2=Free Spin).
@export_range(-1, 2) var control_style_override: int = -1

# ---------------------------------------------------------------------------
# Overburn & Stefan-Boltzmann Thermal Physics
# ---------------------------------------------------------------------------
@export_group("Overburn & Thermal Physics")
## Cold equilibrium hull temperature (K) at 0% heat (300 K = ~27 C).
@export var ambient_temp_k: float = 300.0
## Thermal safety redline temperature (K) at 100% heat (650 K = ~377 C).
@export var redline_temp_k: float = 650.0
## Heat fraction below which the thermal safety interlock re-enables Overburn after hitting 100%.
@export_range(0.1, 0.9, 0.05) var overheat_recovery_fraction: float = 0.25
## Enable developer mid-flight D-pad ship/part cycling and fuel refill hotkey.
@export var dev_hotkeys_enabled: bool = false

# ---------------------------------------------------------------------------
# Structural Integrity & Impact Physics
# ---------------------------------------------------------------------------
@export_group("Structural Integrity & Impact Physics")
## Enable real impact G-load calculation and modular part shear/detachment.
@export var destruction_enabled: bool = true
## Fixed structural crush pulse duration (s) converting delta-v into framerate-independent G-load.
@export var impact_pulse_duration_s: float = 0.05
## Baseline Tier 1 whole-ship shock G-limit before Transmitter loses signal.
@export var transmitter_shock_g_limit: float = 60.0
## Metallic restitution (bounciness) used for exact rigid-body rebound of sheared parts.
@export_range(0.0, 0.9, 0.05) var debris_restitution: float = 0.35
## Tangential Coulomb friction coefficient used for wall-scrape spin of sheared parts.
@export_range(0.0, 1.5, 0.05) var debris_friction: float = 0.45

var rotational_stabilize := true
var controls_locked: bool = false
var hold_at_start: bool = false
var is_wrecked: bool = false
var current_heat_kj: float = 0.0
var heat_capacity_kj: float = 100.0
var overburn_locked_out: bool = false
var is_overburning: bool = false
var _current_heating_kw: float = 0.0
var _current_cooling_kw: float = 0.0
var _current_max_cooling_kw: float = 18.0
var _current_transfer_rate_kw: float = 62.0
var _hms_safety_interlock: bool = true

const SIZE_KEYS: PackedStringArray = ["small", "medium", "large"]
const HULL_TIER_SLUGS: PackedStringArray = ["steel", "titanium", "carbon", "exotic"]
const ENGINE_TIER_SLUGS: PackedStringArray = ["chemical", "ntr", "fusion", "exotic"]
const RCS_TIER_SLUGS: PackedStringArray = ["hydrazine", "resistojet", "plasma", "exotic"]
const HMS_TIER_SLUGS: PackedStringArray = ["pumped_panels", "titanium_pipes", "carbon_fins", "droplet_curtain"]

var _active_ship_name: String = "Custom"
var _active_size_index: int = 0
var _hull_tier: int = 1
var _engine_tier: int = 1
var _rcs_tier: int = 1
var _hms_tier: int = 1
var _targeting_tier: int = 0
var _tc_time: float = 0.0
var _tc_locked_target: RigidBody2D = null
var _tc_locked_module_name: String = ""
var _tc_active_aim_world: Vector2 = Vector2.ZERO
var _loaded_hull_scene: PackedScene = null
var _initial_fuel_mass: float = 0.0
var _dry_mass: float = 0.0
var _inertia_si: float = 1.0
var _current_max_thrust_n: float = 0.0
var _current_applied_thrust_n: float = 0.0
var _last_active_throttle: float = 0.0
var _spectator_hidden: bool = false
var _current_fuel_burn_rate: float = 0.0
var _current_rcs_burn_rate: float = 0.0
var _current_rcs_nozzle_thrust_n: float = 0.0
var _current_rcs_torque: float = 0.0
var _max_rcs_cw_torque: float = 0.0
var _max_rcs_ccw_torque: float = 0.0
var _current_rcs_linear_force: float = 0.0
var _size_warnings: PackedStringArray = PackedStringArray()

var _active_hull_node: Node2D = null
var _active_collisions: Array[Node2D] = []
var _part_collider_map: Dictionary = {}
var _exhaust_sprite: Sprite2D = null
var _exhaust_base_scale: Vector2 = Vector2.ONE

# Per-part geometry properties cached from modular hull Shape polygons. Each entry:
#   "node": Node2D, "name": String, "role": int (ShipModule.ModuleRole),
#   "hull_mass_weight": float, "area_m2": float, "centroid_m": Vector2,
#   "i_cm_per_kg": float (moment of inertia per kg about part's own centroid)
var _modular_parts: Array[Dictionary] = []
var _aux_mount_positions_m: Array[Vector2] = []
var _hardpoint_sockets: Dictionary = {} # socket_name -> {node, pos_px, pos_m, rotation, firing_arc_deg, is_weld_on, structural_g_multiplier}
var _attached_point_masses: Array[Dictionary] = [] # non-visual attached parts: {id, part, mass_kg, pos_m, socket}
var _mounted_weapons: Array[Dictionary] = [] # active mounted weapons linked to _modular_parts entries
var _center_of_mass_m: Vector2 = Vector2.ZERO
var _main_engine_pos_m: Vector2 = Vector2.ZERO
var _last_main_engine_torque_nm: float = 0.0
var _next_attach_uid: int = 1
var _initial_total_hull_weight: float = 0.0
var _initial_rcs_nozzle_count: int = 0
var _has_main_engine: bool = true
var _hull_damaged: bool = false
var _last_impact_g: float = 0.0

## External pilot command dictionary used by standalone ShipBase instances (or overridden by PlayerShip / AIShip).
## Supported keys: throttle (float), overburn (bool), stick (Vector2), stabilize (bool),
## control_style (int, -1 = default), linear_rcs_world (Vector2), linear_rcs_n (float),
## desired_torque_override (float or null).
var pilot_command: Dictionary = {}

# Impact tracking & detached zero-G debris management
var _prev_linear_velocity: Vector2 = Vector2.ZERO
var _prev_angular_velocity: float = 0.0
var _has_prev_velocity: bool = false
var _ccd_hold_frames: int = 0
var _pending_detach_ids: Dictionary = {}
var _spawned_debris: Array[RigidBody2D] = []
var _debris_exception_timers: Array[Dictionary] = []
var _default_collision_layer: int = 1
var _default_collision_mask: int = 1
var _wreck_drifting_z: bool = false
var _wreck_z_depth: float = 1.0
var _wreck_z_vel: float = 0.0
var _spawn_generation: int = 0

# Discovered RCS nozzles in ship-local space. Each entry stores:
#   "node": Node2D, "name": String, "pos_px": Vector2, "pos_m": Vector2,
#   "thrust_dir_local": Vector2, "unit_torque_per_n": float,
#   "is_rotational": bool, "valve_on": bool, "valve_timer": float
var _rcs_nozzles: Array[Dictionary] = []


func _ready() -> void:
	add_to_group("ships")
	_default_collision_layer = collision_layer
	_default_collision_mask = collision_mask
	contact_monitor = true
	max_contacts_reported = 8
	_init_starting_loadout()


func _init_starting_loadout() -> void:
	_active_size_index = clampi(starting_ship, 0, 2)
	var init_tier := clampi(starting_tier, 1, 4)
	_hull_tier = init_tier
	_engine_tier = init_tier
	_rcs_tier = init_tier
	_hms_tier = init_tier

	# If custom parts were already dragged onto the ship in the Inspector, keep them;
	# otherwise load the selected starting ship size and tech tier.
	if installed_hull != null:
		_active_ship_name = "Custom (%s)" % installed_hull.part_name
		_sync_indices_from_installed_parts()
		_initial_fuel_mass = maxf(installed_hull.fuel_capacity_kg, 0.0)
		fuel_mass = _initial_fuel_mass
		_rebuild_hull_visuals()
		_refresh_all_stats()
	else:
		equip_size_and_tiers(_active_size_index, _hull_tier, _engine_tier, _rcs_tier, _hms_tier)


## Virtual pilot command hook. Standalone ShipBase reads `pilot_command`;
## PlayerShip overrides to read gamepad/keyboard; AIShip overrides with AI driving logic.
func _get_pilot_command(_delta: float) -> Dictionary:
	return pilot_command


## Virtual pre-physics hook (used by PlayerShip for optional developer hotkeys).
func _on_before_physics_step(_delta: float) -> void:
	pass


func get_active_control_style() -> int:
	if control_style_override >= 0:
		return clampi(control_style_override, 0, 2)
	var gs := get_node_or_null("/root/GameState")
	if gs != null and "control_style" in gs:
		return clampi(int(gs.control_style), 0, 2)
	return 0


func get_safe_structural_angular_speed_rad_s() -> float:
	if _modular_parts.is_empty():
		return turn_mode_max_speed_rad_s
	var tier_mult := _get_hull_tier_strength_multiplier()
	var min_break_omega := INF
	for entry in _modular_parts:
		var props := _compute_module_mass_and_inertia(entry)
		var r_len: float = ((props["com_ship_m"] as Vector2) - _center_of_mass_m).length()
		if r_len < 0.05:
			continue
		var tensile_limit_g: float = (
			float(entry.get("tensile_g_limit", 200.0))
			* tier_mult
			* 0.97 # Conservative lower bound accounting for weld tolerance
		)
		var break_omega := sqrt((tensile_limit_g * STANDARD_GRAVITY) / r_len)
		min_break_omega = minf(min_break_omega, break_omega)
	if min_break_omega == INF:
		return turn_mode_max_speed_rad_s
	# Fly-by-wire governor caps safely at 85% of weakest part's breakup speed
	return min_break_omega * 0.85


func _compute_rotational_rcs_torque(stick: Vector2, delta: float, style_override: int = -1) -> float:
	if fuel_mass <= 0.0 or _current_rcs_torque <= 0.0 or _inertia_si <= 0.0 or delta <= 0.0:
		return 0.0

	var style := clampi(style_override, 0, 2) if style_override >= 0 else get_active_control_style()
	if style == 0:
		# POINT MODE: Left stick points the nose directly at that compass heading
		if stick.length() > 0.2:
			var target_rot: float = stick.angle() + PI * 0.5
			var error: float = wrapf(target_rot - rotation, -PI, PI)
			var abs_error: float = abs(error)
			var abs_vel: float = abs(angular_velocity)

			if abs_error < aim_deadband_rad:
				if abs_vel < 0.08:
					angular_velocity = 0.0
					return 0.0
				var stop_torque: float = -angular_velocity * _inertia_si / delta
				return clampf(stop_torque, -_current_rcs_torque, _current_rcs_torque)

			var alpha: float = _current_rcs_torque / _inertia_si
			var alpha_brake: float = alpha / maxf(brake_multiplier, 1.0)
			var desired_speed: float = minf(sqrt(2.0 * alpha_brake * abs_error), abs_error / delta)
			var desired_vel: float = signf(error) * desired_speed
			var required_torque: float = (desired_vel - angular_velocity) * _inertia_si / delta
			return clampf(required_torque, -_current_rcs_torque, _current_rcs_torque)
	else:
		# TURN (1 = Fly-by-Wire Rate w/ Structural Redline Governor) or FREE SPIN (2 = Uncapped Torque)
		var turn_axis := stick.x
		var db := clampf(turn_stick_deadband, 0.02, 0.45)
		if absf(turn_axis) > db:
			var mag := clampf((absf(turn_axis) - db) / maxf(1.0 - db, 0.01), 0.0, 1.0)
			if style == 1:
				var curved := pow(mag, maxf(turn_mode_stick_curve, 1.0))
				var governed_max := minf(maxf(turn_mode_max_speed_rad_s, 0.1), get_safe_structural_angular_speed_rad_s())
				var target_vel := signf(turn_axis) * curved * governed_max
				var req_torque := (target_vel - angular_velocity) * _inertia_si / delta
				return clampf(req_torque, -_current_rcs_torque, _current_rcs_torque)
			else:
				return signf(turn_axis) * mag * _current_rcs_torque

	# Always auto-correct to despin cleanly to 0 rad/s when no rotational input is held
	if absf(angular_velocity) > 0.001:
		var stop_torque: float = -angular_velocity * _inertia_si / delta
		return clampf(stop_torque, -_current_rcs_torque, _current_rcs_torque)
	angular_velocity = 0.0
	return 0.0


func _sync_indices_from_installed_parts() -> void:
	if installed_hull != null:
		_hull_tier = clampi(installed_hull.tech_tier, 1, 4)
		match installed_hull.size_class:
			ShipPart.SizeClass.SMALL:
				_active_size_index = 0
			ShipPart.SizeClass.MEDIUM:
				_active_size_index = 1
			ShipPart.SizeClass.LARGE:
				_active_size_index = 2
	if installed_thruster != null:
		_engine_tier = clampi(installed_thruster.tech_tier, 1, 4)
	if installed_rcs != null:
		_rcs_tier = clampi(installed_rcs.tech_tier, 1, 4)
	if installed_hms != null:
		_hms_tier = clampi(installed_hms.tech_tier, 1, 4)


func _load_hull_part(size_index: int, tier: int) -> HullPart:
	var s_key := SIZE_KEYS[clampi(size_index, 0, 2)]
	var t := clampi(tier, 1, 4)
	var path := "res://parts/hulls/%s/tier_%d/hull_%s_t%d_%s.tres" % [s_key, t, s_key, t, HULL_TIER_SLUGS[t - 1]]
	return load(path) as HullPart


func _load_thruster_part(size_index: int, tier: int) -> ThrusterPart:
	var s_key := SIZE_KEYS[clampi(size_index, 0, 2)]
	var t := clampi(tier, 1, 4)
	var path := "res://parts/thrusters/%s/tier_%d/thruster_%s_t%d_%s.tres" % [s_key, t, s_key, t, ENGINE_TIER_SLUGS[t - 1]]
	return load(path) as ThrusterPart


func _load_rcs_part(size_index: int, tier: int) -> RCSPart:
	var s_key := SIZE_KEYS[clampi(size_index, 0, 2)]
	var t := clampi(tier, 1, 4)
	var path := "res://parts/rcs/%s/tier_%d/rcs_%s_t%d_%s.tres" % [s_key, t, s_key, t, RCS_TIER_SLUGS[t - 1]]
	return load(path) as RCSPart


func _load_hms_part(size_index: int, tier: int) -> ShipPart:
	if tier <= 0:
		return null
	var s_key := SIZE_KEYS[clampi(size_index, 0, 2)]
	var t := clampi(tier, 1, 4)
	var path := "res://parts/hms/%s/tier_%d/hms_%s_t%d_%s.tres" % [s_key, t, s_key, t, HMS_TIER_SLUGS[t - 1]]
	return load(path) as ShipPart


func _load_targeting_part(tier: int) -> ShipPart:
	if tier <= 0:
		return null
	var t := clampi(tier, 1, 4)
	return load("res://parts/targeting/targeting_t%d.tres" % t) as ShipPart


func has_targeting_computer() -> bool:
	return installed_targeting_computer != null and installed_targeting_computer is TargetingComputerPartScript


func get_targeting_tier() -> int:
	if has_targeting_computer():
		return clampi(int(installed_targeting_computer.tech_tier), 1, 4)
	return 0


func get_targeting_lock_info() -> Dictionary:
	if _tc_locked_target == null or not is_instance_valid(_tc_locked_target):
		return {}
	return {
		"target": _tc_locked_target,
		"module_name": _tc_locked_module_name,
		"aim_world": _tc_active_aim_world,
		"tier": get_targeting_tier(),
	}


func get_build_tiers() -> Dictionary:
	var hms_t := 0
	if has_hms() and installed_hms != null:
		hms_t = clampi(installed_hms.tech_tier, 1, 4)
	return {
		"size_idx": _active_size_index,
		"hull_tier": clampi(installed_hull.tech_tier if installed_hull != null else _hull_tier, 1, 4),
		"engine_tier": clampi(installed_thruster.tech_tier if installed_thruster != null else _engine_tier, 1, 4),
		"rcs_tier": clampi(installed_rcs.tech_tier if installed_rcs != null else _rcs_tier, 1, 4),
		"hms_tier": hms_t,
		"targeting_tier": get_targeting_tier(),
	}


func equip_ship(data: ShipData) -> void:
	if data == null:
		return

	_active_ship_name = data.ship_name
	installed_hull = data.hull
	installed_thruster = data.thruster
	installed_rcs = data.rcs
	installed_hms = data.hms
	installed_targeting_computer = data.targeting_computer if "targeting_computer" in data else null
	installed_aux_parts = data.aux_parts.duplicate()
	attached_parts.clear()
	if "attached_parts" in data:
		for raw_item in data.attached_parts:
			if raw_item is Dictionary and raw_item.get("part", null) is ShipPart:
				var copy_item := (raw_item as Dictionary).duplicate()
				if str(copy_item.get("id", "")).is_empty():
					copy_item["id"] = "att_%d" % _next_attach_uid
					_next_attach_uid += 1
				attached_parts.append(copy_item)
	_sync_indices_from_installed_parts()

	_initial_fuel_mass = maxf(installed_hull.fuel_capacity_kg, 0.0) if installed_hull != null else 0.0
	fuel_mass = _initial_fuel_mass

	_rebuild_hull_visuals()
	_refresh_all_stats()


func equip_size_and_tier(size_index: int, tier: int) -> void:
	var t := clampi(tier, 1, 4)
	equip_size_and_tiers(size_index, t, t, t, t)


func equip_size_and_tiers(
	size_index: int,
	hull_tier: int,
	engine_tier: int,
	rcs_tier: int,
	hms_tier: int = -1,
	extra_attached_parts: Array = [],
	targeting_tier: int = 0
) -> void:
	_active_size_index = clampi(size_index, 0, 2)
	_hull_tier = clampi(hull_tier, 1, 4)
	_engine_tier = clampi(engine_tier, 1, 4)
	_rcs_tier = clampi(rcs_tier, 1, 4)
	_hms_tier = clampi(hms_tier if hms_tier >= 0 else _hull_tier, 0, 4)
	_targeting_tier = clampi(targeting_tier, 0, 4)

	var base_preset: ShipData = ship_small
	match _active_size_index:
		0:
			base_preset = ship_small
		1:
			base_preset = ship_medium
		2:
			base_preset = ship_large

	var hull_res := _load_hull_part(_active_size_index, _hull_tier)
	var eng_res := _load_thruster_part(_active_size_index, _engine_tier)
	var rcs_res := _load_rcs_part(_active_size_index, _rcs_tier)
	var hms_res := _load_hms_part(_active_size_index, _hms_tier)
	var tc_res := _load_targeting_part(_targeting_tier)

	_active_ship_name = base_preset.ship_name if base_preset != null else SIZE_KEYS[_active_size_index].capitalize()
	installed_hull = hull_res if hull_res != null else (base_preset.hull if base_preset != null else null)
	installed_thruster = eng_res if eng_res != null else (base_preset.thruster if base_preset != null else null)
	installed_rcs = rcs_res if rcs_res != null else (base_preset.rcs if base_preset != null else null)
	installed_hms = null if _hms_tier == 0 else (hms_res if hms_res != null else (base_preset.hms if base_preset != null else null))
	installed_targeting_computer = null if _targeting_tier == 0 else tc_res
	installed_aux_parts = base_preset.aux_parts.duplicate() if base_preset != null else []
	attached_parts.clear()
	if base_preset != null and "attached_parts" in base_preset:
		for raw_item in base_preset.attached_parts:
			if raw_item is Dictionary and raw_item.get("part", null) is ShipPart:
				var copy_item := (raw_item as Dictionary).duplicate()
				if str(copy_item.get("id", "")).is_empty():
					copy_item["id"] = "att_%d" % _next_attach_uid
					_next_attach_uid += 1
				attached_parts.append(copy_item)
	for raw_extra in extra_attached_parts:
		if raw_extra is Dictionary and raw_extra.get("part", null) is ShipPart:
			var copy_extra := (raw_extra as Dictionary).duplicate()
			if str(copy_extra.get("id", "")).is_empty():
				copy_extra["id"] = "att_%d" % _next_attach_uid
				_next_attach_uid += 1
			attached_parts.append(copy_extra)

	_initial_fuel_mass = maxf(installed_hull.fuel_capacity_kg, 0.0) if installed_hull != null else 0.0
	fuel_mass = _initial_fuel_mass

	_rebuild_hull_visuals()
	_refresh_all_stats()


func cycle_ship_size() -> void:
	var next_size := (_active_size_index + 1) % 3
	equip_size_and_tiers(next_size, _hull_tier, _engine_tier, _rcs_tier, _hms_tier)


func cycle_hull_tier() -> void:
	_hull_tier = (_hull_tier % 4) + 1
	var next_hull := _load_hull_part(_active_size_index, _hull_tier)
	if next_hull != null:
		install_hull(next_hull, false)


func cycle_engine_tier() -> void:
	_engine_tier = (_engine_tier % 4) + 1
	var next_eng := _load_thruster_part(_active_size_index, _engine_tier)
	if next_eng != null:
		install_thruster(next_eng)


func cycle_rcs_tier() -> void:
	_rcs_tier = (_rcs_tier % 4) + 1
	var next_rcs := _load_rcs_part(_active_size_index, _rcs_tier)
	if next_rcs != null:
		install_rcs(next_rcs)


func cycle_hms_tier() -> void:
	_hms_tier = (_hms_tier % 4) + 1
	var next_hms := _load_hms_part(_active_size_index, _hms_tier)
	if next_hms != null:
		install_hms(next_hms)


func install_hull(part: HullPart, refill_fuel: bool = true) -> void:
	installed_hull = part
	if installed_hull != null:
		_initial_fuel_mass = maxf(installed_hull.fuel_capacity_kg, 0.0)
		if refill_fuel:
			fuel_mass = _initial_fuel_mass
		else:
			fuel_mass = minf(fuel_mass, _initial_fuel_mass)
	_rebuild_hull_visuals()
	_refresh_all_stats()


func install_thruster(part: ThrusterPart) -> void:
	installed_thruster = part
	_refresh_all_stats()


func install_rcs(part: RCSPart) -> void:
	installed_rcs = part
	_refresh_all_stats()


func install_hms(part: ShipPart) -> void:
	installed_hms = part
	if installed_hms != null:
		_hms_tier = clampi(installed_hms.tech_tier, 1, 4)
	_refresh_all_stats()


# ---------------------------------------------------------------------------
# Unlimited Socketed / Internal Part Attachment API (Backend Uncapped)
# ---------------------------------------------------------------------------
func get_available_hardpoints() -> PackedStringArray:
	var names := PackedStringArray()
	for k in _hardpoint_sockets.keys():
		names.append(String(k))
	names.sort()
	return names


func get_hardpoint_position_m(socket_name: String) -> Vector2:
	if _hardpoint_sockets.has(socket_name):
		return (_hardpoint_sockets[socket_name] as Dictionary)["pos_m"] as Vector2
	return Vector2.ZERO


func get_attached_part_count() -> int:
	return attached_parts.size()


func attach_part(
	part: ShipPart,
	socket_name: String = "",
	local_offset_m: Vector2 = Vector2.ZERO,
	rebuild: bool = true
) -> String:
	if part == null:
		return ""
	var uid := "att_%d" % _next_attach_uid
	_next_attach_uid += 1
	attached_parts.append({
		"id": uid,
		"part": part,
		"socket": socket_name,
		"local_offset_m": local_offset_m,
	})
	if rebuild and _active_hull_node != null:
		_rebuild_hull_visuals(false)
		_refresh_all_stats()
	return uid


func detach_attached_part(mount_id: String, rebuild: bool = true) -> bool:
	for i in range(attached_parts.size() - 1, -1, -1):
		if str(attached_parts[i].get("id", "")) == mount_id:
			attached_parts.remove_at(i)
			if rebuild and _active_hull_node != null:
				_rebuild_hull_visuals(false)
				_refresh_all_stats()
			return true
	return false


func clear_attached_parts(rebuild: bool = true) -> void:
	attached_parts.clear()
	if rebuild and _active_hull_node != null:
		_rebuild_hull_visuals(false)
		_refresh_all_stats()


func get_flip_and_burn_projection() -> Dictionary:
	var speed_px := linear_velocity.length()
	if speed_px < 10.0 or mass <= 0.0:
		return {"valid": false}

	var vel_dir := linear_velocity / speed_px
	var retro_rot := (-vel_dir).angle() + PI * 0.5
	var turn_angle := absf(wrapf(retro_rot - global_rotation, -PI, PI))

	# Time to finish turning from current heading to retrograde using live RCS & inertia
	var t_flip := 0.0
	if turn_angle > aim_deadband_rad and _current_rcs_torque > 0.0 and _inertia_si > 0.0 and fuel_mass > 0.0:
		var alpha := _current_rcs_torque / _inertia_si
		var alpha_brake := alpha / maxf(brake_multiplier, 1.0)
		t_flip = sqrt(2.0 * turn_angle * (1.0 / alpha + 1.0 / alpha_brake))

	var flip_drift_px := speed_px * t_flip

	# Main engine retro-burn stopping distance using live wet mass & thrust
	var max_accel_px := (_current_max_thrust_n / mass) * pixels_per_meter
	var can_burn := fuel_mass > 0.0 and max_accel_px > 0.001
	var burn_dist_px := (speed_px * speed_px) / (2.0 * max_accel_px) if can_burn else 0.0

	var flip_end_world := global_position + vel_dir * flip_drift_px
	var stop_world := global_position + vel_dir * (flip_drift_px + burn_dist_px)

	return {
		"valid": can_burn,
		"vel_dir": vel_dir,
		"flip_drift_px": flip_drift_px,
		"burn_dist_px": burn_dist_px,
		"total_stop_px": flip_drift_px + burn_dist_px,
		"t_flip": t_flip,
		"flip_end_world": flip_end_world,
		"stop_world": stop_world,
	}


func set_spectator_hidden(hidden: bool) -> void:
	_spectator_hidden = hidden
	if hidden:
		controls_locked = true
		hold_at_start = true
		linear_velocity = Vector2.ZERO
		angular_velocity = 0.0
		collision_layer = 0
		collision_mask = 0
		contact_monitor = false
		if _active_hull_node != null and is_instance_valid(_active_hull_node):
			_active_hull_node.visible = false
	else:
		collision_layer = _default_collision_layer
		collision_mask = _default_collision_mask
		contact_monitor = true
		if _active_hull_node != null and is_instance_valid(_active_hull_node):
			_active_hull_node.visible = true


func get_ghost_snapshot(t: float, teleported: bool = false) -> Array:
	var rcs_mask := 0
	for i in _rcs_nozzles.size():
		var n: Node2D = _rcs_nozzles[i]["node"]
		if is_instance_valid(n) and n.visible:
			rcs_mask |= (1 << i)

	var parts_mask := 0
	var std_names: PackedStringArray = [
		"FuelTank", "Transmitter", "MainEngine", "TrussNE", "TrussSE", "TrussSW", "TrussNW"
	]
	for entry in _modular_parts:
		var idx := std_names.find(String(entry["name"]))
		if idx >= 0:
			parts_mask |= (1 << idx)

	return [
		t,
		global_position.x,
		global_position.y,
		global_rotation,
		_last_active_throttle,
		1 if is_overburning else 0,
		rcs_mask,
		parts_mask,
		1 if teleported else 0,
	]


func place_at_spawn(
	world_pos: Vector2,
	world_rot: float,
	refill_fuel: bool = true,
	clear_existing_debris: bool = true,
	snap_camera: bool = true
) -> void:
	linear_velocity = Vector2.ZERO
	angular_velocity = 0.0
	global_position = world_pos
	global_rotation = world_rot
	# Keep PhysicsServer2D in sync immediately so teleporting a RigidBody2D leaves no residual momentum
	PhysicsServer2D.body_set_state(
		get_rid(),
		PhysicsServer2D.BODY_STATE_TRANSFORM,
		Transform2D(world_rot, world_pos)
	)
	PhysicsServer2D.body_set_state(get_rid(), PhysicsServer2D.BODY_STATE_LINEAR_VELOCITY, Vector2.ZERO)
	PhysicsServer2D.body_set_state(get_rid(), PhysicsServer2D.BODY_STATE_ANGULAR_VELOCITY, 0.0)
	if refill_fuel:
		_spawn_generation += 1
		if clear_existing_debris:
			clear_debris()
		collision_layer = _default_collision_layer
		collision_mask = _default_collision_mask
		contact_monitor = true
		_wreck_drifting_z = false
		_wreck_z_depth = 1.0
		_wreck_z_vel = 0.0
		is_wrecked = false
		_last_impact_g = 0.0
		_has_prev_velocity = false
		_ccd_hold_frames = 0
		_prev_linear_velocity = Vector2.ZERO
		_prev_angular_velocity = 0.0
		_pending_detach_ids.clear()
		fuel_mass = _initial_fuel_mass
		current_heat_kj = 0.0
		overburn_locked_out = false
		is_overburning = false
		if _hull_damaged or _active_hull_node == null or _modular_parts.is_empty():
			_rebuild_hull_visuals(clear_existing_debris)
			_refresh_all_stats()
		else:
			if _active_hull_node != null:
				_active_hull_node.scale = Vector2.ONE
				_active_hull_node.modulate = Color.WHITE
				_active_hull_node.z_index = 0
			_reset_module_thermals()
			_reset_module_health_and_weapons()
			_recalculate_mass_and_inertia()
			_recalculate_propulsion()
	if snap_camera:
		var cam := get_node_or_null("Camera2D")
		if cam != null and cam.has_method("reset_snap"):
			cam.reset_snap()
	_update_telemetry()


func respawn_at_checkpoint(world_pos: Vector2, world_rot: float, swoop_duration_s: float = 1.0) -> void:
	var cam := get_node_or_null("Camera2D")
	var from_world := global_position
	var from_zoom := 1.0
	if cam != null:
		if cam.has_method("get_camera_world_center"):
			from_world = cam.get_camera_world_center()
		from_zoom = cam.zoom.x

	abandon_current_drone_as_derelict()
	place_at_spawn(world_pos, world_rot, true, false, false)

	if cam != null and cam.has_method("start_respawn_swoop"):
		cam.start_respawn_swoop(from_world, from_zoom, swoop_duration_s)


func _register_spawned_debris(piece: RigidBody2D) -> void:
	if is_instance_valid(piece) and not _spawned_debris.has(piece):
		_spawned_debris.append(piece)


func abandon_current_drone_as_derelict() -> RigidBody2D:
	if _active_hull_node == null or not is_instance_valid(_active_hull_node):
		return null
	if _modular_parts.is_empty():
		return null

	var parent_node := get_parent()
	if parent_node == null:
		return null

	var ppm := maxf(pixels_per_meter, 0.001)
	var derelict := RigidBody2D.new()
	derelict.set_script(DebrisBodyScript)
	derelict.name = "DerelictDrone"
	derelict.pixels_per_meter = pixels_per_meter
	derelict.impact_pulse_duration_s = impact_pulse_duration_s
	derelict.tier_strength_multiplier = _get_hull_tier_strength_multiplier()
	derelict.debris_restitution = debris_restitution
	derelict.debris_friction = debris_friction
	derelict.spawn_callback = _register_spawned_debris
	derelict.mass = maxf(mass, 0.5)
	derelict.inertia = maxf(_inertia_si, 0.02) * ppm * ppm
	derelict.center_of_mass_mode = center_of_mass_mode
	derelict.center_of_mass = center_of_mass
	derelict.global_position = global_position
	derelict.global_rotation = global_rotation
	derelict.linear_velocity = linear_velocity
	derelict.angular_velocity = angular_velocity

	var vroot: Node2D = derelict.ensure_visual_root()
	var hull_node := _active_hull_node
	_active_hull_node = null
	_hide_visual_effects_recursive(hull_node)
	hull_node.scale = Vector2.ONE
	hull_node.modulate = Color(hull_node.modulate.r, hull_node.modulate.g, hull_node.modulate.b, 1.0)
	hull_node.z_index = 0
	remove_child(hull_node)
	hull_node.owner = null
	vroot.add_child(hull_node)

	# Transfer every surviving module collider & structural properties onto the derelict body
	var derelict_entries: Array[Dictionary] = []
	var col_map: Dictionary = {}
	for entry in _modular_parts:
		var part_node: Node2D = entry["node"]
		var col_poly: Node2D = entry.get("collider", null)
		if not is_instance_valid(part_node):
			continue
		var props := _compute_module_mass_and_inertia(entry)
		if is_instance_valid(col_poly):
			if col_poly.get_parent() == self:
				remove_child(col_poly)
			col_poly.owner = null
			derelict.add_child(col_poly)
		var d_entry := {
			"node": part_node,
			"collider": col_poly,
			"name": String(entry["name"]),
			"role": int(entry["role"]),
			"mass": float(props["mass"]),
			"inertia": float(props["inertia"]),
			"com_local_m": props["com_ship_m"] as Vector2,
			"shear_g_limit": float(entry["shear_g_limit"]),
			"axial_strength_multiplier": float(entry["axial_strength_multiplier"]),
			"axis_local": entry["axis_local"] as Vector2,
		}
		derelict_entries.append(d_entry)
		if is_instance_valid(col_poly):
			col_map[col_poly] = d_entry

	derelict.modular_entries = derelict_entries
	derelict.collider_to_entry = col_map

	# Clear PlayerShip references to the handed-off hull so place_at_spawn builds a fresh drone
	_active_collisions.clear()
	_part_collider_map.clear()
	_modular_parts.clear()
	_mounted_weapons.clear()
	_rcs_nozzles.clear()
	_exhaust_sprite = null
	_hull_damaged = true

	var was_drifting_z := _wreck_drifting_z
	var saved_z_depth := _wreck_z_depth
	var saved_z_vel := _wreck_z_vel

	parent_node.add_child(derelict)
	_register_spawned_debris(derelict)

	if was_drifting_z:
		derelict.z_depth = saved_z_depth
		derelict.enter_z_drift(0.0, saved_z_vel)
	else:
		add_collision_exception_with(derelict)
		_debris_exception_timers.append({"body": derelict, "time": 0.15})

	return derelict


func _enter_wreck_z_drift(impact_speed_m_s: float = 6.0, expected_gen: int = -1) -> void:
	if expected_gen >= 0 and expected_gen != _spawn_generation:
		return
	if _wreck_drifting_z:
		return
	_wreck_drifting_z = true
	_wreck_z_depth = 1.0
	var speed_boost := clampf(impact_speed_m_s * 0.006, 0.0, 0.10)
	if randf() < 0.5:
		_wreck_z_vel = -(randf_range(0.06, 0.20) + speed_boost * 0.7)
	else:
		_wreck_z_vel = randf_range(0.07, 0.24) + speed_boost
	collision_layer = 0
	collision_mask = 0
	contact_monitor = false
	if _active_hull_node != null and is_instance_valid(_active_hull_node):
		_active_hull_node.z_index = 10 if _wreck_z_vel < 0.0 else -5


func _step_wreck_z_drift(delta: float) -> void:
	if not _wreck_drifting_z:
		return
	_wreck_z_depth = clampf(_wreck_z_depth + _wreck_z_vel * delta, 0.14, 7.0)
	if _active_hull_node != null and is_instance_valid(_active_hull_node):
		var persp := clampf(1.0 / maxf(_wreck_z_depth, 0.14), 0.12, 4.5)
		_active_hull_node.scale = Vector2(persp, persp)
		if _wreck_z_depth >= 1.0:
			var depth_t := clampf((_wreck_z_depth - 1.0) / 3.5, 0.0, 1.0)
			var fade_a := clampf(1.0 - maxf(_wreck_z_depth - 4.5, 0.0) / 2.5, 0.0, 1.0)
			_active_hull_node.modulate = Color(
				lerpf(1.0, 0.52, depth_t),
				lerpf(1.0, 0.58, depth_t),
				lerpf(1.0, 0.70, depth_t),
				fade_a
			)
		else:
			var fade_a := clampf((_wreck_z_depth - 0.14) / maxf(0.42 - 0.14, 0.05), 0.0, 1.0)
			_active_hull_node.modulate = Color(1.0, 1.0, 1.0, fade_a)


func get_heat_fraction() -> float:
	if heat_capacity_kj <= 0.001:
		return 0.0
	return clampf(current_heat_kj / heat_capacity_kj, 0.0, 1.0)


func get_hull_temp_k() -> float:
	return lerpf(ambient_temp_k, redline_temp_k, get_heat_fraction())


func _compute_radiative_cooling_kw(heat_frac: float) -> float:
	var h := clampf(heat_frac, 0.0, 1.0)
	var t_amb := maxf(ambient_temp_k, 1.0)
	var t_max := maxf(redline_temp_k, t_amb + 1.0)
	var t_cur := lerpf(t_amb, t_max, h)
	var t_amb4 := pow(t_amb, 4.0)
	var t_max4 := pow(t_max, 4.0)
	var rad_factor := clampf((pow(t_cur, 4.0) - t_amb4) / maxf(t_max4 - t_amb4, 1.0), 0.0, 1.0)
	return _current_max_cooling_kw * rad_factor


func _get_desired_hull_scene() -> PackedScene:
	if test_hull_scene_override != null:
		return test_hull_scene_override
	return installed_hull.hull_scene if installed_hull != null else null


func _get_transform_relative_to_ship(node: Node2D) -> Transform2D:
	var xform := Transform2D.IDENTITY
	var cur: Node = node
	while cur != null and cur != self:
		if cur is Node2D:
			xform = (cur as Node2D).transform * xform
		cur = cur.get_parent()
	return xform


func _find_first_node_by_name(root: Node, target_name: String) -> Node:
	if root == null:
		return null
	for child in root.get_children():
		if child.name == target_name:
			return child
		var found := _find_first_node_by_name(child, target_name)
		if found != null:
			return found
	return null


func _collect_rcs_nozzles(node: Node) -> void:
	if node == null:
		return
	for child in node.get_children():
		if child is Node2D and child.get_node_or_null("Plume") != null:
			var nozzle_node := child as Node2D
			var xform := _get_transform_relative_to_ship(nozzle_node)
			var pos_px := xform.origin
			var pos_m := pos_px / maxf(pixels_per_meter, 0.001)
			# Exhaust plume shoots along local -Y (Vector2.UP), so Newton's 3rd law
			# thrust acts along local +Y (Vector2.DOWN).
			var thrust_dir_local := xform.basis_xform(Vector2.DOWN).normalized()
			var unit_torque_per_n := pos_m.cross(thrust_dir_local)
			var lever_len := pos_m.length()
			var tangentiality := (absf(unit_torque_per_n) / lever_len) if lever_len > 0.001 else 0.0
			var is_rotational := absf(unit_torque_per_n) > 0.01 and tangentiality >= 0.5
			nozzle_node.visible = false
			_rcs_nozzles.append({
				"node": nozzle_node,
				"name": String(nozzle_node.name),
				"pos_px": pos_px,
				"pos_m": pos_m,
				"thrust_dir_local": thrust_dir_local,
				"unit_torque_per_n": unit_torque_per_n,
				"is_rotational": is_rotational,
				"valve_on": false,
				"valve_timer": 0.0,
			})
		else:
			_collect_rcs_nozzles(child)


func _compute_polygon_mass_properties(poly_px: PackedVector2Array) -> Dictionary:
	var n := poly_px.size()
	if n < 3:
		return {"area_m2": 0.0, "centroid_m": Vector2.ZERO, "i_cm_per_kg": 0.0}

	var inv_ppm := 1.0 / maxf(pixels_per_meter, 0.001)
	var twice_area := 0.0
	var centroid_acc := Vector2.ZERO
	var j_origin_acc := 0.0

	for i in n:
		var a := poly_px[i] * inv_ppm
		var b := poly_px[(i + 1) % n] * inv_ppm
		var cross := a.cross(b)
		twice_area += cross
		centroid_acc += (a + b) * cross
		j_origin_acc += cross * (a.dot(a) + a.dot(b) + b.dot(b))

	var signed_area := 0.5 * twice_area
	if absf(signed_area) < 1e-8:
		var avg := Vector2.ZERO
		for pt in poly_px:
			avg += pt * inv_ppm
		return {"area_m2": 0.0, "centroid_m": avg / float(n), "i_cm_per_kg": 0.0}

	var centroid_m := centroid_acc / (6.0 * signed_area)
	var j_origin := j_origin_acc / 12.0
	# Parallel Axis Theorem back to the polygon's own centroid: I_cm / m = J_origin / A - |C|^2
	var i_cm_per_kg := maxf((j_origin / signed_area) - centroid_m.length_squared(), 0.0)
	return {
		"area_m2": absf(signed_area),
		"centroid_m": centroid_m,
		"i_cm_per_kg": i_cm_per_kg,
	}


func _infer_module_role(part_node: Node2D) -> int:
	if part_node is ShipModuleScript:
		return int(part_node.role)
	var lower := String(part_node.name).to_lower()
	if lower.contains("fuel") or lower.contains("tank"):
		return ShipModuleScript.ModuleRole.FUEL_TANK
	if lower.contains("engine") or lower.contains("thruster"):
		return ShipModuleScript.ModuleRole.MAIN_ENGINE
	if lower.contains("transmitter") or lower.contains("receiver") or lower.contains("avionics"):
		return ShipModuleScript.ModuleRole.TRANSMITTER
	return ShipModuleScript.ModuleRole.STRUCTURE


func clear_debris() -> void:
	for entry in _debris_exception_timers:
		var body: RigidBody2D = entry["body"]
		if is_instance_valid(body):
			remove_collision_exception_with(body)
	_debris_exception_timers.clear()

	for debris in _spawned_debris:
		if is_instance_valid(debris):
			debris.queue_free()
	_spawned_debris.clear()


func _get_hull_tier_strength_multiplier() -> float:
	var tier := clampi(installed_hull.tech_tier if installed_hull != null else _hull_tier, 1, 4)
	match tier:
		1:
			return 1.0
		2:
			return 1.25
		3:
			return 1.50
		4:
			return 1.80
	return 1.0


func _rebuild_hull_visuals(clear_existing_debris: bool = true) -> void:
	if clear_existing_debris:
		clear_debris()
	_pending_detach_ids.clear()
	_hull_damaged = false
	_has_main_engine = true
	_initial_total_hull_weight = 0.0
	_initial_rcs_nozzle_count = 0

	# Immediately detach and free previous hull and reparented/generated collision shapes
	for col in _active_collisions:
		if is_instance_valid(col):
			if col.get_parent() == self:
				remove_child(col)
			col.queue_free()
	_active_collisions.clear()
	_part_collider_map.clear()
	_modular_parts.clear()
	_mounted_weapons.clear()
	_aux_mount_positions_m.clear()
	_hardpoint_sockets.clear()
	_attached_point_masses.clear()
	_center_of_mass_m = Vector2.ZERO
	_main_engine_pos_m = Vector2.ZERO
	_last_main_engine_torque_nm = 0.0

	if _active_hull_node != null:
		remove_child(_active_hull_node)
		_active_hull_node.queue_free()
		_active_hull_node = null

	_loaded_hull_scene = _get_desired_hull_scene()
	_exhaust_sprite = null
	_exhaust_base_scale = Vector2.ONE
	_rcs_nozzles.clear()

	if _loaded_hull_scene != null:
		_active_hull_node = _loaded_hull_scene.instantiate() as Node2D
		add_child(_active_hull_node)

		# 1) Legacy single-collider hulls: reparent HullCollision (or any direct Collision* child)
		var legacy_cols: Array[Node2D] = []
		var hull_col: Node2D = _active_hull_node.get_node_or_null("HullCollision") as Node2D
		if hull_col != null:
			legacy_cols.append(hull_col)
		else:
			for child in _active_hull_node.get_children():
				if child is CollisionShape2D or child is CollisionPolygon2D:
					legacy_cols.append(child as Node2D)

		if not legacy_cols.is_empty():
			for col in legacy_cols:
				var col_transform := _get_transform_relative_to_ship(col)
				col.get_parent().remove_child(col)
				col.owner = null
				add_child(col)
				col.transform = col_transform
				_active_collisions.append(col)
		else:
			# 2) Modular blueprints: auto-generate one CollisionPolygon2D per part's Shape Polygon2D
			# and cache each part's centroid, area, and self-inertia for exact CoM & Moment of Inertia.
			var inv_ppm := 1.0 / maxf(pixels_per_meter, 0.001)
			for child in _active_hull_node.get_children():
				if child is Marker2D:
					var cname_lower := String(child.name).to_lower()
					if cname_lower.begins_with("auxmount"):
						var mx := _get_transform_relative_to_ship(child as Node2D)
						_aux_mount_positions_m.append(mx.origin * inv_ppm)
						continue
					if cname_lower.begins_with("hardpoint"):
						var hx := _get_transform_relative_to_ship(child as Node2D)
						var s_arc := float(child.firing_arc_deg) if ("firing_arc_deg" in child) else 360.0
						var s_weld := bool(child.is_weld_on) if ("is_weld_on" in child) else false
						var s_gmult := float(child.structural_g_multiplier) if ("structural_g_multiplier" in child) else 1.0
						_hardpoint_sockets[String(child.name)] = {
							"node": child as Marker2D,
							"pos_px": hx.origin,
							"pos_m": hx.origin * inv_ppm,
							"rotation": hx.get_rotation(),
							"firing_arc_deg": s_arc,
							"is_weld_on": s_weld,
							"structural_g_multiplier": s_gmult,
						}
						continue
				if not (child is Node2D):
					continue
				var part_node := child as Node2D
				var shape_poly := part_node.get_node_or_null("Shape") as Polygon2D
				if shape_poly == null or shape_poly.polygon.size() < 3:
					continue
				var xform := _get_transform_relative_to_ship(shape_poly)
				var transformed_pts := PackedVector2Array()
				transformed_pts.resize(shape_poly.polygon.size())
				for idx in shape_poly.polygon.size():
					transformed_pts[idx] = xform * shape_poly.polygon[idx]
				var col_poly := CollisionPolygon2D.new()
				col_poly.name = "%sCollision" % part_node.name
				col_poly.polygon = transformed_pts
				add_child(col_poly)
				_active_collisions.append(col_poly)
				_part_collider_map[col_poly] = part_node

				var props := _compute_polygon_mass_properties(transformed_pts)
				var role := _infer_module_role(part_node)
				var weight: float
				var shear_limit := 11.0
				var axial_mult := 2.2
				var tensile_limit := 200.0
				var base_temp_c := 20.0
				var max_temp_c := 400.0
				var spec_heat := 0.045
				var idle_heat_kw := 0.0
				var tap_frac := 0.50
				if part_node is ShipModuleScript:
					weight = maxf(float(part_node.hull_mass_weight), 0.0)
					shear_limit = maxf(float(part_node.shear_g_limit), 1.0)
					axial_mult = maxf(float(part_node.axial_strength_multiplier), 1.0)
					tensile_limit = maxf(float(part_node.tensile_g_limit), 10.0)
					base_temp_c = float(part_node.baseline_temp_c)
					max_temp_c = maxf(float(part_node.max_temp_c), base_temp_c + 10.0)
					spec_heat = maxf(float(part_node.specific_heat_kj_per_kg_c), 0.005)
					idle_heat_kw = maxf(float(part_node.natural_idle_heat_kw), 0.0)
					tap_frac = clampf(float(part_node.hms_tap_fraction), 0.0, 1.0)
				else:
					weight = 0.0 if role == ShipModuleScript.ModuleRole.MAIN_ENGINE else maxf(float(props["area_m2"]), 0.001)
					if role == ShipModuleScript.ModuleRole.FUEL_TANK:
						shear_limit = 32.0
						axial_mult = 1.0
						tensile_limit = 320.0
						max_temp_c = 220.0
						spec_heat = 0.055
						tap_frac = 0.50
					elif role == ShipModuleScript.ModuleRole.TRANSMITTER:
						shear_limit = 22.0
						axial_mult = 1.5
						tensile_limit = 160.0
						max_temp_c = 100.0
						spec_heat = 0.055
						idle_heat_kw = 0.2
						tap_frac = 0.35
					elif role == ShipModuleScript.ModuleRole.MAIN_ENGINE:
						shear_limit = 17.0
						axial_mult = 1.8
						tensile_limit = 260.0
						max_temp_c = 600.0
						spec_heat = 0.056
						tap_frac = 1.0

				var part_xform := _get_transform_relative_to_ship(part_node)
				var axis_local := part_xform.basis_xform(Vector2.UP).normalized()

				var max_hp_mod := _compute_module_max_hp(role)
				_modular_parts.append({
					"node": part_node,
					"collider": col_poly,
					"shape": shape_poly,
					"base_shape_color": shape_poly.color,
					"name": String(part_node.name),
					"role": role,
					"hull_mass_weight": weight,
					"shear_g_limit": shear_limit,
					"axial_strength_multiplier": axial_mult,
					"tensile_g_limit": tensile_limit,
					"weld_variance": randf_range(0.97, 1.03),
					"axis_local": axis_local,
					"area_m2": float(props["area_m2"]),
					"centroid_m": props["centroid_m"] as Vector2,
					"i_cm_per_kg": float(props["i_cm_per_kg"]),
					"baseline_temp_c": base_temp_c,
					"max_temp_c": max_temp_c,
					"specific_heat_kj_per_kg_c": spec_heat,
					"natural_idle_heat_kw": idle_heat_kw,
					"hms_tap_fraction": tap_frac,
					"temp_c": base_temp_c,
					"internal_heat_kw": 0.0,
					"external_heat_kw": 0.0,
					"weapon_heat_kw": 0.0,
					"laser_ext_heat_kw": 0.0,
					"hp": max_hp_mod,
					"max_hp": max_hp_mod,
					"hit_flash_timer": 0.0,
					"melted": false,
				})
				_initial_total_hull_weight += weight

			# Spawn unlimited socket-keyed & internal attached_parts (weapons, ballast, computers, etc.)
			_spawn_attached_part_modules()

		# Find ExhaustSprite anywhere inside the hull (supports both hull root and MainEngine/ExhaustSprite)
		_exhaust_sprite = _find_first_node_by_name(_active_hull_node, "ExhaustSprite") as Sprite2D
		if _exhaust_sprite != null:
			_exhaust_base_scale = _exhaust_sprite.scale

		# Discover every mounted RCS nozzle recursively (any Node2D with a Plume child)
		_collect_rcs_nozzles(_active_hull_node)
		_initial_rcs_nozzle_count = _rcs_nozzles.size()

	_update_exhaust_visual(0.0)
	var empty_throttles := PackedFloat32Array()
	empty_throttles.resize(_rcs_nozzles.size())
	_update_rcs_visuals(empty_throttles, 0.0)


func _spawn_attached_part_modules() -> void:
	if _active_hull_node == null or attached_parts.is_empty():
		return
	var ppm := maxf(pixels_per_meter, 0.001)
	var inv_ppm := 1.0 / ppm
	for idx in attached_parts.size():
		var item: Dictionary = attached_parts[idx]
		var part: ShipPart = item.get("part", null) as ShipPart
		if part == null:
			continue
		var mount_id := str(item.get("id", "att_%d" % (idx + 1)))
		var socket_name := str(item.get("socket", ""))
		var pos_px := Vector2.ZERO
		var rot_rad := 0.0
		if not socket_name.is_empty() and _hardpoint_sockets.has(socket_name):
			var s_info: Dictionary = _hardpoint_sockets[socket_name]
			pos_px = s_info["pos_px"] as Vector2
			rot_rad = float(s_info["rotation"])
		else:
			var offset_m: Vector2 = item.get("local_offset_m", Vector2.ZERO) as Vector2
			pos_px = offset_m * ppm

		var mount_dir_deg := float(item.get("mount_dir_deg", 0.0))
		if absf(mount_dir_deg) > 0.01:
			var is_turret_part := (
				part is WeaponPartScript
				and int((part as WeaponPartScript).mount_style) != int(WeaponPartScript.MountStyle.FIXED)
			)
			if not is_turret_part:
				rot_rad += deg_to_rad(mount_dir_deg)

		if part.visual_scene != null:
			var mod_inst := part.visual_scene.instantiate() as Node2D
			if mod_inst != null:
				mod_inst.name = "%s_%s" % [socket_name if not socket_name.is_empty() else "Internal", mount_id]
				mod_inst.position = pos_px
				mod_inst.rotation = rot_rad
				if mod_inst is ShipModuleScript:
					mod_inst.role = ShipModuleScript.ModuleRole.HARDPOINT_MOUNT
					mod_inst.attached_part_mass_kg = maxf(part.mass_kg, 0.0)
					mod_inst.mounted_socket_name = socket_name
				_active_hull_node.add_child(mod_inst)

				var shape_poly := mod_inst.get_node_or_null("Shape") as Polygon2D
				var col_poly: CollisionPolygon2D = null
				var props := {"area_m2": 0.04, "centroid_m": pos_px * inv_ppm, "i_cm_per_kg": 0.01}
				if shape_poly != null and shape_poly.polygon.size() >= 3:
					var xform := _get_transform_relative_to_ship(shape_poly)
					var transformed_pts := PackedVector2Array()
					transformed_pts.resize(shape_poly.polygon.size())
					for p_idx in shape_poly.polygon.size():
						transformed_pts[p_idx] = xform * shape_poly.polygon[p_idx]
					col_poly = CollisionPolygon2D.new()
					col_poly.name = "%sCollision" % mod_inst.name
					col_poly.polygon = transformed_pts
					add_child(col_poly)
					_active_collisions.append(col_poly)
					_part_collider_map[col_poly] = mod_inst
					props = _compute_polygon_mass_properties(transformed_pts)

				var part_xform := _get_transform_relative_to_ship(mod_inst)
				var axis_local := part_xform.basis_xform(Vector2.UP).normalized()
				var sock_g_mult := 1.0
				var sock_arc_deg := 360.0
				if not socket_name.is_empty() and _hardpoint_sockets.has(socket_name):
					sock_g_mult = float((_hardpoint_sockets[socket_name] as Dictionary).get("structural_g_multiplier", 1.0))
					sock_arc_deg = float((_hardpoint_sockets[socket_name] as Dictionary).get("firing_arc_deg", 360.0))
				var att_max_hp := _compute_module_max_hp(ShipModuleScript.ModuleRole.HARDPOINT_MOUNT)
				var mod_entry := {
					"node": mod_inst,
					"collider": col_poly,
					"shape": shape_poly,
					"base_shape_color": shape_poly.color if shape_poly != null else Color.WHITE,
					"name": String(mod_inst.name),
					"role": ShipModuleScript.ModuleRole.HARDPOINT_MOUNT,
					"hull_mass_weight": 0.0,
					"attached_part_mass_kg": maxf(part.mass_kg, 0.0),
					"attached_part": part,
					"mount_id": mount_id,
					"mounted_socket_name": socket_name,
					"shear_g_limit": maxf(part.shear_g_limit * sock_g_mult, 1.0),
					"axial_strength_multiplier": maxf(part.axial_strength_multiplier, 1.0),
					"tensile_g_limit": maxf(part.tensile_g_limit, 10.0),
					"weld_variance": randf_range(0.97, 1.03),
					"axis_local": axis_local,
					"area_m2": float(props["area_m2"]),
					"centroid_m": props["centroid_m"] as Vector2,
					"i_cm_per_kg": float(props["i_cm_per_kg"]),
					"baseline_temp_c": 20.0,
					"max_temp_c": maxf(part.max_temp_c, 50.0),
					"specific_heat_kj_per_kg_c": maxf(part.specific_heat_kj_per_kg_c, 0.005),
					"natural_idle_heat_kw": maxf(part.natural_idle_heat_kw, 0.0),
					"hms_tap_fraction": clampf(part.hms_tap_fraction, 0.0, 1.0),
					"temp_c": 20.0,
					"internal_heat_kw": 0.0,
					"external_heat_kw": 0.0,
					"weapon_heat_kw": 0.0,
					"laser_ext_heat_kw": 0.0,
					"hp": att_max_hp,
					"max_hp": att_max_hp,
					"hit_flash_timer": 0.0,
					"melted": false,
				}
				_modular_parts.append(mod_entry)

				if part is WeaponPartScript:
					var wpart := part as WeaponPartScript
					var eff_arc := minf(float(wpart.firing_arc_deg), sock_arc_deg)
					if int(wpart.mount_style) == int(WeaponPartScript.MountStyle.FIXED):
						eff_arc = 0.0
					var pivot := mod_inst.get_node_or_null("BarrelPivot") as Node2D
					var muzzle := pivot.get_node_or_null("MuzzlePoint") as Marker2D if pivot != null else null
					var mflash := pivot.get_node_or_null("MuzzleFlash") as CanvasItem if pivot != null else null
					var w_entry := {
						"part": wpart,
						"node": mod_inst,
						"module_entry": mod_entry,
						"socket": socket_name,
						"pivot": pivot,
						"muzzle": muzzle,
						"muzzle_flash": mflash,
						"firing_arc_deg": eff_arc,
						"ammo_remaining": int(wpart.max_ammo) if int(wpart.weapon_kind) == int(WeaponPartScript.WeaponKind.KINETIC_AUTOCANNON) else 0,
						"shots_fired": 0,
						"cooldown": 0.05,
						"flash_timer": 0.0,
						"local_aim_angle": 0.0,
						"mount_dir_deg": mount_dir_deg,
						"tc_phase": float(idx) * 1.93 + 0.37,
					}
					mod_entry["weapon_ref"] = w_entry
					_mounted_weapons.append(w_entry)
				continue

		# Internal / non-visual attached part: exact position-based point mass & inertia
		_attached_point_masses.append({
			"id": mount_id,
			"part": part,
			"mass_kg": maxf(part.mass_kg, 0.0),
			"pos_m": pos_px * inv_ppm,
			"socket": socket_name,
		})


func _refresh_all_stats() -> void:
	_validate_installed_part_sizes()
	_recalculate_mass_and_inertia()
	_recalculate_propulsion()
	_current_applied_thrust_n = 0.0
	_current_fuel_burn_rate = 0.0
	_current_rcs_burn_rate = 0.0
	_update_telemetry()


func _validate_installed_part_sizes() -> void:
	_size_warnings.clear()
	if installed_hull == null:
		return
	var hull_size := installed_hull.size_class
	var hull_label := ShipPart.size_class_name(hull_size)

	if installed_thruster != null and not installed_thruster.fits_hull_size(hull_size):
		_size_warnings.append(
			"Engine %s (%s) > %s hull"
			% [installed_thruster.part_name, ShipPart.size_class_name(installed_thruster.size_class), hull_label]
		)
	if installed_rcs != null and not installed_rcs.fits_hull_size(hull_size):
		_size_warnings.append(
			"RCS %s (%s) > %s hull"
			% [installed_rcs.part_name, ShipPart.size_class_name(installed_rcs.size_class), hull_label]
		)
	if installed_hms != null and not installed_hms.fits_hull_size(hull_size):
		_size_warnings.append(
			"HMS %s (%s) > %s hull"
			% [installed_hms.part_name, ShipPart.size_class_name(installed_hms.size_class), hull_label]
		)
	for aux in installed_aux_parts:
		if aux != null and not aux.fits_hull_size(hull_size):
			_size_warnings.append(
				"Aux %s (%s) > %s hull"
				% [aux.part_name, ShipPart.size_class_name(aux.size_class), hull_label]
			)
	for item in attached_parts:
		var ap: ShipPart = item.get("part", null) as ShipPart
		if ap != null and not ap.fits_hull_size(hull_size):
			_size_warnings.append(
				"Part %s (%s) > %s hull"
				% [ap.part_name, ShipPart.size_class_name(ap.size_class), hull_label]
			)

	for warning in _size_warnings:
		push_warning("SPAAAAAAAAAACE part size mismatch: %s" % warning)


func _get_inertia_radius_m() -> float:
	return maxf(installed_hull.inertia_radius_m, 0.01) if installed_hull != null else 1.5


func _get_rcs_lever_arm_m() -> float:
	return maxf(installed_hull.rcs_lever_arm_m, 0.0) if installed_hull != null else 1.8


# Returns every installed part's mass and radial distance from the center of mass.
# Currently all parts share the hull's inertia_radius_m, making it easy to swap in
# per-part positions or pixel-based CoM calculations later.
func _get_ship_parts() -> Array[Dictionary]:
	var r := _get_inertia_radius_m()
	var parts: Array[Dictionary] = []

	if installed_hull != null:
		parts.append({"name": "hull", "mass": maxf(installed_hull.mass_kg, 0.0), "radius_m": r})
	if installed_thruster != null:
		parts.append({"name": "thruster", "mass": maxf(installed_thruster.mass_kg, 0.0), "radius_m": r})
	if installed_rcs != null:
		parts.append({"name": "rcs", "mass": maxf(installed_rcs.mass_kg, 0.0), "radius_m": r})
	if installed_hms != null:
		parts.append({"name": "hms", "mass": maxf(installed_hms.mass_kg, 0.0), "radius_m": r})
	for i in installed_aux_parts.size():
		var aux := installed_aux_parts[i]
		if aux != null:
			parts.append({"name": "aux_%d" % i, "mass": maxf(aux.mass_kg, 0.0), "radius_m": r})
	for i in attached_parts.size():
		var ap: ShipPart = attached_parts[i].get("part", null) as ShipPart
		if ap != null:
			parts.append({"name": "attached_%d" % i, "mass": maxf(ap.mass_kg, 0.0), "radius_m": r})

	parts.append({"name": "fuel", "mass": maxf(fuel_mass, 0.0), "radius_m": r})
	return parts


func _recalculate_mass_and_inertia() -> void:
	# Modular hull path: real per-part Center of Mass + Parallel Axis Theorem Moment of Inertia
	if not _modular_parts.is_empty():
		var mass_elements: Array[Dictionary] = []
		var hull_mass_kg := maxf(installed_hull.mass_kg, 0.0) if installed_hull != null else 0.0
		var thruster_mass_kg := maxf(installed_thruster.mass_kg, 0.0) if installed_thruster != null else 0.0
		var rcs_mass_kg := maxf(installed_rcs.mass_kg, 0.0) if installed_rcs != null else 0.0
		var cur_fuel_kg := maxf(fuel_mass, 0.0)

		var total_hull_weight := _initial_total_hull_weight
		var fuel_tank_count := 0
		var main_engine_count := 0
		for part in _modular_parts:
			var role: int = part["role"]
			if role == ShipModuleScript.ModuleRole.FUEL_TANK:
				fuel_tank_count += 1
			elif role == ShipModuleScript.ModuleRole.MAIN_ENGINE:
				main_engine_count += 1
		if total_hull_weight <= 0.0:
			for part in _modular_parts:
				total_hull_weight += float(part["hull_mass_weight"])

		# Distribute hull dry mass by explicit per-part weights (preserving original denominator
		# so detaching a part genuinely removes its mass from the ship!), thruster mass onto
		# MainEngine(s), live fuel_mass onto FuelTank(s), and attached hardpoint part mass onto
		# HARDPOINT_MOUNT modules.
		var dry := 0.0
		var engine_pos_accum := Vector2.ZERO
		var engine_pos_count := 0
		for part in _modular_parts:
			var role: int = part["role"]
			var centroid_m: Vector2 = part["centroid_m"]
			var i_cm_per_kg: float = part["i_cm_per_kg"]
			var part_dry_kg := 0.0

			if total_hull_weight > 0.0:
				part_dry_kg += hull_mass_kg * (float(part["hull_mass_weight"]) / total_hull_weight)
			if role == ShipModuleScript.ModuleRole.MAIN_ENGINE and main_engine_count > 0 and _has_main_engine:
				part_dry_kg += thruster_mass_kg / float(main_engine_count)
				engine_pos_accum += centroid_m
				engine_pos_count += 1
			elif role == ShipModuleScript.ModuleRole.HARDPOINT_MOUNT:
				part_dry_kg += maxf(float(part.get("attached_part_mass_kg", 0.0)), 0.0)
				# Live kinetic ammo mass sheds in real time at the gun's exact hardpoint position!
				if part.has("weapon_ref"):
					var wref: Dictionary = part["weapon_ref"] as Dictionary
					var wp: WeaponPartScript = wref.get("part", null) as WeaponPartScript
					if wp != null:
						var ammo_kg := wp.get_ammo_mass_kg(int(wref.get("ammo_remaining", 0)))
						if ammo_kg > 0.0:
							mass_elements.append({
								"mass": ammo_kg,
								"pos_m": centroid_m,
								"i_cm_per_kg": i_cm_per_kg,
							})

			if part_dry_kg > 0.0:
				dry += part_dry_kg
				mass_elements.append({
					"mass": part_dry_kg,
					"pos_m": centroid_m,
					"i_cm_per_kg": i_cm_per_kg,
				})

			if role == ShipModuleScript.ModuleRole.FUEL_TANK and fuel_tank_count > 0 and cur_fuel_kg > 0.0:
				mass_elements.append({
					"mass": cur_fuel_kg / float(fuel_tank_count),
					"pos_m": centroid_m,
					"i_cm_per_kg": i_cm_per_kg,
				})

		_main_engine_pos_m = (engine_pos_accum / float(engine_pos_count)) if engine_pos_count > 0 else Vector2.ZERO

		# Fallbacks only on intact custom blueprints that omitted FuelTank or MainEngine roles
		if main_engine_count == 0 and _has_main_engine and not _hull_damaged and thruster_mass_kg > 0.0:
			dry += thruster_mass_kg
			mass_elements.append({"mass": thruster_mass_kg, "pos_m": Vector2.ZERO, "i_cm_per_kg": 0.0})
		if fuel_tank_count == 0 and not _hull_damaged and cur_fuel_kg > 0.0:
			mass_elements.append({"mass": cur_fuel_kg, "pos_m": Vector2.ZERO, "i_cm_per_kg": 0.0})

		# Distribute RCS system mass across surviving RCS nozzles (preserving per-nozzle mass)
		if rcs_mass_kg > 0.0:
			if not _rcs_nozzles.is_empty():
				var denom := float(maxi(_initial_rcs_nozzle_count, _rcs_nozzles.size()))
				var per_nozzle_kg := rcs_mass_kg / denom
				dry += per_nozzle_kg * float(_rcs_nozzles.size())
				for noz in _rcs_nozzles:
					mass_elements.append({
						"mass": per_nozzle_kg,
						"pos_m": noz["pos_m"] as Vector2,
						"i_cm_per_kg": 0.0,
					})
			elif not _hull_damaged:
				dry += rcs_mass_kg
				mass_elements.append({"mass": rcs_mass_kg, "pos_m": Vector2.ZERO, "i_cm_per_kg": 0.0})

		# Distribute installed HMS symmetrically across AuxMount* markers (paired radiator panels/bus)
		if installed_hms != null:
			var hms_kg := maxf(installed_hms.mass_kg, 0.0)
			if hms_kg > 0.0:
				dry += hms_kg
				if not _aux_mount_positions_m.is_empty():
					var per_mount_hms := hms_kg / float(_aux_mount_positions_m.size())
					for mount_pos_m in _aux_mount_positions_m:
						mass_elements.append({"mass": per_mount_hms, "pos_m": mount_pos_m, "i_cm_per_kg": 0.0})
				else:
					mass_elements.append({"mass": hms_kg, "pos_m": Vector2.ZERO, "i_cm_per_kg": 0.0})

		# Dedicated Avionics Bay: Targeting Computer adds real core mass (zero CoM shift)
		if installed_targeting_computer != null:
			var tc_kg := maxf(installed_targeting_computer.mass_kg, 0.0)
			if tc_kg > 0.0:
				dry += tc_kg
				mass_elements.append({"mass": tc_kg, "pos_m": Vector2.ZERO, "i_cm_per_kg": 0.0})

		# Distribute each installed aux part symmetrically across AuxMount* markers
		# (e.g., paired port/starboard mounts) so symmetric gear stays balanced in CoM
		# while still adding its real radial inertia at the mount distance.
		for aux in installed_aux_parts:
			if aux == null:
				continue
			var aux_kg := maxf(aux.mass_kg, 0.0)
			if aux_kg <= 0.0:
				continue
			dry += aux_kg
			if not _aux_mount_positions_m.is_empty():
				var per_mount_kg := aux_kg / float(_aux_mount_positions_m.size())
				for mount_pos_m in _aux_mount_positions_m:
					mass_elements.append({"mass": per_mount_kg, "pos_m": mount_pos_m, "i_cm_per_kg": 0.0})
			else:
				mass_elements.append({"mass": aux_kg, "pos_m": Vector2.ZERO, "i_cm_per_kg": 0.0})

		# Exact per-socket / per-offset point mass for internal or non-visual attached parts
		for pm in _attached_point_masses:
			var pm_kg: float = maxf(float(pm.get("mass_kg", 0.0)), 0.0)
			if pm_kg <= 0.0:
				continue
			dry += pm_kg
			mass_elements.append({
				"mass": pm_kg,
				"pos_m": pm.get("pos_m", Vector2.ZERO) as Vector2,
				"i_cm_per_kg": 0.0,
			})

		# 1) Total mass and exact Center of Mass
		var total_mass := 0.0
		var com_weighted := Vector2.ZERO
		for el in mass_elements:
			var m: float = el["mass"]
			total_mass += m
			com_weighted += (el["pos_m"] as Vector2) * m

		_center_of_mass_m = (com_weighted / total_mass) if total_mass > MIN_TOTAL_MASS else Vector2.ZERO
		center_of_mass_mode = RigidBody2D.CENTER_OF_MASS_MODE_CUSTOM
		center_of_mass = _center_of_mass_m * pixels_per_meter

		# 2) Exact Moment of Inertia via Parallel Axis Theorem: I = sum(m_i * (i_cm_i + |p_i - CoM|^2))
		var total_inertia := 0.0
		for el in mass_elements:
			var m: float = el["mass"]
			var d_sq: float = ((el["pos_m"] as Vector2) - _center_of_mass_m).length_squared()
			total_inertia += m * (float(el["i_cm_per_kg"]) + d_sq)

		_dry_mass = dry
		mass = maxf(total_mass, MIN_TOTAL_MASS)
		_inertia_si = maxf(total_inertia, MIN_INERTIA)
		# Godot 2D RigidBody2D operates in pixels (kg*px^2), so scale SI inertia by ppm^2
		# so wall/ship collision spin matches real-world rotational inertia!
		var ppm_sq := maxf(pixels_per_meter, 0.001) * maxf(pixels_per_meter, 0.001)
		inertia = _inertia_si * ppm_sq
		if get_rid().is_valid():
			PhysicsServer2D.body_set_param(get_rid(), PhysicsServer2D.BODY_PARAM_MASS, mass)
			PhysicsServer2D.body_set_param(get_rid(), PhysicsServer2D.BODY_PARAM_INERTIA, inertia)
		return

	# Legacy single-collider hull path: uniform-radius inertia approximation around origin
	_center_of_mass_m = Vector2.ZERO
	center_of_mass_mode = RigidBody2D.CENTER_OF_MASS_MODE_AUTO
	var parts := _get_ship_parts()
	var total_mass := 0.0
	var total_inertia := 0.0
	var dry := 0.0

	for part in parts:
		var part_mass: float = part["mass"]
		var part_radius: float = part["radius_m"]
		total_mass += part_mass
		total_inertia += part_mass * part_radius * part_radius
		if part["name"] != "fuel":
			dry += part_mass

	_dry_mass = dry
	mass = maxf(total_mass, MIN_TOTAL_MASS)
	_inertia_si = maxf(total_inertia, MIN_INERTIA)
	var ppm_sq := maxf(pixels_per_meter, 0.001) * maxf(pixels_per_meter, 0.001)
	inertia = _inertia_si * ppm_sq


func _recalculate_propulsion() -> void:
	if installed_thruster != null and _has_main_engine:
		_current_max_thrust_n = installed_thruster.get_max_thrust_newtons(
			reference_thruster_mass, reference_thrust_newtons, thrust_mass_exponent
		)
	else:
		_current_max_thrust_n = 0.0

	if installed_rcs != null:
		_current_rcs_nozzle_thrust_n = installed_rcs.get_nozzle_thrust_newtons(
			reference_rcs_mass, reference_rcs_nozzle_thrust_n, rcs_mass_exponent
		)
	else:
		_current_rcs_nozzle_thrust_n = 0.0

	# Derive real RCS rotational & linear authority directly from every discovered nozzle
	# relative to the ship's live Center of Mass (_center_of_mass_m).
	# Falls back to symmetric 2-nozzle hull estimates only if a hull has no mounted nozzles.
	if not _rcs_nozzles.is_empty():
		var cw_tau := 0.0
		var ccw_tau := 0.0
		var max_axis_linear := 0.0
		for nozzle in _rcs_nozzles:
			var r_m: Vector2 = (nozzle["pos_m"] as Vector2) - _center_of_mass_m
			var thrust_dir_local: Vector2 = nozzle["thrust_dir_local"]
			var unit_tau := r_m.cross(thrust_dir_local)
			var lever_len := r_m.length()
			var tangentiality := (absf(unit_tau) / lever_len) if lever_len > 0.001 else 0.0
			var is_rot := absf(unit_tau) > 0.01 and tangentiality >= 0.5
			nozzle["unit_torque_per_n"] = unit_tau
			nozzle["is_rotational"] = is_rot

			if is_rot:
				if unit_tau > 0.0:
					cw_tau += unit_tau * _current_rcs_nozzle_thrust_n
				elif unit_tau < 0.0:
					ccw_tau += (-unit_tau) * _current_rcs_nozzle_thrust_n

		# Sample cardinal axes to estimate linear RCS authority for HUD / braking availability
		for dir in [Vector2.UP, Vector2.DOWN, Vector2.LEFT, Vector2.RIGHT]:
			var axis_n := 0.0
			for nozzle in _rcs_nozzles:
				var d: float = (nozzle["thrust_dir_local"] as Vector2).dot(dir)
				if d > 0.1:
					axis_n += d * _current_rcs_nozzle_thrust_n
			max_axis_linear = maxf(max_axis_linear, axis_n)

		_max_rcs_cw_torque = cw_tau
		_max_rcs_ccw_torque = ccw_tau
		_current_rcs_torque = maxf(cw_tau, ccw_tau)
		_current_rcs_linear_force = max_axis_linear
	else:
		if _hull_damaged:
			_max_rcs_cw_torque = 0.0
			_max_rcs_ccw_torque = 0.0
			_current_rcs_torque = 0.0
			_current_rcs_linear_force = 0.0
		else:
			var lever_arm := _get_rcs_lever_arm_m()
			_max_rcs_cw_torque = 2.0 * _current_rcs_nozzle_thrust_n * lever_arm
			_max_rcs_ccw_torque = _max_rcs_cw_torque
			_current_rcs_torque = _max_rcs_cw_torque
			_current_rcs_linear_force = 2.0 * _current_rcs_nozzle_thrust_n

	if installed_hms != null and installed_hms is HeatManagementPartScript:
		heat_capacity_kj = maxf(float(installed_hms.heat_capacity_kj), 1.0)
		_current_max_cooling_kw = maxf(float(installed_hms.max_radiative_cooling_kw), 0.0)
		_current_transfer_rate_kw = maxf(float(installed_hms.transfer_rate_kw), 0.0)
		_hms_safety_interlock = bool(installed_hms.overburn_safety_interlock)
	else:
		# Flying naked (no HMS): zero main thermal bus, zero active transfer pipe, no safety interlock
		heat_capacity_kj = 0.0
		_current_max_cooling_kw = 0.0
		_current_transfer_rate_kw = 0.0
		_hms_safety_interlock = false
		overburn_locked_out = false
	current_heat_kj = clampf(current_heat_kj, 0.0, heat_capacity_kj) if heat_capacity_kj > 0.001 else 0.0


func _find_modular_part_entry(part_node: Node2D) -> Dictionary:
	for entry in _modular_parts:
		if entry["node"] == part_node:
			return entry
	return {}


func _compute_module_mass_and_inertia(part_entry: Dictionary) -> Dictionary:
	var part_node: Node2D = part_entry["node"]
	var role: int = part_entry["role"]
	var hull_mass_kg := maxf(installed_hull.mass_kg, 0.0) if installed_hull != null else 0.0
	var thruster_mass_kg := maxf(installed_thruster.mass_kg, 0.0) if installed_thruster != null else 0.0
	var rcs_mass_kg := maxf(installed_rcs.mass_kg, 0.0) if installed_rcs != null else 0.0

	var base_kg := 0.0
	if _initial_total_hull_weight > 0.0:
		base_kg += hull_mass_kg * (float(part_entry["hull_mass_weight"]) / _initial_total_hull_weight)
	if role == ShipModuleScript.ModuleRole.MAIN_ENGINE and _has_main_engine:
		base_kg += thruster_mass_kg
	if role == ShipModuleScript.ModuleRole.FUEL_TANK:
		base_kg += maxf(fuel_mass, 0.0)
	if role == ShipModuleScript.ModuleRole.HARDPOINT_MOUNT:
		base_kg += maxf(float(part_entry.get("attached_part_mass_kg", 0.0)), 0.0)

	var centroid_m: Vector2 = part_entry["centroid_m"]
	var i_cm_per_kg: float = part_entry["i_cm_per_kg"]
	var total_kg := base_kg
	var com_weighted := centroid_m * base_kg

	# Include any RCS nozzles mounted on this module (e.g. RcsCW + RcsCCW on a truss)
	var child_nozzles: Array[Dictionary] = []
	var per_nozzle_kg := (rcs_mass_kg / float(_initial_rcs_nozzle_count)) if _initial_rcs_nozzle_count > 0 else 0.0
	if per_nozzle_kg > 0.0:
		for noz in _rcs_nozzles:
			var noz_node: Node2D = noz["node"]
			if is_instance_valid(noz_node) and part_node.is_ancestor_of(noz_node):
				child_nozzles.append(noz)
				total_kg += per_nozzle_kg
				com_weighted += (noz["pos_m"] as Vector2) * per_nozzle_kg

	total_kg = maxf(total_kg, 0.5)
	var module_com_m := (com_weighted / total_kg) if base_kg > 0.0 or not child_nozzles.is_empty() else centroid_m

	# Parallel Axis Theorem around the module's combined center of mass
	var total_i := base_kg * (i_cm_per_kg + (centroid_m - module_com_m).length_squared())
	for noz in child_nozzles:
		total_i += per_nozzle_kg * ((noz["pos_m"] as Vector2) - module_com_m).length_squared()

	return {
		"mass": total_kg,
		"inertia": maxf(total_i, 0.02),
		"com_ship_m": module_com_m,
	}


func _integrate_forces(state: PhysicsDirectBodyState2D) -> void:
	if hold_at_start:
		_prev_linear_velocity = Vector2.ZERO
		_prev_angular_velocity = 0.0
		_has_prev_velocity = true
		return

	if not _has_prev_velocity:
		_prev_linear_velocity = state.linear_velocity
		_prev_angular_velocity = state.angular_velocity
		_has_prev_velocity = true
		return

	var contact_count := state.get_contact_count()
	if contact_count > 0 and destruction_enabled and not _wreck_drifting_z and not _modular_parts.is_empty():
		var ppm := maxf(pixels_per_meter, 0.001)
		var pulse_s := maxf(impact_pulse_duration_s, 0.005)
		var tier_mult := _get_hull_tier_strength_multiplier()
		var ship_xform: Transform2D = state.transform
		var ship_com_world: Vector2 = ship_xform * center_of_mass

		# Aggregate strongest contact per hit modular part
		var part_hits: Dictionary = {}
		var fuel_tank_contacted := false
		var max_close_speed_m_s := 0.0

		for i in contact_count:
			var local_shape_idx := state.get_contact_local_shape(i)
			var owner_id := shape_find_owner(local_shape_idx)
			var col_node := shape_owner_get_owner(owner_id) as Node2D
			var part_node: Node2D = _part_collider_map.get(col_node, null)
			if part_node == null or not is_instance_valid(part_node):
				continue

			var part_id := part_node.get_instance_id()
			if _pending_detach_ids.has(part_id):
				continue

			var contact_world: Vector2 = state.get_contact_collider_position(i)
			var push_normal: Vector2 = state.get_contact_local_normal(i).normalized()
			if push_normal.length_squared() < 0.01:
				continue

			var r_ship_px := contact_world - ship_com_world
			var v_self_contact := _prev_linear_velocity + Vector2(
				-_prev_angular_velocity * r_ship_px.y,
				_prev_angular_velocity * r_ship_px.x
			)
			var v_other_contact: Vector2 = state.get_contact_collider_velocity_at_position(i)
			var v_rel_px := v_self_contact - v_other_contact
			var v_close_m_s := maxf(-v_rel_px.dot(push_normal), 0.0) / ppm
			max_close_speed_m_s = maxf(max_close_speed_m_s, v_close_m_s)

			# Reduced-mass factor: walls=1.0, tiny debris=~0.04, heavier ships=m_other/(m_self+m_other)
			var mass_factor := 1.0
			var other_obj := state.get_contact_collider_object(i)
			if other_obj is RigidBody2D:
				var m_other := maxf((other_obj as RigidBody2D).mass, 0.01)
				mass_factor = m_other / (mass + m_other)

			var eff_dv_m_s := v_close_m_s * mass_factor
			var local_g := (eff_dv_m_s / pulse_s) / STANDARD_GRAVITY
			_last_impact_g = maxf(_last_impact_g, local_g)

			var entry := _find_modular_part_entry(part_node)
			if entry.is_empty():
				continue
			if int(entry["role"]) == ShipModuleScript.ModuleRole.FUEL_TANK:
				fuel_tank_contacted = true

			if not part_hits.has(part_id) or local_g > float(part_hits[part_id]["impact_g"]):
				part_hits[part_id] = {
					"entry": entry,
					"impact_g": local_g,
					"contact_world": contact_world,
					"push_normal": push_normal,
					"v_other_contact": v_other_contact,
				}

		var sheared_outer := false
		var strongest_shear_frac := 1.0
		var fatal_reason := ""
		var fatal_g := 0.0

		for part_id in part_hits.keys():
			var hit: Dictionary = part_hits[part_id]
			var entry: Dictionary = hit["entry"]
			var impact_g: float = hit["impact_g"]
			var push_normal: Vector2 = hit["push_normal"]
			# Directional structural strength: axial compression (straight down the beam into
			# the hub) is stronger than 90-deg perpendicular shear/bending at the tip.
			var axis_world := ship_xform.basis_xform(entry["axis_local"] as Vector2).normalized()
			var axial := clampf(absf(push_normal.dot(axis_world)), 0.0, 1.0)
			var axial_mult := maxf(float(entry.get("axial_strength_multiplier", 1.0)), 1.0)
			var limit_g := float(entry["shear_g_limit"]) * tier_mult * lerpf(1.0, axial_mult, axial * axial)
			if impact_g <= limit_g:
				continue

			var part_node: Node2D = entry["node"]
			var role: int = entry["role"]
			var props := _compute_module_mass_and_inertia(entry)
			var m_part: float = props["mass"]
			var i_part: float = props["inertia"]
			var part_com_world: Vector2 = ship_xform * ((props["com_ship_m"] as Vector2) * ppm)

			# Exact 2D rigid-body post-impact velocity & spin of the detached part (zero randomness!)
			var r_part_ship_px := part_com_world - ship_com_world
			var v_part_pre := _prev_linear_velocity + Vector2(
				-_prev_angular_velocity * r_part_ship_px.y,
				_prev_angular_velocity * r_part_ship_px.x
			)
			var contact_world: Vector2 = hit["contact_world"]
			var v_other_contact: Vector2 = hit["v_other_contact"]
			var r_tip_m := (contact_world - part_com_world) / ppm
			var v_tip_rel_m := (v_part_pre - v_other_contact) / ppm + Vector2(
				-_prev_angular_velocity * r_tip_m.y,
				_prev_angular_velocity * r_tip_m.x
			)

			var v_n := v_tip_rel_m.dot(push_normal)
			var r_cross_n := r_tip_m.cross(push_normal)
			var denom_n := (1.0 / m_part) + (r_cross_n * r_cross_n) / maxf(i_part, 0.001)
			var j_n := -(1.0 + debris_restitution) * minf(v_n, 0.0) / denom_n

			var tangent := Vector2(-push_normal.y, push_normal.x)
			var v_t := v_tip_rel_m.dot(tangent)
			var r_cross_t := r_tip_m.cross(tangent)
			var denom_t := (1.0 / m_part) + (r_cross_t * r_cross_t) / maxf(i_part, 0.001)
			var j_t := clampf(-v_t / denom_t, -debris_friction * j_n, debris_friction * j_n)

			var j_si := push_normal * j_n + tangent * j_t
			var v_debris_px := v_part_pre + (j_si / m_part) * ppm
			var w_debris := _prev_angular_velocity + r_tip_m.cross(j_si) / maxf(i_part, 0.001)

			_pending_detach_ids[part_id] = true
			call_deferred("_execute_detach_module", {
				"spawn_gen": _spawn_generation,
				"part_node": part_node,
				"impact_g": impact_g,
				"impact_speed_m_s": max_close_speed_m_s,
				"enter_z_immediately": true,
				"mass": m_part,
				"inertia": i_part,
				"com_ship_m": props["com_ship_m"],
				"v_debris_px": v_debris_px,
				"w_debris": w_debris,
				"push_normal": push_normal,
				"emit_signal": not is_wrecked,
			})

			if role == ShipModuleScript.ModuleRole.FUEL_TANK:
				fatal_reason = "HULL RUPTURE"
				fatal_g = maxf(fatal_g, impact_g)
			elif role == ShipModuleScript.ModuleRole.TRANSMITTER:
				if fatal_reason.is_empty():
					fatal_reason = "SIGNAL LOST"
				fatal_g = maxf(fatal_g, impact_g)
			else:
				sheared_outer = true
				strongest_shear_frac = minf(strongest_shear_frac, clampf(limit_g / maxf(impact_g, 0.001), 0.2, 0.85))

		# Glancing shear-through: if only outer appendages sheared off (not the core tank),
		# cap the remaining ship's velocity change to the weld's shear yield fraction.
		if sheared_outer and not fuel_tank_contacted and fatal_reason.is_empty():
			state.linear_velocity = _prev_linear_velocity.lerp(state.linear_velocity, strongest_shear_frac)
			state.angular_velocity = lerpf(_prev_angular_velocity, state.angular_velocity, strongest_shear_frac)

		# Whole-ship transmitted shock check on Transmitter (even if outer parts took the contact)
		var body_dv_m_s := (state.linear_velocity - _prev_linear_velocity).length() / ppm
		var whole_ship_g := (body_dv_m_s / pulse_s) / STANDARD_GRAVITY
		_last_impact_g = maxf(_last_impact_g, whole_ship_g)
		if fatal_reason.is_empty() and whole_ship_g > transmitter_shock_g_limit * tier_mult:
			fatal_reason = "SIGNAL LOST"
			fatal_g = whole_ship_g

		if is_wrecked:
			# Already-uncontrollable drone (e.g. mid-flight thermal meltdown) just had its first impact:
			# shatter on tank rupture or immediately drift away onto the Z-axis!
			if fatal_reason == "HULL RUPTURE":
				call_deferred("_execute_fatal_wreck", "HULL RUPTURE", fatal_g, state.linear_velocity, state.angular_velocity, false, true, _spawn_generation)
			else:
				call_deferred("_enter_wreck_z_drift", max_close_speed_m_s, _spawn_generation)
		elif not fatal_reason.is_empty():
			is_wrecked = true
			controls_locked = true
			call_deferred("_execute_fatal_wreck", fatal_reason, fatal_g, state.linear_velocity, state.angular_velocity, true, true, _spawn_generation)

		_ccd_hold_frames = 0
		_prev_linear_velocity = state.linear_velocity
		_prev_angular_velocity = state.angular_velocity
	else:
		# Godot's CCD_MODE_CAST_RAY often pre-brakes linear_velocity 1 frame BEFORE
		# reporting polygon contacts (contact_count == 0). If speed drops sharply without
		# thruster explanation, preserve the true pre-CCD velocity for up to 2 ticks so
		# the immediately following contact frame measures the real impact speed.
		var max_expected_dv_px := (
			((_current_applied_thrust_n + _current_rcs_linear_force) / maxf(mass, MIN_TOTAL_MASS))
			* maxf(pixels_per_meter, 0.001)
			* maxf(state.step, 0.001)
		) + 24.0
		var dv_px := (state.linear_velocity - _prev_linear_velocity).length()
		var slowed_down := state.linear_velocity.length_squared() < _prev_linear_velocity.length_squared()
		if _ccd_hold_frames == 0 and slowed_down and dv_px > max_expected_dv_px:
			_ccd_hold_frames = 2
		elif _ccd_hold_frames > 0:
			_ccd_hold_frames -= 1
			if _ccd_hold_frames == 0:
				_prev_linear_velocity = state.linear_velocity
				_prev_angular_velocity = state.angular_velocity
		else:
			_prev_linear_velocity = state.linear_velocity
			_prev_angular_velocity = state.angular_velocity


func _hide_visual_effects_recursive(node: Node) -> void:
	if node == null:
		return
	for child in node.get_children():
		if child.name == "ExhaustSprite" and child is CanvasItem:
			(child as CanvasItem).visible = false
		elif child is Node2D and child.get_node_or_null("Plume") != null:
			(child as Node2D).visible = false
		else:
			_hide_visual_effects_recursive(child)


func _execute_detach_module(info: Dictionary) -> void:
	var expected_gen: int = int(info.get("spawn_gen", -1))
	if expected_gen >= 0 and expected_gen != _spawn_generation:
		return
	var part_node: Node2D = info["part_node"]
	if not is_instance_valid(part_node) or _active_hull_node == null:
		return
	if not _active_hull_node.is_ancestor_of(part_node):
		return

	var entry := _find_modular_part_entry(part_node)
	if entry.is_empty():
		return

	_hull_damaged = true
	var role: int = entry["role"]
	var mod_name: String = entry["name"]
	var ppm := maxf(pixels_per_meter, 0.001)

	# 1) Remove old collider from PlayerShip
	var col_poly: Node2D = entry["collider"]
	if is_instance_valid(col_poly):
		_part_collider_map.erase(col_poly)
		_active_collisions.erase(col_poly)
		if col_poly.get_parent() == self:
			remove_child(col_poly)
		col_poly.queue_free()

	# 2) Remove any RCS nozzles mounted on this module
	for i in range(_rcs_nozzles.size() - 1, -1, -1):
		var noz_node: Node2D = _rcs_nozzles[i]["node"]
		if not is_instance_valid(noz_node) or part_node.is_ancestor_of(noz_node):
			_rcs_nozzles.remove_at(i)

	# 3) If MainEngine detached, shut off main thruster and exhaust reference
	if role == ShipModuleScript.ModuleRole.MAIN_ENGINE:
		_has_main_engine = false
		if _exhaust_sprite != null and (not is_instance_valid(_exhaust_sprite) or part_node.is_ancestor_of(_exhaust_sprite)):
			_exhaust_sprite = null

	# 3b) If a mounted weapon detached, remove it from active weapons so it stops firing & drops ammo mass
	if entry.has("weapon_ref"):
		_mounted_weapons.erase(entry["weapon_ref"])

	_modular_parts.erase(entry)

	# 4) Spawn zero-G RigidBody2D debris with exact world transform, mass, inertia, and velocity
	var part_world_xform := part_node.global_transform
	var shape_poly := part_node.get_node_or_null("Shape") as Polygon2D
	var push_normal: Vector2 = info["push_normal"]

	var debris := RigidBody2D.new()
	debris.set_script(DebrisBodyScript)
	debris.name = "%sDebris" % mod_name
	debris.pixels_per_meter = pixels_per_meter
	debris.impact_pulse_duration_s = impact_pulse_duration_s
	debris.tier_strength_multiplier = _get_hull_tier_strength_multiplier()
	debris.debris_restitution = debris_restitution
	debris.debris_friction = debris_friction
	debris.mass = maxf(float(info["mass"]), 0.5)
	debris.inertia = maxf(float(info["inertia"]), 0.02) * ppm * ppm

	# Compute CoM in the debris body's local coordinates (matching part_node's local frame)
	var com_ship_px := (info["com_ship_m"] as Vector2) * ppm
	var part_rel_ship := _get_transform_relative_to_ship(part_node)
	var com_local_px := part_rel_ship.affine_inverse() * com_ship_px
	debris.center_of_mass_mode = RigidBody2D.CENTER_OF_MASS_MODE_CUSTOM
	debris.center_of_mass = com_local_px

	debris.global_position = part_world_xform.origin + push_normal * 1.5
	debris.global_rotation = part_world_xform.get_rotation()
	debris.linear_velocity = info["v_debris_px"]
	debris.angular_velocity = float(info["w_debris"])

	# Reparent visual module onto the debris body's VisualRoot and shut off plumes/exhaust
	var vroot: Node2D = debris.ensure_visual_root()
	part_node.get_parent().remove_child(part_node)
	part_node.owner = null
	part_node.transform = Transform2D.IDENTITY
	_hide_visual_effects_recursive(part_node)
	vroot.add_child(part_node)

	if shape_poly != null and shape_poly.polygon.size() >= 3:
		var debris_col := CollisionPolygon2D.new()
		var pts := PackedVector2Array()
		pts.resize(shape_poly.polygon.size())
		var s_xform := shape_poly.transform
		for idx in shape_poly.polygon.size():
			pts[idx] = s_xform * shape_poly.polygon[idx]
		debris_col.polygon = pts
		debris.add_child(debris_col)

	var enter_z_now := bool(info.get("enter_z_immediately", false))
	var impact_spd := float(info.get("impact_speed_m_s", 6.0))

	var parent_node := get_parent()
	if parent_node != null:
		parent_node.add_child(debris)
		_register_spawned_debris(debris)
		if enter_z_now:
			debris.enter_z_drift(impact_spd)
		else:
			add_collision_exception_with(debris)
			_debris_exception_timers.append({"body": debris, "time": 0.15})
	else:
		debris.queue_free()

	# 5) Recompute live mass, CoM, inertia, and remaining thruster/RCS authority
	_recalculate_mass_and_inertia()
	_recalculate_propulsion()
	if bool(info.get("emit_signal", true)):
		module_detached.emit(mod_name, float(info["impact_g"]))

	# 6) If all engines AND all RCS nozzles are now gone, drone is uncontrollable -> derelict/wreck!
	if not is_wrecked and not _has_main_engine and _rcs_nozzles.is_empty():
		is_wrecked = true
		controls_locked = true
		_execute_fatal_wreck(
			"PROPULSION LOST",
			float(info["impact_g"]),
			linear_velocity,
			angular_velocity,
			true,
			bool(info.get("enter_z_immediately", false))
		)


func _execute_fatal_wreck(
	reason: String,
	impact_g: float,
	ship_vel_px: Vector2,
	ship_ang_vel: float,
	emit_wreck_signal: bool = true,
	from_wall_impact: bool = true,
	expected_gen: int = -1
) -> void:
	if expected_gen >= 0 and expected_gen != _spawn_generation:
		return
	_update_exhaust_visual(0.0, false)
	var empty_throttles := PackedFloat32Array()
	empty_throttles.resize(_rcs_nozzles.size())
	_update_rcs_visuals(empty_throttles, 0.0)

	var from_impact := from_wall_impact and impact_g > 0.01

	# On core Hull Rupture, scatter every remaining attached module along its true rigid-body tangent
	if reason == "HULL RUPTURE":
		var ppm := maxf(pixels_per_meter, 0.001)
		var ship_com_world := global_transform * center_of_mass
		var remaining := _modular_parts.duplicate()
		for entry in remaining:
			var part_node: Node2D = entry["node"]
			if not is_instance_valid(part_node):
				continue
			var props := _compute_module_mass_and_inertia(entry)
			var part_com_world := global_transform * ((props["com_ship_m"] as Vector2) * ppm)
			var r_px := part_com_world - ship_com_world
			var v_part := ship_vel_px + Vector2(-ship_ang_vel * r_px.y, ship_ang_vel * r_px.x)
			var out_dir := r_px.normalized() if r_px.length_squared() > 0.1 else Vector2.ZERO
			_execute_detach_module({
				"part_node": part_node,
				"impact_g": impact_g,
				"impact_speed_m_s": maxf(ship_vel_px.length() / ppm, 6.0),
				"enter_z_immediately": from_impact,
				"mass": props["mass"],
				"inertia": props["inertia"],
				"com_ship_m": props["com_ship_m"],
				"v_debris_px": v_part + out_dir * (3.0 * ppm),
				"w_debris": ship_ang_vel,
				"push_normal": out_dir,
				"emit_signal": false,
			})
		# Empty camera anchor never collides once shattered
		collision_layer = 0
		collision_mask = 0
		contact_monitor = false
	elif from_impact:
		# Killed by an impact (e.g. SIGNAL LOST or last propulsion sheared on wall):
		# that impact was its bounce -> immediately drift off-plane along the Z-axis!
		_enter_wreck_z_drift(maxf(ship_vel_px.length() / maxf(pixels_per_meter, 0.001), 6.0))

	if emit_wreck_signal:
		ship_wrecked.emit(reason, impact_g)


func _physics_process(delta: float) -> void:
	# Expire temporary spawn collision exceptions on detached debris so wreckage becomes solid
	for i in range(_debris_exception_timers.size() - 1, -1, -1):
		var item: Dictionary = _debris_exception_timers[i]
		var t: float = float(item["time"]) - delta
		var body: RigidBody2D = item["body"]
		if t <= 0.0 or not is_instance_valid(body):
			if is_instance_valid(body):
				remove_collision_exception_with(body)
			_debris_exception_timers.remove_at(i)
		else:
			item["time"] = t
	_on_before_physics_step(delta)

	# Auto-despin is always active (decoupled rotational toggle disabled for now)
	rotational_stabilize = true

	# Support live drag-and-drop HullPart or override scene replacement in Remote Inspector
	var desired_scene: PackedScene = _get_desired_hull_scene()
	if desired_scene != _loaded_hull_scene:
		_rebuild_hull_visuals()

	_recalculate_mass_and_inertia()
	_recalculate_propulsion()

	var main_throttle := 0.0
	var overburn_active := false
	var desired_rcs_torque := 0.0
	var desired_rcs_linear_n := 0.0
	var desired_rcs_linear_dir_world := Vector2.ZERO
	var cmd_fire_weapons := false
	var cmd_aim_stick := Vector2.ZERO
	_last_main_engine_torque_nm = 0.0

	if hold_at_start:
		linear_velocity = Vector2.ZERO
		angular_velocity = 0.0

	if not controls_locked:
		var cmd := _get_pilot_command(delta)
		cmd_fire_weapons = bool(cmd.get("fire_weapons", false))
		cmd_aim_stick = cmd.get("aim_stick", Vector2.ZERO) as Vector2

		# Main thruster throttle
		var cmd_throttle := clampf(float(cmd.get("throttle", 0.0)), 0.0, 1.0)
		if cmd_throttle > 0.05:
			main_throttle = maxf(main_throttle, cmd_throttle)

		# Dedicated Overburn: fires full throttle at 200% thrust / 400% fuel burn
		# while allowed by the thermal safety interlock.
		var cmd_overburn := bool(cmd.get("overburn", false))
		if cmd_overburn and not overburn_locked_out and fuel_mass > 0.0 and _current_max_thrust_n > 0.0:
			overburn_active = true
			main_throttle = 1.0

		# Rotational control (explicit torque override for AI, or Point / Turn / Free Spin via stick)
		var torque_override: Variant = cmd.get("desired_torque_override", null)
		if torque_override != null:
			desired_rcs_torque = clampf(float(torque_override), -_current_rcs_torque, _current_rcs_torque)
		else:
			var stick: Vector2 = cmd.get("stick", Vector2.ZERO) as Vector2
			var style_ovr: int = int(cmd.get("control_style", -1))
			desired_rcs_torque = _compute_rotational_rcs_torque(stick, delta, style_ovr)

		# Direct linear RCS command (optional, e.g. AI lateral correction)
		var cmd_lin_dir: Vector2 = cmd.get("linear_rcs_world", Vector2.ZERO) as Vector2
		var cmd_lin_n: float = maxf(float(cmd.get("linear_rcs_n", 0.0)), 0.0)
		if cmd_lin_n > 0.0 and cmd_lin_dir.length_squared() > 0.0001:
			desired_rcs_linear_n = cmd_lin_n
			desired_rcs_linear_dir_world = cmd_lin_dir.normalized()

		# Momentum stabilize (uses main engine when nose is aligned opposite velocity;
		# otherwise falls back to symmetric linear RCS — both draw from shared fuel_mass)
		if bool(cmd.get("stabilize", false)):
			var speed: float = linear_velocity.length()
			if speed > 0.5 and delta > 0.0 and fuel_mass > 0.0:
				var vel_dir: Vector2 = linear_velocity.normalized()
				var forward: Vector2 = Vector2.UP.rotated(rotation)
				var alignment: float = forward.dot(-vel_dir)
				if alignment > 0.1 and _current_max_thrust_n > 0.0:
					main_throttle = maxf(main_throttle, clampf(alignment, 0.0, 1.0))
				elif _current_rcs_linear_force > 0.0:
					var speed_m_s: float = speed / maxf(pixels_per_meter, 0.001)
					var force_to_stop_n: float = speed_m_s * mass / delta
					desired_rcs_linear_n = force_to_stop_n
					if desired_rcs_linear_n > 0.0:
						desired_rcs_linear_dir_world = -vel_dir
			elif fuel_mass > 0.0:
				linear_velocity = Vector2.ZERO

	# Allocate per-nozzle RCS throttles (works for any N-nozzle geometry: 8-nozzle X-frame,
	# 6-nozzle legacy hulls, double-truss, or asymmetric damaged craft).
	var desired_rcs_linear_dir_local := (
		desired_rcs_linear_dir_world.rotated(-rotation).normalized()
		if desired_rcs_linear_dir_world.length_squared() > 0.0
		else Vector2.ZERO
	)
	var rcs_throttles := _allocate_rcs_nozzles(
		desired_rcs_torque, desired_rcs_linear_n, desired_rcs_linear_dir_local
	)

	# Compute combined propellant draw from shared fuel_mass for both main engine & RCS
	_current_applied_thrust_n = 0.0
	_current_fuel_burn_rate = 0.0
	_current_rcs_burn_rate = 0.0
	var active_throttle := 0.0
	var applied_rcs_throttles := PackedFloat32Array()
	applied_rcs_throttles.resize(_rcs_nozzles.size())

	var clamped_throttle := clampf(main_throttle, 0.0, 1.0)
	var ob_thrust_mult := (
		installed_thruster.overburn_thrust_multiplier
		if (overburn_active and installed_thruster != null)
		else (2.0 if overburn_active else 1.0)
	)
	var ob_fuel_mult := (
		installed_thruster.overburn_fuel_multiplier
		if (overburn_active and installed_thruster != null)
		else (4.0 if overburn_active else 1.0)
	)

	var base_main_thrust_n := (_current_max_thrust_n * clamped_throttle) if (clamped_throttle > 0.0 and _current_max_thrust_n > 0.0) else 0.0
	var desired_main_thrust_n := base_main_thrust_n * ob_thrust_mult

	var total_desired_rcs_thrust_n := 0.0
	if not _rcs_nozzles.is_empty():
		for t in rcs_throttles:
			total_desired_rcs_thrust_n += t * _current_rcs_nozzle_thrust_n
	else:
		var lever_arm := _get_rcs_lever_arm_m()
		var rotational_rcs_thrust_n := (absf(desired_rcs_torque) / lever_arm) if lever_arm > 0.0 else 0.0
		total_desired_rcs_thrust_n = rotational_rcs_thrust_n + minf(desired_rcs_linear_n, _current_rcs_linear_force)

	var main_isp := installed_thruster.specific_impulse if installed_thruster != null else 310.0
	var rcs_isp := installed_rcs.specific_impulse if installed_rcs != null else 260.0
	var main_exhaust_v := maxf(main_isp * STANDARD_GRAVITY, 0.01)
	var rcs_exhaust_v := maxf(rcs_isp * STANDARD_GRAVITY, 0.01)

	var desired_main_burn_rate := (base_main_thrust_n / main_exhaust_v) * ob_fuel_mult
	var desired_rcs_burn_rate := total_desired_rcs_thrust_n / rcs_exhaust_v
	var total_fuel_needed := (desired_main_burn_rate + desired_rcs_burn_rate) * delta

	var overburn_burn_fraction := 0.0
	if total_fuel_needed > 0.0 and fuel_mass > 0.0 and delta > 0.0:
		var burn_fraction := 1.0
		if total_fuel_needed > fuel_mass:
			burn_fraction = fuel_mass / total_fuel_needed
			fuel_mass = 0.0
		else:
			fuel_mass -= total_fuel_needed

		if desired_rcs_burn_rate > 0.0:
			_current_rcs_burn_rate = desired_rcs_burn_rate * burn_fraction
			if not _rcs_nozzles.is_empty():
				# Sum exact SI force (N) and SI torque (N*m) across every firing nozzle so
				# Godot's pixel-scaled apply_central_force never creates a 256x torque error.
				var total_rcs_force_local_n := Vector2.ZERO
				var total_rcs_torque_nm := 0.0
				for i in _rcs_nozzles.size():
					var t: float = rcs_throttles[i] * burn_fraction
					applied_rcs_throttles[i] = t
					if t <= 0.0:
						continue
					var nozzle: Dictionary = _rcs_nozzles[i]
					var f_n: float = _current_rcs_nozzle_thrust_n * t
					total_rcs_force_local_n += (nozzle["thrust_dir_local"] as Vector2) * f_n
					total_rcs_torque_nm += float(nozzle["unit_torque_per_n"]) * f_n

				var ppm_sq := pixels_per_meter * pixels_per_meter
				if total_rcs_force_local_n.length_squared() > 0.0:
					apply_central_force(total_rcs_force_local_n.rotated(rotation) * pixels_per_meter)
				if absf(total_rcs_torque_nm) > 0.0:
					apply_torque(total_rcs_torque_nm * ppm_sq)
			else:
				var ppm_sq := pixels_per_meter * pixels_per_meter
				if absf(desired_rcs_torque) > 0.0:
					apply_torque(desired_rcs_torque * burn_fraction * ppm_sq)
				if desired_rcs_linear_n > 0.0:
					var lin_n := minf(desired_rcs_linear_n, _current_rcs_linear_force) * burn_fraction
					apply_central_force(desired_rcs_linear_dir_world * lin_n * pixels_per_meter)

		if desired_main_burn_rate > 0.0:
			_current_applied_thrust_n = desired_main_thrust_n * burn_fraction
			_current_fuel_burn_rate = desired_main_burn_rate * burn_fraction
			active_throttle = clamped_throttle * burn_fraction
			if overburn_active:
				overburn_burn_fraction = burn_fraction
			var forward := Vector2.UP.rotated(rotation)
			apply_central_force(forward * _current_applied_thrust_n * pixels_per_meter)
			# Real off-axis thrust torque when asymmetric loads shift CoM off the engine's line of action
			var r_eng_m: Vector2 = _main_engine_pos_m - _center_of_mass_m
			var engine_torque_nm: float = r_eng_m.x * (-_current_applied_thrust_n)
			_last_main_engine_torque_nm = engine_torque_nm
			if absf(engine_torque_nm) > 1e-4:
				var ppm_sq_eng := pixels_per_meter * pixels_per_meter
				apply_torque(engine_torque_nm * ppm_sq_eng)

		# Immediately reflect burned fuel in mass & inertia for this frame's telemetry
		_recalculate_mass_and_inertia()

	# Mounted hardpoint weapons (Fixed & Turret Kinetic Autocannons + Shared-HMS Thermal Lasers)
	if not _mounted_weapons.is_empty():
		_step_weapons(delta, cmd_fire_weapons and not hold_at_start and not controls_locked and not is_wrecked, cmd_aim_stick)

	# 4-Stage Isolated Modular Thermal Solver + Closed-Form Equal-TTO Redistribution
	is_overburning = overburn_active and overburn_burn_fraction > 0.01
	if not hold_at_start and not is_wrecked:
		_step_thermal_system(delta, active_throttle, overburn_burn_fraction)

	# Real Centripetal / Centrifugal Structural Stress Check (a_c = omega^2 * r / g_0)
	if destruction_enabled and not hold_at_start and not _wreck_drifting_z and not _modular_parts.is_empty():
		_step_centripetal_stress()

	_step_wreck_z_drift(delta)
	_last_active_throttle = active_throttle
	_update_exhaust_visual(active_throttle, is_overburning)
	_update_rcs_visuals(applied_rcs_throttles, delta)
	_update_telemetry()


func _step_centripetal_stress() -> void:
	var omega := angular_velocity
	var omega_sq := omega * omega
	if omega_sq < 4.0:
		return

	var tier_mult := _get_hull_tier_strength_multiplier()
	var worst_entry: Dictionary = {}
	var worst_props: Dictionary = {}
	var worst_ratio := 1.0
	var worst_g := 0.0

	for entry in _modular_parts:
		var part_node: Node2D = entry["node"]
		if not is_instance_valid(part_node):
			continue
		var props := _compute_module_mass_and_inertia(entry)
		var r_m: Vector2 = (props["com_ship_m"] as Vector2) - _center_of_mass_m
		var r_len := r_m.length()
		if r_len < 0.04:
			continue
		var centripetal_g := (omega_sq * r_len) / STANDARD_GRAVITY
		var tensile_limit_g: float = (
			float(entry.get("tensile_g_limit", 200.0))
			* tier_mult
			* float(entry.get("weld_variance", 1.0))
		)
		var ratio := centripetal_g / maxf(tensile_limit_g, 0.1)
		if ratio > worst_ratio:
			worst_ratio = ratio
			worst_entry = entry
			worst_props = props
			worst_g = centripetal_g

	if worst_entry.is_empty():
		return

	# Snap the single most over-stressed module this tick; CoM immediately shifts on the next
	# tick so unbalanced spin cascades naturally across the remaining arms.
	var part_node: Node2D = worst_entry["node"]
	var role: int = worst_entry["role"]
	var ppm := maxf(pixels_per_meter, 0.001)
	var ship_com_world := global_transform * center_of_mass
	var part_com_world := global_transform * ((worst_props["com_ship_m"] as Vector2) * ppm)
	var r_px := part_com_world - ship_com_world
	var tangential_v := Vector2(-omega * r_px.y, omega * r_px.x)
	var out_dir := r_px.normalized() if r_px.length_squared() > 0.1 else Vector2.RIGHT
	var v_debris_px := linear_velocity + tangential_v

	# Conservation of linear momentum recoil kick on the surviving ship
	var m_part := float(worst_props["mass"])
	var m_rem := maxf(mass - m_part, 1.0)
	linear_velocity -= tangential_v * (m_part / m_rem)

	_execute_detach_module({
		"part_node": part_node,
		"impact_g": worst_g,
		"enter_z_immediately": false, # Mid-air spin tear-off stays on-plane until hitting a wall
		"mass": m_part,
		"inertia": float(worst_props["inertia"]),
		"com_ship_m": worst_props["com_ship_m"],
		"v_debris_px": v_debris_px,
		"w_debris": omega,
		"push_normal": out_dir,
		"emit_signal": not is_wrecked,
	})

	if not is_wrecked:
		if role == ShipModuleScript.ModuleRole.TRANSMITTER:
			is_wrecked = true
			controls_locked = true
			_execute_fatal_wreck("SIGNAL LOST", worst_g, linear_velocity, angular_velocity, true, false)
		elif role == ShipModuleScript.ModuleRole.FUEL_TANK:
			is_wrecked = true
			controls_locked = true
			_execute_fatal_wreck("HULL RUPTURE", worst_g, linear_velocity, angular_velocity, true, false)


func has_hms() -> bool:
	return installed_hms != null and installed_hms is HeatManagementPartScript


func set_module_external_heat(module_name: String, kw: float) -> void:
	for entry in _modular_parts:
		if String(entry["name"]) == module_name:
			entry["external_heat_kw"] = maxf(kw, 0.0)
			return


func add_module_external_heat(module_name: String, kw: float) -> void:
	for entry in _modular_parts:
		if String(entry["name"]) == module_name:
			entry["external_heat_kw"] = maxf(float(entry["external_heat_kw"]) + kw, 0.0)
			return


func clear_external_heat() -> void:
	for entry in _modular_parts:
		entry["external_heat_kw"] = 0.0


func get_module_temp_c(module_name: String) -> float:
	for entry in _modular_parts:
		if String(entry["name"]) == module_name:
			return float(entry["temp_c"])
	return 20.0


func get_module_thermal_state(module_name: String) -> Dictionary:
	for entry in _modular_parts:
		if String(entry["name"]) == module_name:
			return {
				"name": String(entry["name"]),
				"temp_c": float(entry["temp_c"]),
				"baseline_temp_c": float(entry["baseline_temp_c"]),
				"max_temp_c": float(entry["max_temp_c"]),
				"internal_heat_kw": float(entry["internal_heat_kw"]),
				"external_heat_kw": float(entry["external_heat_kw"]),
				"hms_tap_fraction": float(entry["hms_tap_fraction"]),
				"melted": bool(entry["melted"]),
			}
	return {}


func get_hottest_module_info() -> Dictionary:
	var best_name := ""
	var best_temp := 20.0
	var best_max := 100.0
	var best_frac := 0.0
	for entry in _modular_parts:
		var base_t: float = entry["baseline_temp_c"]
		var max_t: float = entry["max_temp_c"]
		var cur_t: float = entry["temp_c"]
		var frac := clampf((cur_t - base_t) / maxf(max_t - base_t, 1.0), 0.0, 1.0)
		if best_name.is_empty() or frac > best_frac:
			best_name = String(entry["name"])
			best_temp = cur_t
			best_max = max_t
			best_frac = frac
	return {
		"name": best_name,
		"temp_c": best_temp,
		"max_temp_c": best_max,
		"fraction": best_frac,
	}


func get_hottest_module_fraction() -> float:
	return float(get_hottest_module_info()["fraction"])


func _reset_module_thermals() -> void:
	for entry in _modular_parts:
		entry["temp_c"] = float(entry["baseline_temp_c"])
		entry["internal_heat_kw"] = 0.0
		entry["external_heat_kw"] = 0.0
		entry["melted"] = false
		var shape_poly: Polygon2D = entry.get("shape", null)
		if is_instance_valid(shape_poly):
			shape_poly.color = entry["base_shape_color"] as Color


func _compute_module_thermal_capacity_kj_per_c(entry: Dictionary) -> float:
	var role: int = entry["role"]
	var hull_mass_kg := maxf(installed_hull.mass_kg, 0.0) if installed_hull != null else 0.0
	var thruster_mass_kg := maxf(installed_thruster.mass_kg, 0.0) if installed_thruster != null else 0.0
	var eff_mass_kg := 0.0
	if _initial_total_hull_weight > 0.0:
		eff_mass_kg += hull_mass_kg * (float(entry["hull_mass_weight"]) / _initial_total_hull_weight)
	if role == ShipModuleScript.ModuleRole.MAIN_ENGINE:
		eff_mass_kg += thruster_mass_kg
	elif role == ShipModuleScript.ModuleRole.FUEL_TANK:
		eff_mass_kg += 0.15 * maxf(fuel_mass, 0.0)
	elif role == ShipModuleScript.ModuleRole.HARDPOINT_MOUNT:
		eff_mass_kg += maxf(float(entry.get("attached_part_mass_kg", 0.0)), 0.0)
	var thin_wall_scale := pow(maxf(eff_mass_kg, 0.25), 2.0 / 3.0)
	return maxf(thin_wall_scale * float(entry["specific_heat_kj_per_kg_c"]), 0.02)


func _update_module_thermal_glow(entry: Dictionary) -> void:
	var shape_poly: Polygon2D = entry.get("shape", null)
	if not is_instance_valid(shape_poly):
		return
	var base_col: Color = entry["base_shape_color"]
	if bool(entry["melted"]):
		shape_poly.color = base_col.lerp(Color(0.14, 0.10, 0.10, 1.0), 0.72)
		return
	var base_t: float = entry["baseline_temp_c"]
	var max_t: float = entry["max_temp_c"]
	var cur_t: float = entry["temp_c"]
	var frac := clampf((cur_t - base_t) / maxf(max_t - base_t, 1.0), 0.0, 1.0)
	var final_col := base_col
	if frac <= 0.12:
		final_col = base_col
	elif frac <= 0.68:
		var t := (frac - 0.12) / 0.56
		final_col = base_col.lerp(Color(1.0, 0.24, 0.08, 1.0), t)
	else:
		var t := (frac - 0.68) / 0.32
		final_col = Color(1.0, 0.24, 0.08, 1.0).lerp(Color(1.0, 0.88, 0.58, 1.0), t)
	var flash_t: float = float(entry.get("hit_flash_timer", 0.0))
	if flash_t > 0.0:
		final_col = final_col.lerp(Color(1.0, 0.96, 0.72, 1.0), clampf(flash_t / 0.10, 0.0, 1.0))
	shape_poly.color = final_col


func _step_thermal_system(delta: float, active_throttle: float, overburn_burn_fraction: float) -> void:
	if delta <= 0.0:
		return

	var engine_ob_heat_kw := installed_thruster.overburn_heat_kw if installed_thruster != null else 44.0
	var engine_normal_heat_kw := (
		installed_thruster.get_normal_burn_heat_kw()
		if installed_thruster != null
		else (engine_ob_heat_kw * 0.024)
	)
	var active_engine_heat_kw := 0.0
	if _has_main_engine:
		if is_overburning:
			active_engine_heat_kw = engine_ob_heat_kw * overburn_burn_fraction
		elif active_throttle > 0.01:
			active_engine_heat_kw = engine_normal_heat_kw * active_throttle

	var hms_active := has_hms()
	var bus_cap_kj := heat_capacity_kj if hms_active else 0.0

	# Legacy non-modular hull fallback
	if _modular_parts.is_empty():
		_current_heating_kw = active_engine_heat_kw
		if hms_active and bus_cap_kj > 0.001:
			_current_cooling_kw = _compute_radiative_cooling_kw(get_heat_fraction())
			current_heat_kj = clampf(current_heat_kj + (_current_heating_kw - _current_cooling_kw) * delta, 0.0, bus_cap_kj)
			if _hms_safety_interlock:
				if current_heat_kj >= bus_cap_kj - 0.001:
					overburn_locked_out = true
				elif overburn_locked_out and get_heat_fraction() <= overheat_recovery_fraction:
					overburn_locked_out = false
			else:
				overburn_locked_out = false
		else:
			_current_cooling_kw = 0.0
			current_heat_kj = 0.0
			overburn_locked_out = false
		return

	# Stage 1: Compute per-module dual heat inputs (internal + external), thermal capacity,
	# remaining headroom H_i, and one-way local HMS pipe pull request.
	var count := _modular_parts.size()
	var total_in := PackedFloat32Array()
	var caps := PackedFloat32Array()
	var headrooms := PackedFloat32Array()
	var wanted_pull := PackedFloat32Array()
	var actual_pull := PackedFloat32Array()
	total_in.resize(count)
	caps.resize(count)
	headrooms.resize(count)
	wanted_pull.resize(count)
	actual_pull.resize(count)

	var sum_total_in := 0.0
	var sum_wanted_pull := 0.0

	for i in count:
		var entry: Dictionary = _modular_parts[i]
		var role: int = entry["role"]
		var int_kw: float = float(entry["natural_idle_heat_kw"])
		if role == ShipModuleScript.ModuleRole.MAIN_ENGINE and _has_main_engine and not bool(entry["melted"]):
			int_kw += active_engine_heat_kw
		if not bool(entry["melted"]):
			int_kw += maxf(float(entry.get("weapon_heat_kw", 0.0)), 0.0)
		entry["internal_heat_kw"] = int_kw
		entry["weapon_heat_kw"] = 0.0

		var ext_kw := maxf(float(entry["external_heat_kw"]), 0.0) + maxf(float(entry.get("laser_ext_heat_kw", 0.0)), 0.0)
		entry["laser_ext_heat_kw"] = 0.0
		if float(entry.get("hit_flash_timer", 0.0)) > 0.0:
			entry["hit_flash_timer"] = maxf(float(entry["hit_flash_timer"]) - delta, 0.0)
		var q_in := int_kw + ext_kw
		var cap_per_c := _compute_module_thermal_capacity_kj_per_c(entry)
		var base_t: float = entry["baseline_temp_c"]
		var max_t: float = entry["max_temp_c"]
		var cur_t: float = entry["temp_c"]
		var h_i := maxf((max_t - cur_t) * cap_per_c, 0.001)

		var pipe_cap := _current_transfer_rate_kw * float(entry["hms_tap_fraction"]) if hms_active else 0.0
		var cooldown_kw := (maxf(cur_t - base_t, 0.0) * cap_per_c) / delta
		var req_pull := minf(q_in + cooldown_kw, pipe_cap)

		total_in[i] = q_in
		caps[i] = cap_per_c
		headrooms[i] = h_i
		wanted_pull[i] = req_pull
		sum_total_in += q_in
		sum_wanted_pull += req_pull

	_current_heating_kw = sum_total_in

	# Stage 2: Main Bus Stefan-Boltzmann T^4 radiation and available bus acceptance budget.
	var bus_accept_kw := 0.0
	if hms_active and bus_cap_kj > 0.001:
		_current_cooling_kw = _compute_radiative_cooling_kw(get_heat_fraction())
		bus_accept_kw = maxf(((bus_cap_kj - current_heat_kj) / delta) + _current_cooling_kw, 0.0)
	else:
		_current_cooling_kw = 0.0
		bus_accept_kw = 0.0

	# Stage 3: Bus Allocation — full absorption when unsaturated, or Closed-Form Equal-TTO
	# water-filling when the Main Bus is saturated at 100%.
	var total_bus_in_kw := 0.0
	if sum_wanted_pull <= bus_accept_kw + 1e-5:
		for i in count:
			actual_pull[i] = wanted_pull[i]
		total_bus_in_kw = sum_wanted_pull
	elif bus_accept_kw > 1e-5:
		var active_indices: Array[int] = []
		for i in count:
			if wanted_pull[i] > 1e-5:
				active_indices.append(i)
		var remaining_budget := bus_accept_kw
		for _pass in range(count):
			if active_indices.is_empty():
				break
			var sum_in_active := 0.0
			var sum_h_active := 0.0
			for idx in active_indices:
				sum_in_active += total_in[idx]
				sum_h_active += headrooms[idx]
			if sum_h_active <= 0.0:
				break

			var q_over := sum_in_active - remaining_budget
			if q_over <= 0.0:
				# Remaining active parts can all be serviced within remaining_budget (cap cooldown share)
				var sum_req := 0.0
				for idx in active_indices:
					sum_req += wanted_pull[idx]
				var scale := minf(remaining_budget / maxf(sum_req, 1e-5), 1.0)
				for idx in active_indices:
					actual_pull[idx] = wanted_pull[idx] * scale
				break

			var next_active: Array[int] = []
			var any_clamped := false
			for idx in active_indices:
				var q_net_target := q_over * (headrooms[idx] / sum_h_active)
				var ideal_pull := total_in[idx] - q_net_target
				if ideal_pull <= 0.0:
					actual_pull[idx] = 0.0
					any_clamped = true
				elif ideal_pull >= wanted_pull[idx]:
					actual_pull[idx] = wanted_pull[idx]
					remaining_budget = maxf(remaining_budget - wanted_pull[idx], 0.0)
					any_clamped = true
				else:
					actual_pull[idx] = ideal_pull
					next_active.append(idx)
			if not any_clamped:
				break
			active_indices = next_active

		for i in count:
			total_bus_in_kw += actual_pull[i]

	# Update Main Thermal Bus energy & safety interlock
	if hms_active and bus_cap_kj > 0.001:
		current_heat_kj = clampf(current_heat_kj + (total_bus_in_kw - _current_cooling_kw) * delta, 0.0, bus_cap_kj)
		if _hms_safety_interlock:
			if current_heat_kj >= bus_cap_kj - 0.001:
				overburn_locked_out = true
			elif overburn_locked_out and get_heat_fraction() <= overheat_recovery_fraction:
				overburn_locked_out = false
		else:
			overburn_locked_out = false
	else:
		current_heat_kj = 0.0
		overburn_locked_out = false

	# Stage 4: Integrate isolated module temperatures, update diegetic thermal glow, and handle meltdowns.
	var melted_trusses: Array[Dictionary] = []
	var fatal_reason := ""

	for i in count:
		var entry: Dictionary = _modular_parts[i]
		var base_t: float = entry["baseline_temp_c"]
		var max_t: float = entry["max_temp_c"]
		var net_kw := total_in[i] - actual_pull[i]
		var new_t := maxf(float(entry["temp_c"]) + (net_kw * delta) / caps[i], base_t)
		entry["temp_c"] = new_t

		if new_t >= max_t and not bool(entry["melted"]):
			entry["melted"] = true
			var mod_name: String = entry["name"]
			var role: int = entry["role"]
			module_overheated.emit(mod_name, new_t)

			if role == ShipModuleScript.ModuleRole.TRANSMITTER:
				if fatal_reason.is_empty():
					fatal_reason = "SIGNAL LOST"
			elif role == ShipModuleScript.ModuleRole.FUEL_TANK:
				fatal_reason = "HULL RUPTURE"
			elif role == ShipModuleScript.ModuleRole.MAIN_ENGINE:
				_has_main_engine = false
				_hull_damaged = true
				is_overburning = false
				_update_exhaust_visual(0.0, false)
				_recalculate_propulsion()
				if _rcs_nozzles.is_empty() and fatal_reason.is_empty():
					fatal_reason = "PROPULSION LOST"
			else:
				melted_trusses.append(entry)

		_update_module_thermal_glow(entry)

	# Detach any thermally sheared structural trusses cleanly
	if not melted_trusses.is_empty() and fatal_reason.is_empty():
		var ppm := maxf(pixels_per_meter, 0.001)
		var ship_com_world := global_transform * center_of_mass
		for entry in melted_trusses:
			var part_node: Node2D = entry["node"]
			if not is_instance_valid(part_node):
				continue
			var props := _compute_module_mass_and_inertia(entry)
			var part_com_world := global_transform * ((props["com_ship_m"] as Vector2) * ppm)
			var r_px := part_com_world - ship_com_world
			var v_part := linear_velocity + Vector2(-angular_velocity * r_px.y, angular_velocity * r_px.x)
			var out_dir := r_px.normalized() if r_px.length_squared() > 0.1 else Vector2.RIGHT
			_execute_detach_module({
				"part_node": part_node,
				"impact_g": 0.0,
				"enter_z_immediately": false,
				"mass": props["mass"],
				"inertia": props["inertia"],
				"com_ship_m": props["com_ship_m"],
				"v_debris_px": v_part + out_dir * (1.2 * ppm),
				"w_debris": angular_velocity,
				"push_normal": out_dir,
				"emit_signal": false,
			})

	if not fatal_reason.is_empty() and not is_wrecked:
		is_wrecked = true
		controls_locked = true
		is_overburning = false
		_execute_fatal_wreck(fatal_reason, 0.0, linear_velocity, angular_velocity, true)


func _allocate_rcs_nozzles(
	desired_torque_nm: float, desired_linear_n: float, linear_dir_local: Vector2
) -> PackedFloat32Array:
	var count := _rcs_nozzles.size()
	var throttles := PackedFloat32Array()
	throttles.resize(count)
	if count == 0 or _current_rcs_nozzle_thrust_n <= 0.0:
		return throttles

	# 1) Rotational allocation (pure CW or CCW spin across tangential nozzles)
	if desired_torque_nm > 0.0 and _max_rcs_cw_torque > 0.0:
		var rot_frac := clampf(desired_torque_nm / _max_rcs_cw_torque, 0.0, 1.0)
		for i in count:
			var nozzle: Dictionary = _rcs_nozzles[i]
			if nozzle["is_rotational"] and float(nozzle["unit_torque_per_n"]) > 0.0:
				throttles[i] = rot_frac
	elif desired_torque_nm < 0.0 and _max_rcs_ccw_torque > 0.0:
		var rot_frac := clampf(-desired_torque_nm / _max_rcs_ccw_torque, 0.0, 1.0)
		for i in count:
			var nozzle: Dictionary = _rcs_nozzles[i]
			if nozzle["is_rotational"] and float(nozzle["unit_torque_per_n"]) < 0.0:
				throttles[i] = rot_frac

	# 2) Torque-balanced linear allocation across all 360 deg directions
	if desired_linear_n > 0.0 and linear_dir_local.length_squared() > 0.0001:
		var weights := PackedFloat32Array()
		weights.resize(count)
		var tau_pos := 0.0
		var tau_neg := 0.0

		for i in count:
			var nozzle: Dictionary = _rcs_nozzles[i]
			var align: float = (nozzle["thrust_dir_local"] as Vector2).dot(linear_dir_local)
			if align > 0.1:
				weights[i] = align
				var u_tau: float = nozzle["unit_torque_per_n"]
				if u_tau > 0.001:
					tau_pos += align * u_tau
				elif u_tau < -0.001:
					tau_neg += align * (-u_tau)

		# Balance CW vs CCW torque contributions so linear braking induces zero net spin
		if tau_pos > 0.0001 and tau_neg > 0.0001:
			if tau_pos > tau_neg:
				var cw_scale := tau_neg / tau_pos
				for i in count:
					if float(_rcs_nozzles[i]["unit_torque_per_n"]) > 0.001:
						weights[i] *= cw_scale
			elif tau_neg > tau_pos:
				var ccw_scale := tau_pos / tau_neg
				for i in count:
					if float(_rcs_nozzles[i]["unit_torque_per_n"]) < -0.001:
						weights[i] *= ccw_scale
		elif tau_pos > 0.0001 or tau_neg > 0.0001:
			# Only one rotational sign available; keep only zero-torque nozzles if any exist
			for i in count:
				if absf(float(_rcs_nozzles[i]["unit_torque_per_n"])) > 0.001:
					weights[i] = 0.0

		var achieved_n := 0.0
		var max_w := 0.0
		for i in count:
			var w: float = weights[i]
			if w > 0.0:
				var align: float = ( _rcs_nozzles[i]["thrust_dir_local"] as Vector2 ).dot(linear_dir_local)
				achieved_n += w * _current_rcs_nozzle_thrust_n * align
				max_w = maxf(max_w, w)

		if achieved_n > 0.0001 and max_w > 0.0001:
			var lin_scale := minf(desired_linear_n / achieved_n, 1.0 / max_w)
			for i in count:
				if weights[i] > 0.0:
					throttles[i] = clampf(throttles[i] + weights[i] * lin_scale, 0.0, 1.0)

	return throttles


func _update_exhaust_visual(throttle: float, overburning: bool = false) -> void:
	if _exhaust_sprite == null:
		return
	_exhaust_sprite.visible = throttle > 0.01
	if _exhaust_sprite.visible:
		var width_mult := 1.28 if overburning else 1.0
		var len_mult := lerpf(0.35, 1.25, throttle) * (1.55 if overburning else 1.0)
		_exhaust_sprite.scale = Vector2(
			_exhaust_base_scale.x * width_mult,
			_exhaust_base_scale.y * len_mult
		)
		_exhaust_sprite.modulate = Color(1.35, 1.45, 1.65, 1.0) if overburning else Color.WHITE


func _step_rcs_valve(nozzle: Dictionary, desired_on: bool, delta: float) -> bool:
	var is_on: bool = nozzle["valve_on"]
	var timer: float = maxf(float(nozzle["valve_timer"]) - delta, 0.0)

	if is_on:
		# Stay open for at least rcs_min_on_time, and remain open continuously while commanded.
		if not desired_on and timer <= 0.0:
			is_on = false
			timer = maxf(rcs_min_off_time, 0.0)
	else:
		# Wait for rcs_min_off_time cooldown before allowing the valve to crack open again.
		if desired_on and timer <= 0.0:
			is_on = true
			timer = maxf(rcs_min_on_time, 0.0)

	nozzle["valve_on"] = is_on
	nozzle["valve_timer"] = timer
	return is_on


# RCS thrusters are strictly boolean (on/off, never scaled) with minimum valve
# pulse & cooldown durations so they never strobe at the 60 Hz physics tick rate.
func _update_rcs_visuals(applied_throttles: PackedFloat32Array, delta: float) -> void:
	var threshold := maxf(rcs_visual_torque_threshold, 0.0)
	for i in _rcs_nozzles.size():
		var nozzle: Dictionary = _rcs_nozzles[i]
		var nozzle_node: Node2D = nozzle["node"]
		var desired_on := i < applied_throttles.size() and applied_throttles[i] > threshold
		var is_on := _step_rcs_valve(nozzle, desired_on, delta)
		if is_instance_valid(nozzle_node):
			nozzle_node.visible = is_on


# ---------------------------------------------------------------------------
# Mounted Hardpoint Weapons, Per-Module Structural HP, Recoil & Laser Combat
# ---------------------------------------------------------------------------
func _compute_module_max_hp(role: int) -> float:
	var tier_mult := 1.0
	match clampi(_hull_tier, 1, 4):
		2:
			tier_mult = 1.45
		3:
			tier_mult = 2.00
		4:
			tier_mult = 2.75
	match role:
		ShipModuleScript.ModuleRole.FUEL_TANK:
			return 154.0 * tier_mult
		ShipModuleScript.ModuleRole.MAIN_ENGINE:
			return 110.0 * tier_mult
		ShipModuleScript.ModuleRole.TRANSMITTER:
			return 66.0 * tier_mult
		ShipModuleScript.ModuleRole.HARDPOINT_MOUNT:
			return 80.0 * tier_mult
		_:
			return 85.0 * tier_mult


func _reset_module_health_and_weapons() -> void:
	for entry in _modular_parts:
		var mhp := _compute_module_max_hp(int(entry["role"]))
		entry["max_hp"] = mhp
		entry["hp"] = mhp
		entry["hit_flash_timer"] = 0.0
		entry["weapon_heat_kw"] = 0.0
		entry["laser_ext_heat_kw"] = 0.0
	for w in _mounted_weapons:
		var wp: WeaponPartScript = w.get("part", null) as WeaponPartScript
		if wp != null:
			w["ammo_remaining"] = int(wp.max_ammo) if int(wp.weapon_kind) == int(WeaponPartScript.WeaponKind.KINETIC_AUTOCANNON) else 0
		w["shots_fired"] = 0
		w["cooldown"] = 0.05
		w["flash_timer"] = 0.0
		w["local_aim_angle"] = 0.0
		var pv: Node2D = w.get("pivot", null) as Node2D
		if is_instance_valid(pv):
			pv.rotation = 0.0
		var mf: CanvasItem = w.get("muzzle_flash", null) as CanvasItem
		if is_instance_valid(mf):
			mf.visible = false


func has_weapons() -> bool:
	return not _mounted_weapons.is_empty()


func has_turret_weapon() -> bool:
	for w in _mounted_weapons:
		if float(w.get("firing_arc_deg", 0.0)) > 1.0:
			return true
	return false


func get_total_ammo_remaining() -> int:
	var total := 0
	for w in _mounted_weapons:
		total += int(w.get("ammo_remaining", 0))
	return total


func get_total_ammo_max() -> int:
	var total := 0
	for w in _mounted_weapons:
		var wp: WeaponPartScript = w.get("part", null) as WeaponPartScript
		if wp != null and int(wp.weapon_kind) == int(WeaponPartScript.WeaponKind.KINETIC_AUTOCANNON):
			total += int(wp.max_ammo)
	return total


func get_mounted_weapons_summary() -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	for w in _mounted_weapons:
		var wp: WeaponPartScript = w.get("part", null) as WeaponPartScript
		if wp == null:
			continue
		out.append({
			"name": wp.part_name,
			"socket": str(w.get("socket", "")),
			"kind": int(wp.weapon_kind),
			"is_turret": float(w.get("firing_arc_deg", 0.0)) > 1.0,
			"ammo": int(w.get("ammo_remaining", 0)),
			"max_ammo": int(wp.max_ammo),
		})
	return out


func _get_weapon_fx_layer() -> Node2D:
	var parent_node := get_parent()
	if parent_node == null:
		return null
	var existing := parent_node.get_node_or_null("WeaponFXLayer") as Node2D
	if existing != null:
		return existing
	var fx := Node2D.new()
	fx.name = "WeaponFXLayer"
	fx.set_script(WeaponFXLayerScript)
	if parent_node.is_node_ready():
		parent_node.add_child(fx)
	else:
		parent_node.add_child.call_deferred(fx)
	return fx


func _is_valid_targeting_candidate(other: RigidBody2D, max_range_px: float) -> bool:
	if other == null or not is_instance_valid(other) or other == self:
		return false
	if "is_wrecked" in other and bool(other.is_wrecked):
		return false
	if "_wreck_drifting_z" in other and bool(other._wreck_drifting_z):
		return false
	if "_spectator_hidden" in other and bool(other._spectator_hidden):
		return false
	# Skip already-disabled Test Range dummy drones so turrets smoothly move to the next intact drone
	if other.is_in_group("target_drones") and "_has_main_engine" in other and not bool(other._has_main_engine):
		return false
	if global_position.distance_squared_to(other.global_position) > max_range_px * max_range_px:
		return false
	return true


func _find_best_target_ship(max_range_px: float) -> RigidBody2D:
	if get_tree() == null:
		return null
	var best: RigidBody2D = null
	var best_score := INF
	var prev_valid := _is_valid_targeting_candidate(_tc_locked_target, max_range_px)
	for node in get_tree().get_nodes_in_group("ships"):
		var cand := node as RigidBody2D
		if not _is_valid_targeting_candidate(cand, max_range_px):
			continue
		var dist := global_position.distance_to(cand.global_position)
		# Slight hysteresis prevents ping-ponging between equidistant targets
		var score := dist * (0.85 if (prev_valid and cand == _tc_locked_target) else 1.0)
		if score < best_score:
			best_score = score
			best = cand
	return best


func get_priority_target_module(
	is_thermal: bool,
	shooter_muzzle_world: Variant = null,
	space_state: PhysicsDirectSpaceState2D = null,
	shooter_rid: RID = RID()
) -> Dictionary:
	var com_world := global_transform * center_of_mass
	var fallback := {
		"world_pos": com_world,
		"offset_world": com_world - global_position,
		"name": "HULL",
		"role": ShipModuleScript.ModuleRole.FUEL_TANK,
	}
	if _modular_parts.is_empty():
		return fallback

	var ppm := maxf(pixels_per_meter, 0.001)
	var candidates: Array[Dictionary] = []
	for entry in _modular_parts:
		var part_node: Node2D = entry.get("node", null) as Node2D
		if not is_instance_valid(part_node) or bool(entry.get("melted", false)):
			continue
		var role: int = int(entry.get("role", ShipModuleScript.ModuleRole.STRUCTURE))
		var prio := 50
		if is_thermal:
			# Thermal Laser Priority: Transmitter (100°C, 0.35 tap) > FuelTank (220°C) > Hardpoints > Trusses
			# Explicitly avoids MainEngine (600°C ceiling + 1.0 HMS cooling tap = worst laser target!)
			match role:
				ShipModuleScript.ModuleRole.TRANSMITTER:
					prio = 0
				ShipModuleScript.ModuleRole.FUEL_TANK:
					prio = 1
				ShipModuleScript.ModuleRole.HARDPOINT_MOUNT:
					prio = 2
				ShipModuleScript.ModuleRole.STRUCTURE:
					prio = 3
				ShipModuleScript.ModuleRole.MAIN_ENGINE:
					prio = 99
				_:
					prio = 4
		else:
			# Kinetic Autocannon Priority: Transmitter (66 HP) > MainEngine (110 HP) > FuelTank > Hardpoints > Trusses
			match role:
				ShipModuleScript.ModuleRole.TRANSMITTER:
					prio = 0
				ShipModuleScript.ModuleRole.MAIN_ENGINE:
					prio = 1
				ShipModuleScript.ModuleRole.FUEL_TANK:
					prio = 2
				ShipModuleScript.ModuleRole.HARDPOINT_MOUNT:
					prio = 3
				ShipModuleScript.ModuleRole.STRUCTURE:
					prio = 4
				_:
					prio = 5
		var props := _compute_module_mass_and_inertia(entry)
		var mod_world := global_transform * ((props["com_ship_m"] as Vector2) * ppm)
		candidates.append({
			"prio": prio,
			"node": part_node,
			"world_pos": mod_world,
			"offset_world": mod_world - global_position,
			"name": str(entry.get("name", "HULL")),
			"role": role,
		})

	if candidates.is_empty():
		return fallback

	candidates.sort_custom(func(a: Dictionary, b: Dictionary) -> bool:
		var pa := int(a["prio"])
		var pb := int(b["prio"])
		if pa != pb:
			return pa < pb
		if shooter_muzzle_world is Vector2:
			var m_pos := shooter_muzzle_world as Vector2
			return m_pos.distance_squared_to(a["world_pos"] as Vector2) < m_pos.distance_squared_to(b["world_pos"] as Vector2)
		return false
	)

	# True per-module line-of-sight occlusion check (for BOTH Kinetic and Thermal T4 locks):
	# Walk the weapon's priority list and lock the highest-priority module whose collider is
	# actually the FIRST part struck by a ray from the shooter's muzzle.
	if shooter_muzzle_world is Vector2 and space_state != null:
		var m_pos := shooter_muzzle_world as Vector2
		var first_hit_fallback: Dictionary = {}
		for cand in candidates:
			var aim_p: Vector2 = cand["world_pos"] as Vector2
			var to_mod := aim_p - m_pos
			if to_mod.length_squared() < 1.0:
				return cand
			var ray_dir := to_mod.normalized()
			var query := PhysicsRayQueryParameters2D.create(m_pos, aim_p + ray_dir * 6.0)
			query.collide_with_areas = false
			query.collide_with_bodies = true
			if shooter_rid.is_valid():
				query.exclude = [shooter_rid]
			var hit := space_state.intersect_ray(query)
			if not hit.is_empty() and hit.get("collider", null) == self:
				var hit_entry := _find_entry_for_shape_index(int(hit.get("shape", 0)))
				if not hit_entry.is_empty():
					var hit_node: Node2D = hit_entry.get("node", null) as Node2D
					if hit_node == (cand["node"] as Node2D):
						return cand
					if first_hit_fallback.is_empty() and (not is_thermal or int(hit_entry.get("role", -1)) != ShipModuleScript.ModuleRole.MAIN_ENGINE):
						for c2 in candidates:
							if (c2["node"] as Node2D) == hit_node:
								first_hit_fallback = c2
								break
		if not first_hit_fallback.is_empty():
			return first_hit_fallback

	return candidates[0]


static func _solve_ballistic_lead_time(rel_pos: Vector2, rel_vel: Vector2, proj_speed: float) -> float:
	if proj_speed <= 1.0:
		return 0.0
	var a := rel_vel.length_squared() - proj_speed * proj_speed
	var b := 2.0 * rel_pos.dot(rel_vel)
	var c := rel_pos.length_squared()
	if absf(a) < 1e-4:
		if absf(b) < 1e-4:
			return 0.0
		return clampf(-c / b, 0.0, 0.85)
	var disc := b * b - 4.0 * a * c
	if disc < 0.0:
		return clampf(rel_pos.length() / proj_speed, 0.0, 0.85)
	var sq := sqrt(disc)
	var t1 := (-b - sq) / (2.0 * a)
	var t2 := (-b + sq) / (2.0 * a)
	var best_t := INF
	if t1 > 0.0:
		best_t = minf(best_t, t1)
	if t2 > 0.0:
		best_t = minf(best_t, t2)
	if best_t == INF:
		return clampf(rel_pos.length() / proj_speed, 0.0, 0.85)
	return clampf(best_t, 0.0, 0.85)


func _step_weapons(delta: float, fire_pressed: bool, aim_stick: Vector2) -> void:
	if delta <= 0.0:
		return
	_tc_time += delta
	var ppm := maxf(pixels_per_meter, 0.001)
	var fx := _get_weapon_fx_layer()
	var space_state := get_world_2d().direct_space_state if get_world_2d() != null else null
	var ship_com_world := global_transform * center_of_mass
	var mass_changed := false

	var tc: TargetingComputerPartScript = installed_targeting_computer as TargetingComputerPartScript
	var manual_override := aim_stick.length() > 0.16
	var locked_target: RigidBody2D = null
	if tc != null and has_turret_weapon():
		locked_target = _find_best_target_ship(maxf(float(tc.lock_range_m), 20.0) * ppm)
	_tc_locked_target = locked_target
	_tc_locked_module_name = ""
	var registered_reticle := false

	for w in _mounted_weapons:
		var wp: WeaponPartScript = w.get("part", null) as WeaponPartScript
		var mod_node: Node2D = w.get("node", null) as Node2D
		var mod_entry: Dictionary = w.get("module_entry", {}) as Dictionary
		if wp == null or not is_instance_valid(mod_node) or bool(mod_entry.get("melted", false)):
			continue

		var pivot: Node2D = w.get("pivot", null) as Node2D
		var muzzle: Marker2D = w.get("muzzle", null) as Marker2D
		var mflash: CanvasItem = w.get("muzzle_flash", null) as CanvasItem
		var is_thermal := int(wp.weapon_kind) == int(WeaponPartScript.WeaponKind.THERMAL_LASER)

		# 1) Aim Fixed vs. Turret BarrelPivot (Manual R-Stick overrides Targeting System)
		var arc_deg: float = float(w.get("firing_arc_deg", 0.0))
		var cur_local_rot: float = float(w.get("local_aim_angle", 0.0))
		var tc_wants_auto_fire := false
		if arc_deg > 1.0:
			var desired_local_rot := 0.0
			# Integrated Targeting System owns turret swivel speed; fallback to modest manual rate when none equipped
			var turn_rate_rad_s := maxf(float(tc.turret_turn_rate_rad_s), 2.0) if tc != null else 14.0
			if manual_override:
				# Single true circular (radial) deadzone on raw stick vector — zero cardinal axis snapping
				var desired_world_rot := aim_stick.angle() + PI * 0.5
				desired_local_rot = wrapf(desired_world_rot - mod_node.global_rotation, -PI, PI)
				if arc_deg < 359.0:
					var half_arc_rad := deg_to_rad(arc_deg * 0.5)
					desired_local_rot = clampf(desired_local_rot, -half_arc_rad, half_arc_rad)
			elif tc != null and locked_target != null and is_instance_valid(locked_target):
				var ref_muzzle: Vector2 = muzzle.global_position if is_instance_valid(muzzle) else mod_node.global_position
				var aim_info: Dictionary
				if bool(tc.smart_submodule_targeting) and locked_target.has_method("get_priority_target_module"):
					aim_info = locked_target.get_priority_target_module(is_thermal, ref_muzzle, space_state, get_rid())
				else:
					var t_com := locked_target.global_transform * locked_target.center_of_mass
					aim_info = {
						"world_pos": t_com,
						"offset_world": t_com - locked_target.global_position,
						"name": "HULL",
					}

				var base_aim_world: Vector2 = aim_info["world_pos"] as Vector2
				var mod_offset_world: Vector2 = aim_info["offset_world"] as Vector2
				var t_lead := 0.0
				if not is_thermal:
					var v_muz_px := maxf(float(wp.muzzle_velocity_m_s), 50.0) * ppm
					var t_exact := _solve_ballistic_lead_time(
						base_aim_world - ref_muzzle,
						locked_target.linear_velocity - linear_velocity,
						v_muz_px
					)
					t_lead = t_exact * clampf(float(tc.lead_accuracy), 0.0, 1.0)

				var pred_ship_pos := locked_target.global_position + locked_target.linear_velocity * t_lead
				var pred_offset := mod_offset_world.rotated(locked_target.angular_velocity * t_lead)
				var pred_aim_world := pred_ship_pos + pred_offset

				# Accuracy vs. Precision Targeting System pipeline (zero mechanical mount wobble!):
				#   1) Shared central-computer tracking accuracy (`wander_radius_m`, shared across all guns & shown on HUD pip)
				#   2) Per-gun data-bus transmission precision (`bus_jitter_m`, noisy scatter on T1 -> 0.0 on T4)
				#   (Kinetic bullet grouping precision is owned solely by `wp.spread_deg`; lasers have zero spread!)
				var wander_m := maxf(float(tc.wander_radius_m), 0.0)
				var bus_m := maxf(float(tc.bus_jitter_m), 0.0)
				var to_pred := pred_aim_world - ref_muzzle
				var perp := Vector2(-to_pred.y, to_pred.x).normalized() if to_pred.length_squared() > 1.0 else Vector2.RIGHT
				var w_freq := maxf(float(tc.wander_freq_hz), 0.2) * TAU
				var shared_aim_world := pred_aim_world
				if wander_m > 0.001:
					var shared_osc := 0.62 * sin(_tc_time * w_freq + 0.37) + 0.38 * sin(_tc_time * w_freq * 1.61803 + 0.79)
					shared_aim_world = pred_aim_world + perp * (shared_osc * wander_m * ppm)

				var gun_aim_world := shared_aim_world
				if bus_m > 0.001:
					var ph := float(w.get("tc_phase", 0.37))
					var bus_freq := w_freq * 1.27
					var bus_osc := 0.60 * sin(_tc_time * bus_freq + ph * 1.7) + 0.40 * sin(_tc_time * bus_freq * 1.41421 + ph * 2.9)
					gun_aim_world = shared_aim_world + perp * (bus_osc * bus_m * ppm)

				var to_aim := gun_aim_world - ref_muzzle
				if to_aim.length_squared() > 1.0:
					var desired_world_rot := to_aim.angle() + PI * 0.5
					desired_local_rot = wrapf(desired_world_rot - mod_node.global_rotation, -PI, PI)
					if arc_deg < 359.0:
						var half_arc_rad := deg_to_rad(arc_deg * 0.5)
						desired_local_rot = clampf(desired_local_rot, -half_arc_rad, half_arc_rad)

				_tc_locked_module_name = str(aim_info.get("name", "HULL"))
				_tc_active_aim_world = shared_aim_world
				if not registered_reticle and fx != null and fx.has_method("register_target_lock"):
					registered_reticle = true
					fx.register_target_lock(
						shared_aim_world,
						locked_target.global_position,
						int(tc.tech_tier),
						_tc_locked_module_name if bool(tc.smart_submodule_targeting) else "",
						tc.reticle_color
					)

				# Check auto-fire alignment & clear range/LOS
				var weapon_range_px := (
					maxf(float(wp.max_range_m), 10.0) * ppm
					if is_thermal
					else maxf(float(tc.lock_range_m), 20.0) * ppm
				)
				var err_pre := absf(wrapf(desired_local_rot - cur_local_rot, -PI, PI))
				var cone_rad := deg_to_rad(maxf(float(tc.auto_fire_cone_deg), 1.0))
				if targeting_auto_fire and err_pre <= cone_rad and to_aim.length() <= weapon_range_px:
					# Avoid blindly firing into walls when auto-firing
					var los_clear := true
					if space_state != null:
						var los_q := PhysicsRayQueryParameters2D.create(ref_muzzle, pred_aim_world)
						los_q.collide_with_areas = false
						los_q.collide_with_bodies = true
						los_q.exclude = [get_rid()]
						var los_hit := space_state.intersect_ray(los_q)
						if not los_hit.is_empty():
							var col_obj: Object = los_hit.get("collider", null)
							if col_obj is StaticBody2D:
								los_clear = false
					tc_wants_auto_fire = los_clear

			var max_step := turn_rate_rad_s * delta
			var err := wrapf(desired_local_rot - cur_local_rot, -PI, PI)
			cur_local_rot = wrapf(cur_local_rot + clampf(err, -max_step, max_step), -PI, PI)
		else:
			cur_local_rot = 0.0
		w["local_aim_angle"] = cur_local_rot
		if is_instance_valid(pivot):
			pivot.rotation = cur_local_rot

		var effective_fire := fire_pressed or tc_wants_auto_fire

		# Decay transient muzzle flash
		var fl_t: float = float(w.get("flash_timer", 0.0))
		if fl_t > 0.0:
			fl_t = maxf(fl_t - delta, 0.0)
			w["flash_timer"] = fl_t
			if is_instance_valid(mflash):
				mflash.visible = fl_t > 0.0

		var aim_world_rot: float = pivot.global_rotation if is_instance_valid(pivot) else mod_node.global_rotation
		var aim_dir := Vector2.UP.rotated(aim_world_rot)
		var muzzle_world: Vector2 = muzzle.global_position if is_instance_valid(muzzle) else (mod_node.global_position + aim_dir * 12.0)

		# 2) Kinetic Autocannon Firing (exact Newtonian recoil, live ammo shedding, 1:1 tracers)
		if int(wp.weapon_kind) == int(WeaponPartScript.WeaponKind.KINETIC_AUTOCANNON):
			var cd: float = maxf(float(w.get("cooldown", 0.0)) - delta, 0.0)
			w["cooldown"] = cd
			var ammo: int = int(w.get("ammo_remaining", 0))
			if effective_fire and cd <= 0.0 and ammo > 0:
				var shot_interval := 60.0 / maxf(float(wp.fire_rate_rpm), 10.0)
				w["cooldown"] = shot_interval
				ammo -= 1
				w["ammo_remaining"] = ammo
				var shots: int = int(w.get("shots_fired", 0)) + 1
				w["shots_fired"] = shots
				mass_changed = true

				var spread_rad := deg_to_rad(maxf(float(wp.spread_deg), 0.0))
				var fire_dir := aim_dir.rotated(randf_range(-spread_rad, spread_rad))
				var v_muzzle_px := float(wp.muzzle_velocity_m_s) * ppm
				var bullet_vel_px := linear_velocity + fire_dir * v_muzzle_px

				# Exact Newtonian recoil impulse J = m_bullet * v_muzzle * gas_mult at exact hardpoint offset
				var j_recoil_si := float(wp.bullet_mass_kg) * float(wp.muzzle_velocity_m_s) * maxf(float(wp.recoil_gas_multiplier), 1.0)
				var j_recoil_px := -fire_dir * (j_recoil_si * ppm)
				var r_gun_px := muzzle_world - ship_com_world
				apply_impulse(j_recoil_px, r_gun_px)

				var t_int := maxi(int(wp.tracer_interval), 1)
				var is_tracer := (shots % t_int == 0)
				if fx != null and fx.has_method("spawn_bullet"):
					fx.spawn_bullet(
						self,
						muzzle_world,
						bullet_vel_px,
						float(wp.bullet_mass_kg),
						float(wp.module_damage_per_hit),
						is_tracer,
						wp.tracer_color
					)

				w["flash_timer"] = 0.045
				if is_instance_valid(mflash):
					mflash.visible = true

		# 3) Thermal Laser Firing (zero recoil/ammo; shares cooling with ship's Main HMS Heat Bus!)
		elif int(wp.weapon_kind) == int(WeaponPartScript.WeaponKind.THERMAL_LASER):
			var laser_allowed := effective_fire and (not overburn_locked_out or not has_hms())
			if laser_allowed:
				# Dump waste heat into this laser module -> routed into the shared HMS Main Bus!
				mod_entry["weapon_heat_kw"] = float(mod_entry.get("weapon_heat_kw", 0.0)) + maxf(float(wp.waste_heat_kw), 0.0)
				var max_range_px := maxf(float(wp.max_range_m), 10.0) * ppm
				var end_pos := muzzle_world + aim_dir * max_range_px
				var hit_something := false
				if space_state != null:
					var query := PhysicsRayQueryParameters2D.create(muzzle_world, end_pos)
					query.collide_with_areas = false
					query.collide_with_bodies = true
					query.exclude = [get_rid()]
					var hit := space_state.intersect_ray(query)
					if not hit.is_empty():
						hit_something = true
						end_pos = hit["position"] as Vector2
						var hit_norm: Vector2 = hit["normal"] as Vector2
						var collider_obj: Object = hit.get("collider", null)
						var shape_idx: int = int(hit.get("shape", 0))
						if collider_obj is RigidBody2D and collider_obj.has_method("apply_laser_heat"):
							collider_obj.apply_laser_heat(shape_idx, float(wp.beam_power_kw), delta)
							if fx != null and fx.has_method("spawn_impact_sparks") and randf() < 0.35:
								fx.spawn_impact_sparks(end_pos, hit_norm, Color(1.0, 0.48, 0.16, 1.0), 2)
				if fx != null and fx.has_method("register_laser_beam"):
					fx.register_laser_beam(muzzle_world, end_pos, wp.beam_color, hit_something)

	if mass_changed:
		_recalculate_mass_and_inertia()


func _find_entry_for_shape_index(shape_idx: int) -> Dictionary:
	var owner_id := shape_find_owner(shape_idx)
	if owner_id == -1:
		return {}
	var col_node := shape_owner_get_owner(owner_id) as Node2D
	if col_node == null:
		return {}
	var part_node: Node2D = _part_collider_map.get(col_node, null)
	if part_node == null or not is_instance_valid(part_node):
		return {}
	return _find_modular_part_entry(part_node)


func apply_ballistic_hit(
	shape_idx: int,
	hit_world_pos: Vector2,
	bullet_vel_px: Vector2,
	bullet_mass_kg: float,
	damage: float
) -> Dictionary:
	if _wreck_drifting_z:
		return {"hit": false}

	# 1) Exact Newtonian linear & angular momentum transfer at the hit point
	var ship_com_world := global_transform * center_of_mass
	var r_px := hit_world_pos - ship_com_world
	var v_point := linear_velocity + Vector2(-angular_velocity * r_px.y, angular_velocity * r_px.x)
	var rel_vel_px := bullet_vel_px - v_point
	apply_impulse(rel_vel_px * maxf(bullet_mass_kg, 0.0), r_px)

	# 2) Per-module structural HP deduction & breakapart on zero HP
	var entry := _find_entry_for_shape_index(shape_idx)
	if entry.is_empty():
		return {"hit": true, "module": "", "destroyed": false}

	var cur_hp: float = maxf(float(entry.get("hp", 80.0)) - maxf(damage, 0.0), 0.0)
	entry["hp"] = cur_hp
	entry["hit_flash_timer"] = 0.10
	_update_module_thermal_glow(entry)

	var mod_name := str(entry.get("name", ""))
	var role: int = int(entry.get("role", ShipModuleScript.ModuleRole.STRUCTURE))
	var destroyed := false

	if cur_hp <= 0.0 and destruction_enabled:
		destroyed = true
		var part_node: Node2D = entry["node"]
		var part_id := part_node.get_instance_id()
		if not _pending_detach_ids.has(part_id):
			_pending_detach_ids[part_id] = true
			var ppm := maxf(pixels_per_meter, 0.001)
			var props := _compute_module_mass_and_inertia(entry)
			var part_com_world := global_transform * ((props["com_ship_m"] as Vector2) * ppm)
			var r_part_px := part_com_world - ship_com_world
			var v_part := linear_velocity + Vector2(-angular_velocity * r_part_px.y, angular_velocity * r_part_px.x)
			var kick_dir := rel_vel_px.normalized() if rel_vel_px.length_squared() > 1.0 else Vector2.RIGHT
			if role == ShipModuleScript.ModuleRole.FUEL_TANK and not is_wrecked:
				is_wrecked = true
				controls_locked = true
				call_deferred("_execute_fatal_wreck", "HULL RUPTURE", 60.0, linear_velocity, angular_velocity, true, true, _spawn_generation)
			elif role == ShipModuleScript.ModuleRole.TRANSMITTER and not is_wrecked:
				is_wrecked = true
				controls_locked = true
				call_deferred("_execute_fatal_wreck", "SIGNAL LOST", 45.0, linear_velocity, angular_velocity, true, true, _spawn_generation)
			else:
				call_deferred("_execute_detach_module", {
					"spawn_gen": _spawn_generation,
					"part_node": part_node,
					"impact_g": 40.0,
					"impact_speed_m_s": maxf(rel_vel_px.length() / ppm * 0.05, 6.0),
					"enter_z_immediately": false,
					"mass": props["mass"],
					"inertia": props["inertia"],
					"com_ship_m": props["com_ship_m"],
					"v_debris_px": v_part + kick_dir * (4.5 * ppm),
					"w_debris": angular_velocity + randf_range(-3.0, 3.0),
					"push_normal": kick_dir,
					"emit_signal": not is_wrecked,
				})

	return {"hit": true, "module": mod_name, "hp": cur_hp, "destroyed": destroyed}


func apply_laser_heat(shape_idx: int, heat_kw: float, _delta: float) -> Dictionary:
	if _wreck_drifting_z or heat_kw <= 0.0:
		return {"hit": false}
	var entry := _find_entry_for_shape_index(shape_idx)
	if entry.is_empty():
		return {"hit": false}
	entry["laser_ext_heat_kw"] = float(entry.get("laser_ext_heat_kw", 0.0)) + heat_kw
	return {"hit": true, "module": str(entry.get("name", "")), "temp_c": float(entry.get("temp_c", 20.0))}


func _update_telemetry() -> void:
	pass
