## Radial verb coin — the touch-friendly SCUMM verb picker.
## RefCounted builder owned by the UI layer (game_manager). Creates its own
## overlay Control which the caller parents into the scene tree.
##
## Engine law #4: every verb is an intent — the coin emits verb_selected and
## never mutates game state.
##
## House palette: dark navy #070c1c, gold #ffcf5c, cyan #5ce1ff.

extends RefCounted

signal verb_selected(verb: String, object_id: String)

const COLOR_NAVY := Color("070c1c")
const COLOR_GOLD := Color("ffcf5c")
const COLOR_CYAN := Color("5ce1ff")

const VERBS := [
	{"verb": "look", "icon": "👁", "label": "LOOK"},
	{"verb": "talk", "icon": "💬", "label": "TALK"},
	{"verb": "use", "icon": "✋", "label": "USE"},
	{"verb": "take", "icon": "🖐", "label": "TAKE"},
	{"verb": "go", "icon": "➡", "label": "GO"},
]

const BUTTON_SIZE := 64.0          # touch-first: minimum 64px hit area
const RADIUS := 92.0               # coin ring radius around the tap point
const START_ANGLE_DEG := -90.0     # LOOK sits at 12 o'clock
const DEFAULT_TIMEOUT := 3.0
const OVERLAY_NAME := "VerbCoinOverlay"
const BACKDROP_NAME := "VerbCoinBackdrop"

var timeout_seconds: float = DEFAULT_TIMEOUT

var _overlay: Control
var _object_id: String = ""
var _open: bool = false
var _timer_generation: int = 0


func is_open() -> bool:
	return _open


func get_object_id() -> String:
	return _object_id


## Open the coin centered on `center` (coordinates of `parent`'s space).
func open(object_id: String, center: Vector2, parent: Control) -> void:
	if parent == null:
		return
	_ensure_overlay(parent)
	_object_id = object_id
	_open = true
	_overlay.visible = true
	_clear_buttons()
	_build_backdrop()
	_build_buttons(center)
	_start_timeout()


func dismiss() -> void:
	_open = false
	_timer_generation += 1
	if _overlay != null and is_instance_valid(_overlay):
		_overlay.visible = false
		_clear_buttons()


# ============================================================
# Construction
# ============================================================

func _ensure_overlay(parent: Control) -> void:
	if _overlay != null and is_instance_valid(_overlay):
		if _overlay.get_parent() != parent:
			_overlay.get_parent().remove_child(_overlay)
			parent.add_child(_overlay)
		return
	_overlay = Control.new()
	_overlay.name = OVERLAY_NAME
	_overlay.set_anchors_preset(Control.PRESET_FULL_RECT)
	_overlay.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_overlay.z_index = 100
	parent.add_child(_overlay)


func _clear_buttons() -> void:
	if _overlay == null or not is_instance_valid(_overlay):
		return
	for child in _overlay.get_children():
		_overlay.remove_child(child)
		child.queue_free()


func _build_backdrop() -> void:
	# Full-screen catcher: any tap outside the coin dismisses it.
	var backdrop := Control.new()
	backdrop.name = BACKDROP_NAME
	backdrop.set_anchors_preset(Control.PRESET_FULL_RECT)
	backdrop.mouse_filter = Control.MOUSE_FILTER_STOP
	backdrop.gui_input.connect(_on_backdrop_input)
	_overlay.add_child(backdrop)


func _build_buttons(center: Vector2) -> void:
	var count := VERBS.size()
	var step := TAU / float(count)
	for i in count:
		var v: Dictionary = VERBS[i]
		var angle := deg_to_rad(START_ANGLE_DEG) + step * float(i)
		var offset := Vector2(cos(angle), sin(angle)) * RADIUS
		var btn := _make_button(v)
		btn.position = center + offset - Vector2(BUTTON_SIZE, BUTTON_SIZE) * 0.5
		_overlay.add_child(btn)


func _make_button(v: Dictionary) -> Button:
	var btn := Button.new()
	btn.name = "VerbBtn_%s" % v.verb
	btn.text = "%s\n%s" % [v.icon, v.label]
	btn.custom_minimum_size = Vector2(BUTTON_SIZE, BUTTON_SIZE)
	btn.size = Vector2(BUTTON_SIZE, BUTTON_SIZE)
	btn.focus_mode = Control.FOCUS_NONE
	btn.add_theme_font_size_override("font_size", 15)
	btn.add_theme_color_override("font_color", COLOR_GOLD)
	btn.add_theme_color_override("font_hover_color", COLOR_CYAN)
	btn.add_theme_color_override("font_pressed_color", COLOR_CYAN)

	var normal := StyleBoxFlat.new()
	normal.bg_color = Color(COLOR_NAVY.r, COLOR_NAVY.g, COLOR_NAVY.b, 0.92)
	normal.set_border_width_all(2)
	normal.border_color = COLOR_GOLD
	normal.set_corner_radius_all(32)  # round coin face
	normal.set_content_margin_all(4)
	btn.add_theme_stylebox_override("normal", normal)

	var hover := normal.duplicate()
	hover.border_color = COLOR_CYAN
	hover.bg_color = Color(COLOR_NAVY.r, COLOR_NAVY.g, COLOR_NAVY.b, 1.0)
	btn.add_theme_stylebox_override("hover", hover)
	btn.add_theme_stylebox_override("pressed", hover)

	btn.pressed.connect(_on_verb_pressed.bind(str(v.verb)))
	return btn


func _start_timeout() -> void:
	_timer_generation += 1
	var gen := _timer_generation
	var tree := _overlay.get_tree()
	if tree == null:
		return
	tree.create_timer(timeout_seconds).timeout.connect(func():
		if gen == _timer_generation and _open:
			dismiss())


# ============================================================
# Events
# ============================================================

func _on_verb_pressed(verb: String) -> void:
	if not _open:
		return
	var oid := _object_id
	dismiss()
	verb_selected.emit(verb, oid)


func _on_backdrop_input(event: InputEvent) -> void:
	if event is InputEventMouseButton and event.pressed:
		dismiss()
	elif event is InputEventScreenTouch and event.pressed:
		dismiss()
