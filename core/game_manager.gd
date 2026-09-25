# SCULMM ENGINE LAW:
# 1. The engine is the authority — the LLM proposes, the engine validates
# 2. Audio is the clock — word alignments drive every cut
# 3. Walkboxes constrain movement — NavigationRegion3D is the law
# 4. Every verb is an intent — UI emits, never mutates
# 5. Logic-separate — game state in RefCounted classes
# 6. The user gates every look — art, characters, cutscenes

## Main scene orchestrator for SCUMM-L.
## Builds UI programmatically, wires signals, handles input → LLM → state update flow.
## Uses RoomRenderer for 3D scene with Kenney GLB models.
## Integrates image_client for AI-generated visuals.

extends Node

var game_state: Node
var llm_client: Node
var prompt_builder: Node
var response_parser: Node
var game_master: RefCounted
var room_renderer: Node
var image_client: Node
var tts_client: Node
var _ui_icons: RefCounted

# UI references
var root_control: Control
var room_title: Label
var sentence_line: Label  # classic SCUMM "USE KEY ON DOOR" feedback
var room_area_host: Control  # Container that holds the SubViewportContainer
var narration_box: RichTextLabel
var input_field: LineEdit
var send_button: Button
var status_label: Label
var inventory_label: Label

# New UI references (image integration)
var portrait_panel: TextureRect
var closeup_overlay: PanelContainer
var room_bg_texture: TextureRect

# Phase 3: touch UI modules (RefCounted — logic lives outside the tree)
var verb_coin: RefCounted
var event_system: RefCounted
var inventory_ui: RefCounted
var active_item: String = ""  # inventory item armed for the next verb

# Phase 7: the game's content + puzzle scripting ("The Rusty Key")
var game_data: RefCounted

# Known image IDs (to avoid re-requesting)
var _known_image_ids: Array[String] = []
var _typing_tween: Tween


func _ready() -> void:
	game_state = get_node("/root/GameState")

	# Create core child nodes (not autoloads — owned by game_manager)
	prompt_builder = Node.new()
	prompt_builder.name = "PromptBuilder"
	prompt_builder.set_script(load("res://core/prompt_builder.gd"))
	add_child(prompt_builder)

	response_parser = Node.new()
	response_parser.name = "ResponseParser"
	response_parser.set_script(load("res://core/response_parser.gd"))
	add_child(response_parser)

	llm_client = Node.new()
	llm_client.name = "LLMClient"
	llm_client.set_script(load("res://core/llm_client.gd"))
	add_child(llm_client)

	room_renderer = Node.new()
	room_renderer.name = "RoomRenderer"
	room_renderer.set_script(load("res://core/room_renderer.gd"))
	add_child(room_renderer)

	image_client = Node.new()
	image_client.name = "ImageClient"
	image_client.set_script(load("res://core/image_client.gd"))
	add_child(image_client)

	tts_client = Node.new()
	tts_client.name = "TTSClient"
	tts_client.set_script(load("res://core/tts_client.gd"))
	add_child(tts_client)

	_ui_icons = RefCounted.new()
	_ui_icons.set_script(load("res://core/ui_icons.gd"))

	# Phase 4: the Game Master owns the LLM interaction loop
	game_master = RefCounted.new()
	game_master.set_script(load("res://scripts/game_master.gd"))

	# Phase 3: touch UI modules (RefCounted — build Controls, parented under root)
	verb_coin = RefCounted.new()
	verb_coin.set_script(load("res://scripts/verb_coin.gd"))

	event_system = RefCounted.new()
	event_system.set_script(load("res://scripts/event_system.gd"))

	inventory_ui = RefCounted.new()
	inventory_ui.set_script(load("res://scripts/inventory_ui.gd"))

	# Phase 7: load the world — rooms, cast, items, puzzle handlers. The
	# engine handles everything from here (verb clicks -> event system ->
	# scripted puzzles or LLM -> state changes -> room transitions).
	game_data = RefCounted.new()
	game_data.set_script(load("res://scripts/game_data.gd"))
	if not game_data.load_all(game_state, event_system, game_master, tts_client):
		push_warning("[Game] data/ world files missing or malformed — built-in test world active")
	game_data.narration_line.connect(_on_game_narration)
	game_data.room_mutated.connect(_on_room_mutated)

	_build_ui()
	_wire_signals()
	_show_room(game_state.current_room)


