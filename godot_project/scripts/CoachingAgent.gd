extends RefCounted
class_name CoachingAgent

## In-game port of the Python coaching agent (coaching/agent_workflow.py).
##
## The browser build cannot run Python, so the same pipeline runs here:
## session stats -> weakness signals -> one retrieval query per signal ->
## grounded action items from the shared knowledge base (coaching/tips.md,
## kept identical to coaching/knowledge/tips.md by a Python test).
## Thresholds and queries mirror the Python implementation.

const KNOWLEDGE_PATH := "res://coaching/tips.md"
const EARLY_DAMAGE_THRESHOLD_SEC := 8.0

const SIGNAL_QUERIES := {
	"accuracy": "crosshair aim pre-aim burst recoil first shot accuracy",
	"exposure": "cover open lanes reposition retreat after contact",
	"damage_trade": "low-percentage fights break line of sight reset survival",
	"losing_rounds": "decision making angle timing hold cover information",
	"early_damage": "pre-aim angles before peeking cover re-peek",
	"consistency": "isolate one skill per block measurable goals practice",
}

var _passages: Array[String] = []
var _search_tokens: Array[PackedStringArray] = []
var _doc_freq: Dictionary = {}
var _token_regex := RegEx.new()


func _init() -> void:
	_token_regex.compile("[a-zA-Z0-9_]+")
	_load_knowledge()


# --- Retrieval (port of coaching/retrieval.py) -------------------------------

func _load_knowledge() -> void:
	var file := FileAccess.open(KNOWLEDGE_PATH, FileAccess.READ)
	if file == null:
		push_warning("CoachingAgent: knowledge base not found at %s" % KNOWLEDGE_PATH)
		return
	var raw := file.get_as_text().replace("\r\n", "\n")
	var heading := ""
	for chunk_raw in raw.split("\n\n"):
		var chunk := chunk_raw.strip_edges()
		if chunk.is_empty():
			continue
		var lines := chunk.split("\n")
		var all_headings := true
		for line in lines:
			if not line.strip_edges().begins_with("#"):
				all_headings = false
		if all_headings:
			heading = lines[lines.size() - 1].lstrip("#").strip_edges()
			continue
		var bullets: Array[String] = []
		for line in lines:
			var stripped := line.strip_edges()
			if stripped.begins_with("- ") or stripped.begins_with("* "):
				bullets.append(stripped.substr(2).strip_edges())
		var items: Array[String] = bullets if bullets.size() == lines.size() else [chunk]
		for item in items:
			_passages.append(item)
			_search_tokens.append(tokenize("%s %s" % [heading, item]))
	for tokens in _search_tokens:
		var seen := {}
		for token in tokens:
			if not seen.has(token):
				seen[token] = true
				_doc_freq[token] = int(_doc_freq.get(token, 0)) + 1


func tokenize(text: String) -> PackedStringArray:
	var tokens := PackedStringArray()
	for match in _token_regex.search_all(text):
		tokens.append(match.get_string().to_lower())
	return tokens


func _idf(token: String) -> float:
	var num_docs := float(_passages.size())
	return log((1.0 + num_docs) / (1.0 + float(_doc_freq.get(token, 0)))) + 1.0


func retrieve(query: String) -> Array:
	## Returns [[score, passage], ...] sorted best first.
	var query_tokens := tokenize(query)
	var scored: Array = []
	for i in _passages.size():
		var tf := {}
		for token in _search_tokens[i]:
			tf[token] = int(tf.get(token, 0)) + 1
		var score := 0.0
		for token in query_tokens:
			score += float(tf.get(token, 0)) * _idf(token)
		scored.append([score, _passages[i]])
	scored.sort_custom(func(a, b): return a[0] > b[0])
	return scored


func passage_count() -> int:
	return _passages.size()


# --- Live tactical advice (port of recommend_macro_decision) ------------------

