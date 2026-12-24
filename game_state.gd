extends Node

# ---------------------------------------------------------------------------
# Session GameState Autoload (Zero Disk Writes for MVP)
# Holds:
#   - 5 curated deterministic preset tracks + 6th Random Sector slot
#   - Active menu selections (Track, Mode, Weight Class, and independent
#     Hull / Engine / RCS / HMS tiers — including HMS = 0 for Uncooled)
#   - Forza-style Performance Index (PI 100..999) & Leagues (D/C/B/A/S/X)
#     plus global low-to-high normalized visual stat bars (Accel/Turn/Thermal/Durability)
#   - In-memory session best times keyed by (Track, League)
# ---------------------------------------------------------------------------

const STANDARD_GRAVITY: float = 9.80665
const REF_THRUSTER_MASS: float = 35.0
const REF_THRUST_N: float = 9000.0
const REF_RCS_MASS: float = 20.0
const REF_RCS_NOZZLE_N: float = 300.0
const SQUARE_CUBE_EXP: float = 2.0 / 3.0

# Exact X-frame effective radii & 4-nozzle-per-side lever arms matching PlayerShip physics
const XFRAME_INERTIA_RADIUS_M: PackedFloat32Array = [0.457, 0.786, 1.131]
const XFRAME_RCS_LEVER_M: PackedFloat32Array = [0.966, 1.690, 2.415]
const XFRAME_CHASSIS_DURABILITY_BONUS: PackedFloat32Array = [0.0, 0.14, 0.28]

const SIZE_KEYS: PackedStringArray = ["small", "medium", "large"]
const SIZE_CODE_LETTERS: PackedStringArray = ["S", "M", "L"]
const SIZE_DISPLAY_NAMES: PackedStringArray = ["Small — Dart", "Medium — Vector", "Large — Titan"]
const SIZE_SHORT_NAMES: PackedStringArray = ["Small (Dart)", "Medium (Vector)", "Large (Titan)"]
const SIZE_BLURBS: PackedStringArray = [
	"Ultralight agile drone. Snaps 180° almost instantly and dominates tight hairpins.",
	"Balanced all-rounder. Strong straight-line thrust with forgiving rotational control.",
	"Heavy high-thrust cruiser. Blistering flip-and-burn acceleration on long straights; demands early turn-in.",
]

const HULL_TIER_SLUGS: PackedStringArray = ["steel", "titanium", "carbon", "exotic"]
const ENGINE_TIER_SLUGS: PackedStringArray = ["chemical", "ntr", "fusion", "exotic"]
const RCS_TIER_SLUGS: PackedStringArray = ["hydrazine", "resistojet", "plasma", "exotic"]
const HMS_TIER_SLUGS: PackedStringArray = ["pumped_panels", "titanium_pipes", "carbon_fins", "droplet_curtain"]

const TIER_NAMES: PackedStringArray = [
	"Tier 1 — Chemical",
	"Tier 2 — Nuclear Thermal",
	"Tier 3 — Fusion Torch",
	"Tier 4 — Exotic Drive",
]
const TIER_BLURBS: PackedStringArray = [
	"1960s NASA-era bipropellant hardware (310 s Isp). Modest thrust; tight fuel margin.",
	"Fission thermal propulsion (900 s Isp) & Titanium hull. Major leap in speed and range.",
	"Fusion torch drive (2,400 s Isp) & Carbon frame. High-G burns and fast thermal rejection.",
	"Exotic metamaterial lattice & torch drive (5,500 s Isp). Extreme acceleration and agility.",
]

const LEAGUE_ORDER: PackedStringArray = ["D", "C", "B", "A", "S", "X"]

enum ControlStyle {
	POINT = 0,
	TURN = 1,
	FREE_SPIN = 2,
}

const CONTROL_STYLE_NAMES: PackedStringArray = ["Point", "Turn", "Free Spin"]
const CONTROL_STYLE_DESCRIPTIONS: PackedStringArray = [
	"Point: Left stick aims your nose directly toward the stick's direction.",
	"Turn: Left/Right sets target turn speed (CCW/CW); releasing auto-stops spin.",
	"Free Spin: Direct analog RCS torque (CCW/CW) with no spin cap; releasing auto-stops spin.",
]

# 5 curated deterministic preset circuits spanning all archetypes (visually verified clean)
const PRESET_TRACKS: Array[Dictionary] = [
	{
		"id": "preset_helios",
		"name": "Helios Speedway",
		"track_type": 1, # TrackType.TYPE_1 (Speedway)
		"seed": 3100132,
		"blurb": "High-speed orbital speedway with long flowing arcs and massive flip-and-burn straights.",
	},
	{
		"id": "preset_lagrange",
		"name": "Lagrange GP",
		"track_type": 2, # TrackType.TYPE_2 (Circuit)
		"seed": 3151610,
		"blurb": "Classic Grand Prix rhythm: blistering straightaways slamming straight into sharp hairpins.",
	},
	{
		"id": "preset_kepler",
		"name": "Kepler Drift",
		"track_type": 5, # TrackType.DYNAMIC (Mixed Sectors)
		"seed": 7161512,
		"blurb": "Mixed-sector circuit pairing an open power straight with a fierce chained hairpin wing.",
	},
	{
		"id": "preset_kessler",
		"name": "Kessler Slalom",
		"track_type": 3, # TrackType.TYPE_3 (Technical)
		"seed": 3203088,
		"blurb": "Technical orbital slalom packed with sweeping S-bends, chicanes, and tight apexes.",
	},
	{
		"id": "preset_kuiper",
		"name": "Kuiper Switchback",
		"track_type": 4, # TrackType.TYPE_4 (Switchback)
		"seed": 3100525,
		"blurb": "Relentless switchback circuit. Back-to-back hairpins test RCS authority and Overburn saves.",
	},
]

const RANDOM_TRACK_INDEX: int = 5
const GAME_VERSION: String = "0.2.0"
const RECORD_SCHEMA_VERSION: int = 2
const MIN_COMPATIBLE_SCHEMA_VERSION: int = 2
const PHYSICS_VERSION: int = 1
const MIN_COMPATIBLE_PHYSICS_VERSION: int = 1
const DEFAULT_TRACK_REV: int = 1
const TRACK_REVISIONS: Dictionary = {
	"preset_helios": 1,
	"preset_lagrange": 1,
	"preset_kepler": 1,
	"preset_kessler": 1,
	"preset_kuiper": 1,
}
const TRACK_MIN_COMPATIBLE_REVISIONS: Dictionary = {
	"preset_helios": 1,
	"preset_lagrange": 1,
	"preset_kepler": 1,
	"preset_kessler": 1,
	"preset_kuiper": 1,
}
const RECORDS_VERSION: int = RECORD_SCHEMA_VERSION
const MAX_LEADERBOARD_ENTRIES: int = 50

enum ChallengeMode {
	DEFAULT_PB = 0,
	RACE_GHOST = 1,
	RACE_TIME = 2,
	WATCH_GHOST = 3,
}

# Active selections
signal telemetry_visibility_changed(is_visible: bool)
signal control_style_changed(style: int)

