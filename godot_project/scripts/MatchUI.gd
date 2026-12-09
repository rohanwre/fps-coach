extends CanvasLayer
class_name MatchUI

## Menu, match HUD, live coaching callouts, pause screen, and the post-match
## coaching report. Built in code so the scene file stays small.

signal start_requested(difficulty: String)
signal demo_requested(difficulty: String)
signal resume_requested
signal restart_requested
signal menu_requested
signal download_log_requested
signal sensitivity_changed(scale: float)

const ACCENT := Color(0.35, 0.85, 1.0)
const PANEL_BG := Color(0.07, 0.08, 0.1, 0.94)
const MUTED := Color(0.68, 0.71, 0.76)
const PRIORITY_COLORS := {
	"high": Color(1.0, 0.42, 0.36),
	"medium": Color(1.0, 0.75, 0.3),
	"low": Color(0.5, 0.85, 0.55),
}
const DIFFICULTIES := [
	["adaptive", "Adaptive (recommended)"],
	["easy", "Easy"],
	["medium", "Medium"],
	["hard", "Hard"],
]
const TIP_TITLES := {
	"take_cover": "TAKE COVER",
	"retreat": "RETREAT",
	"push": "PUSH",
}

var _menu: Control
var _pause: Control
var _report: Control
var _hud: Control
var _difficulty: OptionButton
var _score_label: Label
var _round_label: Label
var _tip_panel: PanelContainer
var _tip_title: Label
var _tip_text: Label
var _banner: Label
var _report_body: VBoxContainer
var _tip_tween: Tween
var _banner_tween: Tween
var _demo_bar: HBoxContainer
var _tip_decision := ""
var _hit_marker: Control
var _hit_marker_tween: Tween
var _damage_flash: ColorRect
var _damage_flash_tween: Tween
var _sensitivity := 1.0
var _sensitivity_sliders: Array[HSlider] = []
var _sensitivity_labels: Array[Label] = []
var _sfx_hit: AudioStreamPlayer
var _sfx_kill: AudioStreamPlayer
var _sfx_hurt: AudioStreamPlayer

const SETTINGS_PATH := "user://settings.cfg"


func _ready() -> void:
	# Above CombatHUD (layer 120) so menus dim the health bars too.
	layer = 130
	process_mode = Node.PROCESS_MODE_ALWAYS
	_load_settings()
	_sfx_hit = _sound(Sfx.hit_tick(), -8.0)
	_sfx_kill = _sound(Sfx.kill_chime(), -6.0)
	_sfx_hurt = _sound(Sfx.hurt(), -4.0)
	_build_hud()
	_build_menu()
	_build_pause()
	_report = _overlay()
	hide_all()


# --- Public API used by Game.gd ----------------------------------------------

func hide_all() -> void:
	_menu.visible = false
	_pause.visible = false
	_report.visible = false
	_hud.visible = false


func show_menu() -> void:
	hide_all()
	_menu.visible = true


func show_hud(demo := false) -> void:
	hide_all()
	_hud.visible = true
	_demo_bar.visible = demo


func show_pause() -> void:
	hide_all()
	_hud.visible = true
	_pause.visible = true


func set_score(player_wins: int, enemy_wins: int, rounds_to_win: int) -> void:
	_score_label.text = "YOU  %d   :   %d  ENEMY" % [player_wins, enemy_wins]
	_score_label.tooltip_text = "First to %d" % rounds_to_win


func set_round_info(round_index: int, enemy_profile: String, adaptive: bool, seconds_left: float) -> void:
	var enemy_text := enemy_profile.capitalize()
	if adaptive:
		enemy_text += " (adaptive)"
	_round_label.text = "Round %d   ·   Enemy: %s   ·   %ds" % [round_index, enemy_text, ceili(seconds_left)]


