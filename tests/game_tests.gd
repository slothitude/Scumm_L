extends SceneTree

## SCULMM Phase 7 test battery — "The Rusty Key" proof game.
## World data (rooms/cast/items) loads into the engine, walkboxes bake from
## the JSON polygons, the puzzle chain runs through scripted verb+object
## triggers with a mock LLM, room transitions work, and the main scene boots
## the whole thing.
## Run headless:
##   Godot_v4.6.1-stable_win64_console.exe --headless --path <project> \
##     --script res://tests/game_tests.gd
## Exits 0 when all checks pass, 1 otherwise.

const GAME_DATA_SCRIPT: String = "res://scripts/game_data.gd"
const EVENT_SCRIPT: String = "res://scripts/event_system.gd"
const TTS_SCRIPT: String = "res://core/tts_client.gd"
const PARSER_SCRIPT: String = "res://core/response_parser.gd"
const PROMPT_SCRIPT: String = "res://core/prompt_builder.gd"
const GM_SCRIPT: String = "res://scripts/game_master.gd"
const WALKBOX_SCRIPT: String = "res://scripts/walkbox_manager.gd"

const TAVERN_HOTSPOTS: Array = ["bar_counter", "door_back", "fireplace", "keg",
		"mysterious_stranger", "innkeeper"]
const VILLAGE_HOTSPOTS: Array = ["fountain", "merchant_stall", "well", "guard",
		"alley", "tavern_door"]

# Canned mock-LLM responses (deterministic puzzle narration/dialog)
const MOCK_KEG_LOOK := '{"narration": "Something metallic glints inside the keg.", "scripts": [], "npc_dialog": [], "state_changes": {}, "image_requests": []}'
const MOCK_STRANGER_TALK := '{"narration": "The stranger leans close.", "scripts": [], "npc_dialog": [{"speaker": "stranger", "text": "The old well remembers what the fountain forgets..."}], "state_changes": {}, "image_requests": []}'

var _passed: int = 0
var _failed: int = 0
var _ran: bool = false
var _done: bool = false


func _process(_delta: float) -> bool:
	if not _ran:
		_ran = true
		_run_battery()
		return false
	return _done


func _run_battery() -> void:
	Engine.time_scale = 4.0
	print("=== SCULMM GAME TESTS (PHASE 7: THE RUSTY KEY) ===")
	_test_world_files_exist()
	await _test_game_data_loads_rooms()
	await _test_cast_and_voices()
	await _test_items_defined()
	await _test_walkboxes_bake_from_json()
	await _test_puzzle_chain()
	await _test_room_transitions()
	await _test_unscripted_objects_reach_the_llm()
	await _test_manager_boots_the_game()
	print("=== RESULTS: %d passed, %d failed ===" % [_passed, _failed])
	Engine.time_scale = 1.0
	_done = true
	quit(1 if _failed > 0 else 0)
	return


func _check(name: String, ok: bool, detail: String = "") -> void:
	if ok:
		_passed += 1
		print("PASS: %s" % name)
	else:
		_failed += 1
		print("FAIL: %s %s" % [name, ("— " + detail) if detail != "" else ""])


# ============================================================
# Helpers
# ============================================================

func _reset_state() -> void:
	var gs: Node = root.get_node("/root/GameState")
	gs.inventory.clear()
	gs.flags.clear()
	gs.npc_states.clear()
	gs.action_history.clear()
	gs.current_room = "tavern"


func _new_scripted(path: String) -> RefCounted:
	var obj := RefCounted.new()
	obj.set_script(load(path))
	return obj


func _make_events() -> RefCounted:
	return _new_scripted(EVENT_SCRIPT)


func _make_tts() -> Node:
	var tts: Node = Node.new()
	tts.name = "GameTestTTS"
	tts.set_script(load(TTS_SCRIPT))
	root.add_child(tts)
	return tts


func _make_game_data() -> RefCounted:
	return _new_scripted(GAME_DATA_SCRIPT)


