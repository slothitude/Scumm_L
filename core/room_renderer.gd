## 3D room renderer using SubViewport + Kenney GLB models.
## Builds a mini 3D scene per room with Camera3D, lighting, loaded models,
## and click-detection via raycasting against invisible StaticBody3D hitboxes.
## Phase 2: clicks also walk the player — WalkboxManager bakes the room's
## NavigationRegion3D walkboxes, ActorMovement drives the capsule, and a
## hotspot click is queued until the actor arrives (SCUMM law: walk first,
## then interact).
## Phase 6: the cinematic layer — every mesh gets the 3-band toon cel look,
## a spring-arm camera follows the actor inside the room bounds, and a
## character GLB (Monkey Mesh) replaces the capsule when one is available.
## Raycast layers are untouched: the toon shader is visual only.

extends Node

signal hotspot_clicked(hotspot_id: String)

const WALKBOX_SCRIPT: String = "res://scripts/walkbox_manager.gd"
const MOVEMENT_SCRIPT: String = "res://scripts/actor_movement.gd"
const TOON_SCRIPT: String = "res://scripts/toon_cel.gd"
const SPRING_SCRIPT: String = "res://scripts/spring_camera.gd"
const CHARACTER_SCRIPT: String = "res://scripts/character_actor.gd"
const PLAYER_CAPSULE_RADIUS: float = 0.3
const PLAYER_CAPSULE_HEIGHT: float = 1.0
const PLAYER_COLOR: Color = Color(0.85, 0.75, 0.5)
const PROP_TINT: Color = Color(1, 1, 1, 1)   # GLB props keep their own albedo texture
const WALK_RAY_LENGTH: float = 50.0
const CHARACTER_DIR: String = "res://assets/characters"
const CAMERA_BOUNDS: AABB = AABB(Vector3(-9.5, 1.2, -9.5), Vector3(19.0, 12.0, 19.0))

var _viewport_container: SubViewportContainer
var _sub_viewport: SubViewport
var _room_root: Node3D
var _camera: Camera3D
var _objects_node: Node3D
var _click_areas_node: Node3D

# Phase 6 — cinematic layer
var _toon: RefCounted
var _spring: RefCounted
var _character: RefCounted

# Phase 2 — walkboxes + actor
var _walkbox: RefCounted
var _player: CharacterBody3D
var _movement: RefCounted
var _pending_hotspot: String = ""      # interaction queued until the actor arrives
var _pending_room_data: Dictionary = {}