var selected_track_index: int = 0
var random_track_seed: int = 0
var custom_build_mode: bool = false
var selected_weight_class: int = 0 # 0 = Small, 1 = Medium, 2 = Large
var selected_tech_tier: int = 1    # 1..4 (used by Standard Drone Quick-Pick)
var selected_hull_tier: int = 1    # 1..4
var selected_engine_tier: int = 1  # 1..4
var selected_rcs_tier: int = 1     # 1..4
var selected_hms_tier: int = 1     # 0 = None (Uncooled), 1..4 = HMS Tier
var selected_targeting_tier: int = 0 # 0 = None (Manual R-Stick), 1..4 = Targeting Computer Tier
var targeting_auto_fire: bool = false
## Unlimited socketed or internal attached parts for the active player loadout.
## Each entry: { "part": ShipPart, "socket": String, "local_offset_m": Vector2, "mount_dir_deg": float }
var selected_attached_parts: Array[Dictionary] = []
var selected_hardpoint_options: Dictionary = {} # socket_name -> index in GARAGE_HARDPOINT_OPTIONS
var selected_hardpoint_facings: Dictionary = {} # socket_name -> 0:FWD, 1:REAR, 2:PORT, 3:STBD
var test_range_mode: bool = false
var launched_from_menu: bool = false
var skip_title_screen: bool = false
var show_telemetry: bool = false
var exhibition_ai_rival: bool = false
var ai_rival_count: int = 0
var spectate_ai_mode: bool = false
var selected_backup_drones: int = 3
var control_style: int = ControlStyle.POINT

const AI_RIVAL_COUNT_OPTIONS: PackedInt32Array = [0, 1, 3, 5]
const BACKUP_STOCK_OPTIONS: PackedInt32Array = [0, 1, 2, 3]
const RACE_POINTS_TABLE: PackedInt32Array = [10, 6, 4, 3, 2, 1]

const FIXED_MOUNT_FACING_LABELS: PackedStringArray = ["FWD", "REAR", "PORT", "STBD"]
const FIXED_MOUNT_FACING_DEGS: PackedFloat32Array = [0.0, 180.0, -90.0, 90.0]

const GARAGE_HARDPOINT_OPTIONS: Array[Dictionary] = [
	{"label": "Empty", "path": "", "fixed": false},
	{"label": "12.7mm Autocannon [Fixed 50.5kg]", "path": "res://parts/weapons/autocannon_fixed.tres", "fixed": true},
	{"label": "12.7mm Autocannon [Turret 55.5kg]", "path": "res://parts/weapons/autocannon_turret.tres", "fixed": false},
	{"label": "85kW Thermal Laser [Fixed 24kg]", "path": "res://parts/weapons/laser_fixed.tres", "fixed": true},
	{"label": "85kW Thermal Laser [Turret 29kg]", "path": "res://parts/weapons/laser_turret.tres", "fixed": false},
	{"label": "Counter-Ballast [15kg]", "path": "res://parts/aux/ballast_15kg.tres", "fixed": false},
	{"label": "Counter-Ballast [30kg]", "path": "res://parts/aux/ballast_30kg.tres", "fixed": false},
	{"label": "Counter-Ballast [50kg]", "path": "res://parts/aux/ballast_50kg.tres", "fixed": false},
]

const HARDPOINT_SOCKETS_BY_SIZE: Array = [
	[
		{"socket": "HardpointPort", "label": "PORT MOUNT", "offset_m": Vector2(-0.531, -0.094)},
		{"socket": "HardpointStarboard", "label": "STBD MOUNT", "offset_m": Vector2(0.531, -0.094)},
	],
	[
		{"socket": "HardpointPortFore", "label": "PORT FORE", "offset_m": Vector2(-0.844, -0.281)},
		{"socket": "HardpointStarboardFore", "label": "STBD FORE", "offset_m": Vector2(0.844, -0.281)},
		{"socket": "HardpointPortAft", "label": "PORT AFT", "offset_m": Vector2(-0.844, 0.281)},
		{"socket": "HardpointStarboardAft", "label": "STBD AFT", "offset_m": Vector2(0.844, 0.281)},
	],
	[
		{"socket": "HardpointPortFore", "label": "PORT FORE", "offset_m": Vector2(-1.188, -0.469)},
		{"socket": "HardpointStarboardFore", "label": "STBD FORE", "offset_m": Vector2(1.188, -0.469)},
		{"socket": "HardpointPortMid", "label": "PORT MID", "offset_m": Vector2(-1.250, 0.0)},
		{"socket": "HardpointStarboardMid", "label": "STBD MID", "offset_m": Vector2(1.250, 0.0)},
		{"socket": "HardpointPortAft", "label": "PORT AFT", "offset_m": Vector2(-1.188, 0.469)},
		{"socket": "HardpointStarboardAft", "label": "STBD AFT", "offset_m": Vector2(1.188, 0.469)},
	],
]

# Ghost, Time Challenge & Replay state
var challenge_mode: int = ChallengeMode.DEFAULT_PB
var ghost_enabled: bool = false
var watch_ghost_mode: bool = false
# Explicit leaderboard record chosen by user (supports cross-league challenges); empty = #1 PB of flown league
var selected_ghost_record: Dictionary = {}

# Persistent Per-Track Per-League Leaderboard (saved atomically to storage_root + "records.json"):
#   track_records[track_id][league] -> Array[Dictionary] (up to 50 entries sorted fastest-first)
var storage_root: String = "user://"
var track_records: Dictionary = {}
var last_archived_count: int = 0
# Legacy alias kept populated for #1 entries
var session_best_times: Dictionary = {}

var _rng := RandomNumberGenerator.new()
var _part_cache: Dictionary = {}
var _bounds_ready: bool = false
var _global_bounds: Dictionary = {}


func _ready() -> void:
	_rng.randomize()
	_ensure_ui_gamepad_binds()
	reroll_random_track()
	_ensure_global_bounds()
	load_records()


func _ensure_ui_gamepad_binds() -> void:
	_add_joy_button_if_missing(&"ui_accept", JOY_BUTTON_A)
	_add_joy_button_if_missing(&"ui_cancel", JOY_BUTTON_B)
	_add_joy_button_if_missing(&"ui_left", JOY_BUTTON_DPAD_LEFT)
	_add_joy_button_if_missing(&"ui_right", JOY_BUTTON_DPAD_RIGHT)
	_add_joy_button_if_missing(&"ui_up", JOY_BUTTON_DPAD_UP)
	_add_joy_button_if_missing(&"ui_down", JOY_BUTTON_DPAD_DOWN)
	# Weapon controls: LT (axis 4) / Space to fire, Right Stick (axes 2/3) to aim turrets
	_ensure_action_exists(&"fire_weapons", 0.2)
	_add_joy_axis_if_missing(&"fire_weapons", JOY_AXIS_TRIGGER_LEFT, 1.0)
	_add_key_if_missing(&"fire_weapons", KEY_SPACE)
	# Use 0.0 per-axis deadzone on analog aim actions; PlayerShip / ShipBase apply a single
	# true circular (radial) deadzone so aiming never snaps to the 4 cardinal axes.
	_ensure_action_exists(&"aim_left", 0.0)
	_add_joy_axis_if_missing(&"aim_left", JOY_AXIS_RIGHT_X, -1.0)
	_ensure_action_exists(&"aim_right", 0.0)
	_add_joy_axis_if_missing(&"aim_right", JOY_AXIS_RIGHT_X, 1.0)
	_ensure_action_exists(&"aim_up", 0.0)
	_add_joy_axis_if_missing(&"aim_up", JOY_AXIS_RIGHT_Y, -1.0)
	_ensure_action_exists(&"aim_down", 0.0)
	_add_joy_axis_if_missing(&"aim_down", JOY_AXIS_RIGHT_Y, 1.0)


func _ensure_action_exists(action: StringName, deadzone: float = 0.2) -> void:
	if not InputMap.has_action(action):
		InputMap.add_action(action, deadzone)


func _add_joy_axis_if_missing(action: StringName, axis_idx: JoyAxis, axis_val: float) -> void:
	if not InputMap.has_action(action):
		return
	for ev in InputMap.action_get_events(action):
		if ev is InputEventJoypadMotion and ev.axis == axis_idx and signf(ev.axis_value) == signf(axis_val):
			return
	var jm := InputEventJoypadMotion.new()
	jm.axis = axis_idx
	jm.axis_value = axis_val
	InputMap.action_add_event(action, jm)


