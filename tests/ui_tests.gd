extends SceneTree

## SCULMM Phase 3 UI test battery — verb coin, event system, inventory UI.
## Run headless:
##   Godot_v4.6.1-stable_win64_console.exe --headless --path <project> \
##     --script res://tests/ui_tests.gd
## Exits 0 when all checks pass, 1 otherwise.

var _passed: int = 0
var _failed: int = 0
var _ran: bool = false


func _process(_delta: float) -> bool:
	if _ran:
		return false  # keep the loop alive — the coroutine calls quit() itself
	_ran = true

	print("=== SCULMM PHASE 3 UI TESTS ===")
	_run_tests()
	return false


func _run_tests() -> void:
	_test_scripts_load()
	_test_event_system()
	_test_verb_coin_appears()
	_test_verb_coin_radial_layout()
	_test_verbs_trigger_events()
	_test_verb_coin_dismiss_tap_elsewhere()
	await _test_verb_coin_dismiss_timeout()
	_test_inventory_ui()
	_test_sentence_line()
	print("=== RESULTS: %d passed, %d failed ===" % [_passed, _failed])
	quit(1 if _failed > 0 else 0)


func _check(name: String, ok: bool, detail: String = "") -> void:
	if ok:
		_passed += 1
		print("PASS: %s" % name)
	else:
		_failed += 1
		print("FAIL: %s %s" % [name, ("— " + detail) if detail != "" else ""])


func _new_scripted(path: String) -> RefCounted:
	var obj := RefCounted.new()
	obj.set_script(load(path))
	return obj


func _live_buttons(container: Node, prefix: String) -> Array:
	var out: Array = []
	for child in container.get_children():
		if str(child.name).begins_with(prefix) and not child.is_queued_for_deletion():
			out.append(child)
	return out


# 1. All three Phase 3 scripts load
func _test_scripts_load() -> void:
	_check("verb_coin.gd loads", load("res://scripts/verb_coin.gd") != null)
	_check("event_system.gd loads", load("res://scripts/event_system.gd") != null)
	_check("inventory_ui.gd loads", load("res://scripts/inventory_ui.gd") != null)


# 2. Event system: registration, defaults, unhandled fallthrough, items
func _test_event_system() -> void:
	var es := _new_scripted("res://scripts/event_system.gd")
	var calls: Array = []

	es.register_handler("door", "look", func(p): calls.append(p))
	var handled: bool = es.trigger("door", "look")
	_check("registered handler fires", handled and calls.size() == 1, str(calls))
	if calls.size() == 1:
		var p: Dictionary = calls[0]
		_check("handler payload carries object/event", p.get("object") == "door" and p.get("event") == "look", str(p))

	_check("trigger without handler falls through", es.trigger("chest", "use") == false)

	var unhandled: Array = []
	es.unhandled_event.connect(func(oid, ev, item): unhandled.append([oid, ev, item]))
	es.trigger("chest", "use")
	_check("unhandled_event emitted with item arg",
			unhandled.size() == 1 and unhandled[0][0] == "chest" and unhandled[0][1] == "use", str(unhandled))

	es.register_default_handler("use", func(p): calls.append(p))
	_check("default handler catches unregistered object", es.trigger("chest", "use") == true and calls.size() == 2)

	es.register_handler("rusty_key", "use", func(p): calls.append(p))
	_check("inventory item acts as handler object", es.trigger_item("rusty_key", "use") == true and calls.size() == 3)
	if calls.size() == 3:
		_check("item-as-object payload identifies the item", calls[2].get("object") == "rusty_key"
				and calls[2].get("item") == "rusty_key", str(calls[2]))

	var got: Array = []
	var es2 := _new_scripted("res://scripts/event_system.gd")
	es2.register_handler("door", "use", func(p): got.append(p))
	es2.trigger("door", "use", "rusty_key")
	_check("item passed through trigger lands in payload",
			got.size() == 1 and got[0].get("item") == "rusty_key", str(got))