func show_live_tip(decision: String, message: String, hold_seconds := 5.0) -> void:
	# Repeating the call that is already on screen only extends it, so the panel
	# doesn't blink out and fade back in.
	var already_showing := _tip_panel.visible and _tip_decision == decision
	_tip_decision = decision
	_tip_title.text = "COACH  ·  %s" % TIP_TITLES.get(decision, decision.to_upper())
	_tip_text.text = message
	if _tip_tween != null:
		_tip_tween.kill()
	_tip_panel.visible = true
	_tip_tween = create_tween()
	if already_showing:
		_tip_panel.modulate.a = 1.0
	else:
		_tip_panel.modulate.a = 0.0
		_tip_tween.tween_property(_tip_panel, "modulate:a", 1.0, 0.15)
	_tip_tween.tween_interval(hold_seconds)
	_tip_tween.tween_property(_tip_panel, "modulate:a", 0.0, 0.5)
	_tip_tween.tween_callback(_clear_tip_state)


func clear_live_tip() -> void:
	if _tip_tween != null:
		_tip_tween.kill()
	_clear_tip_state()


func _clear_tip_state() -> void:
	_tip_panel.visible = false
	_tip_decision = ""


func get_sensitivity() -> float:
	return _sensitivity


func show_hit_marker(kill: bool) -> void:
	(_sfx_kill if kill else _sfx_hit).play()
	_hit_marker.modulate = Color(1.0, 0.3, 0.25) if kill else Color.WHITE
	_hit_marker.scale = Vector2.ONE * (1.35 if kill else 1.0)
	_hit_marker.visible = true
	if _hit_marker_tween != null:
		_hit_marker_tween.kill()
	_hit_marker_tween = create_tween()
	_hit_marker_tween.tween_interval(0.12 if not kill else 0.35)
	_hit_marker_tween.tween_property(_hit_marker, "modulate:a", 0.0, 0.15)
	_hit_marker_tween.tween_callback(func(): _hit_marker.visible = false)


func show_damage_flash() -> void:
	_sfx_hurt.play()
	if _damage_flash_tween != null:
		_damage_flash_tween.kill()
	_damage_flash.visible = true
	_damage_flash.color.a = 0.2
	_damage_flash_tween = create_tween()
	_damage_flash_tween.tween_property(_damage_flash, "color:a", 0.0, 0.45)
	_damage_flash_tween.tween_callback(func(): _damage_flash.visible = false)


func show_round_result(text: String, color: Color) -> void:
	# The live tip stays up through the banner so it can still be read; Game.gd
	# clears it when the next round starts.
	_banner.text = text
	_banner.add_theme_color_override("font_color", color)
	if _banner_tween != null:
		_banner_tween.kill()
	_banner.modulate.a = 1.0
	_banner.visible = true
	_banner_tween = create_tween()
	_banner_tween.tween_interval(1.8)
	_banner_tween.tween_property(_banner, "modulate:a", 0.0, 0.3)
	_banner_tween.tween_callback(func(): _banner.visible = false)


