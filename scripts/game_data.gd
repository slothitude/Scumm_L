extends RefCounted
## GameData — "The Rusty Key" world loader + puzzle scripting (Phase 7).
##
## Loads the demo world from data/ (rooms, cast, items), populates GameState,
## layers the cast's voices onto the TTS client, and registers the puzzle
## chain with the event system. Engine laws honoured here:
##   #1 the engine is the authority — every mutation goes through
##      GameState.apply_state_changes(), which validates before applying
##   #4 every verb is an intent — handlers are routed by the event system;
##      this module never touches the UI
##   #5 logic-separate — game logic lives in this RefCounted, not in the UI
##
## Division of labour between script and LLM:
##   - puzzle MECHANICS (items, flags, the hidden door) are scripted and
##     deterministic, so the demo can always be finished
##   - the riddle beats (LOOK at the keg, TALK to the stranger) are narrated
##     by the LLM through the Game Master; a canned line covers the case
##     where the LLM is unavailable, busy, or fails
##   - everything unscripted (bar, fireplace, fountain, guard, free text)
##     falls through to the LLM via event_system.unhandled_event

signal narration_line(text: String)
signal room_mutated(room_id: String)

const ROOM_FILES: Array[String] = [
	"res://data/rooms/tavern.json",
	"res://data/rooms/village.json",
]
const CAST_PATH: String = "res://data/characters/cast.json"
const ITEMS_PATH: String = "res://data/items/items.json"

# --- Puzzle law: flags and item ids ---
const FLAG_KEG_LOOKED := "keg_looked"
const FLAG_KEG_TAKEN := "keg_taken"
const FLAG_MET_STRANGER := "met_stranger"
const FLAG_WELL_UNLOCKED := "well_unlocked"
const FLAG_MERCHANT_PAID := "merchant_paid"
const FLAG_ALLEY_LIT := "alley_lit"
const FLAG_DEMO_COMPLETE := "demo_complete"
const KEY_ITEM := "rusty_key"
const COIN_ITEM := "coin"
const LANTERN_ITEM := "lantern"
const HIDDEN_DOOR_ID := "hidden_door"

# --- Canned lines: the mechanics' own voice (LLM-independent) ---
const LINE_KEG_LOOK := "Inside the keg, something metallic glints beneath the stale ale."
const LINE_KEG_TAKE := "You reach into the keg past the beer dregs and fish out a rusty key."
const LINE_KEG_TAKE_AGAIN := "Nothing left in the keg but dregs and regret."
const LINE_STRANGER_TALK := "The stranger leans close: \"The old well remembers what the fountain forgets...\""
const LINE_WELL_LOCKED := "The well's winch is locked tight. There is a keyhole under the rim."
const LINE_WELL_WRONG := "The %s slips uselessly against the well's rusted lock."
const LINE_WELL_OPENED := "The rusty key turns with a clunk. A coin rises out of the dark water, gleaming."
const LINE_WELL_EMPTY := "The well gives up nothing more. It has done its remembering."
const LINE_MERCHANT_PITCH := "The skeleton merchant taps the counter: \"Coin first. Wonders second.\""
const LINE_MERCHANT_WRONG := "The merchant eyes the %s and shakes his skull."
const LINE_MERCHANT_DEAL := "The merchant bites the coin, grins bone-to-bone, and hands over an old lantern."
const LINE_MERCHANT_PAID := "\"Paid in full,\" the merchant croaks. \"Tell your friends.\""
const LINE_ALLEY_DARK := "The alley is too dark without a light source."
const LINE_ALLEY_DARK_HINT := "The alley is too dark without a light source. Something in your pack might help."
const LINE_ALLEY_WRONG := "You wave the %s at the darkness. The darkness wins."
const LINE_ALLEY_LIT := "Lantern light spills into the alley — and a hidden door shivers into view. (End of the demo. Thanks for playing!)"
const LINE_ALLEY_LIT_AGAIN := "The hidden door waits, patiently lit."

var game_state: Node
var events: RefCounted
var game_master: RefCounted
var tts_client: Node

var cast: Dictionary = {}      # character_id -> {label, voice, personality, room, hotspot, mood, ...}
var items: Dictionary = {}     # item_id -> {label, icon, description}
var rooms: Dictionary = {}     # room_id -> engine room dict (Vector3s, walkboxes baked out)
var loaded: bool = false

