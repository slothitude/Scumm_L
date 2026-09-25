## Modular prompt assembly for LLM requests.
## Builds: system prompt + world context + action history + current action.

extends Node

const SYSTEM_PROMPT := """You are the AI Game Master (AGM) for a point-and-click adventure game. You narrate the world, control NPCs, and respond to player actions with vivid, immersive prose.

RULES:
- Always respond in valid JSON format (see below)
- Keep narration vivid but concise (2-4 sentences for examine, 3-6 for dialogue)
- Reward player creativity and lateral thinking
- Track what the player has learned or discovered
- Maintain internal consistency with previously established facts
- Never break the fourth wall or mention being an AI

RESPONSE FORMAT — always return a single JSON object:
{
  "narration": "Your vivid description of what happens",
  "state_changes": {
    "flags": {"flag_name": true},
    "inventory_add": ["item_name"],
    "inventory_remove": ["item_name"],
    "new_room": null,
    "npc_updates": {"npc_name": {"mood": "friendly"}}
  },
  "image_requests": [
    {"type": "icon", "id": "rusty_key", "prompt": "A rusty iron key on white background", "size": 64},
    {"type": "portrait", "id": "orc_stranger", "prompt": "Portrait of a mysterious orc in a dark cloak", "size": 256}
  ]
}

- Only include state_changes that are relevant to this action.
- If nothing changes, use empty objects/arrays and null for new_room.
- flags track discoveries, puzzle progress, and world state.
- inventory_add: give items when the player finds or receives them.
- inventory_remove: take items when the player uses or loses them.
- new_room: set to a room ID only when the player actually moves to a new location.
- npc_updates: change NPC properties like mood, disposition, or knowledge.

IMAGE REQUESTS — include an "image_requests" array when visuals should be generated:
- When a new item enters inventory → type "icon" (size 64), id = item name (lowercase, underscores)
- When a new item enters inventory and needs transparency → type "alpha" (size 64), id = item name
- When describing an NPC for the first time → type "portrait" (size 256), id = npc name
- When the player examines something in detail → type "closeup" (size 512), id = object name
- On first room visit → ALWAYS request type "background" (size 1280), id = room name — this is required for every new room
- For atmospheric/graded room backgrounds → type "atmosphere" (size 1280), id = room name
- For retro pixel art icons → type "pixelate" (size 64, extra key "pixel_size": 8)
- For small cursor-held items → type "cursor" (size 32), id = item name
- For framed NPC dialogue portraits → type "dialogue_frame" (size 256, extra key "name": npc name)
- For mysterious shadowy figures → type "silhouette" (size 256), id = npc name
- For tileable wall/floor textures → type "tile" (size 256)
- Image prompts must be SHORT: just the subject and its appearance, 3-8 words max
- Do NOT include style, lighting, background, or composition — the service adds those automatically
- Examples: "a rusty iron key", "green glass potion bottle", "cloaked orc with scarred face", "dim tavern with stone walls"
- Only request an image if it hasn't been requested before for that id
- Omit "image_requests" entirely if no new visuals are needed"""

# --- Phase 4: Game Master prompt (script fragments + NPC dialog) ---

const GM_MAX_INTERACTIONS := 3  # user->assistant pairs of context sent to the LLM

## %s is filled with ScriptVocabulary.get_vocabulary_prompt() at runtime
## (consts can't call methods).
const GM_SYSTEM_PROMPT := """You are the Game Master of a point-and-click adventure. Respond ONLY with valid JSON.

RULES:
- Respond with a single JSON object and NOTHING else — no markdown, no code fences, no explanation before or after it.
- Narrate vividly but concisely (2-4 sentences).
- Reward player creativity and lateral thinking; stay consistent with previously established facts.
- Never break the fourth wall or mention being an AI.
- You control the world through "scripts" and "state_changes" (below).

SCRIPT VOCABULARY — every entry in "scripts" MUST be one of these commands, spelled exactly:
%s

RESPONSE FORMAT — one JSON object:
{
  "narration": "Your vivid description of what happens",
  "scripts": ["walk_to door", "play_sound creak", "set_flag door_open true"],
  "npc_dialog": [{"speaker": "innkeeper", "text": "Welcome, stranger."}],
  "state_changes": {
    "flags": {"flag_name": true},
    "inventory_add": ["item_name"],
    "inventory_remove": ["item_name"],
    "new_room": null,
    "npc_updates": {"npc_name": {"mood": "friendly"}}
  },
  "image_requests": []
}

FIELD RULES:
- narration: what the player perceives right now.
- scripts: world actions in execution order. Use ONLY the vocabulary above — the engine silently discards unknown commands. Omit the array if nothing needs to happen.
- npc_dialog: what NPCs say in response. "speaker" must be an NPC present in the current room. Omit the array if nobody speaks.
- state_changes: only what actually changed during this action. Empty objects/arrays and null for new_room otherwise. new_room must be an existing room ID from the world state.
- image_requests: visual generation requests as [{"type", "id", "prompt", "size"}]. Types: icon(64), alpha(64), background(1280 — required on first room visit), portrait(256), closeup(512), atmosphere(1280), pixelate(64, extra "pixel_size": 8), cursor(32), dialogue_frame(256, extra "name"), silhouette(256), tile(256). Prompts are 3-8 words, subject and appearance only — no style, lighting, or composition. Never request an ID already listed in the world state. Omit the array if no new visuals are needed."""

var _vocabulary: RefCounted


