extends Control
class_name Crosshair

## Four-line crosshair with a center dot and a dark outline so it reads on any
## background. The lines open up briefly when you fire.

@export var weapon_path: NodePath
@export var color := Color(0.95, 0.98, 1.0, 0.95)
@export var outline := Color(0.0, 0.0, 0.0, 0.55)
@export var gap := 5.0
@export var length := 8.0
@export var thickness := 2.0
@export var kick_spread := 6.0

var _spread := 0.0


func _ready() -> void:
	set_anchors_preset(Control.PRESET_FULL_RECT)
	mouse_filter = Control.MOUSE_FILTER_IGNORE
	var weapon := get_node_or_null(weapon_path) as RaycastWeapon
	if weapon != null:
		weapon.shot_fired.connect(func(_shooter: String, _origin: Vector3, _direction: Vector3) -> void:
			_spread = kick_spread
			queue_redraw())


func _process(delta: float) -> void:
	if _spread > 0.05:
		_spread *= exp(-delta * 12.0)
		queue_redraw()
	elif _spread != 0.0:
		_spread = 0.0
		queue_redraw()


func _draw() -> void:
	var center := (size * 0.5).round()
	var inner := gap + _spread
	for direction in [Vector2.RIGHT, Vector2.LEFT, Vector2.DOWN, Vector2.UP]:
		var from: Vector2 = center + direction * inner
		var to: Vector2 = center + direction * (inner + length)
		draw_line(from - direction, to + direction, outline, thickness + 2.0)
		draw_line(from, to, color, thickness)
	draw_rect(Rect2(center - Vector2(2, 2), Vector2(4, 4)), outline)
	draw_rect(Rect2(center - Vector2(1, 1), Vector2(2, 2)), color)