var _pending_fallback: String = ""


## Load the world and wire it into the engine. Returns false when any data
## file is missing or malformed — the caller keeps whatever world it had.
func load_all(p_state: Node, p_events: RefCounted, p_master: RefCounted = null,
		p_tts: Node = null) -> bool:
	game_state = p_state
	events = p_events
	game_master = p_master
	tts_client = p_tts

	var ok := _load_cast()
	ok = _load_items() and ok
	ok = _load_rooms() and ok
	if not ok:
		return false

	_populate_state()
	_register_handlers()
	_merge_voices()
	_listen_to_game_master()
	loaded = true
	return true


## The room the demo starts in (first file in ROOM_FILES).
func start_room() -> String:
	for room_id in rooms:
		return room_id
	return ""


## Display label for an inventory item (items.json), falling back to the id.
func item_label(item_id: String) -> String:
	return str(items.get(item_id, {}).get("label", item_id.replace("_", " ")))


## Display label for a hotspot, bridged through the cast when it is a
## character anchor ("mysterious_stranger" -> "Mysterious Stranger").
func target_label(object_id: String) -> String:
	var hotspot: Dictionary = game_state.get_hotspot_data(object_id) if game_state != null else {}
	if not hotspot.is_empty() and hotspot.has("label"):
		return str(hotspot.label)
	return object_id.replace("_", " ")


# ============================================================
# Loading
# ============================================================

func _load_cast() -> bool:
	var data: Variant = _read_json(CAST_PATH)
	if data is not Dictionary:
		return false
	cast = data
	return cast.size() > 0


func _load_items() -> bool:
	var data: Variant = _read_json(ITEMS_PATH)
	if data is not Dictionary:
		return false
	items = data
	return items.size() > 0


func _load_rooms() -> bool:
	rooms.clear()
	for path in ROOM_FILES:
		var data: Variant = _read_json(path)
		if data is not Dictionary:
			push_warning("[GameData] unreadable room file: %s" % path)
			return false
		var room := _room_from_json(data)
		if room.is_empty():
			push_warning("[GameData] malformed room file: %s" % path)
			return false
		rooms[str(room.id)] = room
	return rooms.size() > 0


## Convert a JSON room into the engine's room shape: arrays become Vector3s,
## rotation degrees become radians, walkboxes become PackedVector3Arrays.
func _room_from_json(data: Dictionary) -> Dictionary:
	var id := str(data.get("id", ""))
	if id == "" or not data.has("hotspots"):
		return {}

	var hotspots: Dictionary = {}
	var raw_hotspots: Dictionary = data["hotspots"]
	for hotspot_id in raw_hotspots:
		hotspots[hotspot_id] = _hotspot_from_json(raw_hotspots[hotspot_id])

	var walkboxes: Array = []
	for poly in data.get("walkboxes", []):
		var points := PackedVector3Array()
		if poly is Array:
			for p in poly:
				if p is Array:
					points.append(_to_vector3(p, Vector3.ZERO))
		if points.size() >= 3:
			walkboxes.append(points)

	return {
		"id": id,
		"name": str(data.get("name", id)),
		"description": str(data.get("description", "")),
		"player_spawn": _to_vector3(data.get("player_spawn", [0, 0.55, 3.0]), Vector3(0, 0.55, 3.0)),
		"hotspots": hotspots,
		"walkboxes": walkboxes,
		"exits": data.get("exits", {}) if data.get("exits", {}) is Dictionary else {},
		"npcs": data.get("npcs", []) if data.get("npcs", []) is Array else [],
	}


func _hotspot_from_json(data: Dictionary) -> Dictionary:
	var hotspot := {}
	for key in ["label", "description", "model", "character"]:
		if data.has(key) and data[key] != null:
			hotspot[key] = str(data[key])
	hotspot["position"] = _to_vector3(data.get("position", [0, 0, 0]), Vector3.ZERO)
	hotspot["rotation"] = _degrees_to_radians(data.get("rotation", [0, 0, 0]))
	hotspot["scale"] = _to_vector3(data.get("scale", [1, 1, 1]), Vector3.ONE)
	hotspot["click_size"] = _to_vector3(data.get("click_size", [1, 1.5, 1]), Vector3(1, 1.5, 1))
	return hotspot


