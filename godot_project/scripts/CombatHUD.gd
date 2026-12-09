extends CanvasLayer
class_name CombatHUD

## Health bars for both fighters, built in code. Each bar eases to its new value
## and leaves a pale "damage trail" that drains a moment later, so you can see
## how big a hit was. The player's bar pulses when health is low.

@export var player_health_path: NodePath
@export var enemy_health_path: NodePath
@export var bar_width := 280.0
@export var bar_height := 12.0

const PLAYER_COLOR := Color(0.25, 0.62, 1.0)
const ENEMY_COLOR := Color(1.0, 0.3, 0.24)
const LOW_HEALTH_COLOR := Color(1.0, 0.36, 0.3)
const TRAIL_COLOR := Color(1.0, 1.0, 1.0, 0.55)
const PANEL_BG := Color(0.05, 0.06, 0.075, 0.78)

@onready var player_health: Health = get_node(player_health_path)
@onready var enemy_health: Health = get_node(enemy_health_path)

var _bars := {}


func _ready() -> void:
	_bars["player"] = _build_bar("YOU", PLAYER_COLOR, false)
	_bars["enemy"] = _build_bar("ENEMY", ENEMY_COLOR, true)
	player_health.damaged.connect(func(_a: int, _s: String, _r: int) -> void: _refresh("player", player_health, false))
	player_health.reset.connect(func(_c: int) -> void: _refresh("player", player_health, true))
	enemy_health.damaged.connect(func(_a: int, _s: String, _r: int) -> void: _refresh("enemy", enemy_health, false))
	enemy_health.reset.connect(func(_c: int) -> void: _refresh("enemy", enemy_health, true))
	_refresh("player", player_health, true)
	_refresh("enemy", enemy_health, true)


func _process(_delta: float) -> void:
	var bar: Dictionary = _bars["player"]
	var fill: ColorRect = bar["fill"]
	if player_health.get_health_fraction() <= 0.35 and not player_health.is_dead:
		var pulse := 0.5 + 0.5 * sin(Time.get_ticks_msec() / 1000.0 * TAU * 2.0)
		fill.color = PLAYER_COLOR.lerp(LOW_HEALTH_COLOR, 0.55 + 0.45 * pulse)
	else:
		fill.color = PLAYER_COLOR


func _build_bar(title: String, color: Color, right_side: bool) -> Dictionary:
	var panel := PanelContainer.new()
	var style := StyleBoxFlat.new()
	style.bg_color = PANEL_BG
	style.set_corner_radius_all(8)
	style.content_margin_left = 14
	style.content_margin_right = 14
	style.content_margin_top = 8
	style.content_margin_bottom = 11
	style.border_width_bottom = 2
	style.border_color = Color(color, 0.7)
	panel.add_theme_stylebox_override("panel", style)
	panel.mouse_filter = Control.MOUSE_FILTER_IGNORE
	if right_side:
		panel.anchor_left = 1.0
		panel.anchor_right = 1.0
		panel.grow_horizontal = Control.GROW_DIRECTION_BEGIN
		panel.offset_left = -24.0
		panel.offset_right = -24.0
		panel.offset_top = 20.0
	else:
		panel.position = Vector2(24, 20)
	add_child(panel)

	var column := VBoxContainer.new()
	column.add_theme_constant_override("separation", 6)
	column.mouse_filter = Control.MOUSE_FILTER_IGNORE
	panel.add_child(column)

	var row := HBoxContainer.new()
	row.mouse_filter = Control.MOUSE_FILTER_IGNORE
	column.add_child(row)
	var name_label := _label(title, 13, Color(color.lightened(0.25)))
	var value_label := _label("100", 15, Color(0.95, 0.96, 0.98))
	value_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	value_label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	if right_side:
		name_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
		name_label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		value_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_LEFT
		value_label.size_flags_horizontal = Control.SIZE_FILL
		row.add_child(value_label)
		row.add_child(name_label)
	else:
		row.add_child(name_label)
		row.add_child(value_label)

	var track := ColorRect.new()
	track.color = Color(1, 1, 1, 0.08)
	track.custom_minimum_size = Vector2(bar_width, bar_height)
	track.mouse_filter = Control.MOUSE_FILTER_IGNORE
	column.add_child(track)
	var trail := ColorRect.new()
	trail.color = TRAIL_COLOR
	trail.size = Vector2(bar_width, bar_height)
	trail.mouse_filter = Control.MOUSE_FILTER_IGNORE
	track.add_child(trail)
	var fill := ColorRect.new()
	fill.color = color
	fill.size = Vector2(bar_width, bar_height)
	fill.mouse_filter = Control.MOUSE_FILTER_IGNORE
	track.add_child(fill)
	if right_side:
		# The enemy's bar drains toward the screen edge, mirroring yours.
		trail.position.x = 0.0
		fill.position.x = 0.0
	return {"panel": panel, "value": value_label, "fill": fill, "trail": trail, "right": right_side, "tween": null}


func _refresh(actor: String, health: Health, instant: bool) -> void:
	var bar: Dictionary = _bars[actor]
	var fraction := health.get_health_fraction()
	var width := bar_width * fraction
	(bar["value"] as Label).text = str(health.current_health)
	var fill: ColorRect = bar["fill"]
	var trail: ColorRect = bar["trail"]
	var right: bool = bar["right"]
	var fill_x := bar_width - width if right else 0.0
	if bar["tween"] != null:
		(bar["tween"] as Tween).kill()
	if instant:
		fill.size.x = width
		fill.position.x = fill_x
		trail.size.x = width
		trail.position.x = fill_x
		return
	var tween := create_tween().set_parallel(true)
	tween.tween_property(fill, "size:x", width, 0.12).set_trans(Tween.TRANS_QUAD).set_ease(Tween.EASE_OUT)
	tween.tween_property(fill, "position:x", fill_x, 0.12).set_trans(Tween.TRANS_QUAD).set_ease(Tween.EASE_OUT)
	tween.tween_property(trail, "size:x", width, 0.35).set_delay(0.35).set_trans(Tween.TRANS_QUAD).set_ease(Tween.EASE_IN_OUT)
	tween.tween_property(trail, "position:x", fill_x, 0.35).set_delay(0.35).set_trans(Tween.TRANS_QUAD).set_ease(Tween.EASE_IN_OUT)
	bar["tween"] = tween


func _label(text: String, size: int, color: Color) -> Label:
	var label := Label.new()
	label.text = text
	label.add_theme_font_size_override("font_size", size)
	label.add_theme_color_override("font_color", color)
	label.add_theme_color_override("font_outline_color", Color(0, 0, 0, 0.6))
	label.add_theme_constant_override("outline_size", 3)
	label.mouse_filter = Control.MOUSE_FILTER_IGNORE
	return label