# ============================================================
# UI Construction
# ============================================================

func _build_ui() -> void:
	# Root fills the viewport
	root_control = Control.new()
	root_control.name = "RootUI"
	root_control.set_anchors_preset(Control.PRESET_FULL_RECT)
	add_child(root_control)

	# Dark background
	var bg := ColorRect.new()
	bg.name = "Background"
	bg.color = GameConsts.COLOR_BG
	bg.set_anchors_preset(Control.PRESET_FULL_RECT)
	root_control.add_child(bg)

	# --- Top bar: room title + inventory ---
	var top_bar := HBoxContainer.new()
	top_bar.name = "TopBar"
	top_bar.set_anchors_preset(Control.PRESET_TOP_WIDE)
	top_bar.offset_bottom = 50
	top_bar.add_theme_constant_override("separation", 20)
	root_control.add_child(top_bar)

	room_title = Label.new()
	room_title.name = "RoomTitle"
	room_title.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	room_title.add_theme_font_size_override("font_size", 26)
	room_title.add_theme_color_override("font_color", GameConsts.COLOR_ACCENT)
	room_title.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	top_bar.add_child(room_title)

	inventory_label = Label.new()
	inventory_label.name = "InventoryLabel"
	inventory_label.add_theme_font_size_override("font_size", 14)
	inventory_label.add_theme_color_override("font_color", Color(0.7, 0.7, 0.5))
	inventory_label.custom_minimum_size = Vector2(200, 0)
	inventory_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	top_bar.add_child(inventory_label)
	_update_inventory_display()

	# --- Middle: room area host (holds 3D SubViewportContainer) ---
	room_area_host = Control.new()
	room_area_host.name = "RoomArea"
	room_area_host.anchor_left = 0.0
	room_area_host.anchor_top = 0.0
	room_area_host.anchor_right = 1.0
	room_area_host.anchor_bottom = 1.0
	room_area_host.offset_left = 40
	room_area_host.offset_top = 88  # below the sentence line
	room_area_host.offset_right = -40
	room_area_host.offset_bottom = -240  # above the inventory panel
	# Dark background behind 3D viewport
	var room_bg := ColorRect.new()
	room_bg.name = "RoomBG"
	room_bg.color = Color(0.04, 0.03, 0.06)
	room_bg.set_anchors_preset(Control.PRESET_FULL_RECT)
	room_area_host.add_child(room_bg)

	# Room background texture (behind 3D viewport)
	room_bg_texture = TextureRect.new()
	room_bg_texture.name = "RoomBGTexture"
	room_bg_texture.set_anchors_preset(Control.PRESET_FULL_RECT)
	room_bg_texture.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	room_bg_texture.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_COVERED
	room_bg_texture.modulate = Color(1, 1, 1, 0.85)  # Visible behind 3D viewport
	room_bg_texture.visible = false
	room_area_host.add_child(room_bg_texture)

	root_control.add_child(room_area_host)

	# --- Sentence line (classic SCUMM "USE KEY ON DOOR" feedback) ---
	sentence_line = Label.new()
	sentence_line.name = "SentenceLine"
	sentence_line.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	sentence_line.add_theme_font_size_override("font_size", 20)
	sentence_line.add_theme_color_override("font_color", GameConsts.COLOR_ACCENT)
	sentence_line.anchor_left = 0.0
	sentence_line.anchor_right = 1.0
	sentence_line.offset_left = 40
	sentence_line.offset_right = -40
	sentence_line.offset_top = 54
	sentence_line.offset_bottom = 84
	sentence_line.text = ""
	root_control.add_child(sentence_line)

	# --- Inventory panel (bottom dock, Phase 3) ---
	var inv_panel: PanelContainer = inventory_ui.build()
	inv_panel.offset_left = 20
	inv_panel.offset_right = -20
	inv_panel.offset_top = -232
	inv_panel.offset_bottom = -160
	root_control.add_child(inv_panel)
	inventory_ui.refresh(game_state.inventory)

	# --- Portrait panel (NPC portrait in narration area) ---
	portrait_panel = TextureRect.new()
	portrait_panel.name = "PortraitPanel"
	portrait_panel.custom_minimum_size = Vector2(64, 64)
	portrait_panel.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	portrait_panel.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
	portrait_panel.visible = false
	root_control.add_child(portrait_panel)
	portrait_panel.z_index = 10  # Above other content
	# Position top-left of narration area
	portrait_panel.anchor_left = 0.0
	portrait_panel.anchor_top = 1.0
	portrait_panel.anchor_right = 0.0
	portrait_panel.anchor_bottom = 1.0
	portrait_panel.offset_left = 45
	portrait_panel.offset_top = -155
	portrait_panel.offset_right = 115
	portrait_panel.offset_bottom = -85

	# --- Closeup overlay (centered panel for object detail views) ---
	closeup_overlay = PanelContainer.new()
	closeup_overlay.name = "CloseupOverlay"
	closeup_overlay.set_anchors_preset(Control.PRESET_CENTER)
	closeup_overlay.offset_left = -280
	closeup_overlay.offset_top = -280
	closeup_overlay.offset_right = 280
	closeup_overlay.offset_bottom = 280
	closeup_overlay.visible = false
	var closeup_vbox := VBoxContainer.new()
	closeup_vbox.name = "CloseupVBox"
	closeup_vbox.alignment = BoxContainer.ALIGNMENT_CENTER
	closeup_overlay.add_child(closeup_vbox)

	var closeup_img := TextureRect.new()
	closeup_img.name = "CloseupImage"
	closeup_img.custom_minimum_size = Vector2(512, 512)
	closeup_img.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	closeup_img.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
	closeup_vbox.add_child(closeup_img)

	var closeup_label := Label.new()
	closeup_label.name = "CloseupLabel"
	closeup_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	closeup_label.add_theme_font_size_override("font_size", 14)
	closeup_label.add_theme_color_override("font_color", GameConsts.COLOR_TEXT)
	closeup_vbox.add_child(closeup_label)

	var closeup_dismiss := Button.new()
	closeup_dismiss.name = "CloseupDismiss"
	closeup_dismiss.text = "Close"
	closeup_dismiss.custom_minimum_size = Vector2(100, 0)
	closeup_vbox.add_child(closeup_dismiss)

	root_control.add_child(closeup_overlay)

	# --- Narration box ---
	narration_box = RichTextLabel.new()
	narration_box.name = "NarrationBox"
	narration_box.bbcode_enabled = true
	narration_box.scroll_following = true
	narration_box.add_theme_font_size_override("normal_font_size", 17)
	narration_box.add_theme_color_override("default_color", GameConsts.COLOR_TEXT)
	narration_box.anchor_left = 0.0
	narration_box.anchor_right = 1.0
	narration_box.anchor_bottom = 1.0
	narration_box.anchor_top = 1.0
	narration_box.offset_left = 40
	narration_box.offset_top = -155
	narration_box.offset_right = -40
	narration_box.offset_bottom = -60
	# Background panel — sibling behind RichTextLabel, not a child
	var narr_bg := ColorRect.new()
	narr_bg.name = "NarrationBG"
	narr_bg.color = GameConsts.COLOR_NARRATION_BG
	narr_bg.anchor_left = 0.0
	narr_bg.anchor_right = 1.0
	narr_bg.anchor_bottom = 1.0
	narr_bg.anchor_top = 1.0
	narr_bg.offset_left = 40
	narr_bg.offset_top = -155
	narr_bg.offset_right = -40
	narr_bg.offset_bottom = -60
	root_control.add_child(narr_bg)
	root_control.add_child(narration_box)

	# --- Bottom bar: input + status ---
	var bottom_bar := HBoxContainer.new()
	bottom_bar.name = "BottomBar"
	bottom_bar.anchor_left = 0.0
	bottom_bar.anchor_right = 1.0
	bottom_bar.anchor_bottom = 1.0
	bottom_bar.anchor_top = 1.0
	bottom_bar.offset_left = 40
	bottom_bar.offset_top = -50
	bottom_bar.offset_right = -40
	bottom_bar.offset_bottom = -10
	bottom_bar.add_theme_constant_override("separation", 10)
	root_control.add_child(bottom_bar)

	input_field = LineEdit.new()
	input_field.name = "InputField"
	input_field.placeholder_text = "Type an action... (examine, talk, use, go, or free text)"
	input_field.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	input_field.add_theme_font_size_override("font_size", 16)
	bottom_bar.add_child(input_field)

	send_button = Button.new()
	send_button.name = "SendButton"
	send_button.text = "Send"
	send_button.custom_minimum_size = Vector2(90, 0)
	bottom_bar.add_child(send_button)

	status_label = Label.new()
	status_label.name = "StatusLabel"
	status_label.add_theme_font_size_override("font_size", 13)
	status_label.add_theme_color_override("font_color", Color(0.5, 0.8, 0.5))
	status_label.custom_minimum_size = Vector2(150, 0)
	status_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	bottom_bar.add_child(status_label)