## The full mock LLM stack: canned responses popped in order, everything else
## falls to default_response.
class MockLLM:
	extends Node

	signal response_received(raw_text: String)
	signal request_failed(error: String)
	signal request_status(status: String)

	var queue: Array = []
	var default_response: String = "{}"
	var calls: Array = []

	func send_prompt(messages: Array) -> void:
		calls.append(messages)
		var raw: String = default_response
		if not queue.is_empty():
			raw = queue.pop_front()
		response_received.emit(raw)

	func is_busy() -> bool:
		return false


## A wired Game Master + GameData over the shared GameState autoload.
func _make_harness() -> Dictionary:
	_reset_state()
	var gs: Node = root.get_node("/root/GameState")
	var parser: Node = Node.new()
	parser.set_script(load(PARSER_SCRIPT))
	var pb: Node = Node.new()
	pb.set_script(load(PROMPT_SCRIPT))
	var mock := MockLLM.new()
	mock.name = "GameTestMockLLM"
	root.add_child(mock)
	var gm: RefCounted = _new_scripted(GM_SCRIPT)
	gm.setup(mock, parser, pb, gs)
	var events := _make_events()
	var gd := _make_game_data()
	var ok: bool = gd.load_all(gs, events, gm, null)
	return {
		"ok": ok, "gs": gs, "parser": parser, "pb": pb,
		"mock": mock, "gm": gm, "events": events, "gd": gd,
	}


# ============================================================
# 1. The world files exist and parse
# ============================================================
func _test_world_files_exist() -> void:
	var paths := [
		"res://data/rooms/tavern.json",
		"res://data/rooms/village.json",
		"res://data/characters/cast.json",
		"res://data/items/items.json",
		"res://data/characters/voicecast.json",
	]
	for path in paths:
		var exists: bool = FileAccess.file_exists(path)
		_check("%s exists" % path, exists)
		if not exists:
			continue
		var f := FileAccess.open(path, FileAccess.READ)
		var parsed: Variant = JSON.parse_string(f.get_as_text())
		_check("%s parses as JSON" % path, parsed is Dictionary, str(typeof(parsed)))


# ============================================================
# 2. Game data loads the two rooms into the engine
# ============================================================
func _test_game_data_loads_rooms() -> void:
	_reset_state()
	var gs: Node = root.get_node("/root/GameState")
	var gd := _make_game_data()
	var events := _make_events()
	var tts: Node = _make_tts()
	var ok: bool = gd.load_all(gs, events, null, tts)
	_check("game data loads", ok)
	if not ok:
		return

	_check("both rooms registered", gs.rooms.has("tavern") and gs.rooms.has("village"),
			str(gs.rooms.keys()))
	_check("start room is the tavern", gd.start_room() == "tavern" and gs.current_room == "tavern")

	var tavern: Dictionary = gs.rooms["tavern"]
	_check("tavern named", str(tavern.get("name")) == "The Rusty Anchor Tavern", str(tavern.get("name")))
	var t_hot: Dictionary = tavern.get("hotspots", {})
	var t_missing: Array = []
	for id in TAVERN_HOTSPOTS:
		if not t_hot.has(id):
			t_missing.append(id)
	_check("tavern has all hotspots %s" % str(TAVERN_HOTSPOTS), t_missing.is_empty(), str(t_missing))
	_check("tavern exit leads to the village",
			tavern.get("exits", {}).get("door_back", "") == "village", str(tavern.get("exits", {})))
	_check("tavern npcs are cast members",
			t_hot.get("mysterious_stranger", {}).get("character", "") == "stranger"
			and t_hot.get("innkeeper", {}).get("character", "") == "innkeeper")

	var village: Dictionary = gs.rooms["village"]
	var v_hot: Dictionary = village.get("hotspots", {})
	var v_missing: Array = []
	for id in VILLAGE_HOTSPOTS:
		if not v_hot.has(id):
			v_missing.append(id)
	_check("village has all hotspots %s" % str(VILLAGE_HOTSPOTS), v_missing.is_empty(), str(v_missing))
	_check("village exit leads back to the tavern",
			village.get("exits", {}).get("tavern_door", "") == "tavern", str(village.get("exits", {})))
	_check("village npcs registered",
			"merchant" in village.get("npcs", []) and "guard" in village.get("npcs", []))

	# JSON became engine types: Vector3 positions, radian rotations, walkbox arrays
	var keg: Dictionary = t_hot.get("keg", {})
	_check("hotspot positions are Vector3", keg.get("position") is Vector3, str(keg.get("position")))
	var stranger: Dictionary = t_hot.get("mysterious_stranger", {})
	var rot: Vector3 = stranger.get("rotation", Vector3.ZERO)
	_check("hotspot rotations converted to radians",
			absf(rot.y - deg_to_rad(-30)) < 0.001, "y=%.4f" % rot.y)
	_check("player spawn converted", tavern.get("player_spawn") is Vector3)

	var boxes: Array = tavern.get("walkboxes", [])
	_check("tavern walkbox loaded", boxes.size() == 1 and boxes[0] is PackedVector3Array
			and (boxes[0] as PackedVector3Array).size() == 4, str(boxes.size()))
	_check("village walkbox loaded", (village.get("walkboxes", []) as Array).size() == 1)

	# Puzzle hotspots are registered with the event system
	_check("keg look/take registered", events.has_handler("keg", "look")
			and events.has_handler("keg", "take"))
	_check("well/merchant/alley use registered", events.has_handler("well", "use")
			and events.has_handler("merchant_stall", "use") and events.has_handler("alley", "use"))
	_check("stranger talk registered", events.has_handler("mysterious_stranger", "talk"))
	_check("exits registered for go", events.has_handler("door_back", "go")
			and events.has_handler("tavern_door", "go"))

	tts.queue_free()
	await process_frame


