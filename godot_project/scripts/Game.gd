extends Node3D
class_name Game

## Round coordinator for the MVP.
##
## This is the only script that knows about both actors. It wires gameplay logs,
## listens for death, waits briefly for human play, and resets immediately
## when the enemy is controlled by Godot RL Agents.

@export var player_path: NodePath
@export var enemy_path: NodePath
@export var gameplay_log_writer_path: NodePath
@export var player_frame_capture_path: NodePath
@export var round_reset_delay_seconds := 1.25
## Pause between rounds in a played match: long enough to read the result
## banner and the coach's last callout before the next round starts.
@export var match_round_reset_delay_seconds := 2.5
@export var training_mode := false
@export var behavior_sample_interval_frames := 10
@export var adaptive_skill_window_rounds := 5
@export var baseline_duration_seconds := 0.0
@export var coaching_capture_interval_seconds := 2.0
@export var match_ui_path: NodePath
@export var rounds_to_win := 5
@export var round_time_limit_seconds := 75.0
## Hard cap so a match of drawn rounds still ends with a report.
@export var max_rounds_per_match := 15
@export var live_tip_cooldown_seconds := 5.0
## Pause when the mouse is released (Esc / browser exit). Off for automated tests.
@export var pause_when_mouse_released := true

@onready var player: PlayerController = get_node(player_path)
@onready var enemy: EnemyController = get_node(enemy_path)
@onready var gameplay_logs: Node = get_node(gameplay_log_writer_path)
@onready var player_frame_capture: Node = get_node_or_null(player_frame_capture_path)
@onready var match_ui: MatchUI = get_node_or_null(match_ui_path)

## Interactive (human) play: menu -> match of rounds -> coaching report.
## Training runs (a Python trainer connected, or training CLI flags) skip all of it.
enum MatchState { MENU, PLAYING, PAUSED, MATCH_OVER, TRAINING }

var _state := MatchState.MENU
var _coach := CoachingAgent.new()
var _player_round_wins := 0
var _enemy_round_wins := 0
var _match_rounds: Array[Dictionary] = []
var _match_enemy_hits := 0
var _match_enemy_misses := 0
var _match_macro_checks := 0
var _match_danger_checks := 0
var _match_early_damage_rounds: Array[int] = []
var _match_difficulty_path: Array[String] = []
var _round_elapsed_seconds := 0.0
var _last_live_decision := ""
var _live_tip_elapsed_seconds := 999.0
var _capture_grace_seconds := 0.0
var _demo_mode := false
var _match_id := 0
var _log_has_match := false
var _web_time_scale := 1.0
var _autostart_demo := false
## The match setup chosen in the menu (see MatchUI.default_setup()).
var _setup: Dictionary = {}
var _coach_tips_enabled := true
## Setup choices from the page URL (?mode=, ?enemy=, ?difficulty=) for ?demo.
var _url_setup: Dictionary = {}

var _round_index := 0
var _round_is_resetting := false
var _round_start_time_msec := 0.0
var _baseline_elapsed_seconds := 0.0
var _current_player_hits := 0
var _current_player_misses := 0
var _current_player_damage_dealt := 0
var _current_player_damage_taken := 0
var _player_skill_history: Array[Dictionary] = []
var _reward_profile := "default"
var _agent_role := "enemy"
var _last_coaching_line_of_sight := false
var _has_coaching_line_of_sight_sample := false
var _coaching_capture_elapsed_seconds := 0.0


func _ready() -> void:
	_apply_command_line_overrides()
	_connect_actor_signals("player", player, player.health, player.weapon)
	_connect_actor_signals("enemy", enemy, enemy.health, enemy.weapon)
	enemy.shot_blocked.connect(_on_enemy_shot_blocked)
	if training_mode or match_ui == null:
		_enter_training_mode()
		return
	match_ui.start_requested.connect(_on_start_requested)
	match_ui.demo_requested.connect(_on_demo_requested)
	match_ui.resume_requested.connect(_on_resume_requested)
	match_ui.restart_requested.connect(_on_restart_requested)
	match_ui.menu_requested.connect(_enter_menu)
	match_ui.download_log_requested.connect(_on_download_log_requested)
	match_ui.sensitivity_changed.connect(func(scale: float) -> void: player.sensitivity_scale = scale)
	player.sensitivity_scale = match_ui.get_sensitivity()
	_install_web_pointer_lock_helper()
	_apply_web_url_options()
	_enter_menu()
	_warm_up_effects()
	_watch_for_training_connection()


## Draws every shot effect once while the menu is up, so their shaders compile
## now. In the browser a first-time shader compile stalls the game for a
## noticeable moment, which would otherwise land on the first shot of a match.
func _warm_up_effects() -> void:
	var view := get_viewport().get_camera_3d()
	for weapon in [player.weapon, enemy.weapon]:
		if weapon.effects != null:
			weapon.effects.warm_up(view)


# --- Interactive match flow --------------------------------------------------

