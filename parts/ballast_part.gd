class_name BallastPart
extends ShipPart

## True if this ballast block is intended purely as a passive CoM counterweight
## (no active heat generation, high structural robustness).
@export var is_counterweight: bool = true
