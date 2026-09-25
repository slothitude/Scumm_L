extends RefCounted
## CharacterActor — character visuals + animation controller (Phase 6).
##
## Loads a character GLB (Monkey Mesh) over the player body via GLTFDocument
## and plays its named animations (walk / idle / talk) through its
## AnimationPlayer. When there is no GLB — or the GLB carries no such animation
## — the controller falls back to procedural motion: the capsule bobs while
## walking and breathes at IDLE_SPEED while idle. Lip sync (Phase 5 TTS word
## timings) drives mouth openness on word boundaries.
##
## Drive with tick(delta) once per physics frame (the room renderer does this).

const IDLE_SPEED: float = 1.0              # idle breathe cycles / second
const WALK_BOB_AMPLITUDE: float = 0.12     # walk bob height (world units)
const WALK_BOB_SPEED: float = 8.0          # walk bob cycles / second
const LIP_SYNC_SCALE: float = 0.35         # max mouth-open scale (1.0 = mouth's own height)
const LIP_SYNC_RAMP: float = 4.0           # open/close ramp across a word (0..0.5 -> 0..1)
const MOUTH_NODE_HINT: String = "mouth"    # node-name substring treated as the mouth
const MODE_IDLE: String = "idle"
const MODE_WALK: String = "walk"
const MODE_TALK: String = "talk"

var _body: CharacterBody3D
var _visual: Node3D
var _visual_base_y: float = 0.0
var _using_gltf: bool = false
var _anim_player: AnimationPlayer
var _mouth_node: Node3D
var _mouth_base_scale_y: float = 1.0
var _mode: String = MODE_IDLE
var _walking: bool = false
var _clock: float = 0.0
var _timings: Array = []
var _talk_clock: float = -1.0              # < 0 = lip sync idle


## Wires the controller to an actor body and its fallback visual (the capsule).
func setup(body: CharacterBody3D, fallback_visual: Node3D = null) -> void:
	_body = body
	_visual = fallback_visual
	_visual_base_y = fallback_visual.position.y if fallback_visual != null else 0.0
	_using_gltf = false
	_scan_anim_player(_body)
	_scan_mouth(_visual)


## Loads a character GLB over the body and swaps it in as the visual.
## Returns false (and keeps the current visual) when the file is missing or
## cannot be parsed — the capsule stays.
func load_character(glb_path: String) -> bool:
	if _body == null or glb_path == "" or not FileAccess.file_exists(glb_path):
		return false

	var gltf := GLTFDocument.new()
	var state := GLTFState.new()
	if gltf.append_from_file(glb_path, state) != OK:
		return false
	var scene: Node = gltf.generate_scene(state)
	if scene == null:
		return false

	var visual := scene as Node3D
	if visual == null:
		visual = Node3D.new()
		visual.add_child(scene)
	visual.name = "CharacterVisual"

	var previous := _visual
	_body.add_child(visual)
	_visual = visual
	_visual_base_y = 0.0
	_using_gltf = true
	_scan_anim_player(visual)
	_scan_mouth(visual)

	if previous != null and is_instance_valid(previous):
		previous.queue_free()
	return true


## Plays a named animation (walk / idle / talk / any GLTF clip). Returns true
## when the character really has that clip; false means the procedural
## fallback (bob / breathe) drives the visuals instead.
func play_animation(name: String) -> bool:
	_set_mode(name)
	return has_animation(name)


func has_animation(name: String) -> bool:
	return _anim_player != null and _anim_player.has_animation(name)


## Feeds Phase 5 TTS word timings ([{word, start_ms, end_ms}, ...]) and starts
## the talk clock. Malformed entries are dropped; returns true when every
## entry was accepted.
func set_lip_sync(word_timings: Array) -> bool:
	var clean: Array = []
	for entry in word_timings:
		if entry is Dictionary and entry.has_all(["start_ms", "end_ms"]):
			clean.append({
				"word": str(entry.get("word", "")),
				"start_ms": int(entry["start_ms"]),
				"end_ms": int(entry["end_ms"]),
			})
	_timings = clean
	_talk_clock = 0.0 if not clean.is_empty() else -1.0
	if _talk_clock >= 0.0:
		_set_mode(MODE_TALK)
	return clean.size() == word_timings.size()