func _watch_for_training_connection() -> void:
	# The RL Sync node connects to a Python trainer about one second after start.
	# If it did, hand the scene back to training exactly as before.
	await get_tree().create_timer(1.5, true).timeout
	if _is_enemy_training_active() or player.is_model_controlled():
		_enter_training_mode()
	elif _autostart_demo and _state == MatchState.MENU:
		# ?demo in the URL: skip the menu and start the AI demo right away. Waiting
		# until here lets the RL Sync node finish its startup first.
		var setup := MatchUI.default_setup()
		setup.merge(_url_setup, true)
		_on_demo_requested(setup)


func _enter_training_mode() -> void:
	_state = MatchState.TRAINING
	if match_ui != null:
		match_ui.hide_all()
	_set_actors_active(true)
	_start_round()


func _enter_menu() -> void:
	_match_id += 1
	_set_web_pointer_lock_wanted(false)
	_state = MatchState.MENU
	_set_actors_active(false)
	Input.mouse_mode = Input.MOUSE_MODE_VISIBLE
	match_ui.show_menu()


func _on_demo_requested(setup: Dictionary) -> void:
	_demo_mode = true
	player.scripted_profile = "hard"
	player.scripted_shot_alignment_override = 0.998
	_configure_match(setup)
	_begin_match()


func _on_start_requested(setup: Dictionary) -> void:
	_demo_mode = false
	player.scripted_profile = "human"
	player.scripted_shot_alignment_override = 0.0
	_configure_match(setup)
	_begin_match()


## Applies the menu's match setup: training type, enemy type, difficulty, and
## the tuning sliders. Training runs never come through here.
func _configure_match(setup: Dictionary) -> void:
	_setup = MatchUI.default_setup()
	_setup.merge(setup, true)
	if not str(_setup["mode"]) in ["duel", "targets", "tracking"]:
		_setup["mode"] = "duel"
	var mode := str(_setup["mode"])
	var enemy_type := str(_setup["enemy_type"])
	if mode == "tracking":
		enemy_type = "strafer"
	# Only the duel enemy shoots back; the drills are pure aim practice. Only
	# the enemy hunts: if both sides flanked they would chase each other around
	# the wall (the human or demo bot holds or moves on their own).
	enemy.configure_for_human(str(_setup["difficulty"]), enemy_type, mode == "duel")
	enemy.scripted_aim_spread_enabled = true
	enemy.custom_fire_rate_scale = float(_setup["enemy_fire_rate"])
	enemy.custom_accuracy_scale = float(_setup["enemy_accuracy"])
	enemy.custom_speed_scale = float(_setup["enemy_speed"])
	# Damage comes from "hits to kill": 3 hits is 34 damage, 1 hit is 100.
	var hits_to_kill_player := maxi(int(_setup["hits_you_can_take"]), 1)
	var hits_to_kill_enemy := maxi(int(_setup["hits_to_kill_enemy"]), 1)
	if mode == "tracking":
		hits_to_kill_enemy *= 3  # a tanky target you have to stay on
	enemy.weapon.damage = ceili(float(player.health.max_health) / float(hits_to_kill_player))
	player.weapon.damage = ceili(float(enemy.health.max_health) / float(hits_to_kill_enemy))
	rounds_to_win = clampi(int(_setup["rounds"]), 1, 15)
	max_rounds_per_match = maxi(rounds_to_win * 3, 5)
	round_time_limit_seconds = float(_setup["round_time"])
	_coach_tips_enabled = bool(_setup["coach_tips"]) and mode == "duel"
	player.set_view_fov(float(_setup["fov"]))
	enemy.reset_adaptive_difficulty()


func _is_drill() -> bool:
	return str(_setup.get("mode", "duel")) != "duel"


func _on_restart_requested() -> void:
	_begin_match()


func _begin_match() -> void:
	_match_id += 1
	if OS.has_feature("web"):
		Engine.time_scale = _web_time_scale
	_player_round_wins = 0
	_enemy_round_wins = 0
	_match_rounds.clear()
	_match_enemy_hits = 0
	_match_enemy_misses = 0
	_match_macro_checks = 0
	_match_danger_checks = 0
	_match_early_damage_rounds.clear()
	_match_difficulty_path.clear()
	_round_index = 0
	_player_skill_history.clear()
	# One log file per match; the first match reuses the file opened at startup.
	if _log_has_match:
		gameplay_logs.start_new_run()
	_log_has_match = true
	player.reset_for_round()
	enemy.reset_for_round()
	_state = MatchState.PLAYING
	match_ui.show_hud(_demo_mode)
	match_ui.set_mode(str(_setup.get("mode", "duel")))
	match_ui.set_score(_player_round_wins, _enemy_round_wins, rounds_to_win)
	if not _demo_mode:
		_capture_mouse()
	_set_actors_active(true)
	_start_round()


func _on_resume_requested() -> void:
	if _state != MatchState.PAUSED:
		return
	_state = MatchState.PLAYING
	match_ui.show_hud(_demo_mode)
	if not _demo_mode:
		_capture_mouse()
	_set_actors_active(true)


func _pause_match() -> void:
	_state = MatchState.PAUSED
	_set_actors_active(false)
	Input.mouse_mode = Input.MOUSE_MODE_VISIBLE
	match_ui.show_pause()