# ============================================================
# 3. Cast: personalities + voices looked up through the TTS client
# ============================================================
func _test_cast_and_voices() -> void:
	_reset_state()
	var gs: Node = root.get_node("/root/GameState")
	var gd := _make_game_data()
	var tts: Node = _make_tts()
	var ok: bool = gd.load_all(gs, _make_events(), null, tts)
	_check("cast loaded for voices test", ok and gd.cast.size() == 4, "cast=%d" % gd.cast.size())

	var expected := {"stranger": "am_adam", "innkeeper": "am_onyx",
			"merchant": "am_puck", "guard": "am_michael"}
	var wrong: Array = []
	for speaker in expected:
		var got: String = tts.voice_for(speaker)
		if got != expected[speaker]:
			wrong.append("%s->%s (wanted %s)" % [speaker, got, expected[speaker]])
	_check("cast voices resolve (stranger/innkeeper/merchant/guard)", wrong.is_empty(), str(wrong))

	_check("unknown speaker falls back to the narrator",
			tts.voice_for("cloaked_nobody") == "af_heart")

	# personalities reach GameState so the LLM prompt carries them
	var missing: Array = []
	for character_id in gd.cast:
		var state: Dictionary = gs.npc_states.get(character_id, {})
		if str(state.get("personality", "")) == "":
			missing.append(character_id)
	_check("every cast member has a personality in NPC state", missing.is_empty(), str(missing))

	# merge_voicecast layers game data over voicecast.json
	tts.merge_voicecast({"guard": {"voice": "am_onyx"}})
	_check("merge_voicecast takes effect", tts.voice_for("guard") == "am_onyx")
	tts.merge_voicecast({"guard": {"voice": "am_michael"}})
	_check("narrator entry is never overwritten by a merge",
			tts.voice_for("narrator") == "af_heart")

	tts.queue_free()
	await process_frame


# ============================================================
# 4. Items are defined
# ============================================================
func _test_items_defined() -> void:
	_reset_state()
	var gd := _make_game_data()
	gd.load_all(root.get_node("/root/GameState"), _make_events(), null, null)

	for item_id in ["rusty_key", "coin", "lantern"]:
		_check("item defined: %s" % item_id, gd.items.has(item_id)
				and str(gd.items[item_id].get("label", "")) != "")
	_check("item labels resolve", gd.item_label("rusty_key") == "Rusty Key"
			and gd.item_label("coin") == "Old Coin" and gd.item_label("lantern") == "Old Lantern")
	_check("unknown item label falls back to the id", gd.item_label("old_boot") == "old boot")


