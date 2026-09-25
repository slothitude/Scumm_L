## The LLM Game Master orchestrator (Phase 4).
## Pipeline: verb+object -> prompt build -> LLM -> parse -> script validation
## -> state apply. Engine law #1: the LLM proposes, the engine validates —
## every script fragment is checked against ScriptVocabulary and every state
## change is checked by GameState; invalid proposals are rejected and logged.
## Validated script fragments are returned (and logged by game_manager) —
## their execution engine arrives with Phase 2's integration.

extends RefCounted

signal interaction_completed(result: Dictionary)
signal interaction_failed(error: String)

const SCRIPT_VOCABULARY_PATH := "res://scripts/script_vocabulary.gd"

var vocabulary: RefCounted
var llm_client: Node
var response_parser: Node
var prompt_builder: Node
var game_state: Node

var _busy: bool = false
var _pending_verb: String = ""
var _pending_object: String = ""
var _pending_context: Dictionary = {}
var _last_result: Dictionary = {}


## Inject the engine collaborators. llm_client is anything with
## send_prompt(messages) + response_received/request_failed signals —
## the real core/llm_client.gd or a mock in tests.
func setup(p_llm_client: Node, p_parser: Node, p_prompt_builder: Node, p_game_state: Node) -> void:
	llm_client = p_llm_client
	response_parser = p_parser
	prompt_builder = p_prompt_builder
	game_state = p_game_state

	vocabulary = RefCounted.new()
	vocabulary.set_script(load(SCRIPT_VOCABULARY_PATH))

	if llm_client != null and llm_client.has_signal("response_received"):
		if not llm_client.response_received.is_connected(_on_llm_response):
			llm_client.response_received.connect(_on_llm_response)
	if llm_client != null and llm_client.has_signal("request_failed"):
		if not llm_client.request_failed.is_connected(_on_llm_failed):
			llm_client.request_failed.connect(_on_llm_failed)


## Kick off one interaction. Builds the prompt, sends it, and returns either
## the finished result (synchronous/mock client) or a pending stub — the real
## result always arrives via interaction_completed.
func process_interaction(verb: String, object_id: String, context: Dictionary = {}) -> Dictionary:
	if llm_client == null or prompt_builder == null or response_parser == null or game_state == null:
		return {"error": "GameMaster not set up — call setup() first"}
	if _busy:
		return {"error": "GameMaster is busy"}

	_busy = true
	_pending_verb = verb
	_pending_object = object_id
	_pending_context = context.duplicate(true)

	var messages: Array = prompt_builder.build_gm_messages(verb, object_id, game_state)
	llm_client.send_prompt(messages)

	# A synchronous (mock) client completes inside send_prompt.
	if not _busy:
		return _last_result
	return {"status": "pending", "verb": verb, "object": object_id, "messages": messages}


## Synchronous path used by the async handler and by tests:
## raw LLM text -> parse -> validate -> apply -> result.
func _on_llm_response(raw_text: String) -> void:
	var result := _run_pipeline(raw_text)
	_last_result = result
	_busy = false
	interaction_completed.emit(result)


func _on_llm_failed(error: String) -> void:
	_busy = false
	print("[GameMaster] interaction failed: %s" % error)
	interaction_failed.emit(error)


func _run_pipeline(raw_text: String) -> Dictionary:
	var parsed: Dictionary = response_parser.parse_response(raw_text)
	var narration: String = parsed.get("narration", raw_text)

	# 1. Validate every script fragment against the vocabulary
	var valid_scripts: Array = []
	var rejected_scripts: Array = []
	for frag in parsed.get("scripts", []):
		var command := str(frag).strip_edges()
		if command == "":
			continue
		var reason: String = vocabulary.get_rejection_reason(command)
		if reason == "":
			valid_scripts.append(command)
		else:
			print("[GameMaster] REJECTED script: %s — %s" % [command, reason])
			rejected_scripts.append({"command": command, "reason": reason})

	# 2. NPC dialog (already normalized by the parser to {speaker, text})
	var npc_dialog: Array = parsed.get("npc_dialog", [])

	# 3. State changes — script fragments + explicit dict, merged and deduped
	var changes: Array = []
	for command in valid_scripts:
		changes.append_array(_changes_from_script(command))
	changes.append_array(_changes_from_dict(parsed.get("state_changes", {})))
	changes = _dedupe_changes(changes)

	# 4. Apply — GameState is the authority and rejects invalid changes
	var report: Dictionary = game_state.apply_state_changes(changes)

	game_state.add_to_history("assistant", narration)

	return {
		"verb": _pending_verb,
		"object": _pending_object,
		"context": _pending_context,
		"narration": narration,
		"scripts": valid_scripts,
		"rejected_scripts": rejected_scripts,
		"npc_dialog": npc_dialog,
		"state_changes": parsed.get("state_changes", {}),
		"applied_changes": report.get("applied", []),
		"rejected_changes": report.get("rejected", []),
		"image_requests": parsed.get("image_requests", []),
	}


## Script fragments that mutate state map onto the apply_state_changes schema.
func _changes_from_script(command: String) -> Array:
	var cmd: Dictionary = vocabulary.parse(command)
	var action: String = cmd.get("action", "")
	var args: Dictionary = cmd.get("args", {})
	match action:
		"set_flag":
			return [{"_key": "flag:%s" % args.get("name"), "flag": args.get("name"), "value": args.get("value", true)}]
		"give_item":
			return [{"_key": "item_add:%s" % args.get("target"), "item": args.get("target"), "action": "give"}]
		"take_item":
			return [{"_key": "item_remove:%s" % args.get("target"), "item": args.get("target"), "action": "take"}]
		"change_room":
			return [{"_key": "room:%s" % args.get("target"), "room": args.get("target")}]
		"set_npc_mood":
			return [{"_key": "npc:%s" % args.get("npc"), "npc": args.get("npc"), "props": {"mood": args.get("mood")}}]
	return []


## The parser's normalized state_changes dict maps onto the same schema.
func _changes_from_dict(sc: Dictionary) -> Array:
	var changes: Array = []
	for flag_name in sc.get("flags", {}):
		changes.append({"_key": "flag:%s" % flag_name, "flag": flag_name, "value": sc.flags[flag_name]})
	for item in sc.get("inventory_add", []):
		changes.append({"_key": "item_add:%s" % item, "item": str(item), "action": "give"})
	for item in sc.get("inventory_remove", []):
		changes.append({"_key": "item_remove:%s" % item, "item": str(item), "action": "take"})
	if sc.get("new_room", null) != null:
		var room := str(sc.new_room)
		changes.append({"_key": "room:%s" % room, "room": room})
	for npc_name in sc.get("npc_updates", {}):
		var props = sc.npc_updates[npc_name]
		if props is not Dictionary:
			props = {"mood": props}
		if not props.is_empty():
			changes.append({"_key": "npc:%s" % npc_name, "npc": str(npc_name), "props": props})
	return changes


## Same logical change proposed twice (script + dict) applies once.
func _dedupe_changes(changes: Array) -> Array:
	var seen := {}
	var result: Array = []
	for change in changes:
		var key: String = change.get("_key", "")
		if key != "" and seen.has(key):
			continue
		if key != "":
			seen[key] = true
		result.append(change)
	return result
