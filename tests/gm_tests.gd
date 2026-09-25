extends SceneTree

## SCULMM Game Master test battery — Phase 4 (LLM Game Master).
## Run headless:
##   Godot_v4.6.1-stable_win64_console.exe --headless --path <project> \
##     --script res://tests/gm_tests.gd
## Exits 0 when all checks pass, 1 otherwise.

var _passed: int = 0
var _failed: int = 0
var _ran: bool = false
var _captured: Dictionary = {}


func _process(_delta: float) -> bool:
	if _ran:
		return true
	_ran = true

	print("=== SCULMM GAME MASTER TESTS (PHASE 4) ===")
	_test_vocabulary_accepts_known()
	_test_vocabulary_rejects_unknown()
	_test_vocabulary_parses_args()
	_test_vocabulary_prompt()
	_test_gm_prompt_build()
	_test_parser_gm_shape()
	_test_state_change_validation()
	_test_full_pipeline_mock()

	print("=== RESULTS: %d passed, %d failed ===" % [_passed, _failed])
	quit(1 if _failed > 0 else 0)
	return true


func _check(name: String, ok: bool, detail: String = "") -> void:
	if ok:
		_passed += 1
		print("PASS: %s" % name)
	else:
		_failed += 1
		print("FAIL: %s %s" % [name, ("— " + detail) if detail != "" else ""])


func _make_vocabulary() -> RefCounted:
	var vocab: RefCounted = RefCounted.new()
	vocab.set_script(load("res://scripts/script_vocabulary.gd"))
	return vocab


# 1. Every command in the vocabulary validates
func _test_vocabulary_accepts_known() -> void:
	var vocab := _make_vocabulary()
	if vocab.get_script() == null:
		_check("script_vocabulary.gd loads", false)
		return
	_check("script_vocabulary.gd loads", true)
	var samples := [
		"walk_to door",
		"say innkeeper \"Welcome, stranger.\"",
		"say innkeeper Welcome stranger",
		"narrate The wind howls outside.",
		"set_flag door_open true",
		"give_item rusty_key",
		"take_item rusty_key",
		"change_room village",
		"play_animation idle",
		"play_sound creak",
		"set_npc_mood innkeeper friendly",
		"spawn_object barrel 2,0,1",
		"remove_object barrel",
		"cutscene_start",
		"cutscene_end",
	]
	for cmd in samples:
		if not vocab.validate(cmd):
			_check("validates '%s'" % cmd, false, vocab.get_rejection_reason(cmd))
	_check("all 14 vocabulary commands validate", true)

	# Wrong argument counts must fail
	var bad_counts := ["walk_to", "say innkeeper", "narrate", "set_flag door_open",
			"set_npc_mood innkeeper", "spawn_object barrel", "cutscene_start now",
			"cutscene_end later", "give_item rusty key", "walk_to door now"]
	var all_rejected := true
	for cmd in bad_counts:
		if vocab.validate(cmd):
			all_rejected = false
			_check("rejects bad arity '%s'" % cmd, false, "was accepted")
	_check("wrong argument counts rejected", all_rejected)

	# Case tolerance on the action word only
	_check("action word case-tolerant", vocab.validate("Walk_To door"))


# 2. Unknown commands are rejected
func _test_vocabulary_rejects_unknown() -> void:
	var vocab := _make_vocabulary()
	var rejects := {
		"summon dragon": "unknown command",
		"fly_to moon": "unknown command",
		"": "empty command",
		"   ": "empty command",
	}
	var ok := true
	for cmd in rejects:
		if vocab.validate(cmd):
			ok = false
			_check("rejects '%s'" % cmd, false, "was accepted")
		elif vocab.get_rejection_reason(cmd) == "":
			ok = false
	_check("unknown commands rejected", ok)
	_check("unknown command reports reason", vocab.get_rejection_reason("summon dragon").contains("unknown command"))
	_check("parse of unknown command is empty", vocab.parse("summon dragon").is_empty())