func _build_verb_bar() -> void:
	pass  # superseded by the Phase 3 verb coin — kept as a no-op for compatibility


# ============================================================
# Signal Wiring
# ============================================================

func _wire_signals() -> void:
	send_button.pressed.connect(_on_send_pressed)
	input_field.text_submitted.connect(_on_text_submitted)

	# Phase 4: verb+object flows through the Game Master, not straight to the LLM
	game_master.setup(llm_client, response_parser, prompt_builder, game_state)
	game_master.interaction_completed.connect(_on_gm_interaction_completed)
	game_master.interaction_failed.connect(_on_gm_failed)
	llm_client.request_status.connect(_on_llm_status)

	room_renderer.hotspot_clicked.connect(_on_hotspot_clicked)

	game_state.room_changed.connect(_on_room_changed)
	game_state.inventory_changed.connect(_on_inventory_changed)

	# Image client signals
	image_client.image_received.connect(_on_image_received)
	image_client.image_failed.connect(_on_image_failed)

	# TTS client signals
	tts_client.voice_complete.connect(_on_voice_complete)

	# Phase 3: verb coin → event system → (unscripted) Game Master
	verb_coin.verb_selected.connect(_on_verb_selected)
	event_system.unhandled_event.connect(_on_unhandled_event)
	inventory_ui.item_selected.connect(_on_inventory_item_selected)

	# Closeup dismiss button
	var dismiss_btn = closeup_overlay.get_node("CloseupVBox/CloseupDismiss")
	dismiss_btn.pressed.connect(func(): closeup_overlay.visible = false)