func _add_key_if_missing(action: StringName, keycode: Key) -> void:
	if not InputMap.has_action(action):
		return
	for ev in InputMap.action_get_events(action):
		if ev is InputEventKey and (ev.keycode == keycode or ev.physical_keycode == keycode):
			return
	var ke := InputEventKey.new()
	ke.keycode = keycode
	ke.physical_keycode = keycode
	InputMap.action_add_event(action, ke)


func _add_joy_button_if_missing(action: StringName, btn_idx: JoyButton) -> void:
	if not InputMap.has_action(action):
		return
	for ev in InputMap.action_get_events(action):
		if ev is InputEventJoypadButton and ev.button_index == btn_idx:
			return
	var jb := InputEventJoypadButton.new()
	jb.button_index = btn_idx
	InputMap.action_add_event(action, jb)


func reroll_random_track() -> int:
	random_track_seed = _rng.randi_range(1000000, 9999999)
	return random_track_seed


func set_show_telemetry(enabled: bool) -> void:
	show_telemetry = enabled
	telemetry_visibility_changed.emit(show_telemetry)


func toggle_telemetry() -> bool:
	set_show_telemetry(not show_telemetry)
	return show_telemetry


func toggle_exhibition_ai_rival() -> bool:
	set_ai_rival_count(1 if ai_rival_count <= 0 else 0)
	return exhibition_ai_rival


func set_ai_rival_count(count: int) -> int:
	ai_rival_count = clampi(count, 0, 5)
	exhibition_ai_rival = ai_rival_count > 0
	if ai_rival_count <= 0:
		spectate_ai_mode = false
	return ai_rival_count


func cycle_ai_rival_count() -> int:
	for i in range(AI_RIVAL_COUNT_OPTIONS.size()):
		if AI_RIVAL_COUNT_OPTIONS[i] == ai_rival_count:
			var next_val: int = AI_RIVAL_COUNT_OPTIONS[(i + 1) % AI_RIVAL_COUNT_OPTIONS.size()]
			return set_ai_rival_count(next_val)
	return set_ai_rival_count(AI_RIVAL_COUNT_OPTIONS[1])


func set_spectate_ai_mode(enabled: bool) -> bool:
	spectate_ai_mode = enabled
	if spectate_ai_mode and ai_rival_count <= 0:
		set_ai_rival_count(5)
	return spectate_ai_mode


func toggle_spectate_ai_mode() -> bool:
	return set_spectate_ai_mode(not spectate_ai_mode)


func get_effective_ai_rival_count() -> int:
	if ai_rival_count > 0:
		return ai_rival_count
	if spectate_ai_mode:
		return 5
	if exhibition_ai_rival:
		return 1
	return 0


func set_backup_drones(count: int) -> int:
	selected_backup_drones = clampi(count, 0, 5)
	return selected_backup_drones


func cycle_backup_drones() -> int:
	for i in range(BACKUP_STOCK_OPTIONS.size()):
		if BACKUP_STOCK_OPTIONS[i] == selected_backup_drones:
			var next_val: int = BACKUP_STOCK_OPTIONS[(i + 1) % BACKUP_STOCK_OPTIONS.size()]
			return set_backup_drones(next_val)
	return set_backup_drones(BACKUP_STOCK_OPTIONS[0])


static func get_points_for_placement(rank_1based: int, is_dnf: bool = false) -> int:
	if is_dnf or rank_1based <= 0:
		return 0
	var idx := rank_1based - 1
	if idx < RACE_POINTS_TABLE.size():
		return int(RACE_POINTS_TABLE[idx])
	return 0


static func format_ordinal(rank_1based: int) -> String:
	var n := maxi(rank_1based, 1)
	var mod100 := n % 100
	if mod100 >= 11 and mod100 <= 13:
		return "%dTH" % n
	match n % 10:
		1:
			return "%dST" % n
		2:
			return "%dND" % n
		3:
			return "%dRD" % n
		_:
			return "%dTH" % n


func set_control_style(style: int) -> void:
	control_style = posmod(style, CONTROL_STYLE_NAMES.size())
	control_style_changed.emit(control_style)


func cycle_control_style() -> int:
	set_control_style((control_style + 1) % CONTROL_STYLE_NAMES.size())
	return control_style


func get_control_style_name() -> String:
	return CONTROL_STYLE_NAMES[clampi(control_style, 0, CONTROL_STYLE_NAMES.size() - 1)]


func get_control_style_description() -> String:
	return CONTROL_STYLE_DESCRIPTIONS[clampi(control_style, 0, CONTROL_STYLE_DESCRIPTIONS.size() - 1)]


func set_standard_loadout(weight_class: int, tech_tier: int) -> void:
	var s := clampi(weight_class, 0, 2)
	var t := clampi(tech_tier, 1, 4)
	selected_weight_class = s
	selected_tech_tier = t
	selected_hull_tier = t
	selected_engine_tier = t
	selected_rcs_tier = t
	selected_hms_tier = t
	selected_targeting_tier = 0
	selected_attached_parts.clear()
	selected_hardpoint_options.clear()
	selected_hardpoint_facings.clear()


func get_targeting_part(tier: int) -> ShipPart:
	if tier <= 0:
		return null
	var t := clampi(tier, 1, 4)
	return _load_cached("res://parts/targeting/targeting_t%d.tres" % t) as ShipPart


func toggle_targeting_auto_fire() -> bool:
	targeting_auto_fire = not targeting_auto_fire
	return targeting_auto_fire


func is_garage_option_fixed_weapon(option_idx: int) -> bool:
	var idx := clampi(option_idx, 0, GARAGE_HARDPOINT_OPTIONS.size() - 1)
	return bool(GARAGE_HARDPOINT_OPTIONS[idx].get("fixed", false))


func get_garage_hardpoint_facing(socket_name: String) -> int:
	return clampi(int(selected_hardpoint_facings.get(socket_name, 0)), 0, FIXED_MOUNT_FACING_LABELS.size() - 1)


func set_garage_hardpoint_facing(socket_name: String, facing_idx: int, size_idx: int = -1) -> int:
	var clamped := posmod(facing_idx, FIXED_MOUNT_FACING_LABELS.size())
	selected_hardpoint_facings[socket_name] = clamped
	sync_attached_parts_from_garage(size_idx if size_idx >= 0 else selected_weight_class)
	return clamped


func cycle_garage_hardpoint_facing(socket_name: String, delta_dir: int = 1, size_idx: int = -1) -> int:
	return set_garage_hardpoint_facing(socket_name, get_garage_hardpoint_facing(socket_name) + delta_dir, size_idx)


func get_hardpoint_sockets_for_size(size_idx: int) -> Array:
	return HARDPOINT_SOCKETS_BY_SIZE[clampi(size_idx, 0, 2)] as Array


func get_garage_hardpoint_option(socket_name: String) -> int:
	return clampi(int(selected_hardpoint_options.get(socket_name, 0)), 0, GARAGE_HARDPOINT_OPTIONS.size() - 1)


func set_garage_hardpoint_option(socket_name: String, option_idx: int, size_idx: int = -1) -> int:
	var clamped := posmod(option_idx, GARAGE_HARDPOINT_OPTIONS.size())
	selected_hardpoint_options[socket_name] = clamped
	sync_attached_parts_from_garage(size_idx if size_idx >= 0 else selected_weight_class)
	return clamped


func step_garage_hardpoint_option(socket_name: String, delta_dir: int, size_idx: int = -1) -> int:
	var cur := get_garage_hardpoint_option(socket_name)
	return set_garage_hardpoint_option(socket_name, cur + delta_dir, size_idx)


