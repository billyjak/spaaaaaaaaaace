class_name HardpointSocket
extends Marker2D

# ---------------------------------------------------------------------------
# Inspector-Editable Per-Ship Hardpoint Socket (Godot 2D Editor friendly)
# Place as a child Marker2D named `Hardpoint*` on any hull .tscn scene.
# Drag, rotate, add, or delete sockets per ship with zero code changes!
# ---------------------------------------------------------------------------

## Maximum aiming arc in degrees from forward (0 = fixed dumbfire, 360 = full turret).
@export_range(0.0, 360.0, 5.0) var firing_arc_deg: float = 360.0
## True for improvised/Act 1 junkyard weld-on mounts (weaker G tolerance, fixed-biased).
@export var is_weld_on: bool = false
## Structural G-limit multiplier for parts mounted here (< 1.0 for fragile weld-on brackets).
@export_range(0.3, 2.0, 0.05) var structural_g_multiplier: float = 1.0
## Allowed part categories for this socket (e.g. "weapon", "ballast", "utility").
@export var allowed_categories: PackedStringArray = PackedStringArray(["weapon", "ballast", "utility"])
