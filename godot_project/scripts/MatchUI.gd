extends CanvasLayer
class_name MatchUI

## Menu, match HUD, live coaching callouts, pause screen, and the post-match
## coaching report. Built in code so the scene file stays small.

signal start_requested(setup: Dictionary)
signal demo_requested(setup: Dictionary)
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
const MODES := [
	["duel", "Duel", "First to %d rounds against an enemy that shoots back. The coach calls out when to take cover, retreat, or push."],
	["targets", "Target practice", "The enemy moves but never shoots. Down %d targets as quickly and accurately as you can."],
	["tracking", "Tracking drill", "A fast, side-stepping target that takes 3x the hits. Keep your crosshair on it. %d targets."],
]
const ENEMY_TYPES := [
	["balanced", "Balanced", "Holds mid range, strafes, and flanks around cover when it loses sight of you."],
	["rusher", "Rusher", "Charges straight at you and fights up close. Less accurate, but relentless."],
	["marksman", "Marksman", "Hangs back at long range and barely moves. Slower, more precise shots."],
	["strafer", "Strafer", "Side-steps constantly and changes direction often. Hard to track."],
	["turret", "Turret", "Stands still. Good for learning to aim, peek, and use cover."],
]
const DIFFICULTIES := [
	["adaptive", "Adaptive", "Starts on Easy. Drops a level after every round you lose, climbs after two wins in a row, and eases off when you are nearly dead."],
	["beginner", "Beginner", "Slow to react, slow to turn, fires rarely and sprays wide. For your first few rounds."],
	["easy", "Easy", "Reacts in under a second and misses a lot. Very forgiving."],
	["medium", "Medium", "A fair fight: decent aim and steady pressure."],
	["hard", "Hard", "Quick reactions, tight aim, constant strafing."],
	["expert", "Expert", "Near-instant reactions and pinpoint aim. Bring your best."],
]
## The tuning sliders: setup key, label, min, max, step, value format.
const TUNING := [
	["hits_you_can_take", "Hits you can take", 1, 10, 1, "%d"],
	["hits_to_kill_enemy", "Hits to down enemy", 1, 10, 1, "%d"],
	["enemy_fire_rate", "Enemy fire rate", 0.25, 2.0, 0.05, "%.2fx"],
	["enemy_accuracy", "Enemy accuracy", 0.25, 2.0, 0.05, "%.2fx"],
	["enemy_speed", "Enemy speed", 0.0, 1.5, 0.05, "%.2fx"],
	["rounds", "Rounds / targets", 1, 10, 1, "%d"],
	["round_time", "Round time", 30, 180, 15, "%ds"],
	["fov", "Field of view", 65, 110, 1, "%d°"],
]
## Sliders that only matter when the enemy shoots back (dimmed in the drills).
const DUEL_ONLY_TUNING := ["hits_you_can_take", "enemy_fire_rate", "enemy_accuracy"]
const TIP_TITLES := {
	"take_cover": "TAKE COVER",
	"retreat": "RETREAT",
	"push": "PUSH",
}

var _menu: Control
var _pause: Control
var _report: Control
var _hud: Control
var _setup: Dictionary = {}
var _chips := {}
var _chip_descriptions := {}
var _tuning_sliders := {}
var _tuning_values := {}
var _tuning_rows := {}
var _coach_toggle: CheckButton
var _play_button: Button
var _mode := "duel"
var _pause_summary: Label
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
	_pause_summary.text = _setup_summary()
	hide_all()
	_hud.visible = true
	_pause.visible = true


## The match setup the menu starts from, and what "Reset" goes back to.
static func default_setup() -> Dictionary:
	return {
		"mode": "duel",
		"enemy_type": "balanced",
		"difficulty": "adaptive",
		"hits_you_can_take": 3,
		"hits_to_kill_enemy": 3,
		"enemy_fire_rate": 1.0,
		"enemy_accuracy": 1.0,
		"enemy_speed": 1.0,
		"rounds": 5,
		"round_time": 75,
		"fov": 80,
		"coach_tips": true,
	}


func get_setup() -> Dictionary:
	return _setup.duplicate()


func set_mode(mode: String) -> void:
	_mode = mode


func set_score(player_wins: int, enemy_wins: int, rounds_to_win: int) -> void:
	if _mode == "duel":
		_score_label.text = "YOU  %d   :   %d  ENEMY" % [player_wins, enemy_wins]
	else:
		_score_label.text = "TARGETS  %d / %d" % [player_wins, rounds_to_win]
	_score_label.tooltip_text = "First to %d" % rounds_to_win


