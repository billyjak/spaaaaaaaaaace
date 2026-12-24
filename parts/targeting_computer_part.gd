class_name TargetingComputerPart
extends ShipPart

# ---------------------------------------------------------------------------
# Dedicated Avionics Targeting Computer (T1 - T4)
# Mounts in the ship's core avionics bay (real mass, zero CoM offset) and
# drives all turret-mounted weapons on the craft (used identically by both
# human PlayerShip and AI rivals!).
# ---------------------------------------------------------------------------

## Effective acquisition & lock range in meters (pixels = lock_range_m * pixels_per_meter).
@export var lock_range_m: float = 160.0
## Smooth lateral aim wander radius (meters) around target center/module.
## Higher tiers shrink this toward 0.0 m (T1 ~35% hit -> T2 ~75% -> T3 ~95% -> T4 ~100%).
@export var wander_radius_m: float = 3.0
## Wandering frequency (Hz) of the tracking PID oscillation.
@export var wander_freq_hz: float = 1.2
## Ballistic velocity-lead prediction accuracy (0.0 = pure pursuit, 1.0 = exact quadratic lead).
@export_range(0.0, 1.0, 0.01) var lead_accuracy: float = 0.25
## Multiplier on turret slew responsiveness when computer-driven.
@export var slew_multiplier: float = 1.0
## Auto-fire alignment tolerance (degrees) — turret auto-fires when within this cone of aim point.
@export var auto_fire_cone_deg: float = 4.5
## Whether this tier performs weapon-aware sub-module targeting:
##   Kinetic: Transmitter > MainEngine > FuelTank > Hardpoint > Trusses
##   Thermal: Transmitter > FuelTank > Hardpoint > Trusses > MainEngine (avoids 600°C engine!)
@export var smart_submodule_targeting: bool = false
## Nominal hit-rate label shown in Garage UI.
@export var accuracy_label: String = "~35% Hit"
## Reticle accent color for diegetic lock indicator.
@export var reticle_color: Color = Color(1.0, 0.78, 0.30, 0.92)