func show_report(stats: Dictionary, report: Dictionary, is_web: bool, log_path: String) -> void:
	hide_all()
	for child in _report.get_children():
		child.queue_free()
	_report.add_child(_dim())

	var center := CenterContainer.new()
	center.set_anchors_preset(Control.PRESET_FULL_RECT)
	_report.add_child(center)
	var panel := _panel(Vector2(860, 0))
	center.add_child(panel)
	var scroll := ScrollContainer.new()
	scroll.custom_minimum_size = Vector2(820, 560)
	scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	panel.add_child(scroll)
	_report_body = VBoxContainer.new()
	_report_body.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_report_body.add_theme_constant_override("separation", 14)
	scroll.add_child(_report_body)

	var player_wins := int(stats["player_round_wins"])
	var enemy_wins := int(stats["enemy_round_wins"])
	var title := _label("VICTORY", 40, ACCENT)
	if player_wins < enemy_wins:
		title = _label("DEFEAT", 40, PRIORITY_COLORS["high"])
	elif player_wins == enemy_wins:
		title = _label("DRAW", 40, Color.WHITE)
	_report_body.add_child(title)
	_report_body.add_child(_label("Final score %d : %d   ·   Coaching report" % [stats["player_round_wins"], stats["enemy_round_wins"]], 18, MUTED))

	var grid := GridContainer.new()
	grid.columns = 4
	grid.add_theme_constant_override("h_separation", 10)
	grid.add_theme_constant_override("v_separation", 10)
	grid.add_child(_stat_tile("Accuracy", "%d%%" % roundi(float(stats["hit_rate"]) * 100.0), "%d / %d shots" % [stats["hits"], stats["shots"]]))
	grid.add_child(_stat_tile("Rounds won", "%d%%" % roundi(float(stats["win_rate"]) * 100.0), "%d rounds played" % stats["rounds_played"]))
	grid.add_child(_stat_tile("Damage", "%+d" % int(stats["damage_differential"]), "%d dealt / %d taken" % [stats["damage_dealt"], stats["damage_taken"]]))
	grid.add_child(_stat_tile("Avg round", "%.1fs" % float(stats["survival_time_sec"]), "enemy accuracy %d%%" % roundi(float(stats["enemy_hit_rate"]) * 100.0)))
	_report_body.add_child(grid)

	_report_body.add_child(_section_title("COACH SUMMARY"))
	_report_body.add_child(_wrapped(str(report["summary"]), 17, Color.WHITE))

	_report_body.add_child(_section_title("ACTION ITEMS"))
	for item in report["action_items"]:
		_report_body.add_child(_action_item(item))

	var path: Array = stats.get("difficulty_path", [])
	if str(stats.get("enemy_profile", "")) == "adaptive" and not path.is_empty():
		_report_body.add_child(_section_title("HOW THE ENEMY ADAPTED"))
		var compact: Array[String] = []
		for profile in path:
			if compact.is_empty() or compact[compact.size() - 1] != str(profile).capitalize():
				compact.append(str(profile).capitalize())
		_report_body.add_child(_wrapped("Difficulty by round: %s" % "  >  ".join(compact), 16, MUTED))

	var buttons := HBoxContainer.new()
	buttons.add_theme_constant_override("separation", 12)
	buttons.add_child(_button("Play again", func(): restart_requested.emit(), true))
	buttons.add_child(_button("Main menu", func(): menu_requested.emit()))
	buttons.add_child(_button("Download gameplay log" if is_web else "Open log folder", func(): download_log_requested.emit()))
	_report_body.add_child(buttons)
	var log_hint := "The log is JSONL: run it through coaching/run_session_coach.py for the full Python analysis."
	if not is_web:
		log_hint += "\n" + ProjectSettings.globalize_path(log_path)
	_report_body.add_child(_wrapped(log_hint, 13, MUTED))
	_report.visible = true


# --- Builders ------------------------------------------------------------------

