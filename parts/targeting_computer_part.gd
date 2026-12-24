class_name TargetingComputerPart
extends ShipPart

# ---------------------------------------------------------------------------
# Dedicated Avionics Targeting System (T1 - T4)
# Mounts in the ship's core avionics bay (real mass, zero CoM offset) and
# drives all turret-mounted weapons on the craft (used identically by both
# human PlayerShip and AI rivals!).
#
# Accuracy vs. Precision & Gimbal Slew model:
#   - `wander_radius_m` (Tracking Accuracy): shared error in the central
#     computer's firing solution (shown by the HUD aim pip).
#   - `bus_jitter_m` (Data Bus Precision): per-gun inconsistency in
#     transmitting that firing solution to each individual turret mount.
#   - `turret_turn_rate_rad_s` (Gimbal Swivel Speed): closed integrated
#     turret servo rotation speed owned by the Targeting System (T1 -> T4).
#   - Kinetic weapons independently own ballistic bullet grouping (`spread_deg`);
#     thermal lasers have zero spread and zero mount wobble.
# ---------------------------------------------------------------------------

## Effective acquisition & lock range in meters (pixels = lock_range_m * pixels_per_meter).
@export var lock_range_m: float = 160.0
## Shared central-computer tracking error radius (meters) around target center/module (Accuracy).
@export var wander_radius_m: float = 2.15
## Per-gun data-bus transmission inconsistency radius (meters) around the shared solution (Precision).
## High on T1 (scatter-shot across multi-gun ships), zero on T4 (identical uniform data to all guns).
@export var bus_jitter_m: float = 1.35
## Wandering frequency (Hz) of the tracking PID oscillation.
@export var wander_freq_hz: float = 1.2
## Ballistic velocity-lead prediction accuracy (0.0 = pure pursuit, 1.0 = exact quadratic lead).
@export_range(0.0, 1.0, 0.01) var lead_accuracy: float = 0.25
## Integrated turret gimbal swivel speed (rad/s) driven by this Targeting System.
@export var turret_turn_rate_rad_s: float = 16.0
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