func _populate_state() -> void:
	game_state.rooms = rooms
	game_state.current_room = start_room()

	# Seed NPC states from the cast — mood + personality reach the LLM through
	# the prompt builder's world context, and makes every cast member a
	# validated target for npc state changes.
	for character_id in cast:
		var entry: Dictionary = cast[character_id]
		game_state.npc_states[character_id] = {
			"mood": str(entry.get("mood", "neutral")),
			"personality": str(entry.get("personality", "")),
		}


func _merge_voices() -> void:
	if tts_client == null or not tts_client.has_method("merge_voicecast"):
		return
	var voices: Dictionary = {}
	for character_id in cast:
		voices[character_id] = {"voice": str(cast[character_id].get("voice", ""))}
	tts_client.merge_voicecast(voices)


func _listen_to_game_master() -> void:
	if game_master == null:
		return
	if game_master.has_signal("interaction_completed") \
			and not game_master.interaction_completed.is_connected(_on_gm_completed):
		game_master.interaction_completed.connect(_on_gm_completed)
	if game_master.has_signal("interaction_failed") \
			and not game_master.interaction_failed.is_connected(_on_gm_failed):
		game_master.interaction_failed.connect(_on_gm_failed)


func _register_handlers() -> void:
	if events == null:
		return
	events.clear()

	# --- The puzzle chain ---
	events.register_handler("keg", "look", _on_puzzle.bind("keg_look"))
	events.register_handler("keg", "take", _on_puzzle.bind("keg_take"))
	events.register_handler("mysterious_stranger", "talk", _on_puzzle.bind("stranger_talk"))
	events.register_handler("well", "use", _on_puzzle.bind("well_use"))
	events.register_handler("merchant_stall", "use", _on_puzzle.bind("merchant_use"))
	events.register_handler("alley", "use", _on_puzzle.bind("alley_use"))

	# --- Exits: every room's exits dict becomes a GO handler ---
	for room_id in rooms:
		var exits: Dictionary = rooms[room_id].get("exits", {})
		for exit_id in exits:
			events.register_handler(str(exit_id), "go", _on_exit.bind(str(exits[exit_id])))


# ============================================================
# The puzzle chain (Phase 7 — "The Rusty Key")
# ============================================================

func _on_puzzle(payload: Dictionary, step: String) -> void:
	var item := str(payload.get("item", ""))
	match step:
		"keg_look":
			_apply([{"flag": FLAG_KEG_LOOKED, "value": true}])
			_narrate(payload, LINE_KEG_LOOK)
		"keg_take":
			if KEY_ITEM in game_state.inventory:
				narration_line.emit(LINE_KEG_TAKE_AGAIN)
				return
			_apply([
				{"item": KEY_ITEM, "action": "give"},
				{"flag": FLAG_KEG_TAKEN, "value": true},
			])
			narration_line.emit(LINE_KEG_TAKE)
		"stranger_talk":
			_apply([{"flag": FLAG_MET_STRANGER, "value": true}])
			_narrate(payload, LINE_STRANGER_TALK)
		"well_use":
			_well_use(item)
		"merchant_use":
			_merchant_use(item)
		"alley_use":
			_alley_use(item)


func _well_use(item: String) -> void:
	if item == "":
		narration_line.emit(LINE_WELL_LOCKED)
		return
	if item != KEY_ITEM:
		narration_line.emit(LINE_WELL_WRONG % item_label(item))
		return
	if game_state.has_flag(FLAG_WELL_UNLOCKED):
		narration_line.emit(LINE_WELL_EMPTY)
		return
	_apply([
		{"flag": FLAG_WELL_UNLOCKED, "value": true},
		{"item": COIN_ITEM, "action": "give"},
	])
	narration_line.emit(LINE_WELL_OPENED)


func _merchant_use(item: String) -> void:
	if item == "":
		narration_line.emit(LINE_MERCHANT_PITCH)
		return
	if item != COIN_ITEM:
		narration_line.emit(LINE_MERCHANT_WRONG % item_label(item))
		return
	if game_state.has_flag(FLAG_MERCHANT_PAID):
		narration_line.emit(LINE_MERCHANT_PAID)
		return
	_apply([
		{"item": COIN_ITEM, "action": "take"},
		{"item": LANTERN_ITEM, "action": "give"},
		{"flag": FLAG_MERCHANT_PAID, "value": true},
	])
	narration_line.emit(LINE_MERCHANT_DEAL)