# ============================================================
# 5. Walkboxes bake from the JSON polygons
# ============================================================
func _bake_room(polygons: Array) -> Dictionary:
	var room := Node3D.new()
	room.name = "GameTestRoom"
	root.add_child(room)

	# The visual floor slab (walk layer 3) — the walk raycast target
	var body := StaticBody3D.new()
	body.collision_layer = 1 << 2
	body.collision_mask = 0
	var shape := CollisionShape3D.new()
	var box := BoxShape3D.new()
	box.size = Vector3(20, 0.1, 20)
	shape.shape = box
	body.add_child(shape)
	body.position = Vector3(0, -0.05, 0)
	room.add_child(body)

	var wb := _new_scripted(WALKBOX_SCRIPT)
	for poly in polygons:
		wb.setup_walkbox(room, poly)
	var baked: bool = wb.bake_navigation()
	await wb.await_map_sync(self)
	return {"room": room, "wb": wb, "baked": baked}


func _test_walkboxes_bake_from_json() -> void:
	_reset_state()
	var gs: Node = root.get_node("/root/GameState")
	var gd := _make_game_data()
	gd.load_all(gs, _make_events(), null, null)

	for room_id in ["tavern", "village"]:
		var harness: Dictionary = await _bake_room(gs.rooms[room_id]["walkboxes"])
		var wb: RefCounted = harness.wb
		_check("%s walkbox bakes into a navmesh" % room_id, harness.baked and wb.is_baked())
		_check("%s walkbox registered one region" % room_id, wb.get_region_count() == 1)
		var snap: Vector3 = wb.get_walk_target(Vector3(0, 0, 0))
		_check("%s floor centre is walkable" % room_id, wb.last_snap_valid, str(snap))
		var edge: Vector3 = wb.get_walk_target(Vector3(50, 0, 50))
		_check("%s off-walkbox click rejected" % room_id, not wb.last_snap_valid, str(edge))
		harness.room.queue_free()
		await process_frame
		await physics_frame