# 3. Arguments parse into named fields
func _test_vocabulary_parses_args() -> void:
	var vocab := _make_vocabulary()

	var walk: Dictionary = vocab.parse("walk_to door")
	_check("walk_to parses", walk.get("action", "") == "walk_to" and walk.get("args", {}).get("target", "") == "door", str(walk))

	var say: Dictionary = vocab.parse("say innkeeper \"Welcome, stranger.\"")
	_check("say parses quoted text", say.get("args", {}).get("speaker", "") == "innkeeper"
			and say.get("args", {}).get("text", "") == "Welcome, stranger.", str(say))

	var say2: Dictionary = vocab.parse("say innkeeper Welcome stranger")
	_check("say joins unquoted text", say2.get("args", {}).get("text", "") == "Welcome stranger", str(say2))

	var narrate: Dictionary = vocab.parse("narrate The wind howls outside.")
	_check("narrate parses text", narrate.get("args", {}).get("text", "") == "The wind howls outside.", str(narrate))

	var flag: Dictionary = vocab.parse("set_flag door_open true")
	_check("set_flag coerces bool", flag.get("args", {}).get("name", "") == "door_open"
			and flag.get("args", {}).get("value") == true, str(flag))

	var flag_num: Dictionary = vocab.parse("set_flag riddle_count 3")
	_check("set_flag coerces int", flag_num.get("args", {}).get("value") == 3, str(flag_num))

	var mood: Dictionary = vocab.parse("set_npc_mood innkeeper friendly")
	_check("set_npc_mood parses", mood.get("args", {}).get("npc", "") == "innkeeper"
			and mood.get("args", {}).get("mood", "") == "friendly", str(mood))

	var spawn: Dictionary = vocab.parse("spawn_object barrel 2,0,1")
	_check("spawn_object parses", spawn.get("args", {}).get("id", "") == "barrel"
			and spawn.get("args", {}).get("pos", "") == "2,0,1", str(spawn))

	var cs: Dictionary = vocab.parse("cutscene_start")
	_check("cutscene_start parses empty", cs.get("action", "") == "cutscene_start" and cs.get("args", {}).is_empty(), str(cs))


# 4. The vocabulary prompt lists everything the LLM needs
func _test_vocabulary_prompt() -> void:
	var vocab := _make_vocabulary()
	var prompt: String = vocab.get_vocabulary_prompt()
	var missing: Array = []
	for cmd in vocab.get_command_names():
		if not prompt.contains(cmd):
			missing.append(cmd)
	_check("vocabulary prompt lists all commands", missing.is_empty(), str(missing))
	_check("vocabulary prompt shows usages", prompt.contains("walk_to <target>")
			and prompt.contains("say <speaker> <text>") and prompt.contains("set_flag <name> <value>"))


# 5. Game Master builds a valid prompt
func _test_gm_prompt_build() -> void:
	var pb: Node = Node.new()
	pb.set_script(load("res://core/prompt_builder.gd"))
	var gs: Node = root.get_node("/root/GameState")

	var messages: Array = pb.build_gm_messages("examine", "chest", gs)

	_check("gm prompt: system + context + action present", messages.size() >= 3, "size=%d" % messages.size())
	var sys: Dictionary = messages[0]
	_check("gm prompt: first message is system", sys.get("role", "") == "system")
	var content: String = sys.get("content", "")
	_check("gm prompt: GM role law", content.contains("You are the Game Master of a point-and-click adventure"))
	_check("gm prompt: strict JSON instruction", content.contains("Respond ONLY with valid JSON") and content.contains("no markdown"))
	_check("gm prompt: includes script vocabulary", content.contains("walk_to <target>") and content.contains("set_npc_mood <npc> <mood>")
			and content.contains("cutscene_start") and content.contains("change_room <room_id>"))
	_check("gm prompt: shows scripts array in format", content.contains("\"scripts\": [") and content.contains("\"npc_dialog\": ["))

	var world: Dictionary = messages[1]
	_check("gm prompt: world state is system message", world.get("role", "") == "system"
			and world.get("content", "").contains("The Rusty Anchor Tavern"))

	var last: Dictionary = messages[messages.size() - 1]
	_check("gm prompt: current action is last user message", last.get("role", "") == "user"
			and last.get("content", "").contains("Examine") and last.get("content", "").contains("Old Chest"))

	# Last 3 interactions only
	gs.action_history.clear()
	for i in range(5):
		gs.add_to_history("user", "Player turn %d" % i)
		gs.add_to_history("assistant", "GM reply %d" % i)
	var messages2: Array = pb.build_gm_messages("examine", "chest", gs)
	var history: Array = messages2.slice(2, messages2.size() - 1)
	_check("gm prompt: last 3 interactions = 6 messages", history.size() == 6, "size=%d" % history.size())
	_check("gm prompt: history starts at 3rd-last user turn", str(history[0].get("content", "")) == "Player turn 2"
			and str(history[1].get("content", "")) == "GM reply 2", str(history[0]))
	_check("gm prompt: action message still last", messages2[messages2.size() - 1].get("role", "") == "user")
	gs.action_history.clear()
	pb.free()