# ============================================================
# Room Rendering (3D)
# ============================================================

func _show_room(room_id: String) -> void:
	var room: Dictionary = game_state.get_room_data(room_id)
	if room.is_empty():
		narration_box.append_text("[color=red]Error: Room '%s' not found.[/color]\n" % room_id)
		return

	_build_room_view(room_id, room)

	# Show room description on first visit
	if not game_state.has_flag("visited_%s" % room_id):
		narration_box.append_text("[i]%s[/i]\n\n" % room.get("description", ""))
		game_state.set_flag("visited_%s" % room_id, true)
	else:
		narration_box.append_text("[i]You return to %s.[/i]\n" % room.get("name", ""))


## Rebuild just the 3D view of the current room — no intro narration. Used
## when puzzle scripting mutates the room (a revealed hidden door).
func _rebuild_room_view() -> void:
	var room: Dictionary = game_state.get_room_data()
	if room.is_empty():
		return
	_build_room_view(game_state.current_room, room)


func _build_room_view(room_id: String, room: Dictionary) -> void:
	room_title.text = room.get("name", "Unknown")

	# Clear previous room viewport
	for child in room_area_host.get_children():
		if child.name != "RoomBG" and child.name != "RoomBGTexture":
			child.queue_free()

	# Build 3D room via room_renderer
	var viewport_container: SubViewportContainer = room_renderer.build_room(room_id, room)
	viewport_container.set_anchors_preset(Control.PRESET_FULL_RECT)
	room_area_host.add_child(viewport_container)


# ============================================================
# Player Input Handling
# ============================================================

func _on_hotspot_clicked(hotspot_id: String) -> void:
	if llm_client.is_busy():
		return

	# Touch-first: open the verb coin centered on the object's room area.
	# No per-hotspot screen position comes from the renderer, so the coin
	# centers on the room view itself.
	var center: Vector2 = room_area_host.get_global_position() + room_area_host.size * 0.5
	verb_coin.open(hotspot_id, center, root_control)
	sentence_line.text = _display_name(hotspot_id).to_upper()