func _capture_mouse() -> void:
	_set_web_pointer_lock_wanted(true)
	Input.mouse_mode = Input.MOUSE_MODE_CAPTURED
	# Browsers grant pointer lock asynchronously; don't treat the gap as a pause.
	_capture_grace_seconds = 0.6


func _install_web_pointer_lock_helper() -> void:
	# Browsers only grant pointer lock inside a real input event handler. Godot
	# requests it a frame later, which some browsers refuse, so while the game
	# wants the mouse (playing or paused) any click on the canvas locks it.
	if not OS.has_feature("web"):
		return
	JavaScriptBridge.eval("""
		(function () {
			if (window.fpsCoachLockHelper) { return; }
			window.fpsCoachLockHelper = true;
			window.fpsCoachWantLock = false;
			var canvas = document.getElementById('canvas');
			// Ask for raw mouse input: no OS pointer acceleration, and it avoids
			// Chrome's occasional huge jumps in locked-pointer movement. Falls back
			// to a normal lock where the browser doesn't support it.
			var plainLock = canvas.requestPointerLock.bind(canvas);
			canvas.requestPointerLock = function () {
				try {
					var request = plainLock({ unadjustedMovement: true });
					if (request && request.catch) {
						return request.catch(function () { return plainLock(); });
					}
					return request;
				} catch (error) {
					return plainLock();
				}
			};
			canvas.addEventListener('mousedown', function () {
				if (window.fpsCoachWantLock && document.pointerLockElement !== canvas) {
					canvas.requestPointerLock();
				}
			});
		})();
	""", true)


func _apply_web_url_options() -> void:
	# ?demo starts the AI demo without the menu; ?timescale=4 speeds up the
	# browser build (handy for recording the demo).
	if not OS.has_feature("web"):
		return
	var query := str(JavaScriptBridge.eval("window.location.search", true))
	for part in query.trim_prefix("?").split("&", false):
		var pair := part.split("=", false, 1)
		if pair.size() >= 1 and pair[0] == "demo":
			_autostart_demo = true
		if pair.size() == 2 and pair[0] == "timescale" and pair[1].is_valid_float():
			# Applied at match start: the RL Sync node resets time_scale during startup.
			_web_time_scale = clampf(float(pair[1]), 0.25, 8.0)
		# ?demo&mode=tracking&enemy=rusher&difficulty=hard picks what the demo plays.
		var url_keys := {"mode": "mode", "enemy": "enemy_type", "difficulty": "difficulty"}
		if pair.size() == 2 and url_keys.has(pair[0]):
			_url_setup[url_keys[pair[0]]] = pair[1].uri_decode().to_lower()
		if pair.size() == 2 and pair[0] == "quality" and pair[1] == "low":
			_apply_low_quality()
		if pair.size() == 2 and pair[0] == "quality" and pair[1] == "high":
			# Bloom on the light strips and tracers. Off by default: it costs
			# about a third of the frame rate on integrated laptop graphics.
			var world_environment := get_node_or_null("WorldEnvironment") as WorldEnvironment
			if world_environment != null:
				world_environment.environment.glow_enabled = true


## ?quality=low: drops fog and shadows for slow integrated graphics.
func _apply_low_quality() -> void:
	var world_environment := get_node_or_null("WorldEnvironment") as WorldEnvironment
	if world_environment != null:
		world_environment.environment.glow_enabled = false
		world_environment.environment.fog_enabled = false
	var sun := get_node_or_null("Sun") as DirectionalLight3D
	if sun != null:
		sun.shadow_enabled = false


func _set_web_pointer_lock_wanted(wanted: bool) -> void:
	if OS.has_feature("web"):
		JavaScriptBridge.eval("window.fpsCoachWantLock = %s;" % ("true" if wanted else "false"), true)


func _set_actors_active(active: bool) -> void:
	var mode := Node.PROCESS_MODE_INHERIT if active else Node.PROCESS_MODE_DISABLED
	player.process_mode = mode
	enemy.process_mode = mode
	# Health bars and crosshair only belong on screen during a match (they would
	# peek out from behind the menu and report otherwise).
	var in_match := _state == MatchState.PLAYING or _state == MatchState.PAUSED or _state == MatchState.TRAINING
	for hud_name in ["CombatHUD", "CrosshairUI"]:
		var hud := get_node_or_null(hud_name) as CanvasLayer
		if hud != null:
			hud.visible = in_match


var _web_stats_elapsed := 0.0


func _publish_web_stats(delta: float) -> void:
	# Lightweight diagnostics for the browser build (read window.fpsCoachStats).
	_web_stats_elapsed += delta
	if _web_stats_elapsed < 1.0:
		return
	_web_stats_elapsed = 0.0
	JavaScriptBridge.eval("window.fpsCoachStats = {fps: %d, physics_tps: %d, time_scale: %.2f, round_elapsed: %.1f, msec: %d};" % [
		Engine.get_frames_per_second(), Engine.physics_ticks_per_second, Engine.time_scale, _round_elapsed_seconds, Time.get_ticks_msec(),
	], true)