func _build_hud() -> void:
	_hud = Control.new()
	_hud.set_anchors_preset(Control.PRESET_FULL_RECT)
	_hud.mouse_filter = Control.MOUSE_FILTER_IGNORE
	add_child(_hud)

	var top_panel := _panel(Vector2(440, 0), Color(0.05, 0.06, 0.075, 0.62), Color(1, 1, 1, 0.06))
	(top_panel.get_theme_stylebox("panel") as StyleBoxFlat).set_content_margin_all(8)
	top_panel.set_anchors_preset(Control.PRESET_CENTER_TOP)
	top_panel.grow_horizontal = Control.GROW_DIRECTION_BOTH
	top_panel.offset_left = -220
	top_panel.offset_right = 220
	top_panel.offset_top = 16
	top_panel.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_hud.add_child(top_panel)
	var top := VBoxContainer.new()
	top.add_theme_constant_override("separation", 0)
	top.mouse_filter = Control.MOUSE_FILTER_IGNORE
	top_panel.add_child(top)
	_score_label = _label("YOU  0   :   0  ENEMY", 26, Color.WHITE)
	_score_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_score_label.add_theme_constant_override("outline_size", 6)
	_score_label.add_theme_color_override("font_outline_color", Color(0, 0, 0, 0.8))
	top.add_child(_score_label)
	_round_label = _label("", 15, Color(0.85, 0.87, 0.9))
	_round_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_round_label.add_theme_constant_override("outline_size", 4)
	_round_label.add_theme_color_override("font_outline_color", Color(0, 0, 0, 0.8))
	top.add_child(_round_label)

	_damage_flash = ColorRect.new()
	_damage_flash.set_anchors_preset(Control.PRESET_FULL_RECT)
	_damage_flash.color = Color(0.85, 0.05, 0.05, 0.0)
	_damage_flash.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_damage_flash.visible = false
	_hud.add_child(_damage_flash)
	_hud.move_child(_damage_flash, 0)  # under the score and tip text

	# Hit marker: four short diagonal strokes around the crosshair.
	_hit_marker = Control.new()
	_hit_marker.set_anchors_preset(Control.PRESET_CENTER)
	_hit_marker.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_hit_marker.visible = false
	_hud.add_child(_hit_marker)
	for corner in [Vector2(1, 1), Vector2(-1, 1), Vector2(1, -1), Vector2(-1, -1)]:
		var stroke := ColorRect.new()
		stroke.size = Vector2(9, 2.5)
		stroke.pivot_offset = Vector2(0, 1.25)
		stroke.position = corner * 6.0 - Vector2(0, 1.25)
		stroke.rotation = corner.angle()
		stroke.color = Color.WHITE
		stroke.mouse_filter = Control.MOUSE_FILTER_IGNORE
		_hit_marker.add_child(stroke)

	_banner = _label("", 44, Color.WHITE)
	_banner.set_anchors_preset(Control.PRESET_CENTER)
	_banner.position = Vector2(-300, -120)
	_banner.custom_minimum_size = Vector2(600, 0)
	_banner.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_banner.add_theme_constant_override("outline_size", 10)
	_banner.add_theme_color_override("font_outline_color", Color(0, 0, 0, 0.85))
	_banner.visible = false
	_hud.add_child(_banner)

	_tip_panel = _panel(Vector2(520, 0), Color(0.05, 0.12, 0.16, 0.9), ACCENT)
	_tip_panel.set_anchors_preset(Control.PRESET_CENTER_BOTTOM)
	_tip_panel.position = Vector2(-260, -200)
	_tip_panel.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_tip_panel.visible = false
	_hud.add_child(_tip_panel)
	var tip_box := VBoxContainer.new()
	_tip_panel.add_child(tip_box)
	_tip_title = _label("COACH", 14, ACCENT)
	tip_box.add_child(_tip_title)
	_tip_text = _wrapped("", 18, Color.WHITE)
	tip_box.add_child(_tip_text)

	_demo_bar = HBoxContainer.new()
	_demo_bar.set_anchors_preset(Control.PRESET_BOTTOM_LEFT)
	_demo_bar.position = Vector2(20, -64)
	_demo_bar.add_theme_constant_override("separation", 12)
	_demo_bar.visible = false
	_hud.add_child(_demo_bar)
	var exit_demo := _button("Exit demo", func(): menu_requested.emit())
	exit_demo.custom_minimum_size = Vector2(140, 40)
	_demo_bar.add_child(exit_demo)
	var demo_label := _label("DEMO  ·  a scripted bot is playing as you", 16, ACCENT)
	demo_label.add_theme_constant_override("outline_size", 4)
	demo_label.add_theme_color_override("font_outline_color", Color(0, 0, 0, 0.8))
	_demo_bar.add_child(demo_label)