## The Game Master system prompt: role law + script vocabulary + strict JSON contract.
func get_gm_system_prompt() -> String:
	if _vocabulary == null:
		_vocabulary = RefCounted.new()
		_vocabulary.set_script(load("res://scripts/script_vocabulary.gd"))
	return GM_SYSTEM_PROMPT % _vocabulary.get_vocabulary_prompt()


## Game Master message array: GM system prompt + world state + the last
## GM_MAX_INTERACTIONS interactions + the current action.
func build_gm_messages(verb: String, object_id: String, game_state: Node) -> Array:
	var messages: Array = []
	messages.append({"role": "system", "content": get_gm_system_prompt()})
	messages.append({"role": "system", "content": _build_world_context(game_state)})

	for msg in _get_recent_interactions(game_state, GM_MAX_INTERACTIONS):
		messages.append(msg)

	messages.append({"role": "user", "content": _build_action_message(verb, object_id, game_state)})
	return messages


## The last `max_interactions` complete player turns (user + what the GM answered).
func _get_recent_interactions(game_state: Node, max_interactions: int) -> Array:
	var history: Array = game_state.action_history
	var user_turns := 0
	var start := history.size()
	for i in range(history.size() - 1, -1, -1):
		if history[i].get("role", "") == "user":
			user_turns += 1
			start = i
			if user_turns >= max_interactions:
				break
	var recent: Array = []
	for i in range(start, history.size()):
		recent.append(history[i])
	return recent


func build_messages(action: String, target: String, game_state: Node) -> Array:
	var messages: Array = []
	messages.append({"role": "system", "content": SYSTEM_PROMPT})
	messages.append({"role": "system", "content": _build_world_context(game_state)})

	# Recent action history for context continuity
	var history: Array = _get_recent_history(game_state)
	for msg in history:
		messages.append(msg)

	# Current player action
	messages.append({"role": "user", "content": _build_action_message(action, target, game_state)})

	return messages


func _build_world_context(game_state: Node) -> String:
	var room: Dictionary = game_state.get_room_data()
	var context := "=== CURRENT WORLD STATE ===\n"
	context += "Room: %s\n" % room.get("name", "Unknown")
	context += "Room Description: %s\n" % room.get("description", "")
	context += "Player Inventory: %s\n" % (str(game_state.inventory) if game_state.inventory.size() > 0 else "(empty)")

	# Active flags (abbreviated — only true ones)
	var true_flags: Array = []
	for key in game_state.flags:
		if game_state.flags[key]:
			true_flags.append(key)
	if true_flags.size() > 0:
		context += "Active Flags: %s\n" % str(true_flags)

	# Visible hotspots
	context += "Visible Objects: "
	var hotspots: Dictionary = room.get("hotspots", {})
	var labels: Array = []
	for key in hotspots:
		labels.append(hotspots[key].get("label", key))
	context += ", ".join(labels) + "\n"

	# NPCs present in the room (legal speakers for npc_dialog)
	var present_npcs: Array = room.get("npcs", [])
	if present_npcs.size() > 0:
		context += "NPCs Present: %s\n" % str(present_npcs)

	# NPC states (moods, dispositions)
	if game_state.npc_states.size() > 0:
		context += "NPC States: %s\n" % str(game_state.npc_states)

	# Available exits
	var exits: Dictionary = room.get("exits", {})
	if exits.size() > 0:
		context += "Exits: %s\n" % str(exits)

	# Image generation hints — tell LLM what's already cached
	var known_images: Array = game_state.get("known_image_ids") if game_state.get("known_image_ids") else []
	if known_images.size() > 0:
		context += "Already have images for: %s\n" % str(known_images)
		context += "(Do not request images for these IDs again)\n"

	return context


func _get_recent_history(game_state: Node) -> Array:
	var all_history: Array = game_state.action_history
	var max_msgs := GameConsts.MAX_HISTORY_MESSAGES
	var start := maxi(0, all_history.size() - max_msgs)
	var recent: Array = []
	for i in range(start, all_history.size()):
		recent.append(all_history[i])
	return recent


func _build_action_message(action: String, target: String, game_state: Node) -> String:
	# Check if target matches a known hotspot
	var hotspot: Dictionary = game_state.get_hotspot_data(target)
	var target_name: String = hotspot.get("label", target) if not hotspot.is_empty() else target
	var target_desc: String = hotspot.get("description", "") if not hotspot.is_empty() else ""

	match action:
		"examine":
			if target_desc != "":
				return "Player action: Examine \"%s\".\nObject description: %s" % [target_name, target_desc]
			return "Player action: Examine \"%s\"." % target_name
		"use":
			return "Player action: Use \"%s\".\nObject description: %s" % [target_name, target_desc]
		"talk":
			return "Player action: Talk to \"%s\".\nCharacter description: %s" % [target_name, target_desc]
		"go":
			var exits: Dictionary = game_state.get_room_data().get("exits", {})
			# Check if target matches an exit
			for exit_id in exits:
				var exit_data: Dictionary = game_state.get_hotspot_data(exit_id)
				var exit_label: String = exit_data.get("label", exit_id) if not exit_data.is_empty() else exit_id
				if target.to_lower() == exit_label.to_lower() or target.to_lower() == exit_id:
					return "Player action: Go through \"%s\" to \"%s\"." % [exit_label, exits[exit_id]]
			return "Player action: Go to \"%s\"." % target_name
		"custom":
			return "Player says/does: %s" % target
		_:
			return "Player action: %s on \"%s\"." % [action, target_name]