# 6. Response parser handles the GM JSON shape
func _test_parser_gm_shape() -> void:
	var parser: Node = Node.new()
	parser.set_script(load("res://core/response_parser.gd"))

	var raw := """```json
	{
		"narration": "The stranger looks up.",
		"scripts": ["walk_to door", "play_sound creak", "", 42, "summon dragon"],
		"npc_dialog": [
			{"speaker": "innkeeper", "text": "Welcome."},
			{"speaker": "", "text": "orphan"},
			{"speaker": "ghost", "text": ""},
			{"text": "no speaker"},
			"junk"
		],
		"state_changes": {"flags": {"met_stranger": true}},
		"image_requests": []
	}
	```"""
	var parsed: Dictionary = parser.parse_response(raw)
	_check("parser: narration survives fences", parsed.get("narration", "") == "The stranger looks up.")
	_check("parser: scripts normalized to strings", parsed.get("scripts", []) == ["walk_to door", "play_sound creak", "summon dragon"],
			str(parsed.get("scripts", [])))
	_check("parser: npc_dialog normalized", parsed.get("npc_dialog", []) == [{"speaker": "innkeeper", "text": "Welcome."}],
			str(parsed.get("npc_dialog", [])))
	_check("parser: state_changes still normalized", parsed.get("state_changes", {}).get("flags", {}).get("met_stranger", false) == true)

	var junk: Dictionary = parser.parse_response("the orc grunts and looks away")
	_check("parser: junk fallback has empty scripts", junk.get("scripts", []) == [] and junk.get("npc_dialog", []) == [])
	parser.free()


# 7. State changes are validated before applying
func _test_state_change_validation() -> void:
	var gs: Node = root.get_node("/root/GameState")

	var report: Dictionary = gs.apply_state_changes([
		{"flag": "gm_test_flag", "value": true},
		{"warp": "moon"},
		{},
		"not a dict",
		{"flag": "", "value": true},
		{"room": "atlantis"},
		{"npc": "dragon_boss", "props": {"mood": "angry"}},
		{"npc": "innkeeper", "props": {"mood": "friendly"}},
		{"item": "gm_test_item", "action": "give"},
		{"item": "gm_test_item", "action": "borrow"},
		{"flag": "mixed", "room": "village"},
	])
	_check("valid changes applied", report.get("applied", []).size() == 3, str(report))
	_check("invalid changes rejected", report.get("rejected", []).size() == 8, str(report.get("rejected", [])))
	_check("known flag applied", gs.has_flag("gm_test_flag") == true)
	_check("unknown state key rejected", gs.flags.has("warp") == false and not gs.flags.has("mixed"))
	_check("unknown room rejected", gs.current_room == "tavern")
	_check("unknown npc rejected", gs.npc_states.has("dragon_boss") == false)
	_check("known npc mood applied", gs.npc_states.get("innkeeper", {}).get("mood", "") == "friendly")
	_check("item given", "gm_test_item" in gs.inventory)

	# Room change applies when the room exists — then restore
	var room_report: Dictionary = gs.apply_state_changes([{"room": "village"}])
	_check("known room applied", room_report.get("rejected", []).is_empty() and gs.current_room == "village")
	gs.apply_state_changes([{"room": "tavern"}])

	# Cleanup so other batteries start clean
	gs.remove_from_inventory("gm_test_item")
	gs.flags.erase("gm_test_flag")
	gs.npc_states.erase("innkeeper")


# 8. A mock LLM response flows through the full pipeline
class MockLLM:
	extends Node

	signal response_received(raw_text: String)
	signal request_failed(error: String)
	signal request_status(status: String)

	var canned_response: String = ""
	var last_messages: Array = []

	func send_prompt(messages: Array) -> void:
		last_messages = messages
		response_received.emit(canned_response)

	func is_busy() -> bool:
		return false


func _on_pipeline_result(result: Dictionary) -> void:
	_captured = result