func _process(delta: float) -> void:
	if OS.has_feature("web"):
		_publish_web_stats(delta)
	if _state != MatchState.PLAYING:
		return
	_capture_grace_seconds = maxf(_capture_grace_seconds - delta, 0.0)
	# Esc (or the browser dropping pointer lock) pauses the match.
	if pause_when_mouse_released and not _demo_mode and Input.mouse_mode != Input.MOUSE_MODE_CAPTURED and _capture_grace_seconds <= 0.0:
		_pause_match()
		return
	_live_tip_elapsed_seconds += delta
	if not _round_is_resetting:
		_round_elapsed_seconds += delta
		match_ui.set_round_info(_round_index, enemy.get_active_scripted_profile(), enemy.scripted_profile == "adaptive", maxf(round_time_limit_seconds - _round_elapsed_seconds, 0.0), enemy.archetype)
		if round_time_limit_seconds > 0.0 and _round_elapsed_seconds >= round_time_limit_seconds:
			_end_round_draw()


func _end_round_draw() -> void:
	_round_is_resetting = true
	gameplay_logs.log_event("round_ended", {
		"round_index": _round_index,
		"dead_actor_id": "",
		"killer_id": "",
		"end_reason": "timeout",
		"enemy_position": _vec3_to_dict(enemy.global_position),
		"player_position": _vec3_to_dict(player.global_position),
	})
	_record_player_skill_round("", "", "timeout")
	match_ui.show_round_result("Time! Round drawn", Color(0.85, 0.85, 0.85))
	var match_id := _match_id
	await get_tree().create_timer(match_round_reset_delay_seconds).timeout
	if match_id == _match_id:
		_advance_interactive_match()


func _handle_interactive_round_end(killer_id: String, dead_actor_id: String) -> void:
	if dead_actor_id == "enemy":
		_player_round_wins += 1
		match_ui.show_round_result("Target down" if _is_drill() else "Round won", Color(0.35, 0.85, 1.0))
	elif dead_actor_id == "player":
		_enemy_round_wins += 1
		match_ui.show_round_result("Round lost", Color(1.0, 0.4, 0.35))
	match_ui.set_score(_player_round_wins, _enemy_round_wins, rounds_to_win)
	var match_id := _match_id
	await get_tree().create_timer(match_round_reset_delay_seconds).timeout
	if match_id == _match_id:
		_advance_interactive_match()


func _advance_interactive_match() -> void:
	if _state == MatchState.MENU or _state == MatchState.MATCH_OVER:
		return
	if (
		_player_round_wins >= rounds_to_win
		or _enemy_round_wins >= rounds_to_win
		or _match_rounds.size() >= max_rounds_per_match
	):
		_finish_match()
		return
	_reset_round()


func _finish_match() -> void:
	_set_web_pointer_lock_wanted(false)
	_state = MatchState.MATCH_OVER
	_set_actors_active(false)
	Input.mouse_mode = Input.MOUSE_MODE_VISIBLE
	var stats := _build_match_stats()
	var report := _coach.build_report(stats)
	gameplay_logs.log_event("match_finished", {"stats": stats, "coaching": report})
	match_ui.show_report(stats, report, OS.has_feature("web"), gameplay_logs.get_log_path())


func _build_match_stats() -> Dictionary:
	var hits := 0
	var misses := 0
	var damage_dealt := 0
	var damage_taken := 0
	var duration_total := 0.0
	for entry in _match_rounds:
		hits += int(entry["hits"])
		misses += int(entry["misses"])
		damage_dealt += int(entry["damage_dealt"])
		damage_taken += int(entry["damage_taken"])
		duration_total += float(entry["duration_sec"])
	var shots := hits + misses
	var enemy_shots := _match_enemy_hits + _match_enemy_misses
	var decided := _player_round_wins + _enemy_round_wins
	return {
		"player_round_wins": _player_round_wins,
		"enemy_round_wins": _enemy_round_wins,
		"rounds_played": _match_rounds.size(),
		"hit_rate": float(hits) / float(shots) if shots > 0 else 0.0,
		"shots": shots,
		"hits": hits,
		"win_rate": float(_player_round_wins) / float(decided) if decided > 0 else 0.0,
		"enemy_hit_rate": float(_match_enemy_hits) / float(enemy_shots) if enemy_shots > 0 else 0.0,
		"damage_dealt": damage_dealt,
		"damage_taken": damage_taken,
		"damage_differential": damage_dealt - damage_taken,
		"survival_time_sec": duration_total / float(_match_rounds.size()) if _match_rounds.size() > 0 else 0.0,
		"danger_rate": float(_match_danger_checks) / float(_match_macro_checks) if _match_macro_checks > 0 else 0.0,
		"early_damage_rounds": _match_early_damage_rounds.duplicate(),
		"difficulty_path": _match_difficulty_path.duplicate(),
		"enemy_profile": enemy.scripted_profile,
		"mode": str(_setup.get("mode", "duel")),
		"enemy_type": enemy.archetype,
	}