static func recommend_macro_decision(macro_state: Dictionary) -> Dictionary:
	var player_health := float(macro_state.get("player_health_fraction", 1.0))
	var enemy_health := float(macro_state.get("enemy_health_fraction", 1.0))
	var advantage := float(macro_state.get("player_health_advantage", player_health - enemy_health))
	var line_of_sight := bool(macro_state.get("line_of_sight", false))
	var near_cover := bool(macro_state.get("player_near_cover", false))

	if player_health <= 0.35 and line_of_sight:
		var cover_phrase := "Use the nearby cover" if near_cover else "Break line of sight and retreat toward cover"
		return {"decision": "take_cover", "message": "%s now. You're low and still in the enemy's sight." % cover_phrase}
	if advantage <= -0.3:
		return {"decision": "retreat", "message": "Retreat and reset. The enemy has a big health advantage."}
	if enemy_health <= 0.35 and advantage >= 0.25 and line_of_sight:
		return {"decision": "push", "message": "Push now. The enemy is low and you have the advantage."}
	if not line_of_sight:
		return {"decision": "hold", "message": "Hold cover and gather information before re-engaging."}
	return {"decision": "engage", "message": "Take the fight from cover; be ready to disengage."}


# --- Post-match report (port of generate_coaching_feedback) -------------------

func build_report(stats: Dictionary) -> Dictionary:
	var hit_rate := float(stats.get("hit_rate", 0.0))
	var win_rate := float(stats.get("win_rate", 0.0))
	var enemy_hit_rate := float(stats.get("enemy_hit_rate", 0.0))
	var damage_diff := int(stats.get("damage_differential", 0))
	var danger_rate := float(stats.get("danger_rate", 0.0))
	var early_rounds: Array = stats.get("early_damage_rounds", [])

	var signals: Array = []
	if hit_rate < 0.2:
		signals.append(["accuracy", "Hit rate was %d%%" % roundi(hit_rate * 100.0), "high"])
	if enemy_hit_rate > 0.65 or danger_rate > 0.3:
		signals.append(["exposure", "Enemy landed %d%% of shots; you were low and exposed in %d%% of checks" % [roundi(enemy_hit_rate * 100.0), roundi(danger_rate * 100.0)], "high"])
	if damage_diff < -200:
		signals.append(["damage_trade", "Damage differential was %+d" % damage_diff, "high" if damage_diff < -500 else "medium"])
	if win_rate < 0.4:
		signals.append(["losing_rounds", "Won %d%% of rounds" % roundi(win_rate * 100.0), "high" if win_rate < 0.25 else "medium"])
	if not early_rounds.is_empty():
		signals.append(["early_damage", "Took damage within %ds of round start in rounds %s" % [int(EARLY_DAMAGE_THRESHOLD_SEC), _join_ints(early_rounds)], "medium"])
	if signals.is_empty():
		signals.append(["consistency", "No major weakness detected: keep it consistent", "low"])

	var used := {}
	var items: Array = []
	for signal_entry in signals:
		var tip := ""
		for candidate in retrieve(SIGNAL_QUERIES[signal_entry[0]]):
			if not used.has(candidate[1]):
				tip = candidate[1]
				break
		used[tip] = true
		items.append({"signal": signal_entry[0], "tip": tip, "signal_reason": signal_entry[1], "priority": signal_entry[2]})

	return {"summary": _build_summary(stats, items), "action_items": items}


func _build_summary(stats: Dictionary, items: Array) -> String:
	var win_rate := float(stats.get("win_rate", 0.0))
	var hit_rate := float(stats.get("hit_rate", 0.0))
	var damage_diff := int(stats.get("damage_differential", 0))
	var lines: Array[String] = []
	if win_rate >= 0.6:
		lines.append("You won %d%% of rounds: solid performance." % roundi(win_rate * 100.0))
	elif win_rate >= 0.4:
		lines.append("You won %d%% of rounds: room to improve consistency." % roundi(win_rate * 100.0))
	else:
		lines.append("You won %d%% of rounds: there are some clear areas to work on." % roundi(win_rate * 100.0))
	if hit_rate < 0.2:
		lines.append("Accuracy was low at %d%%; prioritize crosshair placement and burst control." % roundi(hit_rate * 100.0))
	elif hit_rate < 0.4:
		lines.append("Accuracy was %d%%: decent, but a tighter first shot will help." % roundi(hit_rate * 100.0))
	else:
		lines.append("Accuracy was strong at %d%%." % roundi(hit_rate * 100.0))
	if damage_diff < -200:
		lines.append("You took far more damage than you dealt (%+d); review positioning and trades." % damage_diff)
	for item in items:
		if item["priority"] == "high":
			lines.append("Top priority: %s" % item["tip"])
			break
	return " ".join(lines)


static func _join_ints(values: Array) -> String:
	var parts: Array[String] = []
	for value in values:
		parts.append(str(value))
	return ", ".join(parts)