func build_room(room_id: String, room_data: Dictionary) -> SubViewportContainer:
	_clear_room()

	# --- SubViewportContainer (2D host, sized by game_manager) ---
	_viewport_container = SubViewportContainer.new()
	_viewport_container.name = "RoomViewport"
	_viewport_container.stretch = true

	# --- SubViewport (3D world) ---
	_sub_viewport = SubViewport.new()
	_sub_viewport.name = "RoomSubViewport"
	_sub_viewport.render_target_update_mode = SubViewport.UPDATE_ALWAYS
	_sub_viewport.transparent_bg = true
	_viewport_container.add_child(_sub_viewport)

	# --- Room root ---
	_room_root = Node3D.new()
	_room_root.name = "RoomRoot"
	_sub_viewport.add_child(_room_root)

	# --- Phase 6 — toon cel factory (visuals only; physics untouched) ---
	_toon = RefCounted.new()
	_toon.set_script(load(TOON_SCRIPT))

	# --- Camera (add to tree first, then set transform) ---
	_camera = Camera3D.new()
	_camera.name = "RoomCamera"
	_camera.projection = Camera3D.PROJECTION_ORTHOGONAL
	_camera.size = GameConsts.CAMERA_SIZE
	_room_root.add_child(_camera)
	# Set transform directly — look_at needs node in scene tree
	_camera.position = GameConsts.CAMERA_OFFSET
	_camera.rotation = Vector3(deg_to_rad(-30), 0, 0)

	# --- Lighting ---
	var dir_light := DirectionalLight3D.new()
	dir_light.name = "DirLight"
	dir_light.light_energy = GameConsts.LIGHT_ENERGY
	dir_light.rotation = Vector3(-0.8, -0.4, 0)
	_room_root.add_child(dir_light)
	# The cel shader bands on NdotL against the room's own key light.
	_toon.set_light_direction(-dir_light.transform.basis.z)

	var world_env := WorldEnvironment.new()
	var env := Environment.new()
	env.ambient_light_source = Environment.AMBIENT_SOURCE_COLOR
	env.ambient_light_color = GameConsts.AMBIENT_COLOR
	env.ambient_light_energy = 0.6
	world_env.environment = env
	_room_root.add_child(world_env)

	# --- Floor (toon cel, no ink outline — a hull on a flat slab just
	# z-fights a black border into the floor) ---
	var floor_mesh := MeshInstance3D.new()
	floor_mesh.name = "Floor"
	var floor_quad := PlaneMesh.new()
	floor_quad.size = Vector2(20, 20)
	floor_mesh.mesh = floor_quad
	_toon.apply_to_mesh(floor_mesh, GameConsts.FLOOR_COLOR)
	floor_mesh.position = Vector3(0, -0.01, 0)
	_room_root.add_child(floor_mesh)

	# Floor collision slab (walk layer) — the walkable surface for nav baking
	# and the target of walk raycasts. Top face sits exactly at y = 0 so props
	# resting on the floor carve cleanly out of the navmesh.
	var floor_body := StaticBody3D.new()
	floor_body.name = "FloorBody"
	floor_body.collision_layer = 1 << 2  # walk layer 3 (WalkboxManager.WALK_LAYER)
	floor_body.collision_mask = 0
	var floor_shape := CollisionShape3D.new()
	var floor_box := BoxShape3D.new()
	floor_box.size = Vector3(20, 0.1, 20)
	floor_shape.shape = floor_box
	floor_body.add_child(floor_shape)
	floor_body.position = Vector3(0, -0.05, 0)
	_room_root.add_child(floor_body)

	# --- Containers ---
	_objects_node = Node3D.new()
	_objects_node.name = "Objects"
	_room_root.add_child(_objects_node)

	_click_areas_node = Node3D.new()
	_click_areas_node.name = "ClickAreas"
	_room_root.add_child(_click_areas_node)

	# --- Load hotspots ---
	var hotspots: Dictionary = room_data.get("hotspots", {})
	for hotspot_id in hotspots:
		var h: Dictionary = hotspots[hotspot_id]
		_build_hotspot(hotspot_id, h)

	# --- Player actor (walkbox-driven) ---
	_build_player(room_data)

	# --- Spring-arm camera (follows the actor inside the room bounds) ---
	_spring = RefCounted.new()
	_spring.set_script(load(SPRING_SCRIPT))
	_spring.setup(_camera, _player)
	_spring.set_room_bounds(CAMERA_BOUNDS)
	_spring.snap_to_target()

	# --- Handle click input on the container (not SubViewport.gui_input) ---
	_viewport_container.gui_input.connect(_on_viewport_input)

	# --- Walkboxes (navigation) — baked once the container enters the tree,
	# because parsing/baking needs live collision geometry and a nav map. ---
	_pending_room_data = room_data
	_pending_hotspot = ""
	if _viewport_container.is_inside_tree():
		_setup_navigation(room_data)
	else:
		_viewport_container.tree_entered.connect(
				_on_room_tree_entered, CONNECT_ONE_SHOT)

	return _viewport_container


func clear_room() -> void:
	_clear_room()