func set_round_info(round_index: int, enemy_profile: String, adaptive: bool, seconds_left: float, enemy_type := "balanced") -> void:
	var enemy_text := enemy_profile.capitalize()
	if adaptive:
		enemy_text += " (adaptive)"
	if enemy_type != "balanced":
		enemy_text = "%s, %s" % [enemy_type.capitalize(), enemy_text]
	var prefix := "Round %d" % round_index if _mode == "duel" else "Target %d" % round_index
	_round_label.text = "%s   ·   Enemy: %s   ·   %ds" % [prefix, enemy_text, ceili(seconds_left)]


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
	var is_drill := str(stats.get("mode", "duel")) != "duel"
	var title := _label("VICTORY", 40, ACCENT)
	if is_drill:
		title = _label("DRILL COMPLETE", 40, ACCENT)
	elif player_wins < enemy_wins:
		title = _label("DEFEAT", 40, PRIORITY_COLORS["high"])
	elif player_wins == enemy_wins:
		title = _label("DRAW", 40, Color.WHITE)
	_report_body.add_child(title)
	if is_drill:
		_report_body.add_child(_label("%d targets down   ·   %s   ·   Coaching report" % [player_wins, _setup_summary()], 18, MUTED))
	else:
		_report_body.add_child(_label("Final score %d : %d   ·   %s   ·   Coaching report" % [player_wins, enemy_wins, _setup_summary()], 18, MUTED))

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
	var columns := HBoxContainer.new()
	columns.add_theme_constant_override("separation", 16)
	center.add_child(columns)

	# Left column: what this is, and the big buttons.
	var intro := _panel(Vector2(390, 640))
	columns.add_child(intro)
	var left := VBoxContainer.new()
	left.add_theme_constant_override("separation", 10)
	intro.add_child(left)
	left.add_child(_label("AI COMBAT TRAINER", 13, ACCENT))
	var title_box := VBoxContainer.new()
	title_box.add_theme_constant_override("separation", -10)
	title_box.add_child(_label("ADAPTIVE", 44, Color.WHITE))
	title_box.add_child(_label("FPS COACH", 44, ACCENT))
	left.add_child(title_box)
	left.add_child(_wrapped("Duel an AI opponent that adapts to your skill while a coaching agent reads the fight and tells you how to improve.", 15, Color(0.86, 0.88, 0.92)))
	for feature in [
		["Adapts every round", "Steps its difficulty down when you lose and up when you win."],
		["Live coaching", "Calls out when to take cover, retreat, or push."],
		["Match report", "Turns your stats into action items you can practice."],
	]:
		left.add_child(_feature_row(feature[0], feature[1]))
	var spacer := Control.new()
	spacer.size_flags_vertical = Control.SIZE_EXPAND_FILL
	left.add_child(spacer)
	_play_button = _button("PLAY", func(): start_requested.emit(get_setup()), true)
	_play_button.custom_minimum_size = Vector2(0, 56)
	_play_button.add_theme_font_size_override("font_size", 21)
	left.add_child(_play_button)
	left.add_child(_button("Watch AI demo  ·  a bot plays as you", func(): demo_requested.emit(get_setup())))
	left.add_child(_sensitivity_row())
	left.add_child(_label("WASD move  ·  Mouse aim  ·  Click shoot  ·  Esc pause", 13, MUTED))

	# Right column: everything about the match you are about to play.
	var setup_panel := _panel(Vector2(720, 640))
	columns.add_child(setup_panel)
	var right := VBoxContainer.new()
	right.add_theme_constant_override("separation", 8)
	setup_panel.add_child(right)
	var header := HBoxContainer.new()
	header.add_child(_label("MATCH SETUP", 18, Color.WHITE))
	var header_spacer := Control.new()
	header_spacer.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	header.add_child(header_spacer)
	var reset := _small_button("Reset to defaults", _reset_setup)
	header.add_child(reset)
	right.add_child(header)

	right.add_child(_setup_section("TRAINING TYPE", "mode", MODES))
	right.add_child(_setup_section("ENEMY TYPE", "enemy_type", ENEMY_TYPES))
	right.add_child(_setup_section("DIFFICULTY", "difficulty", DIFFICULTIES))

	right.add_child(_section_title("TUNING"))
	var grid := GridContainer.new()
	grid.columns = 2
	grid.add_theme_constant_override("h_separation", 28)
	grid.add_theme_constant_override("v_separation", 6)
	for entry in TUNING:
		grid.add_child(_tuning_row(entry))
	right.add_child(grid)

	_coach_toggle = CheckButton.new()
	_coach_toggle.text = "Live coach callouts during duels"
	_coach_toggle.add_theme_font_size_override("font_size", 14)
	_coach_toggle.add_theme_color_override("font_color", Color.WHITE)
	_coach_toggle.add_theme_color_override("font_hover_color", Color.WHITE)
	_coach_toggle.add_theme_color_override("font_pressed_color", Color.WHITE)
	_coach_toggle.add_theme_color_override("font_hover_pressed_color", Color.WHITE)
	_coach_toggle.focus_mode = Control.FOCUS_NONE
	_coach_toggle.button_pressed = bool(_setup["coach_tips"])
	_coach_toggle.toggled.connect(func(on: bool) -> void:
		_setup["coach_tips"] = on
		_save_setup()
	)
	right.add_child(_coach_toggle)
	_refresh_setup_ui()