func _maybe_show_live_tip(macro_state: Dictionary) -> void:
	if _state != MatchState.PLAYING or _round_is_resetting:
		return
	_match_macro_checks += 1
	if bool(macro_state.get("player_in_danger", false)):
		_match_danger_checks += 1
	if not _coach_tips_enabled:
		return
	var decision := CoachingAgent.recommend_macro_decision(macro_state)
	var key := str(decision["decision"])
	# Only interrupt the player for calls that change what they should do.
	if not key in ["take_cover", "retreat", "push"]:
		return
	if key == _last_live_decision and _live_tip_elapsed_seconds < live_tip_cooldown_seconds * 2.0:
		return
	if _live_tip_elapsed_seconds < live_tip_cooldown_seconds:
		return
	_last_live_decision = key
	_live_tip_elapsed_seconds = 0.0
	match_ui.show_live_tip(key, str(decision["message"]))
	gameplay_logs.log_event("live_coaching_tip", {"round_index": _round_index, "decision": key, "message": decision["message"]})


func _on_download_log_requested() -> void:
	var path: String = gameplay_logs.get_log_path()
	var bytes := FileAccess.get_file_as_bytes(path)
	if OS.has_feature("web"):
		JavaScriptBridge.download_buffer(bytes, path.get_file(), "application/x-ndjson")
	else:
		OS.shell_open(ProjectSettings.globalize_path(path.get_base_dir()))


func _physics_process(delta: float) -> void:
	if _state != MatchState.PLAYING and _state != MatchState.TRAINING:
		return
	_update_baseline_timer(delta)
	_update_periodic_coaching_capture(delta)

	if behavior_sample_interval_frames <= 0:
		return
	if _round_is_resetting or player.health.is_dead or enemy.health.is_dead:
		return
	# Keep the sample rate the same in game seconds when the tick rate changes.
	var interval := maxi(1, roundi(behavior_sample_interval_frames * Engine.physics_ticks_per_second / 60.0))
	if Engine.get_physics_frames() % interval != 0:
		return

	_capture_line_of_sight_transition()
	_log_enemy_behavior_sample("periodic")


func _connect_actor_signals(actor_id: String, actor: Node3D, health: Health, weapon: RaycastWeapon) -> void:
	health.damaged.connect(_on_actor_damaged.bind(actor_id, actor))
	health.died.connect(_on_actor_died.bind(actor_id, actor))
	weapon.shot_fired.connect(_on_shot_fired)
	weapon.hit_landed.connect(_on_hit_landed)
	weapon.shot_missed.connect(_on_shot_missed)


func _start_round() -> void:
	_round_is_resetting = false
	_round_index += 1
	_round_start_time_msec = Time.get_unix_time_from_system() * 1000.0
	_current_player_hits = 0
	_current_player_misses = 0
	_current_player_damage_dealt = 0
	_current_player_damage_taken = 0
	_round_elapsed_seconds = 0.0
	_last_live_decision = ""
	_live_tip_elapsed_seconds = 999.0
	if match_ui != null and _state == MatchState.PLAYING:
		match_ui.clear_live_tip()
	if _state == MatchState.PLAYING:
		_match_difficulty_path.append(enemy.get_active_scripted_profile())

	gameplay_logs.log_event("round_started", {
		"round_index": _round_index,
		"player_position": _vec3_to_dict(player.global_position),
		"enemy_position": _vec3_to_dict(enemy.global_position),
		"active_scripted_profile": enemy.get_active_scripted_profile(),
		"active_scripted_player_profile": player.get_active_scripted_profile(),
		"active_enemy_ppo_difficulty": enemy.get_active_model_difficulty_profile(),
		"reward_profile": _reward_profile,
		"agent_role": _agent_role,
		"player_model_auto_fire": player.model_auto_fire_enabled,
	})


func _on_actor_damaged(amount: int, source_id: String, remaining_health: int, actor_id: String, actor: Node3D) -> void:
	gameplay_logs.log_event("actor_damaged", {
		"round_index": _round_index,
		"actor_id": actor_id,
		"source_id": source_id,
		"amount": amount,
		"remaining_health": remaining_health,
		"position": _vec3_to_dict(actor.global_position),
	})
	if actor_id == "player" and source_id == "enemy":
		_current_player_damage_taken += amount
		if _state == MatchState.PLAYING:
			match_ui.show_damage_flash()
		if (
			_state == MatchState.PLAYING
			and _round_elapsed_seconds < CoachingAgent.EARLY_DAMAGE_THRESHOLD_SEC
			and not _match_early_damage_rounds.has(_round_index)
		):
			_match_early_damage_rounds.append(_round_index)
	elif actor_id == "enemy" and source_id == "player":
		_current_player_damage_dealt += amount
	if actor_id == "player":
		_capture_player_frame("player_damaged")
	_log_enemy_behavior_sample("actor_damaged")