func _alley_use(item: String) -> void:
	# A wrong offering: the darkness wins.
	if item != "" and item != LANTERN_ITEM:
		narration_line.emit(LINE_ALLEY_WRONG % item_label(item))
		return
	# The lantern is the only light the alley respects.
	if item == LANTERN_ITEM and LANTERN_ITEM in game_state.inventory:
		if game_state.has_flag(FLAG_ALLEY_LIT):
			narration_line.emit(LINE_ALLEY_LIT_AGAIN)
			return
		_apply([
			{"flag": FLAG_ALLEY_LIT, "value": true},
			{"flag": FLAG_DEMO_COMPLETE, "value": true},
		])
		_reveal_hidden_door()
		narration_line.emit(LINE_ALLEY_LIT)
		return
	# No usable light armed.
	if LANTERN_ITEM in game_state.inventory:
		narration_line.emit(LINE_ALLEY_DARK_HINT)
	else:
		narration_line.emit(LINE_ALLEY_DARK)


## The alley's secret becomes a real hotspot in the room data — the manager
## rebuilds the 3D view when it hears room_mutated.
func _reveal_hidden_door() -> void:
	var room: Dictionary = game_state.rooms.get("village", {})
	if room.is_empty():
		return
	var hotspots: Dictionary = room.get("hotspots", {})
	if hotspots.has(HIDDEN_DOOR_ID):
		return
	hotspots[HIDDEN_DOOR_ID] = {
		"label": "Hidden Door",
		"description": "A door that was never meant to be found, now lit by lantern light.",
		"model": "res://assets/models/mini-dungeon/gate.glb",
		"position": Vector3(6.6, 0, 3.4),
		"rotation": Vector3(0, deg_to_rad(-45), 0),
		"scale": Vector3.ONE,
		"click_size": Vector3(1.2, 2.4, 1.2),
	}
	room_mutated.emit("village")


## Room exit: a validated room change through GameState (walk-first still
## applies — the click already walked the actor to the door).
func _on_exit(_payload: Dictionary, target_room: String) -> void:
	_apply([{"room": target_room}])


# ============================================================
# Mechanics helpers
# ============================================================

## Engine law #1: all mutations go through GameState's validated applier.
func _apply(changes: Array) -> Dictionary:
	if game_state == null:
		return {}
	return game_state.apply_state_changes(changes)


## Ask the LLM (via the Game Master) to narrate a scripted beat. The canned
## line is the safety net: shown when there is no Game Master, when it is
## busy, or when the interaction fails.
func _narrate(payload: Dictionary, fallback: String) -> void:
	if game_master == null or not game_master.has_method("process_interaction"):
		narration_line.emit(fallback)
		return
	_pending_fallback = fallback
	var verb := str(payload.get("event", ""))
	var object_id := str(payload.get("object", ""))
	var ret: Dictionary = game_master.process_interaction(verb, object_id, {
		"verb_label": verb.capitalize(),
		"target_label": target_label(object_id),
		"item": str(payload.get("item", "")),
		"scripted": true,
	})
	if ret.has("error"):
		_pending_fallback = ""
		narration_line.emit(fallback)


func _on_gm_completed(_result: Dictionary) -> void:
	_pending_fallback = ""


func _on_gm_failed(_error: String) -> void:
	if _pending_fallback != "":
		narration_line.emit(_pending_fallback)
		_pending_fallback = ""


# ============================================================
# JSON plumbing
# ============================================================

func _read_json(path: String) -> Variant:
	if not FileAccess.file_exists(path):
		return null
	var f := FileAccess.open(path, FileAccess.READ)
	if f == null:
		return null
	return JSON.parse_string(f.get_as_text())


func _to_vector3(value: Variant, default: Vector3) -> Vector3:
	if value is Array and (value as Array).size() >= 3:
		return Vector3(float(value[0]), float(value[1]), float(value[2]))
	return default


## JSON rotations are human degrees; the engine wants radians.
func _degrees_to_radians(value: Variant) -> Vector3:
	var deg := _to_vector3(value, Vector3.ZERO)
	return Vector3(deg_to_rad(deg.x), deg_to_rad(deg.y), deg_to_rad(deg.z))
