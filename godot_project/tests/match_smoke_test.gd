extends SceneTree

## Headless end-to-end check of the interactive match flow.
##
## Plays full matches with a scripted bot in the player's seat and asserts the
## match ends with a coaching report. Run from the repository root:
##   godot --headless --path godot_project --script res://tests/match_smoke_test.gd

const TIMEOUT_SECONDS := 1000.0  # game seconds (time is scaled 4x)

var _failures: Array[String] = []


func _initialize() -> void:
	_run.call_deferred()


func _run() -> void:
	_check_coaching_agent()
	for bot_profile in ["hard", "medium"]:
		await _play_match(bot_profile)
	await _play_match("hard", {"mode": "targets", "enemy_type": "strafer", "difficulty": "beginner", "rounds": 3})
	_check_human_adaptation()
	if _failures.is_empty():
		print("SMOKE TEST PASSED")
		quit(0)
	else:
		for failure in _failures:
			printerr("FAIL: ", failure)
		quit(1)


func _check_coaching_agent() -> void:
	var coach := CoachingAgent.new()
	_expect(coach.passage_count() >= 10, "knowledge base loaded (%d passages)" % coach.passage_count())
	var report := coach.build_report({
		"hit_rate": 0.1, "win_rate": 0.0, "enemy_hit_rate": 0.8,
		"damage_differential": -400, "danger_rate": 0.5, "early_damage_rounds": [1, 2],
	})
	var tips := {}
	for item in report["action_items"]:
		_expect(not str(item["tip"]).is_empty(), "action item %s has a tip" % item["signal"])
		tips[item["tip"]] = true
	_expect(tips.size() == report["action_items"].size(), "tips are not repeated")
	_expect(report["action_items"][0]["signal"] == "accuracy", "accuracy flagged first")
	var decision := CoachingAgent.recommend_macro_decision({
		"player_health_fraction": 0.2, "enemy_health_fraction": 0.9,
		"line_of_sight": true, "player_near_cover": true,
	})
	_expect(decision["decision"] == "take_cover", "low + visible -> take cover")


func _check_human_adaptation() -> void:
	var scene: Node = load("res://scenes/main.tscn").instantiate()
	root.add_child(scene)
	var enemy: EnemyController = scene.enemy
	enemy.configure_for_human("adaptive", "balanced", true)
	_expect(enemy.get_active_scripted_profile() == "easy", "adaptive starts on easy")
	enemy.adapt_after_round(false, true, 34)
	_expect(enemy.get_active_scripted_profile() == "beginner", "one lost round steps down")
	enemy.adapt_after_round(true, false, 100)
	_expect(enemy.get_active_scripted_profile() == "beginner", "one win does not step up")
	enemy.adapt_after_round(true, false, 100)
	_expect(enemy.get_active_scripted_profile() == "easy", "two wins in a row step up")
	enemy.adapt_after_round(true, false, 100)
	enemy.adapt_after_round(true, false, 100)
	enemy.adapt_after_round(false, true, 0)
	_expect(enemy.get_active_scripted_profile() == "beginner", "a lost round with no hits steps down two")
	scene.queue_free()


func _play_match(bot_profile: String, setup := {}) -> void:
	var scene: Node = load("res://scenes/main.tscn").instantiate()
	scene.pause_when_mouse_released = false
	scene.round_reset_delay_seconds = 0.2
	scene.match_round_reset_delay_seconds = 0.2
	root.add_child(scene)
	await process_frame
	Engine.time_scale = 4.0
	Engine.physics_ticks_per_second = 240

	var ui: MatchUI = scene.match_ui
	var player: PlayerController = scene.player
	# Demo mode puts a bot in the player's seat; then override its skill level.
	var full_setup := MatchUI.default_setup()
	full_setup.merge(setup, true)
	ui.demo_requested.emit(full_setup)
	var label := bot_profile if setup.is_empty() else "%s bot, %s" % [bot_profile, full_setup["mode"]]
	player.scripted_profile = bot_profile

	var report_seen := [false]
	var elapsed := 0.0
	while elapsed < TIMEOUT_SECONDS:
		await process_frame
		elapsed += get_root().get_process_delta_time()
		if scene._state == scene.MatchState.MATCH_OVER:
			report_seen[0] = true
			break

	_expect(report_seen[0], "[%s] match finished" % label)
	if report_seen[0]:
		var stats: Dictionary = scene._build_match_stats()
		var report: Dictionary = scene._coach.build_report(stats)
		print("[%s] score %d:%d, draws %d, rounds %d, accuracy %.0f%%, difficulty path %s" % [
			label, stats["player_round_wins"], stats["enemy_round_wins"],
			stats["rounds_played"] - stats["player_round_wins"] - stats["enemy_round_wins"], stats["rounds_played"],
			float(stats["hit_rate"]) * 100.0, stats["difficulty_path"],
		])
		print("  summary: ", report["summary"])
		for item in report["action_items"]:
			print("  [%s] %s  (why: %s)" % [item["priority"], item["tip"], item["signal_reason"]])
		var finished_by_score: bool = maxi(stats["player_round_wins"], stats["enemy_round_wins"]) == scene.rounds_to_win
		var finished_by_cap: bool = stats["rounds_played"] == scene.max_rounds_per_match
		_expect(finished_by_score or finished_by_cap, "[%s] match ended by score or round cap" % label)
		_expect(ui._report.visible, "[%s] report screen visible" % label)
		var log_text := FileAccess.get_file_as_string(scene.gameplay_logs.get_log_path())
		_expect(log_text.contains("\"match_finished\""), "[%s] log contains match_finished" % label)

	Engine.time_scale = 1.0
	Engine.physics_ticks_per_second = 60
	scene.queue_free()
	await process_frame


func _expect(condition: bool, message: String) -> void:
	if condition:
		print("ok   ", message)
	else:
		_failures.append(message)