func sync_attached_parts_from_garage(size_idx: int = -1) -> Array[Dictionary]:
	var s := clampi(size_idx if size_idx >= 0 else selected_weight_class, 0, 2)
	selected_attached_parts.clear()
	var sockets := get_hardpoint_sockets_for_size(s)
	for sock in sockets:
		var s_dict := sock as Dictionary
		var s_name := str(s_dict["socket"])
		var opt_idx := get_garage_hardpoint_option(s_name)
		if opt_idx <= 0:
			continue
		var path := str(GARAGE_HARDPOINT_OPTIONS[opt_idx]["path"])
		if path.is_empty():
			continue
		var part := _load_cached(path) as ShipPart
		if part != null:
			var facing_deg := 0.0
			if is_garage_option_fixed_weapon(opt_idx):
				facing_deg = float(FIXED_MOUNT_FACING_DEGS[get_garage_hardpoint_facing(s_name)])
			selected_attached_parts.append({
				"part": part,
				"socket": s_name,
				"local_offset_m": s_dict["offset_m"] as Vector2,
				"mount_dir_deg": facing_deg,
			})
	return selected_attached_parts


func get_garage_com_offset_x_m(size_idx: int = -1) -> float:
	var s := clampi(size_idx if size_idx >= 0 else selected_weight_class, 0, 2)
	var stats := compute_custom_ship_stats(
		s, selected_hull_tier, selected_engine_tier, selected_rcs_tier, selected_hms_tier, selected_attached_parts
	)
	var total_wet := maxf(float(stats.get("wet_mass_kg", 100.0)), 1.0)
	var moment_x := 0.0
	for item in selected_attached_parts:
		var ap: ShipPart = item.get("part", null) as ShipPart
		if ap == null:
			continue
		var m_kg: float = float(ap.get_loaded_mass_kg()) if ap.has_method("get_loaded_mass_kg") else maxf(ap.mass_kg, 0.0)
		var off: Vector2 = item.get("local_offset_m", Vector2.ZERO) as Vector2
		moment_x += m_kg * off.x
	return moment_x / total_wet


func get_track_option_count() -> int:
	return PRESET_TRACKS.size() + 1


func get_track_info(track_index: int) -> Dictionary:
	if track_index >= 0 and track_index < PRESET_TRACKS.size():
		return PRESET_TRACKS[track_index]
	return {
		"id": "random_%d" % random_track_seed,
		"name": "Random Sector",
		"track_type": 5, # TrackType.DYNAMIC
		"seed": random_track_seed,
		"blurb": "Fresh procedurally carved mixed-sector track (#%d). Re-roll until you like the layout!" % random_track_seed,
		"is_random": true,
	}


func get_active_track_info() -> Dictionary:
	return get_track_info(selected_track_index)


# ---------------------------------------------------------------------------
# Persistent Per-Track Per-League Leaderboard, Versioning & Compressed Ghosts
# ---------------------------------------------------------------------------
func _records_file_path() -> String:
	return storage_root.path_join("records.json")


func _records_archive_path() -> String:
	return storage_root.path_join("records_archive.json")


func _ghosts_dir_path() -> String:
	return storage_root.path_join("ghosts")


func _ghosts_archive_dir_path() -> String:
	return storage_root.path_join("ghosts_archive")


func get_track_rev(track_id: String) -> int:
	return int(TRACK_REVISIONS.get(track_id, DEFAULT_TRACK_REV))


func get_min_compatible_track_rev(track_id: String) -> int:
	return int(TRACK_MIN_COMPATIBLE_REVISIONS.get(track_id, DEFAULT_TRACK_REV))


func get_record_incompatibility_reason(rec: Dictionary, track_id_hint: String = "", file_schema_version: int = 1) -> String:
	var schema_v: int = int(rec.get("record_schema_version", file_schema_version))
	if schema_v < MIN_COMPATIBLE_SCHEMA_VERSION:
		return "schema_v%d_below_v%d" % [schema_v, MIN_COMPATIBLE_SCHEMA_VERSION]
	var phys_v: int = int(rec.get("physics_version", 0))
	if phys_v < MIN_COMPATIBLE_PHYSICS_VERSION:
		return "physics_v%d_below_v%d" % [phys_v, MIN_COMPATIBLE_PHYSICS_VERSION]
	var tid: String = str(rec.get("track_id", track_id_hint))
	var t_rev: int = int(rec.get("track_rev", 0))
	var min_rev: int = get_min_compatible_track_rev(tid)
	if t_rev < min_rev:
		return "track_rev_%d_below_%d" % [t_rev, min_rev]
	var splits: Variant = rec.get("checkpoint_splits", null)
	if not (splits is Array) or (splits as Array).is_empty():
		return "missing_checkpoint_splits"
	return ""


func is_record_compatible(rec: Dictionary, track_id_hint: String = "", file_schema_version: int = 1) -> bool:
	return get_record_incompatibility_reason(rec, track_id_hint, file_schema_version).is_empty()


func clear_challenge() -> void:
	challenge_mode = ChallengeMode.DEFAULT_PB
	watch_ghost_mode = false
	ghost_enabled = false
	selected_ghost_record = {}


func set_challenge_race_ghost(rec: Dictionary) -> void:
	challenge_mode = ChallengeMode.RACE_GHOST
	watch_ghost_mode = false
	ghost_enabled = true
	selected_ghost_record = rec.duplicate(true)


func set_challenge_race_time(rec: Dictionary) -> void:
	challenge_mode = ChallengeMode.RACE_TIME
	watch_ghost_mode = false
	ghost_enabled = false
	selected_ghost_record = rec.duplicate(true)


func set_challenge_watch_ghost(rec: Dictionary) -> void:
	challenge_mode = ChallengeMode.WATCH_GHOST
	watch_ghost_mode = true
	ghost_enabled = true
	selected_ghost_record = rec.duplicate(true)


func get_challenge_summary_text() -> String:
	if selected_ghost_record.is_empty():
		return ""
	var t_str := format_time_ms(float(selected_ghost_record.get("time", 0.0)))
	var lg := str(selected_ghost_record.get("league", "?"))
	var code := str(selected_ghost_record.get("build_code", "----"))
	match challenge_mode:
		ChallengeMode.RACE_GHOST:
			return "CHALLENGE: Racing vs. %s League Ghost — %s [%s]" % [lg, t_str, code]
		ChallengeMode.RACE_TIME:
			return "CHALLENGE: Racing vs. %s League Time — %s [%s]" % [lg, t_str, code]
		ChallengeMode.WATCH_GHOST:
			return "REPLAY: Watching %s League Ghost — %s [%s]" % [lg, t_str, code]
	return ""


func set_storage_root(new_root: String, reload: bool = true) -> void:
	storage_root = new_root
	if not storage_root.ends_with("/"):
		storage_root += "/"
	if reload:
		load_records()


func _archive_incompatible_records(archived_entries: Array[Dictionary]) -> void:
	if archived_entries.is_empty():
		return
	DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path(storage_root))
	var existing_list: Array = []
	var arch_path := _records_archive_path()
	if FileAccess.file_exists(arch_path):
		var rf := FileAccess.open(arch_path, FileAccess.READ)
		if rf != null:
			var parsed: Variant = JSON.parse_string(rf.get_as_text())
			rf.close()
			if parsed is Dictionary and (parsed as Dictionary).get("archived_records", []) is Array:
				existing_list = (parsed as Dictionary)["archived_records"] as Array

	for entry in archived_entries:
		var g_rel := str(entry.get("ghost_file", ""))
		if not g_rel.is_empty():
			var abs_src := ProjectSettings.globalize_path(storage_root.path_join(g_rel))
			if FileAccess.file_exists(abs_src):
				DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path(_ghosts_archive_dir_path()))
				var arch_rel := "ghosts_archive/%s" % g_rel.get_file()
				var abs_dst := ProjectSettings.globalize_path(storage_root.path_join(arch_rel))
				if DirAccess.rename_absolute(abs_src, abs_dst) == OK:
					entry["ghost_file"] = arch_rel
		existing_list.append(entry)

	var arch_payload := {
		"archive_format": 1,
		"updated_at": Time.get_datetime_string_from_system(true),
		"archived_records": existing_list,
	}
	var wf := FileAccess.open(arch_path, FileAccess.WRITE)
	if wf != null:
		wf.store_string(JSON.stringify(arch_payload, "\t"))
		wf.flush()
		wf.close()