func _on_actor_died(source_id: String, actor_id: String, actor: Node3D) -> void:
	if _round_is_resetting:
		return

	_round_is_resetting = true

	gameplay_logs.log_event("round_ended", {
		"round_index": _round_index,
		"dead_actor_id": actor_id,
		"killer_id": source_id,
		"death_position": _vec3_to_dict(actor.global_position),
	})
	_capture_player_frame("round_ended_%s" % actor_id)
	_log_enemy_behavior_sample("round_ended")
	_record_player_skill_round(source_id, actor_id, "")

	if _state == MatchState.PLAYING or _state == MatchState.PAUSED:
		_handle_interactive_round_end(source_id, actor_id)
		return

	if training_mode or _is_enemy_training_active():
		_reset_round()
		return

	await get_tree().create_timer(round_reset_delay_seconds).timeout
	_reset_round()


func reset_round_for_training() -> void:
	# Godot RL Agents expects the environment to produce a fresh observation
	# quickly after reset. This bypasses the human-friendly visual delay.
	_round_is_resetting = true
	_reset_round()


func end_round_for_training_timeout() -> void:
	if _round_is_resetting:
		return

	_round_is_resetting = true
	gameplay_logs.log_event("round_ended", {
		"round_index": _round_index,
		"dead_actor_id": "",
		"killer_id": "",
		"end_reason": "timeout",
		"enemy_position": _vec3_to_dict(enemy.global_position),
		"player_position": _vec3_to_dict(player.global_position),
	})
	_log_enemy_behavior_sample("round_timeout")
	_record_player_skill_round("", "", "timeout")
	_reset_round()


func _reset_round() -> void:
	player.reset_for_round()
	enemy.reset_for_round()
	_start_round()


func _is_enemy_training_active() -> bool:
	return enemy.ai_controller != null and enemy.ai_controller.get("heuristic") == "model"


func _on_shot_fired(shooter_id: String, origin: Vector3, direction: Vector3) -> void:
	gameplay_logs.log_event("shot_fired", {
		"round_index": _round_index,
		"shooter_id": shooter_id,
		"origin": _vec3_to_dict(origin),
		"direction": _vec3_to_dict(direction),
	})
	if shooter_id == "enemy":
		_log_enemy_behavior_sample("shot_fired")


func _on_hit_landed(shooter_id: String, target_name: String, damage: int, hit_position: Vector3) -> void:
	gameplay_logs.log_event("shot_hit", {
		"round_index": _round_index,
		"shooter_id": shooter_id,
		"target_name": target_name,
		"damage": damage,
		"hit_position": _vec3_to_dict(hit_position),
	})
	if shooter_id == "enemy" or target_name == enemy.name:
		_log_enemy_behavior_sample("shot_hit")
	if shooter_id == "enemy":
		_match_enemy_hits += 1
	if shooter_id == "player":
		_current_player_hits += 1
		if _state == MatchState.PLAYING:
			match_ui.show_hit_marker(enemy.health.is_dead)
		_capture_player_frame("player_hit")


func _on_shot_missed(shooter_id: String, hit_position: Vector3) -> void:
	gameplay_logs.log_event("shot_missed", {
		"round_index": _round_index,
		"shooter_id": shooter_id,
		"end_position": _vec3_to_dict(hit_position),
	})
	if shooter_id == "enemy":
		_match_enemy_misses += 1
		_log_enemy_behavior_sample("shot_missed")
	elif shooter_id == "player":
		_current_player_misses += 1
		_capture_player_frame("player_missed")


func _on_enemy_shot_blocked(reason: String, aim_alignment: float, line_of_sight: bool, reaction_elapsed: float) -> void:
	gameplay_logs.log_event("enemy_shot_blocked", {
		"round_index": _round_index,
		"reason": reason,
		"aim_alignment": aim_alignment,
		"line_of_sight": line_of_sight,
		"reaction_elapsed": reaction_elapsed,
		"weapon_ready": enemy.weapon.can_shoot(),
	})
	_log_enemy_behavior_sample("shot_blocked_%s" % reason)


func _log_enemy_behavior_sample(reason: String) -> void:
	if gameplay_logs == null or player == null or enemy == null:
		return

	var enemy_forward := -enemy.global_basis.z
	gameplay_logs.log_event("enemy_behavior_sample", {
		"round_index": _round_index,
		"sample_reason": reason,
		"physics_frame": Engine.get_physics_frames(),
		"enemy_position": _vec3_to_dict(enemy.global_position),
		"player_position": _vec3_to_dict(player.global_position),
		"enemy_forward": _vec3_to_dict(enemy_forward),
		"enemy_velocity": _vec3_to_dict(enemy.velocity),
		"distance_to_player": enemy.get_distance_to_target(),
		"line_of_sight": enemy.has_line_of_sight_to_target(),
		"line_of_sight_elapsed": enemy.get_line_of_sight_elapsed(),
		"aim_alignment": enemy.get_aim_alignment(),
		"weapon_ready": enemy.weapon.can_shoot(),
		"enemy_health_fraction": enemy.health.get_health_fraction(),
		"player_health_fraction": player.health.get_health_fraction(),
		"is_model_controlled": enemy.is_model_controlled(),
		"scripted_profile": enemy.scripted_profile,
		"active_scripted_profile": enemy.get_active_scripted_profile(),
		"scripted_player_profile": player.scripted_profile,
		"active_scripted_player_profile": player.get_active_scripted_profile(),
		"enemy_ppo_difficulty": enemy.get_active_model_difficulty_profile(),
		"enemy_ppo_difficulty_config": enemy.get_model_difficulty_config(),
	})