# 3. Verb coin appears on an object tap, with 5 large radial buttons
func _test_verb_coin_appears() -> void:
	var main: Node = _spawn_main()
	if main == null:
		return

	var coin: RefCounted = main.verb_coin
	_check("coin closed before tap", coin.is_open() == false)

	main.room_renderer.hotspot_clicked.emit("door")  # the real signal path
	_check("coin opens on hotspot click", coin.is_open() and coin.get_object_id() == "door")

	var overlay: Control = main.root_control.get_node_or_null("VerbCoinOverlay")
	_check("coin overlay parented under root UI", overlay != null and overlay.visible)
	if overlay != null:
		var buttons := _live_buttons(overlay, "VerbBtn_")
		_check("coin shows 5 verb buttons", buttons.size() == 5, str(buttons.size()))
		var big := true
		for b in buttons:
			if b.custom_minimum_size.x < 64.0 or b.custom_minimum_size.y < 64.0:
				big = false
		_check("all verb buttons are 64px touch targets", big)

		# LOOK at 12 o'clock, others spread radially around the tap point
		var look: Control = overlay.get_node_or_null("VerbBtn_look")
		var center: Vector2 = main.room_area_host.get_global_position() + main.room_area_host.size * 0.5
		_check("coin centered on the object's room area",
				look != null and look.position.distance_to(center - look.size * 0.5 + Vector2(0, -coin.RADIUS)) < 2.0,
				str(look.position) if look else "no look button")
	main.free()


func _test_verb_coin_radial_layout() -> void:
	var holder := Control.new()
	root.add_child(holder)
	var coin := _new_scripted("res://scripts/verb_coin.gd")
	coin.open("chest", Vector2(200, 200), holder)
	var overlay: Control = holder.get_node("VerbCoinOverlay")
	var buttons := _live_buttons(overlay, "VerbBtn_")
	_check("standalone coin builds 5 buttons", buttons.size() == 5)

	# No two button centers overlap: ring spacing must exceed the button size
	var centers: Array = []
	for b in buttons:
		centers.append(b.position + b.size * 0.5)
	var clearances := true
	for i in centers.size():
		for j in range(i + 1, centers.size()):
			if centers[i].distance_to(centers[j]) < 64.0:
				clearances = false
	_check("radial buttons never overlap (64px clearance)", clearances)

	# Every button sits on the ring around the tap point
	var on_ring := true
	for c in centers:
		if absf(c.distance_to(Vector2(200, 200)) - float(coin.RADIUS)) > 2.0:
			on_ring = false
	_check("buttons arranged in a circle around the tap point", on_ring)
	holder.free()


# 4. Each verb routes through the event system with the right event name
func _test_verbs_trigger_events() -> void:
	var main: Node = _spawn_main()
	if main == null:
		return

	var seen: Array = []
	for verb in ["look", "talk", "use", "take", "go"]:
		main.event_system.register_handler("door", verb, func(p): seen.append(p))

	for verb in ["look", "talk", "use", "take", "go"]:
		main.room_renderer.hotspot_clicked.emit("door")
		var btn: Control = main.root_control.get_node("VerbCoinOverlay/VerbBtn_%s" % verb)
		btn.pressed.emit()

	_check("all 5 verbs dispatched one event each", seen.size() == 5, str(seen.size()))
	var names: Array = []
	for p in seen:
		names.append(str(p.get("event")))
	_check("events named look/talk/use/take/go", names == ["look", "talk", "use", "take", "go"], str(names))
	for p in seen:
		if p.get("object") != "door":
			_check("event carries the tapped object id", false, str(p))
			return
	_check("event carries the tapped object id", true)

	# Coin must close after picking a verb
	main.room_renderer.hotspot_clicked.emit("door")
	main.root_control.get_node("VerbCoinOverlay/VerbBtn_use").pressed.emit()
	_check("coin closes after verb selected", main.verb_coin.is_open() == false)
	main.free()


# 5. Dismissal: tap elsewhere and 3s-style timeout
func _test_verb_coin_dismiss_tap_elsewhere() -> void:
	var holder := Control.new()
	root.add_child(holder)
	var coin := _new_scripted("res://scripts/verb_coin.gd")
	coin.open("door", Vector2(150, 150), holder)
	var backdrop: Control = holder.get_node("VerbCoinOverlay/VerbCoinBackdrop")

	var ev := InputEventMouseButton.new()
	ev.button_index = MOUSE_BUTTON_LEFT
	ev.pressed = true
	backdrop.gui_input.emit(ev)
	_check("tap elsewhere dismisses the coin", coin.is_open() == false)
	holder.free()