func _clear_room() -> void:
	if _viewport_container != null and _viewport_container.is_inside_tree():
		_viewport_container.queue_free()
	_viewport_container = null
	_sub_viewport = null
	_room_root = null
	_camera = null
	_objects_node = null
	_click_areas_node = null
	if _walkbox != null:
		_walkbox.clear()
	_walkbox = null
	_player = null
	_movement = null
	_toon = null
	_spring = null
	_character = null
	_pending_hotspot = ""
	_pending_room_data = {}


# ============================================================
# Phase 2 — Walkboxes, actor movement, click-to-walk
# ============================================================

func _on_room_tree_entered() -> void:
	# tree_entered fires before the container's descendants are themselves in
	# the tree, so defer: by the next idle frame the whole room subtree is live
	# and navigation parsing/baking can see the collision geometry.
	var data: Dictionary = _pending_room_data
	_pending_room_data = {}
	_setup_navigation.call_deferred(data)


func _setup_navigation(room_data: Dictionary) -> void:
	if _room_root == null or not _room_root.is_inside_tree():
		return
	_walkbox = RefCounted.new()
	_walkbox.set_script(load(WALKBOX_SCRIPT))

	var boxes: Array = room_data.get("walkboxes", [])
	if boxes.is_empty():
		# Default: the whole 20x20 floor, inset from the visual edge.
		_walkbox.setup_walkbox(_room_root, _default_walkbox_polygon())
	else:
		for poly in boxes:
			_walkbox.setup_walkbox(_room_root, PackedVector3Array(poly))

	if not _walkbox.bake_navigation():
		print("[RoomRenderer] Navigation bake produced no walkable area — clicks will not walk.")
		return

	_movement = RefCounted.new()
	_movement.set_script(load(MOVEMENT_SCRIPT))
	_movement.setup(_player, _walkbox)
	_movement.arrived_at.connect(_on_actor_arrived)

	# Sync the nav map so click-to-walk works the moment the room appears.
	await _walkbox.await_map_sync(get_tree())


func _default_walkbox_polygon() -> PackedVector3Array:
	return PackedVector3Array([
		Vector3(-9, 0, -9), Vector3(9, 0, -9),
		Vector3(9, 0, 9), Vector3(-9, 0, 9),
	])


func _build_player(room_data: Dictionary) -> void:
	_player = CharacterBody3D.new()
	_player.name = "Player"
	# The walkbox law constrains the actor — no physical collision needed.
	_player.collision_layer = 0
	_player.collision_mask = 0

	var shape_node := CollisionShape3D.new()
	var capsule := CapsuleShape3D.new()
	capsule.radius = PLAYER_CAPSULE_RADIUS
	capsule.height = PLAYER_CAPSULE_HEIGHT
	shape_node.shape = capsule
	_player.add_child(shape_node)

	# Capsule visual — cel-shaded, ink-outlined, and the fallback actor when
	# no character GLB is available.
	var mesh_node := MeshInstance3D.new()
	var mesh := CapsuleMesh.new()
	mesh.radius = PLAYER_CAPSULE_RADIUS
	mesh.height = PLAYER_CAPSULE_HEIGHT
	mesh_node.mesh = mesh
	mesh_node.position = Vector3(0, PLAYER_CAPSULE_HEIGHT * 0.5, 0)
	_player.add_child(mesh_node)

	_player.position = room_data.get("player_spawn", Vector3(0, 0.55, 3.0))
	_room_root.add_child(_player)

	# --- Phase 6 — character controller (GLB or capsule fallback) ---
	_character = RefCounted.new()
	_character.set_script(load(CHARACTER_SCRIPT))
	_character.setup(_player, mesh_node)
	var glb_path := _find_character_model(room_data)
	if glb_path != "" and _character.load_character(glb_path):
		_toon.apply_to_mesh(_character.get_visual(), PROP_TINT)
		_toon.apply_outline(_character.get_visual(), PROP_TINT)
		print("[RoomRenderer] character GLB loaded: %s" % glb_path)
	else:
		_toon.apply_to_mesh(mesh_node, PLAYER_COLOR)
		_toon.apply_outline(mesh_node, PLAYER_COLOR)
		if glb_path != "":
			print("[RoomRenderer] character GLB failed to load: %s — capsule fallback" % glb_path)