func stop_lip_sync() -> void:
	_talk_clock = -1.0


## 0.0 (closed) .. LIP_SYNC_SCALE (open), sampled at the talk clock.
func get_mouth_open() -> float:
	if _talk_clock < 0.0:
		return 0.0
	var t_ms := _talk_clock * 1000.0
	for timing in _timings:
		var start := float(timing["start_ms"])
		var end := float(timing["end_ms"])
		if t_ms >= start and t_ms < end:
			var span := maxf(end - start, 1.0)
			var progress := (t_ms - start) / span
			var envelope := clampf(minf(progress, 1.0 - progress) * LIP_SYNC_RAMP * 2.0, 0.0, 1.0)
			return LIP_SYNC_SCALE * envelope
	return 0.0


func set_walking(walking: bool) -> void:
	_walking = walking
	if _talk_clock >= 0.0:
		return  # a playing line owns the body until it ends
	_set_mode(MODE_WALK if walking else MODE_IDLE)


func is_using_gltf() -> bool:
	return _using_gltf


func get_visual() -> Node3D:
	return _visual


func get_mode() -> String:
	return _mode


func is_talking() -> bool:
	return _talk_clock >= 0.0


## Call once per physics frame — bobs/breathes the visual and advances lip sync.
func tick(delta: float) -> void:
	if _visual == null or not is_instance_valid(_visual):
		return
	_clock += delta

	# Procedural motion only when the character has no clip for its mode —
	# a real walk/idle animation owns the skeleton instead.
	var amplitude := 0.0
	var speed := IDLE_SPEED
	if not has_animation(_mode):
		if _walking:
			amplitude = WALK_BOB_AMPLITUDE
			speed = WALK_BOB_SPEED
		else:
			amplitude = WALK_BOB_AMPLITUDE * 0.25
			speed = IDLE_SPEED
	_visual.position.y = _visual_base_y + sin(_clock * TAU * speed) * amplitude

	if _talk_clock >= 0.0:
		_talk_clock += delta
		if _past_last_word():
			stop_lip_sync()
			_set_mode(MODE_WALK if _walking else MODE_IDLE)
	_apply_mouth(get_mouth_open())


# ============================================================
# Internals
# ============================================================

## Switches mode and plays the matching GLTF clip when the character has one.
func _set_mode(mode: String) -> void:
	_mode = mode
	if _anim_player != null and _anim_player.has_animation(_mode) \
			and _anim_player.current_animation != _mode:
		_anim_player.play(_mode)


func _past_last_word() -> bool:
	if _timings.is_empty():
		return true
	var last: Dictionary = _timings[_timings.size() - 1]
	return _talk_clock * 1000.0 >= float(last["end_ms"])


func _scan_anim_player(node: Node) -> void:
	_anim_player = null
	if node == null:
		return
	if node is AnimationPlayer:
		_anim_player = node
		return
	for child in node.get_children():
		if child is AnimationPlayer:
			_anim_player = child
			return


func _scan_mouth(node: Node3D) -> void:
	_mouth_node = null
	if node == null:
		return
	if node is Node3D and node.name.to_lower().contains(MOUTH_NODE_HINT):
		_mouth_node = node
		_mouth_base_scale_y = node.scale.y
		return
	for child in node.get_children():
		if child is Node3D:
			_scan_mouth(child)
			if _mouth_node != null:
				return


func _apply_mouth(open_amount: float) -> void:
	if _mouth_node == null or not is_instance_valid(_mouth_node):
		return
	_mouth_node.scale.y = _mouth_base_scale_y * (1.0 + open_amount)