func _feature_row(title: String, text: String) -> HBoxContainer:
	var row := HBoxContainer.new()
	row.add_theme_constant_override("separation", 10)
	var bar := ColorRect.new()
	bar.color = ACCENT
	bar.custom_minimum_size = Vector2(3, 0)
	row.add_child(bar)
	var box := VBoxContainer.new()
	box.add_theme_constant_override("separation", 0)
	box.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	box.add_child(_label(title, 15, Color.WHITE))
	box.add_child(_wrapped(text, 13, MUTED))
	row.add_child(box)
	return row


## A titled row of toggle chips (one choice), with a line describing the choice.
func _setup_section(title: String, key: String, options: Array) -> VBoxContainer:
	var section := VBoxContainer.new()
	section.add_theme_constant_override("separation", 5)
	section.add_child(_section_title(title))
	var row := HBoxContainer.new()
	row.add_theme_constant_override("separation", 6)
	var group := ButtonGroup.new()
	_chips[key] = {}
	for entry in options:
		var id: String = entry[0]
		var chip := _chip(entry[1], group)
		chip.button_pressed = str(_setup[key]) == id
		chip.pressed.connect(func() -> void:
			_setup[key] = id
			_save_setup()
			_refresh_setup_ui()
		)
		_chips[key][id] = chip
		row.add_child(chip)
	section.add_child(row)
	var description := _wrapped("", 13, MUTED)
	description.custom_minimum_size = Vector2(0, 34)
	_chip_descriptions[key] = description
	section.add_child(description)
	return section


func _chip(text: String, group: ButtonGroup) -> Button:
	var chip := Button.new()
	chip.text = text
	chip.toggle_mode = true
	chip.button_group = group
	chip.focus_mode = Control.FOCUS_NONE
	chip.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	chip.custom_minimum_size = Vector2(0, 34)
	chip.add_theme_font_size_override("font_size", 14)
	var looks := {
		"normal": [Color(1, 1, 1, 0.04), Color(1, 1, 1, 0.1)],
		"hover": [Color(1, 1, 1, 0.09), Color(1, 1, 1, 0.2)],
		"pressed": [Color(ACCENT, 0.16), ACCENT],
		"hover_pressed": [Color(ACCENT, 0.22), ACCENT],
		"disabled": [Color(1, 1, 1, 0.015), Color(1, 1, 1, 0.05)],
	}
	for state in looks:
		var style := StyleBoxFlat.new()
		style.bg_color = looks[state][0]
		style.border_color = looks[state][1]
		style.set_border_width_all(1)
		style.set_corner_radius_all(7)
		style.set_content_margin_all(6)
		chip.add_theme_stylebox_override(state, style)
	chip.add_theme_color_override("font_color", Color(0.8, 0.83, 0.88))
	chip.add_theme_color_override("font_hover_color", Color.WHITE)
	chip.add_theme_color_override("font_pressed_color", ACCENT)
	chip.add_theme_color_override("font_hover_pressed_color", ACCENT)
	chip.add_theme_color_override("font_disabled_color", Color(1, 1, 1, 0.25))
	return chip