func load_records() -> void:
	track_records.clear()
	session_best_times.clear()
	last_archived_count = 0
	var path := _records_file_path()
	if not FileAccess.file_exists(path):
		return
	var f := FileAccess.open(path, FileAccess.READ)
	if f == null:
		return
	var parsed: Variant = JSON.parse_string(f.get_as_text())
	f.close()
	if not (parsed is Dictionary):
		return
	var root_dict: Dictionary = parsed
	var file_schema_v: int = int(root_dict.get("record_schema_version", root_dict.get("version", 1)))
	var recs: Variant = root_dict.get("records", {})
	if not (recs is Dictionary):
		return

	var archived_entries: Array[Dictionary] = []
	var archive_stamp := Time.get_datetime_string_from_system(true)
	for track_id in (recs as Dictionary).keys():
		var tid_str := String(track_id)
		var leagues_raw: Variant = (recs as Dictionary)[track_id]
		if not (leagues_raw is Dictionary):
			continue
		var clean_leagues: Dictionary = {}
		for lg in (leagues_raw as Dictionary).keys():
			var lg_str := String(lg).to_upper()
			var list_raw: Variant = (leagues_raw as Dictionary)[lg]
			if not (list_raw is Array):
				continue
			var clean_list: Array[Dictionary] = []
			for item in (list_raw as Array):
				if not (item is Dictionary) or not (item as Dictionary).has("time"):
					continue
				var rec_dict := item as Dictionary
				var incompat := get_record_incompatibility_reason(rec_dict, tid_str, file_schema_v)
				if not incompat.is_empty():
					var arch_copy := rec_dict.duplicate(true)
					arch_copy["archived_reason"] = incompat
					arch_copy["archived_at"] = archive_stamp
					archived_entries.append(arch_copy)
					continue
				clean_list.append(rec_dict)
			clean_list.sort_custom(func(a: Dictionary, b: Dictionary) -> bool: return float(a["time"]) < float(b["time"]))
			if clean_list.size() > MAX_LEADERBOARD_ENTRIES:
				clean_list.resize(MAX_LEADERBOARD_ENTRIES)
			if not clean_list.is_empty():
				clean_leagues[lg_str] = clean_list
				session_best_times["%s_L%s" % [tid_str, lg_str]] = clean_list[0]
		if not clean_leagues.is_empty():
			track_records[tid_str] = clean_leagues

	if not archived_entries.is_empty():
		last_archived_count = archived_entries.size()
		_archive_incompatible_records(archived_entries)
		save_records()


func save_records() -> bool:
	var dir_err := DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path(storage_root))
	if dir_err != OK and dir_err != ERR_ALREADY_EXISTS:
		push_warning("SPAAAAAAAAAACE: could not create save dir %s (err=%d)" % [storage_root, dir_err])

	var payload := {
		"version": RECORD_SCHEMA_VERSION,
		"record_schema_version": RECORD_SCHEMA_VERSION,
		"physics_version": PHYSICS_VERSION,
		"game_version": GAME_VERSION,
		"records": track_records,
	}
	var json_str := JSON.stringify(payload, "\t")
	var final_path := _records_file_path()
	var tmp_path := final_path + ".tmp"

	var f := FileAccess.open(tmp_path, FileAccess.WRITE)
	if f == null:
		push_warning("SPAAAAAAAAAACE: failed to open %s for writing" % tmp_path)
		return false
	f.store_string(json_str)
	f.flush()
	f.close()

	var abs_tmp := ProjectSettings.globalize_path(tmp_path)
	var abs_final := ProjectSettings.globalize_path(final_path)
	var rename_err := DirAccess.rename_absolute(abs_tmp, abs_final)
	if rename_err != OK:
		# Fallback direct write if rename fails on an exotic filesystem
		var f2 := FileAccess.open(final_path, FileAccess.WRITE)
		if f2 == null:
			return false
		f2.store_string(json_str)
		f2.close()
	return true


func save_ghost_file(ghost_rel_path: String, ghost_payload: Dictionary) -> bool:
	if ghost_rel_path.is_empty():
		return false
	DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path(_ghosts_dir_path()))
	var full_path := storage_root.path_join(ghost_rel_path)
	var f := FileAccess.open_compressed(full_path, FileAccess.WRITE, FileAccess.COMPRESSION_ZSTD)
	if f == null:
		f = FileAccess.open(full_path, FileAccess.WRITE)
	if f == null:
		return false
	f.store_var(ghost_payload, false)
	f.flush()
	f.close()
	return true


func load_ghost_file(ghost_rel_path: String) -> Dictionary:
	if ghost_rel_path.is_empty():
		return {}
	var full_path := storage_root.path_join(ghost_rel_path)
	if not FileAccess.file_exists(full_path):
		return {}
	var f := FileAccess.open_compressed(full_path, FileAccess.READ, FileAccess.COMPRESSION_ZSTD)
	if f == null:
		f = FileAccess.open(full_path, FileAccess.READ)
	if f == null:
		return {}
	var data: Variant = f.get_var(false)
	f.close()
	return data as Dictionary if data is Dictionary else {}


func delete_ghost_file(ghost_rel_path: String) -> void:
	if ghost_rel_path.is_empty():
		return
	var abs_path := ProjectSettings.globalize_path(storage_root.path_join(ghost_rel_path))
	if FileAccess.file_exists(abs_path):
		DirAccess.remove_absolute(abs_path)


func get_track_id(track_index: int) -> String:
	var info := get_track_info(track_index)
	if bool(info.get("is_random", false)):
		return "random_%d_%d" % [int(info["track_type"]), int(info["seed"])]
	return str(info["id"])


func get_track_id_for_seed(track_type: int, seed_val: int) -> String:
	for p in PRESET_TRACKS:
		if int(p["track_type"]) == track_type and int(p["seed"]) == seed_val:
			return str(p["id"])
	return "random_%d_%d" % [track_type, seed_val]


func get_league_record_key(track_index: int, league: String) -> String:
	return "%s_L%s" % [get_track_id(track_index), league.to_upper()]


func get_league_record_key_for_seed(track_type: int, seed_val: int, league: String) -> String:
	return "%s_L%s" % [get_track_id_for_seed(track_type, seed_val), league.to_upper()]


func get_top_records_for_track_id(track_id: String, league: String) -> Array[Dictionary]:
	var lg := league.to_upper()
	var t_dict: Dictionary = track_records.get(track_id, {})
	var raw_list: Variant = t_dict.get(lg, [])
	var out: Array[Dictionary] = []
	if raw_list is Array:
		for item in (raw_list as Array):
			if item is Dictionary:
				out.append(item as Dictionary)
	return out


func get_top_records_for_league(track_index: int, league: String) -> Array[Dictionary]:
	return get_top_records_for_track_id(get_track_id(track_index), league)


func get_best_time_for_league(track_index: int, league: String) -> Dictionary:
	var top := get_top_records_for_league(track_index, league)
	return top[0] if not top.is_empty() else {}


func get_best_for_active_league(track_type: int, seed_val: int, league: String) -> Dictionary:
	var tid := get_track_id(selected_track_index) if launched_from_menu else get_track_id_for_seed(track_type, seed_val)
	var top := get_top_records_for_track_id(tid, league)
	return top[0] if not top.is_empty() else {}


