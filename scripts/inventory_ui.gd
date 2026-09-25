## Inventory panel — dockable bottom bar with a grid of item slots.
## RefCounted builder owned by the UI layer (game_manager); builds its own
## PanelContainer which the caller parents into the scene tree.
##
## Tapping a slot makes that item the "active item" — the next verb
## interaction uses it ("USE KEY ON DOOR").
##
## Engine law #4: UI emits, never mutates — this panel only reports taps.
##
## House palette: dark navy #070c1c, gold #ffcf5c, cyan #5ce1ff.

extends RefCounted

signal item_selected(item: String)

const COLOR_NAVY := Color("070c1c")
const COLOR_GOLD := Color("ffcf5c")
const COLOR_CYAN := Color("5ce1ff")

const SLOT_SIZE := 64.0            # touch-first: minimum 64px hit area
const GRID_COLS := 6
const PANEL_NAME := "InventoryPanel"
const GRID_NAME := "InventoryGrid"

# Emoji icons by keyword — no external assets needed.
const ITEM_ICONS := {
	"key": "🔑", "sword": "⚔", "coin": "🪙", "gold": "🪙",
	"potion": "🧪", "flask": "🧪", "bottle": "🍷",
	"scroll": "📜", "book": "📖", "map": "🗺",
	"torch": "🔥", "candle": "🕯", "lantern": "🏮",
	"bread": "🍞", "ale": "🍺", "tankard": "🍺", "apple": "🍎",
	"rope": "🪢", "lockpick": "🗝", "ring": "💍",
	"shield": "🛡", "hammer": "🔨", "shovel": "🥄",
}

var panel: PanelContainer
var grid: GridContainer
var active_item: String = ""

var _empty_label: Label
var _slot_style_normal: StyleBoxFlat
var _slot_style_active: StyleBoxFlat


## Build the panel, docked along the parent's bottom edge. The caller sets
## the pixel offsets and adds it to the tree.
func build() -> PanelContainer:
	panel = PanelContainer.new()
	panel.name = PANEL_NAME
	panel.anchor_left = 0.0
	panel.anchor_right = 1.0
	panel.anchor_top = 1.0
	panel.anchor_bottom = 1.0
	panel.add_theme_stylebox_override("panel", _make_panel_style())

	grid = GridContainer.new()
	grid.name = GRID_NAME
	grid.columns = GRID_COLS
	grid.add_theme_constant_override("h_separation", 6)
	grid.add_theme_constant_override("v_separation", 4)
	panel.add_child(grid)

	_slot_style_normal = _make_slot_style(COLOR_GOLD)
	_slot_style_active = _make_slot_style(COLOR_CYAN)

	_empty_label = Label.new()
	_empty_label.name = "EmptyLabel"
	_empty_label.text = "(no items)"
	_empty_label.add_theme_font_size_override("font_size", 13)
	_empty_label.add_theme_color_override("font_color", Color(0.55, 0.55, 0.45))
	grid.add_child(_empty_label)

	return panel


## Rebuild the slots from the inventory array.
func refresh(inventory: Array) -> void:
	if panel == null or not is_instance_valid(panel):
		return
	for child in grid.get_children():
		grid.remove_child(child)
		child.queue_free()

	if inventory.is_empty():
		_empty_label.visible = true
		grid.add_child(_empty_label)
		return

	_empty_label.visible = false
	for item in inventory:
		grid.add_child(_make_slot(str(item)))


func clear_active() -> void:
	active_item = ""


# ============================================================
# Construction helpers
# ============================================================

func _make_slot(item: String) -> Button:
	var btn := Button.new()
	btn.name = "InvSlot_%s" % item
	btn.text = "%s\n%s" % [_icon_for_item(item), item.to_upper()]
	btn.custom_minimum_size = Vector2(SLOT_SIZE, SLOT_SIZE)
	btn.focus_mode = Control.FOCUS_NONE
	btn.add_theme_font_size_override("font_size", 11)
	btn.add_theme_color_override("font_color", COLOR_GOLD)
	btn.add_theme_color_override("font_hover_color", COLOR_CYAN)
	btn.add_theme_color_override("font_pressed_color", COLOR_CYAN)
	btn.add_theme_stylebox_override("normal", _slot_style_normal)
	btn.add_theme_stylebox_override("hover", _slot_style_active)
	btn.add_theme_stylebox_override("pressed", _slot_style_active)
	btn.tooltip_text = item
	btn.pressed.connect(_on_slot_pressed.bind(item))
	return btn


func _icon_for_item(item: String) -> String:
	var lower := item.to_lower()
	for keyword in ITEM_ICONS:
		if lower.contains(keyword):
			return ITEM_ICONS[keyword]
	return "📦"


func _make_panel_style() -> StyleBoxFlat:
	var style := StyleBoxFlat.new()
	style.bg_color = Color(COLOR_NAVY.r, COLOR_NAVY.g, COLOR_NAVY.b, 0.9)
	style.set_border_width_all(2)
	style.border_color = Color(COLOR_GOLD.r, COLOR_GOLD.g, COLOR_GOLD.b, 0.5)
	style.set_corner_radius_all(8)
	style.set_content_margin_all(6)
	return style


func _make_slot_style(border: Color) -> StyleBoxFlat:
	var style := StyleBoxFlat.new()
	style.bg_color = Color(0.05, 0.08, 0.16, 1.0)
	style.set_border_width_all(2)
	style.border_color = border
	style.set_corner_radius_all(8)
	style.set_content_margin_all(4)
	return style


# ============================================================
# Events
# ============================================================

func _on_slot_pressed(item: String) -> void:
	active_item = item
	# Re-highlight: the active slot shows the cyan border.
	for child in grid.get_children():
		if child is Button:
			child.add_theme_stylebox_override(
					"normal",
					_slot_style_active if str(item) == str(child.tooltip_text) else _slot_style_normal)
	item_selected.emit(item)