func _tuning_row(entry: Array) -> HBoxContainer:
	var key: String = entry[0]
	var row := HBoxContainer.new()
	row.add_theme_constant_override("separation", 10)
	row.custom_minimum_size = Vector2(320, 28)
	var name_label := _label(entry[1], 14, Color(0.86, 0.88, 0.92))
	name_label.custom_minimum_size = Vector2(132, 0)
	row.add_child(name_label)
	var slider := HSlider.new()
	slider.min_value = entry[2]
	slider.max_value = entry[3]
	slider.step = entry[4]
	slider.value = float(_setup[key])
	slider.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	slider.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	slider.focus_mode = Control.FOCUS_NONE
	_style_slider(slider)
	row.add_child(slider)
	var value_label := _label("", 14, ACCENT)
	value_label.custom_minimum_size = Vector2(48, 0)
	value_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	row.add_child(value_label)
	_tuning_sliders[key] = slider
	_tuning_values[key] = value_label
	_tuning_rows[key] = row
	slider.value_changed.connect(func(value: float) -> void:
		_setup[key] = value
		_save_setup()
		_refresh_setup_ui()
	)
	return row


## Updates everything that depends on the setup: chip highlights, the
## descriptions, slider readouts, the play button, and dimmed sliders.
func _refresh_setup_ui() -> void:
	var rounds := int(_setup["rounds"])
	for key in _chips:
		for id in _chips[key]:
			(_chips[key][id] as Button).set_pressed_no_signal(str(_setup[key]) == id)
	for pair in [["mode", MODES], ["enemy_type", ENEMY_TYPES], ["difficulty", DIFFICULTIES]]:
		for entry in pair[1]:
			if entry[0] == str(_setup[pair[0]]):
				var text: String = entry[2]
				_chip_descriptions[pair[0]].text = text % rounds if text.contains("%d") else text
	var is_duel := str(_setup["mode"]) == "duel"
	# The tracking drill always uses the strafing target.
	var type_locked := str(_setup["mode"]) == "tracking"
	for id in _chips["enemy_type"]:
		(_chips["enemy_type"][id] as Button).disabled = type_locked and id != "strafer"
		(_chips["enemy_type"][id] as Button).set_pressed_no_signal(id == ("strafer" if type_locked else str(_setup["enemy_type"])))
	if type_locked:
		_chip_descriptions["enemy_type"].text = "The tracking drill always uses the Strafer."
	for entry in TUNING:
		var key: String = entry[0]
		var slider: HSlider = _tuning_sliders[key]
		slider.set_value_no_signal(float(_setup[key]))
		var value: float = float(_setup[key])
		_tuning_values[key].text = (entry[5] as String) % (int(round(value)) if (entry[5] as String).contains("%d") else value)
		var active := is_duel or not key in DUEL_ONLY_TUNING
		(_tuning_rows[key] as Control).modulate.a = 1.0 if active else 0.35
		slider.editable = active
	if _coach_toggle != null:
		_coach_toggle.set_pressed_no_signal(bool(_setup["coach_tips"]))
		_coach_toggle.disabled = not is_duel
		_coach_toggle.modulate.a = 1.0 if is_duel else 0.35
	if _play_button != null:
		if is_duel:
			_play_button.text = "PLAY  ·  first to %d round%s" % [rounds, "" if rounds == 1 else "s"]
		else:
			_play_button.text = "START DRILL  ·  %d target%s" % [rounds, "" if rounds == 1 else "s"]


func _reset_setup() -> void:
	_setup = default_setup()
	_save_setup()
	_refresh_setup_ui()


func _setup_summary() -> String:
	var parts: Array[String] = []
	for pair in [["mode", MODES], ["enemy_type", ENEMY_TYPES], ["difficulty", DIFFICULTIES]]:
		if pair[0] == "enemy_type" and str(_setup.get("mode", "")) == "tracking":
			parts.append("Strafer")
			continue
		for entry in pair[1]:
			if entry[0] == str(_setup.get(pair[0], "")):
				parts.append(entry[1])
	return "  ·  ".join(parts)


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
	_pause_summary = _label("", 14, MUTED)
	box.add_child(_pause_summary)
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
	return _label(text, 12, ACCENT)