func get_active_target_record(track_type: int, seed_val: int, _league: String) -> Dictionary:
	# Only race against a target time/splits when the player explicitly chose
	# Race vs. Ghost or Race vs. Time from the Leaderboards screen.
	if challenge_mode != ChallengeMode.RACE_GHOST and challenge_mode != ChallengeMode.RACE_TIME:
		return {}
	if selected_ghost_record.is_empty():
		return {}
	var tid := get_track_id(selected_track_index) if launched_from_menu else get_track_id_for_seed(track_type, seed_val)
	var sel_tid := str(selected_ghost_record.get("track_id", tid))
	if sel_tid == tid:
		return selected_ghost_record
	return {}


func get_active_ghost_record(track_type: int, seed_val: int, _league: String) -> Dictionary:
	# Only spawn a ghost hologram when the player explicitly chose
	# Race vs. Ghost or View Ghost (never on a solo run or Race vs. Time).
	if not watch_ghost_mode and challenge_mode != ChallengeMode.RACE_GHOST and challenge_mode != ChallengeMode.WATCH_GHOST:
		return {}
	if selected_ghost_record.is_empty():
		return {}
	var tid := get_track_id(selected_track_index) if launched_from_menu else get_track_id_for_seed(track_type, seed_val)
	var sel_tid := str(selected_ghost_record.get("track_id", tid))
	if watch_ghost_mode or sel_tid == tid:
		return selected_ghost_record
	return {}


func record_run_time_for_league(
	track_type: int,
	seed_val: int,
	league: String,
	pi: int,
	weight_class: int,
	build_code: String,
	run_time: float,
	ghost_frames: Array = [],
	checkpoint_splits: Array = []
) -> Dictionary:
	var tid := get_track_id(selected_track_index) if launched_from_menu else get_track_id_for_seed(track_type, seed_val)
	var lg := league.to_upper()
	var top := get_top_records_for_track_id(tid, lg)
	var prev_best_time: float = float(top[0]["time"]) if not top.is_empty() else INF

	var stamp := Time.get_datetime_string_from_system(true)
	var uniq_id := "%s_%s_%d_%04d" % [tid, lg, Time.get_ticks_usec(), _rng.randi_range(0, 9999)]
	var cls_name := SIZE_SHORT_NAMES[clampi(weight_class, 0, 2)]
	var ghost_rel := ("ghosts/%s.bin" % uniq_id) if not ghost_frames.is_empty() else ""

	var clean_splits: Array[float] = []
	for s_val in checkpoint_splits:
		clean_splits.append(float(s_val))
	if clean_splits.is_empty():
		clean_splits.append(run_time)

	var t_rev := get_track_rev(tid)
	var new_entry := {
		"id": uniq_id,
		"track_id": tid,
		"track_type": track_type,
		"seed": seed_val,
		"time": run_time,
		"weight_class": clampi(weight_class, 0, 2),
		"ship_class": cls_name,
		"build_code": build_code,
		"pi": pi,
		"league": lg,
		"ghost_file": ghost_rel,
		"game_version": GAME_VERSION,
		"record_schema_version": RECORD_SCHEMA_VERSION,
		"physics_version": PHYSICS_VERSION,
		"track_rev": t_rev,
		"checkpoint_splits": clean_splits,
		"updated_at": stamp,
	}

	top.append(new_entry)
	top.sort_custom(func(a: Dictionary, b: Dictionary) -> bool: return float(a["time"]) < float(b["time"]))

	var rank := -1
	for i in top.size():
		if str(top[i].get("id", "")) == uniq_id:
			rank = i + 1
			break

	var made_leaderboard := rank > 0 and rank <= MAX_LEADERBOARD_ENTRIES
	if made_leaderboard and not ghost_rel.is_empty():
		save_ghost_file(ghost_rel, {
			"version": RECORD_SCHEMA_VERSION,
			"record_schema_version": RECORD_SCHEMA_VERSION,
			"physics_version": PHYSICS_VERSION,
			"track_rev": t_rev,
			"track_id": tid,
			"track_type": track_type,
			"seed": seed_val,
			"league": lg,
			"pi": pi,
			"weight_class": clampi(weight_class, 0, 2),
			"ship_class": cls_name,
			"build_code": build_code,
			"time": run_time,
			"checkpoint_splits": clean_splits,
			"frames": ghost_frames,
		})

	# Prune entries past MAX_LEADERBOARD_ENTRIES and remove any orphaned ghost files
	while top.size() > MAX_LEADERBOARD_ENTRIES:
		var dropped: Dictionary = top.pop_back()
		var dropped_ghost := str(dropped.get("ghost_file", ""))
		if not dropped_ghost.is_empty() and str(dropped.get("id", "")) != uniq_id:
			delete_ghost_file(dropped_ghost)

	if not track_records.has(tid):
		track_records[tid] = {}
	(track_records[tid] as Dictionary)[lg] = top
	if not top.is_empty():
		session_best_times["%s_L%s" % [tid, lg]] = top[0]

	if made_leaderboard:
		save_records()

	return {
		"is_new_best": rank == 1,
		"made_top_10": made_leaderboard,
		"made_leaderboard": made_leaderboard,
		"rank": rank if made_leaderboard else -1,
		"prev_time": prev_best_time,
		"best": top[0] if not top.is_empty() else new_entry,
		"entry": new_entry,
	}


# ---------------------------------------------------------------------------
# Cached Part Loading & Compact Build Codes (e.g., "S-1320")
# ---------------------------------------------------------------------------
static func format_build_code(
	size_idx: int, hull_tier: int, engine_tier: int, rcs_tier: int, hms_tier: int
) -> String:
	var s := clampi(size_idx, 0, 2)
	var h := clampi(hull_tier, 1, 4)
	var e := clampi(engine_tier, 1, 4)
	var r := clampi(rcs_tier, 1, 4)
	var c := clampi(hms_tier, 0, 4)
	return "%s-%d%d%d%d" % [SIZE_CODE_LETTERS[s], h, e, r, c]


func _load_cached(path: String) -> Resource:
	if _part_cache.has(path):
		return _part_cache[path] as Resource
	var res := load(path)
	_part_cache[path] = res
	return res


func get_hull_part(size_idx: int, tier: int) -> HullPart:
	var s_key := SIZE_KEYS[clampi(size_idx, 0, 2)]
	var t := clampi(tier, 1, 4)
	return _load_cached("res://parts/hulls/%s/tier_%d/hull_%s_t%d_%s.tres" % [s_key, t, s_key, t, HULL_TIER_SLUGS[t - 1]]) as HullPart


func get_thruster_part(size_idx: int, tier: int) -> ThrusterPart:
	var s_key := SIZE_KEYS[clampi(size_idx, 0, 2)]
	var t := clampi(tier, 1, 4)
	return _load_cached("res://parts/thrusters/%s/tier_%d/thruster_%s_t%d_%s.tres" % [s_key, t, s_key, t, ENGINE_TIER_SLUGS[t - 1]]) as ThrusterPart


func get_rcs_part(size_idx: int, tier: int) -> RCSPart:
	var s_key := SIZE_KEYS[clampi(size_idx, 0, 2)]
	var t := clampi(tier, 1, 4)
	return _load_cached("res://parts/rcs/%s/tier_%d/rcs_%s_t%d_%s.tres" % [s_key, t, s_key, t, RCS_TIER_SLUGS[t - 1]]) as RCSPart


func get_hms_part(size_idx: int, tier: int) -> ShipPart:
	if tier <= 0:
		return null
	var s_key := SIZE_KEYS[clampi(size_idx, 0, 2)]
	var t := clampi(tier, 1, 4)
	return _load_cached("res://parts/hms/%s/tier_%d/hms_%s_t%d_%s.tres" % [s_key, t, s_key, t, HMS_TIER_SLUGS[t - 1]]) as ShipPart