func _test_full_pipeline_mock() -> void:
	var gs: Node = root.get_node("/root/GameState")

	var pb: Node = Node.new()
	pb.set_script(load("res://core/prompt_builder.gd"))
	var parser: Node = Node.new()
	parser.set_script(load("res://core/response_parser.gd"))

	var mock := MockLLM.new()
	root.add_child(mock)
	mock.canned_response = JSON.stringify({
		"narration": "The door creaks open, revealing a dusty tavern.",
		"scripts": ["walk_to door", "play_sound creak", "set_flag door_open true", "summon dragon"],
		"npc_dialog": [
			{"speaker": "innkeeper", "text": "Welcome, stranger."},
			{"speaker": "ghost", "text": ""}
		],
		"state_changes": {
			"flags": {"door_open": true},
			"inventory_add": ["rusty_key"],
			"new_room": "atlantis",
			"npc_updates": {"innkeeper": {"mood": "cheerful"}}
		},
		"image_requests": [{"type": "icon", "id": "rusty_key", "prompt": "a rusty iron key", "size": 64}]
	})

	var gm: RefCounted = RefCounted.new()
	gm.set_script(load("res://scripts/game_master.gd"))
	gm.setup(mock, parser, pb, gs)
	gm.interaction_completed.connect(_on_pipeline_result)

	var ret: Dictionary = gm.process_interaction("use", "door", {"raw_input": "use door"})
	_check("pipeline: mock client completes synchronously", ret.has("narration"), str(ret.keys()))
	_check("pipeline: completion signal fired", _captured.get("narration", "") == ret.get("narration", ""))
	_check("pipeline: mock received gm prompt", mock.last_messages.size() >= 3
			and mock.last_messages[mock.last_messages.size() - 1].get("role", "") == "user")

	_check("pipeline: narration passed through", ret.get("narration", "") == "The door creaks open, revealing a dusty tavern.")
	_check("pipeline: only valid scripts kept", ret.get("scripts", []) == ["walk_to door", "play_sound creak", "set_flag door_open true"],
			str(ret.get("scripts", [])))
	_check("pipeline: invalid script rejected and logged", ret.get("rejected_scripts", []).size() == 1
			and ret.rejected_scripts[0].get("command", "") == "summon dragon", str(ret.get("rejected_scripts", [])))

	# state apply — flag from script AND dict dedupes to one application
	var flag_applies := 0
	for change in ret.get("applied_changes", []):
		if change is Dictionary and change.get("flag", "") == "door_open":
			flag_applies += 1
	_check("pipeline: duplicate flag proposals deduped", flag_applies == 1, "count=%d" % flag_applies)
	_check("pipeline: flag applied to state", gs.has_flag("door_open") == true)
	_check("pipeline: item added to inventory", "rusty_key" in gs.inventory)
	_check("pipeline: npc mood applied", gs.npc_states.get("innkeeper", {}).get("mood", "") == "cheerful")

	# hallucinated room rejected by the engine
	var room_rejected := false
	for rej in ret.get("rejected_changes", []):
		if rej.get("change", {}).get("room", "") == "atlantis":
			room_rejected = true
	_check("pipeline: hallucinated room rejected", room_rejected and gs.current_room == "tavern")

	_check("pipeline: npc dialog normalized", ret.get("npc_dialog", []) == [{"speaker": "innkeeper", "text": "Welcome, stranger."}],
			str(ret.get("npc_dialog", [])))
	_check("pipeline: image requests passed through", ret.get("image_requests", []).size() == 1)
	_check("pipeline: narration recorded in history",
			gs.action_history.size() > 0 and gs.action_history[gs.action_history.size() - 1].get("content", "") == ret.get("narration", ""))

	# busy guard + unset guard
	gm._busy = true
	var second: Dictionary = gm.process_interaction("examine", "chest", {})
	_check("pipeline: busy guard returns error", second.has("error"), str(second))
	gm._busy = false

	var bare: RefCounted = RefCounted.new()
	bare.set_script(load("res://scripts/game_master.gd"))
	var unset: Dictionary = bare.process_interaction("use", "door", {})
	_check("pipeline: unset GameMaster returns error", unset.has("error"), str(unset))

	# Cleanup
	gs.flags.erase("door_open")
	gs.remove_from_inventory("rusty_key")
	gs.npc_states.erase("innkeeper")
	gs.action_history.clear()
	mock.queue_free()
	pb.free()
	parser.free()