func _build_menu() -> void:
	_menu = _overlay()
	var center := CenterContainer.new()
	center.set_anchors_preset(Control.PRESET_FULL_RECT)
	_menu.add_child(center)
	var panel := _panel(Vector2(640, 0))
	center.add_child(panel)
	var box := VBoxContainer.new()
	box.add_theme_constant_override("separation", 14)
	panel.add_child(box)

	box.add_child(_label("ADAPTIVE FPS COACH", 42, ACCENT))
	box.add_child(_wrapped("Duel an AI opponent that adapts to your skill, while a coaching agent reads the fight and tells you how to improve.", 18, Color.WHITE))
	box.add_child(HSeparator.new())
	for line in [
		"Adaptive enemy: steps its difficulty up or down from your recent rounds.",
		"Live coaching: watches health, line of sight, and cover, and calls out when to take cover, retreat, or push.",
		"Match report: turns your stats into action items grounded in a tactics knowledge base.",
	]:
		box.add_child(_wrapped("•  " + line, 15, MUTED))

	var row := HBoxContainer.new()
	row.add_theme_constant_override("separation", 12)
	row.add_child(_label("Enemy difficulty", 16, Color.WHITE))
	_difficulty = OptionButton.new()
	for entry in DIFFICULTIES:
		_difficulty.add_item(entry[1])
	_difficulty.add_theme_font_size_override("font_size", 16)
	_difficulty.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	row.add_child(_difficulty)
	box.add_child(row)

	var play := _button("PLAY  ·  first to 5 rounds", func(): start_requested.emit(DIFFICULTIES[_difficulty.selected][0]), true)
	play.custom_minimum_size = Vector2(0, 54)
	play.add_theme_font_size_override("font_size", 22)
	box.add_child(play)
	box.add_child(_button("Watch AI demo  ·  a bot plays as you, no mouse needed", func(): demo_requested.emit(DIFFICULTIES[_difficulty.selected][0])))
	box.add_child(_sensitivity_row())
	box.add_child(_label("WASD move   ·   Mouse aim   ·   Left click shoot   ·   Esc pause", 14, MUTED))


func _build_pause() -> void:
	_pause = _overlay()
	var center := CenterContainer.new()
	center.set_anchors_preset(Control.PRESET_FULL_RECT)
	_pause.add_child(center)
	var panel := _panel(Vector2(380, 0))
	center.add_child(panel)
	var box := VBoxContainer.new()
	box.add_theme_constant_override("separation", 12)
	panel.add_child(box)
	box.add_child(_label("PAUSED", 34, ACCENT))
	var resume := _button("Click to resume", func(): resume_requested.emit(), true)
	resume.custom_minimum_size = Vector2(0, 50)
	box.add_child(resume)
	box.add_child(_button("Restart match", func(): restart_requested.emit()))
	box.add_child(_button("Main menu", func(): menu_requested.emit()))
	box.add_child(_sensitivity_row())


func _overlay() -> Control:
	var root := Control.new()
	root.set_anchors_preset(Control.PRESET_FULL_RECT)
	add_child(root)
	root.add_child(_dim())
	return root


func _dim() -> ColorRect:
	var dim := ColorRect.new()
	dim.color = Color(0.0, 0.0, 0.0, 0.72)
	dim.set_anchors_preset(Control.PRESET_FULL_RECT)
	return dim


func _panel(min_size: Vector2, bg := PANEL_BG, border := Color(1, 1, 1, 0.08)) -> PanelContainer:
	var panel := PanelContainer.new()
	panel.custom_minimum_size = min_size
	var style := StyleBoxFlat.new()
	style.bg_color = bg
	style.border_color = border
	style.set_border_width_all(1)
	style.set_corner_radius_all(10)
	style.set_content_margin_all(24)
	panel.add_theme_stylebox_override("panel", style)
	return panel


func _label(text: String, size: int, color: Color) -> Label:
	var label := Label.new()
	label.text = text
	label.add_theme_font_size_override("font_size", size)
	label.add_theme_color_override("font_color", color)
	label.mouse_filter = Control.MOUSE_FILTER_IGNORE
	return label


func _wrapped(text: String, size: int, color: Color) -> Label:
	var label := _label(text, size, color)
	label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	return label


func _section_title(text: String) -> Label:
	return _label(text, 14, ACCENT)


