class_name WeaponPart
extends ShipPart

# ---------------------------------------------------------------------------
# Modular Weapon Part Resource (Kinetic Autocannon / Thermal Laser)
# Runs on real SI physics:
#   - Kinetic: real cartridge mass shedding, high-velocity swept projectiles,
#     exact Newtonian recoil impulse (J = m * v * gas_mult) & target momentum
#     transfer, per-module structural damage, and configurable tracer cadence.
#   - Thermal Laser: zero recoil / zero ammo mass, dumps waste heat directly
#     into the ship's shared HMS Main Heat Bus and delivers optical power
#     straight into the struck target module's external_heat_kw.
# ---------------------------------------------------------------------------

enum WeaponKind {
	KINETIC_AUTOCANNON = 0,
	THERMAL_LASER = 1,
}

enum MountStyle {
	FIXED = 0,
	TURRET = 1,
}

@export_group("Weapon Identity & Mount")
@export var weapon_kind: WeaponKind = WeaponKind.KINETIC_AUTOCANNON
@export var mount_style: MountStyle = MountStyle.FIXED
## Maximum aiming arc from forward in degrees (0 = Fixed Dumbfire, 360 = Full Turret).
## Turret swivel speed is owned by the installed Targeting System (manual fallback when none is equipped).
@export_range(0.0, 360.0, 5.0) var firing_arc_deg: float = 0.0

@export_group("Kinetic Ballistics")
@export var fire_rate_rpm: float = 480.0
## Muzzle velocity in m/s (e.g. 900 m/s for 12.7mm / .50 BMG -> 14,400 px/s).
@export var muzzle_velocity_m_s: float = 900.0
## Projectile bullet mass in kg (45 g = 0.045 kg for .50-cal).
@export var bullet_mass_kg: float = 0.045
## Complete round mass shed from ammo bin per shot (caseless/telescoped 65 g = 0.065 kg).
@export var cartridge_mass_kg: float = 0.065
## Muzzle gas ejecta multiplier on recoil impulse (~1.25 for real firearms).
@export var recoil_gas_multiplier: float = 1.25
@export var max_ammo: int = 500
## Tracer cadence (1 = every round is a visible tracer).
@export var tracer_interval: int = 1
## Per-hit structural damage dealt to the struck enemy module's HP.
@export var module_damage_per_hit: float = 22.0
## Kinetic bullet grouping precision (half-angle dispersion cone in degrees; tightens on higher-tier kinetic guns).
@export var spread_deg: float = 0.65
@export var tracer_color: Color = Color(1.0, 0.86, 0.34, 1.0)

@export_group("Thermal Laser")
## Optical power delivered into the struck target module's external_heat_kw (kW).
@export var beam_power_kw: float = 85.0
## Waste heat dumped into the firing ship's shared HMS (kW).
@export var waste_heat_kw: float = 12.0
## Maximum effective beam range in meters.
@export var max_range_m: float = 160.0
@export var beam_color: Color = Color(1.0, 0.28, 0.14, 1.0)


func get_loaded_mass_kg() -> float:
	if weapon_kind == WeaponKind.KINETIC_AUTOCANNON:
		return maxf(mass_kg, 0.0) + float(maxi(max_ammo, 0)) * maxf(cartridge_mass_kg, 0.0)
	return maxf(mass_kg, 0.0)


func get_ammo_mass_kg(ammo_count: int) -> float:
	if weapon_kind != WeaponKind.KINETIC_AUTOCANNON:
		return 0.0
	return float(maxi(ammo_count, 0)) * maxf(cartridge_mass_kg, 0.0)