## Room-declared character model first, then any GLB shipped in
## assets/characters/ (the Monkey Mesh drop folder). "" when neither exists.
func _find_character_model(room_data: Dictionary) -> String:
	var declared := str(room_data.get("character_model", ""))
	if declared != "" and FileAccess.file_exists(declared):
		return declared
	if DirAccess.dir_exists_absolute(CHARACTER_DIR):
		var dir := DirAccess.open(CHARACTER_DIR)
		if dir != null:
			dir.list_dir_begin()
			var file := dir.get_next()
			while file != "":
				if not dir.current_is_dir() and file.to_lower().ends_with(".glb"):
					dir.list_dir_end()
					return CHARACTER_DIR + "/" + file
				file = dir.get_next()
			dir.list_dir_end()
	return ""


## Public click entry point (screen position in SubViewport coordinates).
## Walks to the clicked point; a hotspot click is queued until arrival —
## the SCUMM law: walk first, then interact.
func handle_click(screen_position: Vector2) -> void:
	if _camera == null or _room_root == null or not _room_root.is_inside_tree():
		return

	var from: Vector3 = _camera.project_ray_origin(screen_position)
	var to: Vector3 = from + _camera.project_ray_normal(screen_position) * WALK_RAY_LENGTH

	var hotspot_id := _raycast_hotspot(from, to)
	var walk_point := _raycast_walk_point(from, to)

	var started := false
	if _walkbox != null and _walkbox.is_baked() and _movement != null:
		var from_pos: Vector3 = _player.global_position if _player != null else Vector3.INF
		var target: Vector3 = _walkbox.get_walk_target(walk_point, from_pos)
		if _walkbox.last_snap_valid:
			started = _movement.walk_to(target)

	if hotspot_id == "":
		return
	if started:
		_pending_hotspot = hotspot_id  # interact when the actor arrives
	else:
		# Can't walk there (no walkbox / unreachable / bake failed) —
		# interact from where the actor stands.
		hotspot_clicked.emit(hotspot_id)


func _on_viewport_input(event: InputEvent) -> void:
	if not (event is InputEventMouseButton):
		return
	var mb: InputEventMouseButton = event as InputEventMouseButton
	if not mb.pressed or mb.button_index != MOUSE_BUTTON_LEFT:
		return
	handle_click(mb.position)


## Hotspot hitboxes live on GameConsts.CLICK_LAYER.
func _raycast_hotspot(from: Vector3, to: Vector3) -> String:
	var space_state: PhysicsDirectSpaceState3D = _room_root.get_world_3d().direct_space_state
	var query := PhysicsRayQueryParameters3D.create(from, to)
	query.collision_mask = GameConsts.CLICK_LAYER

	var result: Dictionary = space_state.intersect_ray(query)
	if result.size() > 0:
		var collider: Node = result.collider
		if collider.has_meta("hotspot_id"):
			return str(collider.get_meta("hotspot_id"))
	return ""


## Walkable-surface hit (walk layer), with a mathematical y=0 plane fallback.
func _raycast_walk_point(from: Vector3, to: Vector3) -> Vector3:
	var space_state: PhysicsDirectSpaceState3D = _room_root.get_world_3d().direct_space_state
	var query := PhysicsRayQueryParameters3D.create(from, to)
	query.collision_mask = 1 << 2  # walk layer 3

	var result: Dictionary = space_state.intersect_ray(query)
	if result.size() > 0:
		return result.position

	var dir := to - from
	var hit: Variant = Plane(Vector3.UP, 0.0).intersects_ray(from, dir)
	return hit if hit != null else to