func _button(text: String, on_pressed: Callable, primary := false) -> Button:
	var button := Button.new()
	button.text = text
	button.add_theme_font_size_override("font_size", 17)
	button.custom_minimum_size = Vector2(0, 42)
	button.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	for state in ["normal", "hover", "pressed", "focus"]:
		var style := StyleBoxFlat.new()
		var base := ACCENT if primary else Color(0.22, 0.24, 0.28)
		style.bg_color = base.lightened(0.15) if state == "hover" else (base.darkened(0.2) if state == "pressed" else base)
		if state == "focus":
			style.bg_color = Color(0, 0, 0, 0)
			style.border_color = Color(1, 1, 1, 0.5)
			style.set_border_width_all(2)
		style.set_corner_radius_all(8)
		style.set_content_margin_all(10)
		button.add_theme_stylebox_override(state, style)
	var text_color := Color(0.02, 0.06, 0.08) if primary else Color.WHITE
	for color_name in ["font_color", "font_hover_color", "font_pressed_color", "font_focus_color"]:
		button.add_theme_color_override(color_name, text_color)
	button.pressed.connect(on_pressed)
	return button


func _stat_tile(title: String, value: String, detail: String) -> PanelContainer:
	var tile := _panel(Vector2(190, 0), Color(1, 1, 1, 0.04))
	var box := VBoxContainer.new()
	tile.add_child(box)
	box.add_child(_label(title.to_upper(), 12, MUTED))
	box.add_child(_label(value, 28, Color.WHITE))
	box.add_child(_label(detail, 12, MUTED))
	return tile


func _action_item(item: Dictionary) -> PanelContainer:
	var priority := str(item["priority"])
	var color: Color = PRIORITY_COLORS.get(priority, MUTED)
	var card := _panel(Vector2(0, 0), Color(1, 1, 1, 0.04), color)
	var box := VBoxContainer.new()
	card.add_child(box)
	box.add_child(_label(priority.to_upper() + " PRIORITY", 12, color))
	box.add_child(_wrapped(str(item["tip"]), 18, Color.WHITE))
	box.add_child(_wrapped("Why: " + str(item["signal_reason"]), 14, MUTED))
	return card


# --- Settings and sound --------------------------------------------------------

## A labelled slider for mouse sensitivity. The menu and the pause screen each
## get one; they stay in sync and the value is saved between visits.
func _sensitivity_row() -> HBoxContainer:
	var row := HBoxContainer.new()
	row.add_theme_constant_override("separation", 12)
	row.add_child(_label("Mouse sensitivity", 15, Color.WHITE))
	var slider := HSlider.new()
	slider.min_value = 0.2
	slider.max_value = 3.0
	slider.step = 0.05
	slider.value = _sensitivity
	slider.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	slider.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	slider.custom_minimum_size = Vector2(160, 24)
	slider.focus_mode = Control.FOCUS_NONE
	row.add_child(slider)
	var value_label := _label("%.2fx" % _sensitivity, 15, ACCENT)
	value_label.custom_minimum_size = Vector2(52, 0)
	value_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	row.add_child(value_label)
	_sensitivity_sliders.append(slider)
	_sensitivity_labels.append(value_label)
	slider.value_changed.connect(_on_sensitivity_changed)
	return row


func _on_sensitivity_changed(value: float) -> void:
	_sensitivity = value
	for slider in _sensitivity_sliders:
		slider.set_value_no_signal(value)
	for label in _sensitivity_labels:
		label.text = "%.2fx" % value
	sensitivity_changed.emit(value)
	var config := ConfigFile.new()
	config.load(SETTINGS_PATH)
	config.set_value("input", "mouse_sensitivity", value)
	config.save(SETTINGS_PATH)


func _load_settings() -> void:
	var config := ConfigFile.new()
	if config.load(SETTINGS_PATH) == OK:
		_sensitivity = clampf(float(config.get_value("input", "mouse_sensitivity", 1.0)), 0.2, 3.0)


func _sound(stream: AudioStream, volume_db: float) -> AudioStreamPlayer:
	var player := AudioStreamPlayer.new()
	player.stream = stream
	player.volume_db = volume_db
	add_child(player)
	return player