func _small_button(text: String, on_pressed: Callable) -> Button:
	var button := Button.new()
	button.text = text
	button.focus_mode = Control.FOCUS_NONE
	button.add_theme_font_size_override("font_size", 13)
	for state in ["normal", "hover", "pressed"]:
		var style := StyleBoxFlat.new()
		style.bg_color = Color(1, 1, 1, 0.1 if state == "hover" else 0.04)
		style.border_color = Color(1, 1, 1, 0.14)
		style.set_border_width_all(1)
		style.set_corner_radius_all(6)
		style.content_margin_left = 12
		style.content_margin_right = 12
		style.content_margin_top = 4
		style.content_margin_bottom = 4
		button.add_theme_stylebox_override(state, style)
	button.add_theme_color_override("font_color", MUTED)
	button.add_theme_color_override("font_hover_color", Color.WHITE)
	button.pressed.connect(on_pressed)
	return button


## A thin track with an accent-coloured fill and a round handle.
func _style_slider(slider: HSlider) -> void:
	var track := StyleBoxFlat.new()
	track.bg_color = Color(1, 1, 1, 0.12)
	track.set_corner_radius_all(3)
	track.content_margin_top = 2
	track.content_margin_bottom = 2
	slider.add_theme_stylebox_override("slider", track)
	var fill := track.duplicate() as StyleBoxFlat
	fill.bg_color = ACCENT
	slider.add_theme_stylebox_override("grabber_area", fill)
	var fill_hover := track.duplicate() as StyleBoxFlat
	fill_hover.bg_color = ACCENT.lightened(0.2)
	slider.add_theme_stylebox_override("grabber_area_highlight", fill_hover)
	slider.add_theme_icon_override("grabber", _circle_texture(14, Color.WHITE))
	slider.add_theme_icon_override("grabber_highlight", _circle_texture(16, ACCENT.lightened(0.35)))
	slider.add_theme_icon_override("grabber_disabled", _circle_texture(12, Color(1, 1, 1, 0.5)))


static var _circle_cache := {}


static func _circle_texture(diameter: int, color: Color) -> Texture2D:
	var key := "%d_%s" % [diameter, color]
	if _circle_cache.has(key):
		return _circle_cache[key]
	var image := Image.create(diameter, diameter, false, Image.FORMAT_RGBA8)
	var radius := diameter / 2.0
	for y in diameter:
		for x in diameter:
			var distance := Vector2(x + 0.5 - radius, y + 0.5 - radius).length()
			var coverage := clampf(radius - distance, 0.0, 1.0)
			image.set_pixel(x, y, Color(color, color.a * coverage))
	var texture := ImageTexture.create_from_image(image)
	_circle_cache[key] = texture
	return texture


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
	row.add_child(_label("Mouse sensitivity", 14, Color.WHITE))
	var slider := HSlider.new()
	slider.min_value = 0.2
	slider.max_value = 3.0
	slider.step = 0.05
	slider.value = _sensitivity
	slider.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	slider.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	slider.custom_minimum_size = Vector2(160, 24)
	slider.focus_mode = Control.FOCUS_NONE
	_style_slider(slider)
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
	_setup = default_setup()
	var config := ConfigFile.new()
	if config.load(SETTINGS_PATH) != OK:
		return
	_sensitivity = clampf(float(config.get_value("input", "mouse_sensitivity", 1.0)), 0.2, 3.0)
	var saved: Variant = config.get_value("match", "setup", {})
	if saved is Dictionary:
		for key in _setup:
			if not (saved as Dictionary).has(key):
				continue
			if _setup[key] is bool:
				_setup[key] = bool(saved[key])
			elif _setup[key] is String:
				_setup[key] = str(saved[key])
			else:
				_setup[key] = float(saved[key])
	# Ignore saved choices this version doesn't know.
	for pair in [["mode", MODES], ["enemy_type", ENEMY_TYPES], ["difficulty", DIFFICULTIES]]:
		var known := false
		for entry in pair[1]:
			known = known or entry[0] == str(_setup[pair[0]])
		if not known:
			_setup[pair[0]] = default_setup()[pair[0]]
	for entry in TUNING:
		_setup[entry[0]] = clampf(float(_setup[entry[0]]), float(entry[2]), float(entry[3]))


func _save_setup() -> void:
	var config := ConfigFile.new()
	config.load(SETTINGS_PATH)
	config.set_value("match", "setup", _setup)
	config.save(SETTINGS_PATH)


func _sound(stream: AudioStream, volume_db: float) -> AudioStreamPlayer:
	var player := AudioStreamPlayer.new()
	player.stream = stream
	player.volume_db = volume_db
	add_child(player)
	return player