func _on_verb_selected(verb: String, object_id: String) -> void:
	var item := active_item if verb == "use" else ""
	sentence_line.text = _build_sentence(verb, object_id, item)
	game_state.add_to_history("user", sentence_line.text.to_lower())

	# Law #4: the coin emitted an intent — the event system routes it.
	event_system.trigger(object_id, verb, item)

	active_item = ""
	inventory_ui.clear_active()


func _on_inventory_item_selected(item: String) -> void:
	active_item = item
	sentence_line.text = "USE %s ..." % item.to_upper().replace("_", " ")


## No scripted handler claimed the verb — hand the intent to the Game Master
## so the LLM narrates it (Phase 4 integration point).
func _on_unhandled_event(object_id: String, event: String, _item: String) -> void:
	if llm_client.is_busy():
		return
	narration_box.append_text("\n[color=aqua]> %s[/color]\n" % sentence_line.text)
	game_master.process_interaction(_verb_to_action(event), object_id, {
		"verb_label": event.capitalize(),
		"target_label": _display_name(object_id),
	})


func _verb_to_action(verb: String) -> String:
	match verb:
		"look":
			return "examine"
		_:
			return verb


func _build_sentence(verb: String, object_id: String, item: String) -> String:
	var obj_name := _display_name(object_id).to_upper()
	if verb == "use" and item != "":
		return "USE %s ON %s" % [item.to_upper().replace("_", " "), obj_name]
	var verb_text := verb.to_upper()
	match verb:
		"look":
			verb_text = "LOOK AT"
		"talk":
			verb_text = "TALK TO"
		"go":
			verb_text = "GO TO"
	return "%s %s" % [verb_text, obj_name]


func _display_name(object_id: String) -> String:
	var hotspot: Dictionary = game_state.get_hotspot_data(object_id)
	if not hotspot.is_empty() and hotspot.has("label"):
		return str(hotspot.label)
	return object_id.replace("_", " ")


func _on_send_pressed() -> void:
	var text := input_field.text.strip_edges()
	if text == "" or llm_client.is_busy():
		return
	input_field.text = ""
	_submit_action(text)


func _on_text_submitted(text: String) -> void:
	var stripped := text.strip_edges()
	if stripped == "" or llm_client.is_busy():
		return
	input_field.text = ""
	_submit_action(stripped)


func _submit_action(text: String) -> void:
	narration_box.append_text("\n[color=aqua]> %s[/color]\n" % text)
	game_state.add_to_history("user", text)

	var action: Dictionary = _parse_action(text)
	game_master.process_interaction(action["action"], action["target"], {"raw_input": text})


func _parse_action(text: String) -> Dictionary:
	var lower := text.to_lower()

	# Detect verb patterns — multi-word verbs checked first with explicit offsets
	if lower.begins_with("look at "):
		return {"action": "examine", "target": text.substr(8).strip_edges()}
	if lower.begins_with("talk to "):
		return {"action": "talk", "target": text.substr(8).strip_edges()}
	if lower.begins_with("walk to "):
		return {"action": "go", "target": text.substr(8).strip_edges()}
	if lower.begins_with("pick up "):
		return {"action": "examine", "target": text.substr(8).strip_edges()}
	if lower.begins_with("go to "):
		return {"action": "go", "target": text.substr(6).strip_edges()}

	# Single-word verbs
	if lower.begins_with("examine "):
		return {"action": "examine", "target": text.substr(8).strip_edges()}
	if lower.begins_with("look "):
		return {"action": "examine", "target": text.substr(5).strip_edges()}
	if lower.begins_with("talk "):
		return {"action": "talk", "target": text.substr(5).strip_edges()}
	if lower.begins_with("use "):
		return {"action": "use", "target": text.substr(4).strip_edges()}
	if lower.begins_with("go "):
		return {"action": "go", "target": text.substr(3).strip_edges()}
	if lower.begins_with("walk "):
		return {"action": "go", "target": text.substr(5).strip_edges()}
	if lower.begins_with("take "):
		return {"action": "examine", "target": text.substr(5).strip_edges()}
	if lower.begins_with("grab "):
		return {"action": "examine", "target": text.substr(5).strip_edges()}

	# Default: free-text action
	return {"action": "custom", "target": text}


