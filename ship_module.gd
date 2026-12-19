class_name ShipModule
extends Node2D

## Role determines which installed part / resource mass lives on this module:
## - STRUCTURE / TRANSMITTER: receives a weighted slice of installed_hull.mass_kg
## - FUEL_TANK: receives its weighted slice of installed_hull.mass_kg PLUS live fuel_mass
## - MAIN_ENGINE: carries installed_thruster.mass_kg (hull_mass_weight typically 0)
## - HARDPOINT_MOUNT: carries an arbitrarily attached ShipPart's mass_kg at its socket
enum ModuleRole {
	STRUCTURE = 0,
	FUEL_TANK = 1,
	MAIN_ENGINE = 2,
	TRANSMITTER = 3,
	HARDPOINT_MOUNT = 4,
}

@export var role: ModuleRole = ModuleRole.STRUCTURE
## Explicit component mass (kg) used when role == HARDPOINT_MOUNT (set dynamically from ShipPart.mass_kg).
@export var attached_part_mass_kg: float = 0.0
## Name of the hull hardpoint socket this module is mounted on (empty for baked-in core modules).
@export var mounted_socket_name: String = ""
## Relative weight used to distribute installed_hull.mass_kg across structural modules.
## For example, weights summing to 100 read directly as percentages of hull dry mass.
@export_range(0.0, 100.0, 0.5) var hull_mass_weight: float = 10.0
## Baseline Tier 1 structural impact limit (in G at a 50 ms crush pulse) before this
## module shears off or ruptures. Higher hull tech tiers automatically scale this upward.
@export_range(1.0, 500.0, 1.0) var shear_g_limit: float = 11.0
## Multiplier applied to shear_g_limit when impact force pushes straight along the
## module's axial centerline into the hub (compression) vs perpendicular (90 deg shear).
@export_range(1.0, 5.0, 0.1) var axial_strength_multiplier: float = 2.2
## Baseline Tier 1 pure straight-line tensile G-limit under sustained centrifugal spin
## (much higher than sideways tip-hit bending shear because there is no bending lever arm).
@export_range(10.0, 2000.0, 5.0) var tensile_g_limit: float = 200.0

@export_group("Thermal Properties")
## Normal cool operating temperature (C) when the HMS keeps up with incoming heat.
@export var baseline_temp_c: float = 20.0
## Thermal failure temperature (C): Transmitter ~100 C, FuelTank ~220 C, Truss ~400 C, MainEngine ~600 C.
@export_range(50.0, 2000.0, 5.0) var max_temp_c: float = 400.0
## Effective thin-wall specific heat factor used with m^(2/3) surface scaling (kJ / (kg^(2/3) * C)).
@export_range(0.01, 2.0, 0.005) var specific_heat_kj_per_kg_c: float = 0.045
## Continuous baseline heat (kW) generated naturally by this module (e.g. 0.2 kW avionics idle).
@export_range(0.0, 50.0, 0.1) var natural_idle_heat_kw: float = 0.0
## Fraction of the ship's HMS transfer_rate_kw plumbed to this module (1.0 Engine, 0.50 Tank/Truss, 0.35 Transmitter).
@export_range(0.0, 1.0, 0.05) var hms_tap_fraction: float = 0.50
