extends Node3D
class_name ViewModel

## The first-person gun: recoil kick on each shot, a little lag behind mouse
## movement (sway), and a walking bob. Purely visual; aim and damage come from
## the logic camera in PlayerController.

@export var body_path: NodePath = NodePath("../..")
@export var recoil_distance := 0.04
@export var recoil_pitch := 0.09
@export var camera_kick_pitch := 0.01
@export var sway_amount := 0.0009
@export var sway_limit := 0.035
@export var bob_amount := 0.012

@onready var body: CharacterBody3D = get_node_or_null(body_path)

var _rest_position := Vector3.ZERO
var _rest_rotation := Vector3.ZERO
var _recoil := 0.0
var _sway := Vector2.ZERO
var _bob_phase := 0.0
var _bob_weight := 0.0


func _ready() -> void:
	_rest_position = position
	_rest_rotation = rotation
	physics_interpolation_mode = Node.PHYSICS_INTERPOLATION_MODE_OFF


func kick() -> void:
	_recoil = minf(_recoil + 1.0, 1.6)


func add_sway(mouse_delta: Vector2) -> void:
	_sway += mouse_delta * sway_amount
	_sway = _sway.limit_length(sway_limit)


## Small upward camera kick that follows the gun's recoil (visual only).
func get_camera_kick() -> Vector3:
	return Vector3(_recoil * camera_kick_pitch, 0.0, 0.0)


func _process(delta: float) -> void:
	# Exponential decay that behaves the same at any frame rate.
	_recoil *= exp(-delta * 14.0)
	_sway = _sway.lerp(Vector2.ZERO, 1.0 - exp(-delta * 9.0))

	var speed := 0.0
	if body != null:
		speed = Vector2(body.velocity.x, body.velocity.z).length()
	var moving := clampf(speed / 7.0, 0.0, 1.0)
	_bob_weight = lerpf(_bob_weight, moving, 1.0 - exp(-delta * 8.0))
	_bob_phase = fmod(_bob_phase + delta * 11.0 * maxf(moving, 0.2), TAU)
	var bob := Vector3(cos(_bob_phase * 0.5) * bob_amount, -absf(sin(_bob_phase * 0.5)) * bob_amount, 0.0) * _bob_weight

	position = _rest_position + Vector3(-_sway.x, _sway.y, _recoil * recoil_distance) + bob
	rotation = _rest_rotation + Vector3(_recoil * recoil_pitch, -_sway.x * 1.5, _sway.x * 0.8)
