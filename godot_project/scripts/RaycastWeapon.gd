extends Node3D
class_name RaycastWeapon

## Simple hitscan weapon.
##
## This script does not spawn bullets. It casts one ray from an origin in a
## direction, applies damage to a hit Health component, and emits gameplay-log
## friendly signals that the Game node can log. The look of a shot (tracer,
## muzzle flash, impact, sound) lives in ShotEffects.

signal shot_fired(shooter_id: String, origin: Vector3, direction: Vector3)
signal hit_landed(shooter_id: String, target_name: String, damage: int, hit_position: Vector3)
signal shot_missed(shooter_id: String, hit_position: Vector3)

@export var owner_id := "unknown"
@export var damage := 25
@export var max_range := 40.0
@export var cooldown_seconds := 0.25
@export var muzzle_path: NodePath = NodePath("Muzzle")
@export var muzzle_flash_path: NodePath = NodePath("MuzzleFlash")
@export var tracer_color := Color(1.0, 0.9, 0.25, 1.0)
@export var tracer_lifetime_seconds := 0.06
## Play the shot sound as a 3D sound at the muzzle (the enemy's gun) instead
## of a flat 2D sound (your own gun).
@export var positional_sound := true

@onready var muzzle: Node3D = get_node_or_null(muzzle_path)
@onready var muzzle_flash: Node3D = get_node_or_null(muzzle_flash_path)

var effects: ShotEffects
var _cooldown_remaining := 0.0


func _ready() -> void:
	effects = ShotEffects.new()
	effects.name = "ShotEffects"
	effects.configure(tracer_color, tracer_lifetime_seconds, muzzle_flash, positional_sound)
	add_child(effects)


func _physics_process(delta: float) -> void:
	# Cooldowns are measured in simulation time, not wall-clock time.
	_cooldown_remaining = max(_cooldown_remaining - delta, 0.0)


func can_shoot() -> bool:
	return _cooldown_remaining <= 0.0


func get_cooldown_fraction() -> float:
	# Observation helper: 0 means ready, 1 means the whole cooldown remains.
	if cooldown_seconds <= 0.0:
		return 0.0
	return clamp(_cooldown_remaining / cooldown_seconds, 0.0, 1.0)


func reset_weapon() -> void:
	# Episode resets should not inherit a cooldown from the previous round.
	_cooldown_remaining = 0.0


func shoot(origin: Vector3, direction: Vector3, excluded_body: CollisionObject3D = null) -> bool:
	if not can_shoot():
		return false

	_cooldown_remaining = cooldown_seconds

	var normalized_direction := direction.normalized()
	shot_fired.emit(owner_id, origin, normalized_direction)

	var query := PhysicsRayQueryParameters3D.create(
		origin,
		origin + normalized_direction * max_range
	)

	# Do not let a character shoot itself.
	if excluded_body != null:
		query.exclude = [excluded_body.get_rid()]

	var result := get_world_3d().direct_space_state.intersect_ray(query)
	if result.is_empty():
		var end_position := origin + normalized_direction * max_range
		_show_shot_visual(end_position, Vector3.ZERO, false)
		shot_missed.emit(owner_id, end_position)
		return true

	var collider: Node = result.get("collider") as Node
	var hit_position: Vector3 = result.get("position", origin + normalized_direction * max_range)
	var hit_normal: Vector3 = result.get("normal", -normalized_direction)
	var health := _find_health(collider)
	_show_shot_visual(hit_position, hit_normal, health != null)

	if health != null:
		health.apply_damage(damage, owner_id)
		hit_landed.emit(owner_id, collider.name, damage, hit_position)
	else:
		shot_missed.emit(owner_id, hit_position)

	return true


func _show_shot_visual(end_position: Vector3, hit_normal: Vector3, hit_actor: bool) -> void:
	# Visual-only. Damage, gameplay logs, and RL rewards use the raycast above.
	if effects == null:
		return
	var start_position := muzzle.global_position if muzzle != null else global_position
	effects.play_shot(start_position, end_position, hit_normal, hit_actor)


func _find_health(node: Node) -> Health:
	# The current MVP stores Health as a direct child named "Health".
	# Walking up one level keeps the weapon tolerant of hitting a child collider.
	var cursor := node
	while cursor != null:
		var health := cursor.get_node_or_null("Health")
		if health is Health:
			return health
		cursor = cursor.get_parent()
	return null