# ============================================================
# LLM Response Handling
# ============================================================

## Phase 4: the Game Master has parsed, validated, and applied everything.
## This handler only displays the result (and logs the validated scripts —
## their execution engine arrives with Phase 2's integration).
## Phase 5: every segment is voiced — dialog through its cast voice, narration
## through the narrator — with a typing effect synced to the audio duration.
func _on_gm_interaction_completed(result: Dictionary) -> void:
	var segments := _build_voice_segments(result)
	if not segments.is_empty():
		_speak_segments(segments)  # fire-and-forget coroutine — input stays live

	# Validated script fragments — logged for now
	for frag in result.get("scripts", []):
		print("[GameMaster] script: %s" % frag)

	# Hallucinated locations get a player-facing note
	for rej in result.get("rejected_changes", []):
		var change = rej.get("change", {})
		if change is Dictionary and change.has("room"):
			narration_box.append_text("[color=yellow](Unknown location mentioned — staying here.)[/color]\n")

	# Dispatch image requests (fire-and-forget)
	for req in result.get("image_requests", []):
		_dispatch_image_request(req)

	# Re-enable input
	input_field.editable = true
	send_button.disabled = false
	input_field.grab_focus()


func _on_gm_failed(error: String) -> void:
	narration_box.append_text("\n[color=red]Error: %s[/color]\n" % error)
	input_field.editable = true
	send_button.disabled = false


# ============================================================
# TTS / Voice (Phase 5)
# ============================================================

## Narration first (narrator voice), then each npc_dialog line in its cast
## voice. Unknown speakers fall back to the narrator entry in voicecast.json.
func _build_voice_segments(result: Dictionary) -> Array:
	var segments: Array = []
	var narration := str(result.get("narration", "")).strip_edges()
	if narration != "":
		segments.append({"speaker": "narrator", "text": narration, "bbcode": "\n%s\n" % narration})
	for line in result.get("npc_dialog", []):
		if line is not Dictionary:
			continue
		var speaker := str(line.get("speaker", "?"))
		var text := str(line.get("text", "")).strip_edges()
		if text == "":
			continue
		segments.append({
			"speaker": speaker,
			"text": text,
			"bbcode": "[color=orange]%s:[/color] \"%s\"\n" % [speaker, text],
		})
	return segments


## Speak every segment in order. Each line is appended only once its audio is
## ready, so the typing reveal can run in sync with playback. If the TTS
## service is down the line is appended instantly instead — text never stalls.
func _speak_segments(segments: Array) -> void:
	for seg in segments:
		var text: String = seg["text"]
		var speaker: String = seg["speaker"]
		var voice: String = tts_client.voice_for(speaker)
		var result: Dictionary = await tts_client.synthesize(text, voice)
		if result.is_empty():
			# Service down / failed — text-only fallback, show instantly.
			narration_box.append_text(seg["bbcode"])
			continue
		var base := narration_box.get_total_character_count()
		narration_box.append_text(seg["bbcode"])
		var target := narration_box.get_total_character_count()
		narration_box.visible_characters = base  # hidden until the audio starts
		_start_typing(base, target, float(result["duration_ms"]))
		await tts_client.play_voice(text, voice)  # cache hit — starts immediately
	narration_box.visible_characters = -1


func _start_typing(base: int, target: int, duration_ms: float) -> void:
	if _typing_tween:
		_typing_tween.kill()
		_typing_tween = null
	if duration_ms <= 0.0 or target <= base:
		narration_box.visible_characters = -1
		return
	_typing_tween = create_tween()
	_typing_tween.tween_property(narration_box, "visible_characters", float(target), duration_ms / 1000.0).from(float(base))


## Lip-sync (Phase 6) consumes word_timings here; for now guarantee full reveal.
func _on_voice_complete(_word_timings: Array) -> void:
	narration_box.visible_characters = -1


func _dispatch_image_request(req: Dictionary) -> void:
	var img_type: String = req.get("type", "icon")
	var img_id: String = req.get("id", "")
	var prompt: String = req.get("prompt", "")
	var size: int = int(req.get("size", 64))

	if img_id == "" or prompt == "":
		return

	# Skip if already known
	if img_id in _known_image_ids:
		return

	image_client.request(img_id, img_type, prompt, size)