func _on_actor_arrived(_position: Vector3) -> void:
	if _pending_hotspot != "":
		var hotspot_id := _pending_hotspot
		_pending_hotspot = ""
		hotspot_clicked.emit(hotspot_id)


func _physics_process(delta: float) -> void:
	if _movement != null:
		_movement.tick(delta)
	if _character != null:
		_character.set_walking(_movement != null and _movement.is_walking())
		_character.tick(delta)
	if _spring != null and _camera != null and _camera.is_inside_tree():
		_spring.tick(delta)


func get_camera() -> Camera3D:
	return _camera


func get_spring_camera() -> RefCounted:
	return _spring


func get_character() -> RefCounted:
	return _character


func get_toon() -> RefCounted:
	return _toon


func get_player() -> CharacterBody3D:
	return _player


func get_movement() -> RefCounted:
	return _movement


func get_walkbox() -> RefCounted:
	return _walkbox


func get_pending_interaction() -> String:
	return _pending_hotspot


func _build_hotspot(hotspot_id: String, data: Dictionary) -> void:
	# Load 3D model if specified
	var model_path: String = data.get("model", "")
	if model_path != "":
		var model: Node3D = _load_glb(model_path)
		if model != null:
			model.position = data.get("position", Vector3.ZERO)
			model.rotation = data.get("rotation", Vector3.ZERO)
			model.scale = data.get("scale", Vector3.ONE)
			model.name = "Obj_%s" % hotspot_id
			_objects_node.add_child(model)
			# Phase 6 — the prop gets the cel look and its ink outline.
			_toon.apply_to_mesh(model, data.get("tint", PROP_TINT))
			_toon.apply_outline(model, data.get("tint", PROP_TINT))

	# Create invisible click area (always, even for models)
	var click_size: Vector3 = data.get("click_size", Vector3(1, 1.5, 1))
	var click_pos: Vector3 = data.get("position", Vector3.ZERO)
	# Offset click area center up by half height
	click_pos.y += click_size.y * 0.5

	var body := StaticBody3D.new()
	body.name = "Click_%s" % hotspot_id
	body.collision_layer = GameConsts.CLICK_LAYER
	body.collision_mask = GameConsts.CLICK_LAYER
	body.set_meta("hotspot_id", hotspot_id)
	body.position = click_pos

	var shape := CollisionShape3D.new()
	var box := BoxShape3D.new()
	box.size = click_size
	shape.shape = box
	body.add_child(shape)

	_click_areas_node.add_child(body)

	# Add floating label
	var label_pos: Vector3 = data.get("position", Vector3.ZERO)
	label_pos.y += click_size.y + 0.3
	var label := Label3D.new()
	label.name = "Label_%s" % hotspot_id
	label.text = data.get("label", hotspot_id)
	label.font_size = 16
	label.billboard = BaseMaterial3D.BILLBOARD_ENABLED
	label.position = label_pos
	label.modulate = Color(1, 1, 0.8, 0.7)
	_click_areas_node.add_child(label)


func _load_glb(path: String) -> Node3D:
	# Use FileAccess to check existence — ResourceLoader.exists may not find unimported GLBs
	if not FileAccess.file_exists(path):
		print("[RoomRenderer] GLB file not found: %s" % path)
		return null

	var gltf_doc := GLTFDocument.new()
	var gltf_state := GLTFState.new()
	var err: int = gltf_doc.append_from_file(path, gltf_state)
	if err != OK:
		print("[RoomRenderer] Failed to load GLB %s: %s" % [path, error_string(err)])
		return null

	var scene: Node = gltf_doc.generate_scene(gltf_state)
	if scene == null:
		print("[RoomRenderer] generate_scene returned null for %s" % path)
		return null

	var node_3d: Node3D = null
	if scene is Node3D:
		node_3d = scene
	else:
		# Wrap in Node3D if needed
		node_3d = Node3D.new()
		node_3d.add_child(scene)

	return node_3d
