extends Node3D
class_name ShotEffects

## Everything a shot looks and sounds like: tracer beam, muzzle flash, impact
## flash, sparks, and the gunshot sound.
##
## Every node and material here is created once and reused. The old weapon
## built a new mesh and a new material for every tracer, and in the browser
## each of those made the graphics driver stall for about 100 ms: the "skipping"
## seen whenever anyone fired. warm_up() also draws each effect once while the
## menu is up, so the first real shot doesn't compile shaders mid-fight.

const TRACER_POOL_SIZE := 4
const IMPACT_POOL_SIZE := 3
const IMPACT_LIFETIME := 0.16
const TRACER_WIDTH := 0.035
const FLASH_LIFETIME := 0.05

static var _materials := {}
static var _box_mesh: BoxMesh
static var _sphere_mesh: SphereMesh
static var _spark_mesh: BoxMesh

var _color := Color.WHITE
var _tracer_lifetime := 0.06
var _muzzle_flash: Node3D
var _positional_sound := true

var _tracers: Array[MeshInstance3D] = []
var _tracer_age: Array[float] = []
var _tracer_length: Array[float] = []
var _next_tracer := 0
var _impacts: Array[MeshInstance3D] = []
var _impact_age: Array[float] = []
var _impact_size: Array[float] = []
var _next_impact := 0
var _sparks: CPUParticles3D
var _flash_age := INF
var _flash_base_scale := Vector3.ONE
var _sound: Node


func configure(color: Color, tracer_lifetime: float, muzzle_flash: Node3D, positional_sound: bool) -> void:
	_color = color
	_tracer_lifetime = maxf(tracer_lifetime, 0.04)
	_muzzle_flash = muzzle_flash
	_positional_sound = positional_sound


func _ready() -> void:
	top_level = true
	# Effects finish fading even while the actors are paused or in the menu.
	process_mode = Node.PROCESS_MODE_ALWAYS
	physics_interpolation_mode = Node.PHYSICS_INTERPOLATION_MODE_OFF
	_ensure_shared_meshes()
	var tracer_material := _unshaded_material(_hdr(_color.lightened(0.3), 2.6))
	for i in TRACER_POOL_SIZE:
		var tracer := _make_instance(_box_mesh, tracer_material)
		_tracers.append(tracer)
		_tracer_age.append(INF)
		_tracer_length.append(1.0)
	var impact_material := _unshaded_material(_hdr(_color.lightened(0.5), 2.2))
	for i in IMPACT_POOL_SIZE:
		_impacts.append(_make_instance(_sphere_mesh, impact_material))
		_impact_age.append(INF)
		_impact_size.append(0.2)
	_sparks = _make_sparks()
	add_child(_sparks)
	if _muzzle_flash != null:
		_flash_base_scale = _muzzle_flash.scale
		_muzzle_flash.visible = false
	_sound = _make_sound_player()
	add_child(_sound)


func play_shot(start: Vector3, end: Vector3, hit_normal: Vector3, hit_actor: bool) -> void:
	if not is_inside_tree():
		return
	_start_tracer(start, end)
	_flash_age = 0.0
	if _muzzle_flash != null:
		_muzzle_flash.visible = true
		_muzzle_flash.rotation.z = randf() * TAU
		_muzzle_flash.scale = _flash_base_scale * randf_range(0.85, 1.25)
	if hit_normal != Vector3.ZERO:
		_start_impact(end, 0.32 if hit_actor else 0.2)
		_sparks.global_position = end + hit_normal * 0.04
		_sparks.direction = hit_normal
		_sparks.restart()
	if _sound != null and not DisplayServer.get_name() == "headless":
		if _sound is AudioStreamPlayer3D:
			(_sound as AudioStreamPlayer3D).global_position = start
		_sound.pitch_scale = randf_range(0.92, 1.08)
		_sound.play()


## Draws each effect once in front of the camera so its shaders compile now,
## behind the start menu, instead of during the first firefight.
func warm_up(camera: Camera3D) -> void:
	if camera == null:
		return
	var origin := camera.global_position - camera.global_basis.z * 2.0
	var side := camera.global_basis.x * 0.3
	_start_tracer(origin - side, origin + side)
	_start_impact(origin, 0.05)
	_sparks.global_position = origin
	_sparks.restart()
	if _muzzle_flash != null:
		_flash_age = 0.0
		_muzzle_flash.visible = true