func _capture_player_frame(reason: String) -> void:
	var macro_state := _build_macro_state(reason)
	gameplay_logs.log_event("macro_state", macro_state)
	_maybe_show_live_tip(macro_state)
	if player_frame_capture != null:
		player_frame_capture.request_capture(reason, _round_index)


func _build_macro_state(reason: String) -> Dictionary:
	var player_health_fraction := player.health.get_health_fraction()
	var enemy_health_fraction := enemy.health.get_health_fraction()
	var line_of_sight := enemy.has_line_of_sight_to_target()
	var nearest_cover_distance := _nearest_cover_distance_to_player()
	return {
		"round_index": _round_index,
		"reason": reason,
		"player_health_fraction": player_health_fraction,
		"enemy_health_fraction": enemy_health_fraction,
		"player_health_advantage": player_health_fraction - enemy_health_fraction,
		"distance_to_enemy": player.global_position.distance_to(enemy.global_position),
		"line_of_sight": line_of_sight,
		"nearest_cover_distance": nearest_cover_distance,
		"player_near_cover": nearest_cover_distance <= 4.5,
		"player_in_danger": line_of_sight and player_health_fraction <= 0.35,
		"enemy_is_low": enemy_health_fraction <= 0.35,
	}


func _capture_line_of_sight_transition() -> void:
	var line_of_sight := enemy.has_line_of_sight_to_target()
	if not _has_coaching_line_of_sight_sample:
		_last_coaching_line_of_sight = line_of_sight
		_has_coaching_line_of_sight_sample = true
		return
	if line_of_sight == _last_coaching_line_of_sight:
		return
	_last_coaching_line_of_sight = line_of_sight
	_capture_player_frame("line_of_sight_gained" if line_of_sight else "line_of_sight_lost")


func _update_periodic_coaching_capture(delta: float) -> void:
	if coaching_capture_interval_seconds <= 0.0 or _round_is_resetting:
		return
	_coaching_capture_elapsed_seconds += delta
	if _coaching_capture_elapsed_seconds < coaching_capture_interval_seconds:
		return
	_coaching_capture_elapsed_seconds = 0.0
	_capture_player_frame("tactical_interval")


func _nearest_cover_distance_to_player() -> float:
	var nearest := INF
	for cover in get_tree().get_nodes_in_group("cover"):
		if cover is Node3D:
			nearest = minf(nearest, player.global_position.distance_to((cover as Node3D).global_position))
	return nearest if nearest < INF else 999.0


func _record_player_skill_round(killer_id: String, dead_actor_id: String, end_reason: String) -> void:
	var round_duration_sec: float = maxf(0.0, ((Time.get_unix_time_from_system() * 1000.0) - _round_start_time_msec) / 1000.0)
	var entry := {
		"round_index": _round_index,
		"hits": _current_player_hits,
		"misses": _current_player_misses,
		"damage_dealt": _current_player_damage_dealt,
		"damage_taken": _current_player_damage_taken,
		"kills": 1 if killer_id == "player" else 0,
		"deaths": 1 if dead_actor_id == "player" else 0,
		"duration_sec": round_duration_sec,
		"end_reason": end_reason,
	}
	_player_skill_history.append(entry)
	_match_rounds.append(entry)
	while _player_skill_history.size() > adaptive_skill_window_rounds:
		_player_skill_history.pop_front()

	enemy.adapt_after_round(dead_actor_id == "enemy", dead_actor_id == "player", _current_player_damage_dealt)
	var summary := _build_player_skill_summary()
	var previous_ppo_difficulty := enemy.get_active_model_difficulty_profile()
	enemy.set_adaptive_skill_trend(str(summary["recent_trend"]))
	var enemy_trend := _invert_skill_trend(str(summary["recent_trend"]))
	player.set_scripted_enemy_trend(enemy_trend)
	summary["active_enemy_ppo_difficulty"] = enemy.get_active_model_difficulty_profile()
	summary["active_scripted_player_profile"] = player.get_active_scripted_profile()
	gameplay_logs.log_event("player_skill_updated", summary)
	if previous_ppo_difficulty != enemy.get_active_model_difficulty_profile():
		gameplay_logs.log_event("enemy_ppo_difficulty_changed", {
			"round_index": _round_index,
			"previous_profile": previous_ppo_difficulty,
			"active_profile": enemy.get_active_model_difficulty_profile(),
			"player_trend": summary["recent_trend"],
			"difficulty_config": enemy.get_model_difficulty_config(),
		})


