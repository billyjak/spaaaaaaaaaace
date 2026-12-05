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
const RECORDS_VERSION: int = 1
const MAX_LEADERBOARD_ENTRIES: int = 10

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
var launched_from_menu: bool = false
var skip_title_screen: bool = false
var show_telemetry: bool = false
var control_style: int = ControlStyle.POINT

# Ghost & Replay state
var ghost_enabled: bool = true
var watch_ghost_mode: bool = false
# Explicit ghost record chosen by user in Top-10 menu; if empty, auto-picks #1 PB for (track, league)
var selected_ghost_record: Dictionary = {}

# Persistent Top-10 Leaderboard (saved atomically to storage_root + "records.json"):
#   track_records[track_id][league] -> Array[Dictionary] (up to 10 entries sorted fastest-first)
var storage_root: String = "user://"
var track_records: Dictionary = {}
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
# Persistent Top-10 Per-Track Per-League Leaderboard & Compressed Ghost Storage
# ---------------------------------------------------------------------------
func _records_file_path() -> String:
	return storage_root.path_join("records.json")


func _ghosts_dir_path() -> String:
	return storage_root.path_join("ghosts")


func set_storage_root(new_root: String, reload: bool = true) -> void:
	storage_root = new_root
	if not storage_root.ends_with("/"):
		storage_root += "/"
	if reload:
		load_records()


func load_records() -> void:
	track_records.clear()
	session_best_times.clear()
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
	var recs: Variant = root_dict.get("records", {})
	if not (recs is Dictionary):
		return
	for track_id in (recs as Dictionary).keys():
		var leagues_raw: Variant = (recs as Dictionary)[track_id]
		if not (leagues_raw is Dictionary):
			continue
		var clean_leagues: Dictionary = {}
		for lg in (leagues_raw as Dictionary).keys():
			var list_raw: Variant = (leagues_raw as Dictionary)[lg]
			if not (list_raw is Array):
				continue
			var clean_list: Array[Dictionary] = []
			for item in (list_raw as Array):
				if item is Dictionary and item.has("time"):
					clean_list.append(item as Dictionary)
			clean_list.sort_custom(func(a: Dictionary, b: Dictionary) -> bool: return float(a["time"]) < float(b["time"]))
			if clean_list.size() > MAX_LEADERBOARD_ENTRIES:
				clean_list.resize(MAX_LEADERBOARD_ENTRIES)
			clean_leagues[String(lg).to_upper()] = clean_list
			if not clean_list.is_empty():
				session_best_times["%s_L%s" % [String(track_id), String(lg).to_upper()]] = clean_list[0]
		track_records[String(track_id)] = clean_leagues


func save_records() -> bool:
	var dir_err := DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path(storage_root))
	if dir_err != OK and dir_err != ERR_ALREADY_EXISTS:
		push_warning("SPAAAAAAAAAACE: could not create save dir %s (err=%d)" % [storage_root, dir_err])

	var payload := {
		"version": RECORDS_VERSION,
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


func get_active_ghost_record(track_type: int, seed_val: int, league: String) -> Dictionary:
	var tid := get_track_id(selected_track_index) if launched_from_menu else get_track_id_for_seed(track_type, seed_val)
	# Watch Ghost mode or explicit selection uses selected_ghost_record directly if matching
	if not selected_ghost_record.is_empty():
		var sel_tid := str(selected_ghost_record.get("track_id", tid))
		var sel_lg := str(selected_ghost_record.get("league", league)).to_upper()
		if watch_ghost_mode or (sel_tid == tid and sel_lg == league.to_upper()):
			return selected_ghost_record
	if not ghost_enabled:
		return {}
	# Default: race against #1 PB ghost for this (track, league)
	var top := get_top_records_for_track_id(tid, league)
	for rec in top:
		if not str(rec.get("ghost_file", "")).is_empty():
			return rec
	return {}


func record_run_time_for_league(
	track_type: int,
	seed_val: int,
	league: String,
	pi: int,
	weight_class: int,
	build_code: String,
	run_time: float,
	ghost_frames: Array = []
) -> Dictionary:
	var tid := get_track_id(selected_track_index) if launched_from_menu else get_track_id_for_seed(track_type, seed_val)
	var lg := league.to_upper()
	var top := get_top_records_for_track_id(tid, lg)
	var prev_best_time: float = float(top[0]["time"]) if not top.is_empty() else INF

	var stamp := Time.get_datetime_string_from_system(true)
	var uniq_id := "%s_%s_%d_%04d" % [tid, lg, Time.get_ticks_usec(), _rng.randi_range(0, 9999)]
	var cls_name := SIZE_SHORT_NAMES[clampi(weight_class, 0, 2)]
	var ghost_rel := ("ghosts/%s.bin" % uniq_id) if not ghost_frames.is_empty() else ""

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
		"updated_at": stamp,
	}

	top.append(new_entry)
	top.sort_custom(func(a: Dictionary, b: Dictionary) -> bool: return float(a["time"]) < float(b["time"]))

	var rank := -1
	for i in top.size():
		if str(top[i].get("id", "")) == uniq_id:
			rank = i + 1
			break

	var made_top_10 := rank > 0 and rank <= MAX_LEADERBOARD_ENTRIES
	if made_top_10 and not ghost_rel.is_empty():
		save_ghost_file(ghost_rel, {
			"version": RECORDS_VERSION,
			"track_id": tid,
			"track_type": track_type,
			"seed": seed_val,
			"league": lg,
			"pi": pi,
			"weight_class": clampi(weight_class, 0, 2),
			"ship_class": cls_name,
			"build_code": build_code,
			"time": run_time,
			"frames": ghost_frames,
		})

	# Prune entries past Top 10 and remove any orphaned ghost files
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

	if made_top_10:
		save_records()

	return {
		"is_new_best": rank == 1,
		"made_top_10": made_top_10,
		"rank": rank if made_top_10 else -1,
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
	size_idx: int, hull_tier: int, engine_tier: int, rcs_tier: int, hms_tier: int
) -> Dictionary:
	var s := clampi(size_idx, 0, 2)
	var ht := clampi(hull_tier, 1, 4)
	var et := clampi(engine_tier, 1, 4)
	var rt := clampi(rcs_tier, 1, 4)
	var ct := clampi(hms_tier, 0, 4)

	var hull := get_hull_part(s, ht)
	var thruster := get_thruster_part(s, et)
	var rcs := get_rcs_part(s, rt)
	var hms := get_hms_part(s, ct)
	var aux := _load_cached("res://parts/aux/aux_avionics_basic.tres") as ShipPart

	if hull == null or thruster == null or rcs == null:
		return {}

	var hms_mass := hms.mass_kg if hms != null else 0.0
	var aux_mass := aux.mass_kg if aux != null else 0.0
	var dry_mass := hull.mass_kg + thruster.mass_kg + rcs.mass_kg + hms_mass + aux_mass
	var fuel_cap := hull.fuel_capacity_kg
	var wet_mass := dry_mass + fuel_cap

	var r_i := XFRAME_INERTIA_RADIUS_M[s]
	var inertia_wet := wet_mass * r_i * r_i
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
	weight_class: int, hull_tier: int, engine_tier: int, rcs_tier: int, hms_tier: int
) -> Dictionary:
	_ensure_global_bounds()
	var m := _compute_raw_metrics(weight_class, hull_tier, engine_tier, rcs_tier, hms_tier)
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