func _test_verb_coin_dismiss_timeout() -> void:
	var holder := Control.new()
	root.add_child(holder)
	var coin := _new_scripted("res://scripts/verb_coin.gd")
	coin.timeout_seconds = 0.2  # shrink the 3s law for test speed
	coin.open("door", Vector2(150, 150), holder)
	_check("coin open while waiting for timeout", coin.is_open())
	await create_timer(0.5).timeout
	_check("coin auto-dismisses after timeout", coin.is_open() == false)
	holder.free()


# 6. Inventory panel: slots render, tap selects the active item
func _test_inventory_ui() -> void:
	var holder := Control.new()
	root.add_child(holder)
	var inv := _new_scripted("res://scripts/inventory_ui.gd")
	var panel: PanelContainer = inv.build()
	holder.add_child(panel)

	inv.refresh(["rusty_key", "old_map"])
	var slots := _live_buttons(inv.grid, "InvSlot_")
	_check("inventory renders one slot per item", slots.size() == 2, str(slots.size()))
	var big := true
	for s in slots:
		if s.custom_minimum_size.x < 64.0 or s.custom_minimum_size.y < 64.0:
			big = false
	_check("inventory slots are 64px touch targets", big)

	inv.refresh([])
	var slots_after := _live_buttons(inv.grid, "InvSlot_")
	_check("empty inventory shows no slots", slots_after.is_empty())

	inv.refresh(["rusty_key"])
	var chosen: Array = []
	inv.item_selected.connect(func(item): chosen.append(item))
	var key_slot: Control = inv.grid.get_node("InvSlot_rusty_key")
	key_slot.pressed.emit()
	_check("tapping a slot selects the active item",
			inv.active_item == "rusty_key" and chosen == ["rusty_key"], str(chosen))
	inv.clear_active()
	_check("clear_active disarms the item", inv.active_item == "")
	holder.free()


# 7. Sentence line through the wired game_manager
func _test_sentence_line() -> void:
	var main: Node = _spawn_main()
	if main == null:
		return

	# Phase 7: the world is data-driven — the tavern exit is "door_back"
	# (label "Door to Village") from data/rooms/tavern.json.
	# Script every verb so the tests never touch the LLM
	for verb in ["look", "talk", "use", "take", "go"]:
		main.event_system.register_handler("door_back", verb, func(_p): pass)

	main.room_renderer.hotspot_clicked.emit("door_back")
	_check("sentence line names the tapped object",
			str(main.sentence_line.text) == "DOOR TO VILLAGE", str(main.sentence_line.text))

	main.root_control.get_node("VerbCoinOverlay/VerbBtn_look").pressed.emit()
	_check("sentence line reads LOOK AT DOOR",
			str(main.sentence_line.text).begins_with("LOOK AT DOOR"), str(main.sentence_line.text))

	# Active inventory item composes the classic use-on sentence
	main.inventory_ui.item_selected.emit("key")
	_check("selecting an item arms it as active", main.active_item == "key")
	_check("active item + USE builds USE KEY ON DOOR sentence",
			str(main._build_sentence("use", "door_back", "key")) == "USE KEY ON DOOR TO VILLAGE",
			str(main._build_sentence("use", "door_back", "key")))

	main.room_renderer.hotspot_clicked.emit("door_back")
	main.root_control.get_node("VerbCoinOverlay/VerbBtn_use").pressed.emit()
	_check("armed item flows into the use sentence",
			str(main.sentence_line.text).begins_with("USE KEY ON DOOR"), str(main.sentence_line.text))
	_check("active item clears after the verb fires", main.active_item == "")
	main.free()


## Instantiate the real main scene (full wiring) without leaking it.
func _spawn_main() -> Node:
	var packed: PackedScene = load("res://main.tscn")
	if packed == null:
		_check("main.tscn loads", false)
		return null
	var main: Node = packed.instantiate()
	root.add_child(main)
	var wired: bool = main.get("verb_coin") != null and main.get("event_system") != null \
			and main.get("inventory_ui") != null and main.get("sentence_line") != null
	_check("main scene wires Phase 3 UI modules", wired)
	if not wired:
		main.free()
		return null
	return main