# ---------------------------------------------------------------------------
# Forza-Style Performance Index (PI 100..999) & Global Stat Normalization
# ---------------------------------------------------------------------------
static func get_league_for_pi(pi: int) -> String:
	if pi >= 930:
		return "X"
	if pi >= 810:
		return "S"
	if pi >= 670:
		return "A"
	if pi >= 490:
		return "B"
	if pi >= 300:
		return "C"
	return "D"


static func get_league_color(league: String) -> Color:
	match league.to_upper():
		"D":
			return Color(0.30, 0.72, 0.98, 1.0) # Cyan-Blue
		"C":
			return Color(0.26, 0.88, 0.48, 1.0) # Emerald
		"B":
			return Color(0.98, 0.74, 0.16, 1.0) # Amber Gold
		"A":
			return Color(0.98, 0.36, 0.18, 1.0) # Vivid Orange-Red
		"S":
			return Color(0.78, 0.34, 1.00, 1.0) # Electric Violet
		"X":
			return Color(1.00, 0.94, 0.52, 1.0) # Radiant Hyper-Gold
	return Color(0.80, 0.90, 1.0, 1.0)


func _compute_raw_metrics(
	size_idx: int,
	hull_tier: int,
	engine_tier: int,
	rcs_tier: int,
	hms_tier: int,
	extra_attached_parts: Array = [],
	targeting_tier: int = 0
) -> Dictionary:
	var s := clampi(size_idx, 0, 2)
	var ht := clampi(hull_tier, 1, 4)
	var et := clampi(engine_tier, 1, 4)
	var rt := clampi(rcs_tier, 1, 4)
	var ct := clampi(hms_tier, 0, 4)
	var tt := clampi(targeting_tier, 0, 4)

	var hull := get_hull_part(s, ht)
	var thruster := get_thruster_part(s, et)
	var rcs := get_rcs_part(s, rt)
	var hms := get_hms_part(s, ct)
	var tc := get_targeting_part(tt)
	var aux := _load_cached("res://parts/aux/aux_avionics_basic.tres") as ShipPart

	if hull == null or thruster == null or rcs == null:
		return {}

	var hms_mass := hms.mass_kg if hms != null else 0.0
	var tc_mass := tc.mass_kg if tc != null else 0.0
	var aux_mass := aux.mass_kg if aux != null else 0.0
	var extra_mass := 0.0
	var extra_inertia := 0.0
	var r_i := XFRAME_INERTIA_RADIUS_M[s]
	for item in extra_attached_parts:
		var ap: ShipPart = null
		var offset_r := r_i
		if item is ShipPart:
			ap = item as ShipPart
		elif item is Dictionary and item.get("part", null) is ShipPart:
			ap = item["part"] as ShipPart
			var off_v: Variant = item.get("local_offset_m", null)
			if off_v is Vector2 and (off_v as Vector2).length_squared() > 0.0001:
				offset_r = (off_v as Vector2).length()
		if ap != null:
			var m_kg: float = float(ap.get_loaded_mass_kg()) if ap.has_method("get_loaded_mass_kg") else maxf(ap.mass_kg, 0.0)
			extra_mass += m_kg
			extra_inertia += m_kg * offset_r * offset_r

	var dry_mass := hull.mass_kg + thruster.mass_kg + rcs.mass_kg + hms_mass + tc_mass + aux_mass + extra_mass
	var fuel_cap := hull.fuel_capacity_kg
	var wet_mass := dry_mass + fuel_cap

	var base_wet := wet_mass - extra_mass
	var inertia_wet := base_wet * r_i * r_i + extra_inertia
	var max_thrust_n := thruster.get_max_thrust_newtons(REF_THRUSTER_MASS, REF_THRUST_N, SQUARE_CUBE_EXP)
	var rcs_nozzle_n := rcs.get_nozzle_thrust_newtons(REF_RCS_MASS, REF_RCS_NOZZLE_N, SQUARE_CUBE_EXP)
	var rcs_torque := 4.0 * rcs_nozzle_n * XFRAME_RCS_LEVER_M[s]

	var accel_wet_g := (max_thrust_n / maxf(wet_mass, 0.1)) / STANDARD_GRAVITY
	var accel_dry_g := (max_thrust_n / maxf(dry_mass, 0.1)) / STANDARD_GRAVITY
	var avg_accel_g := 0.5 * (accel_wet_g + accel_dry_g)
	var turn_wet := rcs_torque / maxf(inertia_wet, 0.01)
	var full_burn_rate := max_thrust_n / maxf(thruster.specific_impulse * STANDARD_GRAVITY, 0.01)
	var burn_time_s := fuel_cap / maxf(full_burn_rate, 0.001)

	var heat_cap_kj: float = float(hms.get("heat_capacity_kj")) if hms != null else 0.0
	var max_cool_kw: float = float(hms.get("max_radiative_cooling_kw")) if hms != null else 0.0
	var transfer_kw: float = float(hms.get("transfer_rate_kw")) if hms != null else 0.0
	var ob_kw := maxf(thruster.overburn_heat_kw, 1.0)

	# 4 physics-grounded raw curves:
	# - Accel & Turn both use log() (equal credit per doubling of G-load or turn rate;
	#   rewards big early flip-time & thrust gains while capturing high-end diminishing returns)
	# - Thermal measures Overburn cooling ratio + bus capacity relative to engine heat (0 when uncooled)
	# - Durability mirrors structural tier G-limit multiplier + heavy chassis stability
	var accel_curve := log(maxf(avg_accel_g, 0.01))
	var turn_curve := log(maxf(turn_wet, 0.01))
	var thermal_curve := 0.0
	if hms != null:
		var cool_ratio := max_cool_kw / ob_kw
		var cap_ratio := heat_cap_kj / (ob_kw * 3.5)
		var xfer_factor := clampf(transfer_kw / ob_kw, 0.25, 1.35)
		thermal_curve = pow(maxf(cool_ratio * 0.65 + cap_ratio * 0.35, 0.0) * xfer_factor, 0.72)

	var hull_str_mult := 1.0
	match ht:
		2:
			hull_str_mult = 1.25
		3:
			hull_str_mult = 1.50
		4:
			hull_str_mult = 1.80
	var durability_curve := hull_str_mult + XFRAME_CHASSIS_DURABILITY_BONUS[s]

	# Exact 180-deg flip time (matching PlayerShip brake_multiplier = 1.5) & uncooled engine melt time
	var flip_180_s := sqrt(2.0 * PI * (1.0 / maxf(turn_wet, 0.01) + 1.5 / maxf(turn_wet, 0.01)))
	var eng_cap_per_c := maxf(pow(maxf(thruster.mass_kg, 0.25), 2.0 / 3.0) * 0.056, 0.02)
	var engine_melt_time_s := ((600.0 - 20.0) * eng_cap_per_c) / ob_kw

	var ob_mult := maxf(thruster.overburn_thrust_multiplier, 1.0)
	var max_thrust_kn := max_thrust_n / 1000.0

	return {
		"size_idx": s,
		"hull_tier": ht,
		"engine_tier": et,
		"rcs_tier": rt,
		"hms_tier": ct,
		"hull_name": hull.part_name,
		"engine_name": thruster.part_name,
		"rcs_name": rcs.part_name,
		"hms_name": hms.part_name if hms != null else "None (Uncooled)",
		"build_code": format_build_code(s, ht, et, rt, ct),
		"dry_mass": dry_mass,
		"wet_mass": wet_mass,
		"fuel_cap": fuel_cap,
		"max_thrust_kn": max_thrust_kn,
		"overburn_thrust_kn": max_thrust_kn * ob_mult,
		"accel_wet_g": accel_wet_g,
		"accel_dry_g": accel_dry_g,
		"overburn_accel_wet_g": accel_wet_g * ob_mult,
		"overburn_accel_dry_g": accel_dry_g * ob_mult,
		"rcs_torque_nm": rcs_torque,
		"turn_wet_rad_s2": turn_wet,
		"flip_180_s": flip_180_s,
		"hull_strength_mult": hull_str_mult,
		"truss_shear_g": 11.0 * hull_str_mult,
		"truss_axial_g": 11.0 * 2.2 * hull_str_mult,
		"isp": thruster.specific_impulse,
		"burn_time_s": burn_time_s,
		"heat_cap_kj": heat_cap_kj,
		"max_cool_kw": max_cool_kw,
		"transfer_rate_kw": transfer_kw,
		"overburn_heat_kw": thruster.overburn_heat_kw,
		"engine_melt_time_s": engine_melt_time_s,
		"_accel_curve": accel_curve,
		"_turn_curve": turn_curve,
		"_thermal_curve": thermal_curve,
		"_durability_curve": durability_curve,
	}


