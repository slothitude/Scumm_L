## Event-driven object interaction registry.
## RefCounted — pure logic, no nodes. Game scripts register handlers per
## object per event; trigger() routes a verb intent to the right callback.
##
## Handler signature: func(payload: Dictionary) -> void where payload is
##   {"object": object_id, "event": event, "item": item_id_or_empty}
##
## Engine law #5: logic-separate — this is game logic, kept out of the UI.
##
## Inventory items are handlers too: "use key on door" routes as
## trigger("door", "use", "rusty_key") — and an item can be the object
## itself via trigger_item(item_id, event).

extends RefCounted

## Emitted when no registered or default handler exists — Phase 4 wires
## this to the LLM so unscripted interactions still get a response.
signal unhandled_event(object_id: String, event: String, item: String)

const EVENTS := ["look", "talk", "use", "take", "go"]

var _handlers: Dictionary = {}   # "object_id|event" -> Callable
var _defaults: Dictionary = {}   # event -> Callable


## Register a handler for one object's event. Overwrites any previous one.
func register_handler(object_id: String, event: String, callback: Callable) -> void:
	_handlers[_key(object_id, event)] = callback


## Register a fallback for an event across all objects.
func register_default_handler(event: String, callback: Callable) -> void:
	_defaults[event] = callback


func has_handler(object_id: String, event: String) -> bool:
	return _handlers.has(_key(object_id, event))


func clear() -> void:
	_handlers.clear()
	_defaults.clear()


## Route a verb intent. Returns true when a registered handler (object or
## default) ran; false when the event fell through to unhandled_event.
func trigger(object_id: String, event: String, item: String = "") -> bool:
	var payload := {"object": object_id, "event": event, "item": item}

	var handler: Callable = _handlers.get(_key(object_id, event), Callable())
	if handler.is_valid():
		handler.call(payload)
		return true

	var default: Callable = _defaults.get(event, Callable())
	if default.is_valid():
		default.call(payload)
		return true

	unhandled_event.emit(object_id, event, item)
	return false


## Inventory item as the verb's object ("look at key", "use key" directly).
func trigger_item(item_id: String, event: String) -> bool:
	return trigger(item_id, event, item_id)


func _key(object_id: String, event: String) -> String:
	return "%s|%s" % [object_id, event]