# ============================================================
# Image Response Handling
# ============================================================

func _on_image_received(img_id: String, img_type: String, texture: Texture2D) -> void:
	_known_image_ids.append(img_id)

	match img_type:
		"icon":
			inventory_ui.refresh(game_state.inventory)
		"portrait":
			_show_portrait(img_id, texture)
		"dialogue_frame":
			_show_dialogue_frame(texture)
		"background":
			_show_room_background(texture)
		"atmosphere":
			_show_room_background(texture)
		"closeup":
			_show_closeup(texture)
		"pixelate":
			inventory_ui.refresh(game_state.inventory)
		"cursor":
			inventory_ui.refresh(game_state.inventory)
		"silhouette":
			_show_portrait(img_id, texture)
		"alpha":
			_show_portrait(img_id, texture)


func _on_image_failed(img_id: String, img_type: String, error: String) -> void:
	print("[ImageClient] Failed: %s/%s — %s" % [img_type, img_id, error])
	# Show placeholder on failure
	var placeholder := _make_placeholder(img_type, img_id)
	if placeholder:
		match img_type:
			"portrait":
				_show_portrait(img_id, placeholder)
			"dialogue_frame":
				_show_dialogue_frame(placeholder)
			"silhouette":
				_show_portrait(img_id, placeholder)
			"closeup":
				_show_closeup(placeholder)


func _make_placeholder(img_type: String, img_id: String) -> Texture2D:
	var size := 64
	match img_type:
		"portrait": size = 256
		"dialogue_frame": size = 280
		"silhouette": size = 256
		"closeup": size = 512
		"background": size = 256
		"atmosphere": size = 256
		"pixelate": size = 64
		"cursor": size = 32
		"tile": size = 256

	var img := Image.create(size, size, false, Image.FORMAT_RGBA8)
	img.fill(Color(0.2, 0.15, 0.3, 0.8))
	return ImageTexture.create_from_image(img)


# ============================================================
# Image Display Methods
# ============================================================

func _show_portrait(img_id: String, texture: Texture2D) -> void:
	portrait_panel.texture = texture
	portrait_panel.visible = true
	var timer := get_tree().create_timer(10.0)
	timer.timeout.connect(func(): portrait_panel.visible = false)


func _show_dialogue_frame(texture: Texture2D) -> void:
	portrait_panel.texture = texture
	portrait_panel.visible = true
	# Dialogue frames stay longer — 15 seconds
	var timer := get_tree().create_timer(15.0)
	timer.timeout.connect(func(): portrait_panel.visible = false)


func _show_room_background(texture: Texture2D) -> void:
	room_bg_texture.texture = texture
	room_bg_texture.visible = true


func _show_closeup(texture: Texture2D) -> void:
	var closeup_img = closeup_overlay.get_node("CloseupVBox/CloseupImage")
	closeup_img.texture = texture
	closeup_overlay.visible = true




# ============================================================
# LLM Status Handlers
# ============================================================

func _on_llm_status(status: String) -> void:
	status_label.text = status
	if status != "" and status != "Error":
		input_field.editable = false
		send_button.disabled = true


# ============================================================
# State Change Handlers
# ============================================================

func _on_room_changed(room_id: String) -> void:
	_show_room(room_id)


## Canned lines from the puzzle scripting — the demo mechanics' own voice,
## shown even when the LLM is out of the loop.
func _on_game_narration(text: String) -> void:
	narration_box.append_text("[color=#c8b490]%s[/color]\n" % text)


## Puzzle scripting mutated the current room (e.g. the alley revealed its
## hidden door) — refresh the 3D view so the change is visible.
func _on_room_mutated(room_id: String) -> void:
	if room_id == game_state.current_room:
		_rebuild_room_view()


func _on_inventory_changed(item: String, added: bool) -> void:
	_update_inventory_display()
	inventory_ui.refresh(game_state.inventory)
	if added:
		narration_box.append_text("[color=green]  Acquired: %s[/color]\n" % item)
	else:
		narration_box.append_text("[color=yellow]  Lost: %s[/color]\n" % item)


func _update_inventory_display() -> void:
	if game_state.inventory.is_empty():
		inventory_label.text = "Inventory: (empty)"
	else:
		inventory_label.text = "Inventory: " + ", ".join(game_state.inventory)