func _ensure_global_bounds() -> void:
	if _bounds_ready:
		return
	var min_a := INF
	var max_a := -INF
	var min_t := INF
	var max_t := -INF
	var max_th := 0.001
	var min_d := INF
	var max_d := -INF
	var all_samples: Array[Dictionary] = []

	for s in range(3):
		for ht in range(1, 5):
			for et in range(1, 5):
				for rt in range(1, 5):
					for ct in range(0, 5):
						var m := _compute_raw_metrics(s, ht, et, rt, ct)
						if m.is_empty():
							continue
						all_samples.append(m)
						min_a = minf(min_a, float(m["_accel_curve"]))
						max_a = maxf(max_a, float(m["_accel_curve"]))
						min_t = minf(min_t, float(m["_turn_curve"]))
						max_t = maxf(max_t, float(m["_turn_curve"]))
						max_th = maxf(max_th, float(m["_thermal_curve"]))
						min_d = minf(min_d, float(m["_durability_curve"]))
						max_d = maxf(max_d, float(m["_durability_curve"]))

	var min_perf := INF
	var max_perf := -INF
	for m in all_samples:
		var na := clampf((float(m["_accel_curve"]) - min_a) / maxf(max_a - min_a, 1e-5), 0.0, 1.0)
		var nt := clampf((float(m["_turn_curve"]) - min_t) / maxf(max_t - min_t, 1e-5), 0.0, 1.0)
		var nth := clampf(float(m["_thermal_curve"]) / maxf(max_th, 1e-5), 0.0, 1.0)
		var perf := 0.50 * na + 0.36 * nt + 0.14 * nth
		min_perf = minf(min_perf, perf)
		max_perf = maxf(max_perf, perf)

	_global_bounds = {
		"min_a": min_a,
		"max_a": max_a,
		"min_t": min_t,
		"max_t": max_t,
		"max_th": max_th,
		"min_d": min_d,
		"max_d": max_d,
		"min_perf": min_perf,
		"max_perf": max_perf,
	}
	_bounds_ready = true


func compute_custom_ship_stats(
	weight_class: int,
	hull_tier: int,
	engine_tier: int,
	rcs_tier: int,
	hms_tier: int,
	extra_attached_parts: Array = [],
	targeting_tier: int = 0
) -> Dictionary:
	_ensure_global_bounds()
	var m := _compute_raw_metrics(weight_class, hull_tier, engine_tier, rcs_tier, hms_tier, extra_attached_parts, targeting_tier)
	if m.is_empty():
		return {}

	var min_a: float = _global_bounds["min_a"]
	var max_a: float = _global_bounds["max_a"]
	var min_t: float = _global_bounds["min_t"]
	var max_t: float = _global_bounds["max_t"]
	var max_th: float = _global_bounds["max_th"]
	var min_d: float = _global_bounds["min_d"]
	var max_d: float = _global_bounds["max_d"]
	var min_perf: float = _global_bounds["min_perf"]
	var max_perf: float = _global_bounds["max_perf"]

	var na := clampf((float(m["_accel_curve"]) - min_a) / maxf(max_a - min_a, 1e-5), 0.0, 1.0)
	var nt := clampf((float(m["_turn_curve"]) - min_t) / maxf(max_t - min_t, 1e-5), 0.0, 1.0)
	var nth := clampf(float(m["_thermal_curve"]) / maxf(max_th, 1e-5), 0.0, 1.0)
	var nd := clampf((float(m["_durability_curve"]) - min_d) / maxf(max_d - min_d, 1e-5), 0.0, 1.0)

	# Pure lap-speed Performance Index (100 .. 999)
	var perf_raw := 0.50 * na + 0.36 * nt + 0.14 * nth
	var perf_norm := clampf((perf_raw - min_perf) / maxf(max_perf - min_perf, 1e-5), 0.0, 1.0)
	var pi := int(round(lerpf(100.0, 999.0, perf_norm)))
	var league := get_league_for_pi(pi)

	# Give non-zero visual floor (~6%) on Accel/Turn/Durability so lowest build still reads cleanly;
	# Thermal stays strictly 0.0 when Coolant = None (Uncooled)!
	m["accel_bar"] = lerpf(0.06, 1.0, na)
	m["turn_bar"] = lerpf(0.06, 1.0, nt)
	m["thermal_bar"] = 0.0 if int(m["hms_tier"]) <= 0 else lerpf(0.08, 1.0, nth)
	m["durability_bar"] = lerpf(0.10, 1.0, nd)
	m["pi"] = pi
	m["league"] = league
	m["league_color"] = get_league_color(league)
	return m


func compute_ship_stats(weight_class: int, tech_tier: int) -> Dictionary:
	var t := clampi(tech_tier, 1, 4)
	return compute_custom_ship_stats(weight_class, t, t, t, t)


static func format_time(seconds: float) -> String:
	var clamped := maxf(seconds, 0.0)
	var mins := int(floor(clamped / 60.0))
	var secs := int(floor(fmod(clamped, 60.0)))
	var hundredths := int(floor(fmod(clamped * 100.0, 100.0)))
	return "%02d:%02d.%02d" % [mins, secs, hundredths]


static func format_time_ms(seconds: float) -> String:
	var total_ms := int(round(maxf(seconds, 0.0) * 1000.0))
	var mins := total_ms / 60000
	var rem_ms := total_ms % 60000
	var secs := rem_ms / 1000
	var ms := rem_ms % 1000
	return "%02d:%02d.%03d" % [mins, secs, ms]


static func format_split_delta(delta_seconds: float) -> String:
	var rounded_ms := int(round(delta_seconds * 1000.0))
	if rounded_ms == 0:
		return "0.000s"
	var sign_str := "+" if rounded_ms > 0 else "-"
	var abs_ms := absi(rounded_ms)
	return "%s%d.%03ds" % [sign_str, abs_ms / 1000, abs_ms % 1000]


static func get_split_delta_color(delta_seconds: float, full_saturation_s: float = 0.5) -> Color:
	# Continuous spectrum:
	#   0.000s  -> neutral grey
	#  -0.500s  -> 100% vivid green (ahead / faster)
	#  +0.500s  -> 100% vivid red (behind / slower)
	var grey := Color(0.76, 0.80, 0.84, 1.0)
	var full_green := Color(0.12, 1.00, 0.36, 1.0)
	var full_red := Color(1.00, 0.16, 0.16, 1.0)
	var span := maxf(full_saturation_s, 0.001)
	var t := clampf(absf(delta_seconds) / span, 0.0, 1.0)
	if delta_seconds < 0.0:
		return grey.lerp(full_green, t)
	elif delta_seconds > 0.0:
		return grey.lerp(full_red, t)
	return grey