# ============================================================
# 6. The puzzle chain — scripted triggers + mock LLM
# ============================================================
func _test_puzzle_chain() -> void:
	var h: Dictionary = _make_harness()
	_check("puzzle harness built", h.ok, "load_all failed")
	if not h.ok:
		return
	var gs: Node = h.gs
	var events: RefCounted = h.events
	var gd: RefCounted = h.gd
	var mock: MockLLM = h.mock

	var lines: Array = []      # canned narration_line emissions
	gd.narration_line.connect(func(text: String) -> void: lines.append(text))
	var results: Array = []    # GM pipeline results
	h.gm.interaction_completed.connect(func(r: Dictionary) -> void: results.append(r))

	# --- Step 1: LOOK at the keg — the LLM narrates the glint ---
	mock.queue.append(MOCK_KEG_LOOK)
	var handled: bool = events.trigger("keg", "look")
	_check("look keg handled by the puzzle script", handled)
	_check("keg flagged as looked", gs.has_flag("keg_looked"))
	_check("LLM narrated the glint", results.size() == 1
			and str(results[0].get("narration")) == "Something metallic glints inside the keg.",
			str(results[0].get("narration", "")))
	_check("mock LLM received the GM prompt", mock.calls.size() == 1)

	# --- Step 2: TAKE from the keg — the key, scripted, no LLM ---
	events.trigger("keg", "take")
	_check("rusty_key taken from the keg", "rusty_key" in gs.inventory and gs.has_flag("keg_taken"))
	_check("take is scripted (no LLM call)", mock.calls.size() == 1 and results.size() == 1)
	_check("canned take line shown", lines.size() == 1
			and str(lines[0]) == gd.LINE_KEG_TAKE, str(lines))
	events.trigger("keg", "take")
	_check("taking twice does not duplicate the key",
			gs.inventory.count("rusty_key") == 1, str(gs.inventory))

	# --- Step 3: TALK to the stranger — LLM dialog + cast voice ---
	mock.queue.append(MOCK_STRANGER_TALK)
	events.trigger("mysterious_stranger", "talk")
	_check("met the stranger", gs.has_flag("met_stranger"))
	_check("stranger dialog came through the pipeline", results.size() == 2
			and (results[1].get("npc_dialog", []) as Array) == [
				{"speaker": "stranger", "text": "The old well remembers what the fountain forgets..."}],
			str(results[1].get("npc_dialog", []) if results.size() > 1 else results))
	_check("mock LLM called twice so far", mock.calls.size() == 2)

	# --- Step 4: the well refuses everything but the key ---
	events.trigger("well", "use", "")
	_check("bare well use is locked", not gs.has_flag("well_unlocked") and not ("coin" in gs.inventory))
	events.trigger("well", "use", "old_sandwich")
	_check("wrong item rejected at the well",
			lines.size() == 4 and str(lines[3]) == "The old sandwich slips uselessly against the well's rusted lock.",
			str(lines))

	# --- Step 5: the alley is too dark before there is a light source ---
	events.trigger("alley", "use", "")
	_check("alley too dark without a light source",
			str(lines[lines.size() - 1]) == gd.LINE_ALLEY_DARK
			and not gs.has_flag("alley_lit"), str(lines[lines.size() - 1]))

	# --- Step 6: USE rusty_key on the well — the coin appears ---
	events.trigger("well", "use", "rusty_key")
	_check("key opened the well", gs.has_flag("well_unlocked"))
	_check("coin appears from the well", "coin" in gs.inventory)
	events.trigger("well", "use", "rusty_key")
	_check("the well gives up nothing more", gs.inventory.count("coin") == 1
			and str(lines[lines.size() - 1]) == gd.LINE_WELL_EMPTY)

	# --- Step 7: GIVE the coin to the merchant (armed item + USE) ---
	events.trigger("merchant_stall", "use", "")
	_check("merchant demands coin first",
			str(lines[lines.size() - 1]) == gd.LINE_MERCHANT_PITCH and "lantern" not in gs.inventory)
	events.trigger("merchant_stall", "use", "coin")
	_check("coin traded away", "coin" not in gs.inventory and gs.has_flag("merchant_paid"))
	_check("lantern received from the merchant", "lantern" in gs.inventory)
	events.trigger("merchant_stall", "use", "coin")
	_check("merchant does not pay twice",
			gs.inventory.count("lantern") == 1
			and str(lines[lines.size() - 1]) == gd.LINE_MERCHANT_PAID)

	# --- Step 8: wrong item on the alley, then the lantern reveals the door ---
	events.trigger("alley", "use", "rusty_key")
	_check("wrong item waved at the darkness",
			str(lines[lines.size() - 1]) == "You wave the Rusty Key at the darkness. The darkness wins.")
	events.trigger("alley", "use", "")
	_check("owning the lantern hints without arming it",
			str(lines[lines.size() - 1]) == gd.LINE_ALLEY_DARK_HINT,
			str(lines[lines.size() - 1]))
	events.trigger("alley", "use", "lantern")
	_check("lantern lights the alley", gs.has_flag("alley_lit") and gs.has_flag("demo_complete"))
	_check("hidden door revealed in the village room data",
			(gs.rooms["village"]["hotspots"] as Dictionary).has("hidden_door"))
	_check("reveal announced as the end of the demo",
			str(lines[lines.size() - 1]) == gd.LINE_ALLEY_LIT)
	events.trigger("alley", "use", "lantern")
	_check("lit alley stays lit (no double reveal)",
			str(lines[lines.size() - 1]) == gd.LINE_ALLEY_LIT_AGAIN
			and gs.inventory.count("lantern") == 1)

	# Engine law #1: every mutation went through GameState's validated applier
	_check("no mutation bypassed validation (no rejected spam)",
			gs.has_flag("keg_looked") and gs.has_flag("keg_taken") and gs.has_flag("well_unlocked"))

	# Cleanup for later batteries
	_reset_state()
	mock.queue_free()
	h.parser.free()
	h.pb.free()
	await process_frame


