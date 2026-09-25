## The valid script command vocabulary the LLM Game Master may emit (Phase 4).
## Engine law #1: the LLM proposes, the engine validates — every fragment the
## LLM produces is checked here before the engine will ever execute it.
## Execution itself lands with Phase 2's integration; this file is law + parse.

extends RefCounted

## action -> {usage, min_args, max_args, desc}
## max_args -1 = unbounded (the trailing words form one text argument)
const COMMANDS := {
	"walk_to": {"usage": "walk_to <target>", "min_args": 1, "max_args": 1, "desc": "actor walks to a named position/object"},
	"say": {"usage": "say <speaker> <text>", "min_args": 2, "max_args": -1, "desc": "a character speaks (triggers TTS in Phase 5)"},
	"narrate": {"usage": "narrate <text>", "min_args": 1, "max_args": -1, "desc": "the narrator speaks"},
	"set_flag": {"usage": "set_flag <name> <value>", "min_args": 2, "max_args": 2, "desc": "set a puzzle flag"},
	"give_item": {"usage": "give_item <item_id>", "min_args": 1, "max_args": 1, "desc": "add to inventory"},
	"take_item": {"usage": "take_item <item_id>", "min_args": 1, "max_args": 1, "desc": "remove from inventory"},
	"change_room": {"usage": "change_room <room_id>", "min_args": 1, "max_args": 1, "desc": "transition to another room"},
	"play_animation": {"usage": "play_animation <name>", "min_args": 1, "max_args": 1, "desc": "trigger an actor animation"},
	"play_sound": {"usage": "play_sound <name>", "min_args": 1, "max_args": 1, "desc": "play a sound effect"},
	"set_npc_mood": {"usage": "set_npc_mood <npc> <mood>", "min_args": 2, "max_args": 2, "desc": "change an NPC's disposition"},
	"spawn_object": {"usage": "spawn_object <id> <pos>", "min_args": 2, "max_args": 2, "desc": "make an object appear"},
	"remove_object": {"usage": "remove_object <id>", "min_args": 1, "max_args": 1, "desc": "make an object disappear"},
	"cutscene_start": {"usage": "cutscene_start", "min_args": 0, "max_args": 0, "desc": "begin a cinematic sequence"},
	"cutscene_end": {"usage": "cutscene_end", "min_args": 0, "max_args": 0, "desc": "end the cinematic"},
}

## Single-target commands — their one argument is surfaced as args.target
const TARGET_ARG_ACTIONS := ["walk_to", "give_item", "take_item", "change_room",
		"play_animation", "play_sound", "remove_object"]


## True when the command is in the vocabulary with a legal argument count.
func validate(command: String) -> bool:
	return get_rejection_reason(command) == ""


## "" when valid, otherwise a human-readable reason the command was rejected.
func get_rejection_reason(command: String) -> String:
	var tokens := _tokenize(command.strip_edges())
	if tokens.is_empty():
		return "empty command"
	var action := tokens[0].to_lower()
	if not COMMANDS.has(action):
		return "unknown command '%s'" % tokens[0]
	var spec: Dictionary = COMMANDS[action]
	var arg_count := tokens.size() - 1
	if arg_count < int(spec.min_args):
		return "'%s' needs at least %d argument(s), got %d" % [action, spec.min_args, arg_count]
	if int(spec.max_args) >= 0 and arg_count > int(spec.max_args):
		return "'%s' takes at most %d argument(s), got %d" % [action, spec.max_args, arg_count]
	return ""


## Parse a valid command into {action: String, args: Dictionary}.
## Returns {} for invalid commands. Named args per action:
##   walk_to/give_item/take_item/change_room/play_animation/play_sound/remove_object -> {target}
##   say -> {speaker, text}      narrate -> {text}
##   set_flag -> {name, value}   set_npc_mood -> {npc, mood}
##   spawn_object -> {id, pos}   cutscene_start/cutscene_end -> {}
func parse(command: String) -> Dictionary:
	var reason := get_rejection_reason(command)
	if reason != "":
		return {}
	var tokens := _tokenize(command.strip_edges())
	var action := tokens[0].to_lower()
	var args := tokens.slice(1)
	var result := {"action": action, "args": {}}
	match action:
		"say":
			result.args = {"speaker": args[0], "text": " ".join(args.slice(1))}
		"narrate":
			result.args = {"text": " ".join(args)}
		"set_flag":
			result.args = {"name": args[0], "value": _coerce_value(args[1])}
		"set_npc_mood":
			result.args = {"npc": args[0], "mood": args[1]}
		"spawn_object":
			result.args = {"id": args[0], "pos": args[1]}
		_:
			# single-target commands
			if action in TARGET_ARG_ACTIONS:
				result.args = {"target": args[0]}
	return result


## The vocabulary, formatted for the LLM's system prompt.
func get_vocabulary_prompt() -> String:
	var lines: Array[String] = []
	for action in COMMANDS:
		var spec: Dictionary = COMMANDS[action]
		lines.append("  %s — %s" % [spec.usage, spec.desc])
	return "\n".join(lines)


func get_command_names() -> Array:
	return COMMANDS.keys()


## Split on whitespace, honoring double quotes:
## 'say innkeeper "Welcome, stranger."' -> ["say", "innkeeper", "Welcome, stranger."]
func _tokenize(command: String) -> Array[String]:
	var tokens: Array[String] = []
	var current := ""
	var in_quotes := false
	for ch in command:
		if ch == "\"":
			in_quotes = not in_quotes
		elif ch == " " and not in_quotes:
			if current != "":
				tokens.append(current)
				current = ""
		else:
			current += ch
	if current != "":
		tokens.append(current)
	return tokens


func _coerce_value(raw: String) -> Variant:
	var s := raw.strip_edges()
	if s.to_lower() == "true":
		return true
	if s.to_lower() == "false":
		return false
	if s.is_valid_int():
		return int(s)
	if s.is_valid_float():
		return float(s)
	return s