func _process(delta: float) -> void:
	for i in _tracers.size():
		if _tracer_age[i] == INF:
			continue
		_tracer_age[i] += delta
		var t := _tracer_age[i] / _tracer_lifetime
		if t >= 1.0:
			_tracers[i].visible = false
			_tracer_age[i] = INF
			continue
		var width := TRACER_WIDTH * (1.0 - t)
		var basis := _tracers[i].global_basis.orthonormalized()
		_tracers[i].global_basis = basis.scaled_local(Vector3(width, width, _tracer_length[i]))
	for i in _impacts.size():
		if _impact_age[i] == INF:
			continue
		_impact_age[i] += delta
		var t := _impact_age[i] / IMPACT_LIFETIME
		if t >= 1.0:
			_impacts[i].visible = false
			_impact_age[i] = INF
			continue
		# Pops out fast, then shrinks away.
		var size := _impact_size[i] * (sin(minf(t * 3.0, 1.0) * PI * 0.5)) * (1.0 - t)
		_impacts[i].scale = Vector3.ONE * maxf(size, 0.001)
	if _flash_age != INF:
		_flash_age += delta
		if _flash_age >= FLASH_LIFETIME:
			_flash_age = INF
			if _muzzle_flash != null:
				_muzzle_flash.visible = false


func _start_tracer(start: Vector3, end: Vector3) -> void:
	var length := start.distance_to(end)
	if length < 0.05:
		return
	var tracer := _tracers[_next_tracer]
	_tracer_age[_next_tracer] = 0.0
	_tracer_length[_next_tracer] = length
	_next_tracer = (_next_tracer + 1) % _tracers.size()
	var forward := (end - start) / length
	var up := Vector3.UP if absf(forward.dot(Vector3.UP)) < 0.98 else Vector3.RIGHT
	var basis := Basis.looking_at(forward, up)
	tracer.global_transform = Transform3D(basis.scaled_local(Vector3(TRACER_WIDTH, TRACER_WIDTH, length)), (start + end) * 0.5)
	tracer.visible = true


func _start_impact(position_: Vector3, size: float) -> void:
	var impact := _impacts[_next_impact]
	_impact_age[_next_impact] = 0.0
	_impact_size[_next_impact] = size
	_next_impact = (_next_impact + 1) % _impacts.size()
	impact.global_position = position_
	impact.scale = Vector3.ONE * 0.001
	impact.visible = true


func _make_instance(mesh: Mesh, material: Material) -> MeshInstance3D:
	var instance := MeshInstance3D.new()
	instance.mesh = mesh
	instance.material_override = material
	instance.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	instance.top_level = true
	instance.physics_interpolation_mode = Node.PHYSICS_INTERPOLATION_MODE_OFF
	instance.visible = false
	add_child(instance)
	return instance


func _make_sparks() -> CPUParticles3D:
	var sparks := CPUParticles3D.new()
	sparks.emitting = false
	sparks.one_shot = true
	sparks.amount = 10
	sparks.lifetime = 0.3
	sparks.explosiveness = 1.0
	sparks.local_coords = false
	sparks.mesh = _spark_mesh
	sparks.material_override = _unshaded_material(_hdr(_color.lightened(0.5), 2.4))
	sparks.direction = Vector3.UP
	sparks.spread = 55.0
	sparks.initial_velocity_min = 2.5
	sparks.initial_velocity_max = 6.0
	sparks.gravity = Vector3(0, -14, 0)
	sparks.scale_amount_min = 0.6
	sparks.scale_amount_max = 1.2
	var fade := Curve.new()
	fade.add_point(Vector2(0, 1))
	fade.add_point(Vector2(1, 0))
	sparks.scale_amount_curve = fade
	sparks.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	sparks.top_level = true
	sparks.physics_interpolation_mode = Node.PHYSICS_INTERPOLATION_MODE_OFF
	return sparks


func _make_sound_player() -> Node:
	var stream := Sfx.gunshot()
	if _positional_sound:
		var player3d := AudioStreamPlayer3D.new()
		player3d.stream = stream
		player3d.volume_db = -4.0
		player3d.unit_size = 6.0
		player3d.max_polyphony = 3
		return player3d
	var player := AudioStreamPlayer.new()
	player.stream = stream
	player.volume_db = -9.0
	player.max_polyphony = 3
	return player


static func _ensure_shared_meshes() -> void:
	if _box_mesh != null:
		return
	_box_mesh = BoxMesh.new()
	_box_mesh.size = Vector3.ONE
	_sphere_mesh = SphereMesh.new()
	_sphere_mesh.radius = 0.5
	_sphere_mesh.height = 1.0
	_sphere_mesh.radial_segments = 12
	_sphere_mesh.rings = 6
	_spark_mesh = BoxMesh.new()
	_spark_mesh.size = Vector3(0.025, 0.025, 0.09)


static func _unshaded_material(color: Color) -> StandardMaterial3D:
	var key := str(color)
	if _materials.has(key):
		return _materials[key]
	var material := StandardMaterial3D.new()
	material.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	material.albedo_color = color
	material.disable_receive_shadows = true
	_materials[key] = material
	return material


## Brighter than white, so the glow pass picks it up.
static func _hdr(color: Color, intensity: float) -> Color:
	return Color(color.r * intensity, color.g * intensity, color.b * intensity, 1.0)
