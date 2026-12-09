extends Node3D
class_name ActorModel

## A character's look: flashes white when hit so hits read at a glance.
## Purely visual; it only listens to the actor's Health.

@export var health_path: NodePath = NodePath("../Health")
@export var flash_mesh_paths: Array[NodePath] = []
@export var flash_color := Color(1.0, 1.0, 1.0)
@export var flash_energy := 2.2

@onready var health: Health = get_node_or_null(health_path)

var _materials: Array[StandardMaterial3D] = []
var _tween: Tween


func _ready() -> void:
	for path in flash_mesh_paths:
		var mesh_instance := get_node_or_null(path) as MeshInstance3D
		if mesh_instance == null:
			continue
		var material := mesh_instance.get_active_material(0) as StandardMaterial3D
		if material == null:
			continue
		# Emission stays switched on (at zero) so flashing never changes the
		# shader, which would cost a compile mid-fight.
		material.emission_enabled = true
		material.emission = flash_color
		material.emission_energy_multiplier = 0.0
		_materials.append(material)
	if health != null:
		health.damaged.connect(_on_damaged)
		health.reset.connect(func(_current: int) -> void: _set_flash(0.0))


func _on_damaged(_amount: int, _source_id: String, _remaining_health: int) -> void:
	if _materials.is_empty() or not is_inside_tree():
		return
	if _tween != null:
		_tween.kill()
	_set_flash(flash_energy)
	_tween = create_tween()
	_tween.tween_method(_set_flash, flash_energy, 0.0, 0.18)


func _set_flash(energy: float) -> void:
	for material in _materials:
		material.emission_energy_multiplier = energy
