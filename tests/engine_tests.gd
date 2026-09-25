extends SceneTree

## SCULMM engine test battery — Phase 1 skeleton.
## Run headless:
##   Godot_v4.6.1-stable_win64_console.exe --headless --path <project> \
##     --script res://tests/engine_tests.gd
## Exits 0 when all checks pass, 1 otherwise.

var _passed: int = 0
var _failed: int = 0
var _ran: bool = false


## Autoloads and node _ready only exist once the tree is running, so the
## battery runs on the first process frame instead of _initialize().
func _process(_delta: float) -> bool:
	if _ran:
		return true
	_ran = true

	print("=== SCULMM ENGINE TESTS ===")
	_test_gamestate_autoload()
	_test_llm_client()
	_test_response_parser()
	_test_constants()
	_test_main_scene()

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


# 1. GameState autoload is accessible
func _test_gamestate_autoload() -> void:
	var gs: Node = root.get_node_or_null("/root/GameState")
	_check("GameState autoload exists", gs != null)
	if gs == null:
		return
	_check("GameState has rooms", gs.rooms.size() > 0, "rooms=%s" % str(gs.rooms.keys()))
	_check("GameState current_room valid", gs.rooms.has(gs.current_room))


# 2. LLM client can be instantiated
func _test_llm_client() -> void:
	var script: Script = load("res://core/llm_client.gd")
	_check("llm_client.gd loads", script != null)
	if script == null:
		return
	var client: Node = Node.new()
	client.set_script(script)
	root.add_child(client)  # triggers _ready → HTTPRequest wiring
	var wired: bool = client.get_child_count() > 0 and client.has_method("send_prompt")
	_check("LLM client instantiates and wires HTTPRequest", wired)
	_check("LLM client starts idle", client.is_busy() == false)
	client.queue_free()


# 3. Response parser handles a known-good JSON
func _test_response_parser() -> void:
	var script: Script = load("res://core/response_parser.gd")
	_check("response_parser.gd loads", script != null)
	if script == null:
		return
	var parser: Node = Node.new()
	parser.set_script(script)

	var raw := """```json
	{
		"narration": "The innkeeper slides you a rusty key.",
		"state_changes": {
			"flags": {"met_innkeeper": true},
			"inventory_add": ["rusty_key"],
			"new_room": null
		},
		"image_requests": [
			{"type": "icon", "id": "rusty_key", "prompt": "a rusty iron key", "size": 64}
		]
	}
	```"""
	var parsed: Dictionary = parser.parse_response(raw)

	_check("parser returns narration", parsed.get("narration", "") == "The innkeeper slides you a rusty key.",
			str(parsed.get("narration", "")))
	var sc: Dictionary = parsed.get("state_changes", {})
	_check("parser normalizes state_changes", sc.get("flags", {}).get("met_innkeeper", false) == true
			and sc.get("inventory_add", []) == ["rusty_key"]
			and sc.get("new_room", "sentinel") == null, str(sc))
	_check("parser normalizes image_requests", parsed.get("image_requests", []).size() == 1
			and parsed.image_requests[0].get("type", "") == "icon", str(parsed.get("image_requests", [])))

	# Garbage must degrade to narration-only, not crash
	var junk: Dictionary = parser.parse_response("the orc grunts and looks away")
	_check("parser degrades junk to narration", junk.get("narration", "") == "the orc grunts and looks away"
			and junk.get("image_requests", []).is_empty())
	parser.free()


# 4. Constants are loadable
func _test_constants() -> void:
	var gc: Node = root.get_node_or_null("/root/GameConsts")
	_check("GameConsts autoload exists", gc != null)
	if gc == null:
		return
	_check("brain endpoint configured", String(gc.BRAIN_URL).contains(":8488")
			and gc.BRAIN_MODEL == "Qwen_Qwen3.6-35B-A3B-Q4_K_M.gguf", "%s / %s" % [gc.BRAIN_URL, gc.BRAIN_MODEL])
	_check("fallback tier configured", String(gc.OPENROUTER_URL).contains(":4000")
			and gc.OPENROUTER_MODEL == "openrouter/free")
	_check("LLM settings present", gc.LLM_TIMEOUT > 0.0 and gc.MAX_HISTORY_MESSAGES > 0)


# 5. Main scene loads without errors
func _test_main_scene() -> void:
	var packed: PackedScene = load("res://main.tscn")
	_check("main.tscn loads", packed != null)
	if packed == null:
		return
	var main: Node = packed.instantiate()
	root.add_child(main)
	var built: bool = main.get("root_control") != null and main.get("room_title") != null \
			and main.get("narration_box") != null and main.get("llm_client") != null
	_check("main scene instantiates and builds UI", built)
	main.free()