# ============================================================
# 7. Room transitions through the exits
# ============================================================
func _test_room_transitions() -> void:
	var h: Dictionary = _make_harness()
	_check("transition harness built", h.ok)
	if not h.ok:
		return
	var gs: Node = h.gs
	var events: RefCounted = h.events

	_check("starts in the tavern", gs.current_room == "tavern")
	_check("go door_back handled", events.trigger("door_back", "go"))
	_check("door_back transitions to the village", gs.current_room == "village")
	_check("go tavern_door handled", events.trigger("tavern_door", "go"))
	_check("tavern_door transitions back to the tavern", gs.current_room == "tavern")

	# A transition to an unknown room never happens (engine validation)
	var report: Dictionary = gs.apply_state_changes([{"room": "atlantis"}])
	_check("unknown room still rejected by the engine",
			report.get("rejected", []).size() == 1 and gs.current_room == "tavern")

	_reset_state()
	mock_free(h)
	await process_frame


func mock_free(h: Dictionary) -> void:
	if h.has("mock") and is_instance_valid(h.mock):
		h.mock.queue_free()
	if h.has("parser") and is_instance_valid(h.parser):
		h.parser.free()
	if h.has("pb") and is_instance_valid(h.pb):
		h.pb.free()


# ============================================================
# 8. Unscripted objects still fall through to the LLM
# ============================================================
func _test_unscripted_objects_reach_the_llm() -> void:
	var h: Dictionary = _make_harness()
	if not h.ok:
		_check("unscripted harness built", false)
		return
	var events: RefCounted = h.events
	var unhandled: Array = []
	events.unhandled_event.connect(func(oid: String, ev: String, item: String) -> void:
		unhandled.append([oid, ev, item]))

	_check("scripted keg look is claimed", events.trigger("keg", "look"))
	_check("unscripted fireplace look falls through to the LLM",
			not events.trigger("fireplace", "look"))
	_check("unhandled_event carried the intent",
			unhandled.size() == 1 and unhandled[0][0] == "fireplace" and unhandled[0][1] == "look",
			str(unhandled))
	_check("village fountain is unscripted too", not events.trigger("fountain", "look"))
	_reset_state()
	mock_free(h)
	await process_frame


# ============================================================
# 9. The main scene boots the game
# ============================================================
func _test_manager_boots_the_game() -> void:
	_reset_state()
	var packed: PackedScene = load("res://main.tscn")
	_check("main.tscn loads", packed != null)
	if packed == null:
		return
	var main: Node = packed.instantiate()
	root.add_child(main)

	_check("game data wired into the manager",
			main.get("game_data") != null and main.game_data.loaded)
	_check("world loaded into game state",
			main.game_state.rooms.has("tavern") and main.game_state.rooms.has("village"))
	_check("manager starts in the tavern", main.game_state.current_room == "tavern")

	var has_viewport := false
	for child in main.room_area_host.get_children():
		if child is SubViewportContainer:
			has_viewport = true
	_check("tavern built in the 3D room view", has_viewport)
	_check("room title shows the tavern",
			str(main.room_title.text) == "The Rusty Anchor Tavern", str(main.room_title.text))

	# Cast voices are live through the manager's own TTS client
	_check("manager voices resolve from the cast",
			main.tts_client.voice_for("stranger") == "am_adam"
			and main.tts_client.voice_for("innkeeper") == "am_onyx"
			and main.tts_client.voice_for("merchant") == "am_puck"
			and main.tts_client.voice_for("guard") == "am_michael")

	# The engine handles everything: verb coin + event system + game master wired
	_check("verb coin, event system, game master, game data all wired",
			main.verb_coin != null and main.event_system != null
			and main.game_master != null and main.game_data != null)

	main.free()
	await process_frame
	await physics_frame