func _build_player_skill_summary() -> Dictionary:
	var hits := 0
	var misses := 0
	var damage_dealt := 0
	var damage_taken := 0
	var kills := 0
	var deaths := 0
	var survival_time_total := 0.0

	for entry in _player_skill_history:
		hits += int(entry["hits"])
		misses += int(entry["misses"])
		damage_dealt += int(entry["damage_dealt"])
		damage_taken += int(entry["damage_taken"])
		kills += int(entry["kills"])
		deaths += int(entry["deaths"])
		survival_time_total += float(entry["duration_sec"])

	var total_shots := hits + misses
	var hit_rate := float(hits) / float(total_shots) if total_shots > 0 else 0.0
	var damage_diff := damage_dealt - damage_taken
	var survival_mean := survival_time_total / float(_player_skill_history.size()) if _player_skill_history.size() > 0 else 0.0
	var trend := _classify_player_skill_trend(hit_rate, damage_diff, kills, deaths)
	return {
		"round_index": _round_index,
		"window_rounds": _player_skill_history.size(),
		"hit_rate": hit_rate,
		"damage_dealt": damage_dealt,
		"damage_taken": damage_taken,
		"damage_diff": damage_diff,
		"kills": kills,
		"deaths": deaths,
		"survival_time_mean_sec": survival_mean,
		"recent_trend": trend,
		"active_scripted_profile": enemy.get_active_scripted_profile(),
		"active_scripted_player_profile": player.get_active_scripted_profile(),
		"active_enemy_ppo_difficulty": enemy.get_active_model_difficulty_profile(),
	}


func _classify_player_skill_trend(hit_rate: float, damage_diff: int, kills: int, deaths: int) -> String:
	if kills > deaths or (damage_diff > 50 and hit_rate >= 0.25):
		return "improving"
	if deaths > kills or (damage_diff < -50 and hit_rate < 0.2):
		return "struggling"
	return "stable"


func _invert_skill_trend(trend: String) -> String:
	if trend == "improving":
		return "struggling"
	if trend == "struggling":
		return "improving"
	return "stable"


func _apply_command_line_overrides() -> void:
	var args := _get_all_command_line_args()
	var index := 0
	while index < args.size():
		var key := str(args[index])
		var value := ""
		var step := 1
		if key.find("=") > -1:
			var key_value := key.split("=", false, 1)
			key = key_value[0]
			value = key_value[1] if key_value.size() > 1 else ""
		else:
			value = str(args[index + 1]) if index + 1 < args.size() else ""
			step = 2
		if key == "--baseline-profile" and value in ["easy", "medium", "hard", "adaptive"]:
			enemy.scripted_profile = value
			training_mode = true
			index += step
		elif key == "--scripted-player-profile" and value in ["human", "easy", "medium", "hard", "adaptive"]:
			player.scripted_profile = value
			training_mode = true
			index += step
		elif key == "--ppo-difficulty-profile" and value in ["easy", "medium", "hard", "adaptive"]:
			enemy.set_model_difficulty_profile(value)
			index += step
		elif key == "--baseline-duration-seconds" and value.is_valid_float():
			baseline_duration_seconds = maxf(float(value), 0.0)
			training_mode = true
			index += step
		elif key == "--reward-profile" and value in ["default", "damage", "timeout", "timeout_aim_assist", "volume_combat", "timeout_centered", "timeout_v2", "pressure", "range_los", "combined"]:
			_apply_reward_profile(value)
			index += step
		elif key == "--agent-role" and value in ["enemy", "player"]:
			_configure_agent_role(value)
			index += step
		else:
			index += 1


func _get_all_command_line_args() -> Array[String]:
	var all_args: Array[String] = []
	for argument in OS.get_cmdline_args():
		all_args.append(str(argument))
	for argument in OS.get_cmdline_user_args():
		all_args.append(str(argument))
	return all_args


func _apply_reward_profile(profile: String) -> void:
	_reward_profile = profile
	if enemy.ai_controller != null and enemy.ai_controller.has_method("apply_reward_profile"):
		enemy.ai_controller.apply_reward_profile(profile)
	if gameplay_logs != null:
		var reward_config: Dictionary = {}
		if enemy.ai_controller != null and enemy.ai_controller.has_method("get_reward_config"):
			reward_config = enemy.ai_controller.get_reward_config()
		gameplay_logs.log_event("reward_profile_configured", {
			"reward_profile": profile,
			"reward_config": reward_config,
		})


func _configure_agent_role(role: String) -> void:
	_agent_role = role
	if player.ai_controller == null or enemy.ai_controller == null:
		return
	if role == "player":
		player.ai_controller.control_mode = player.ai_controller.ControlModes.TRAINING
		enemy.ai_controller.control_mode = enemy.ai_controller.ControlModes.HUMAN
		training_mode = true
	else:
		player.ai_controller.control_mode = player.ai_controller.ControlModes.HUMAN
		enemy.ai_controller.control_mode = enemy.ai_controller.ControlModes.TRAINING
		training_mode = true


func _update_baseline_timer(delta: float) -> void:
	if baseline_duration_seconds <= 0.0:
		return
	_baseline_elapsed_seconds += delta
	if _baseline_elapsed_seconds < baseline_duration_seconds:
		return
	gameplay_logs.log_event("baseline_finished", {
		"duration_seconds": baseline_duration_seconds,
		"scripted_profile": enemy.scripted_profile,
		"active_scripted_profile": enemy.get_active_scripted_profile(),
	})
	get_tree().quit()


func _vec3_to_dict(value: Vector3) -> Dictionary:
	return {
		"x": value.x,
		"y": value.y,
		"z": value.z,
	}
