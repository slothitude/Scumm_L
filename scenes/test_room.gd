extends Node3D
## Phase 6 demo — the SCULMM cinematic look: toon cel shading + spring camera.
##
## Run:
##   Godot_v4.6.1-stable_win64_console.exe --path . res://scenes/test_room.tscn
##
## A cel-shaded floor, obstacle box, and capsule player (all with ink
## outlines), under a spring-arm camera that follows the actor inside the room
## bounds. Click anywhere and the capsule walks there; a scripted auto-click
## (fed through the same click pipeline as real mouse clicks) fires on start,
## and on arrival the camera-followed, cel-shaded scene is saved as
## scenes/test_room_cinematic.png as evidence and the demo quits.

const TOON_SCRIPT: String = "res://scripts/toon_cel.gd"
const WALKBOX_SCRIPT: String = "res://scripts/walkbox_manager.gd"
const MOVEMENT_SCRIPT: String = "res://scripts/actor_movement.gd"
const SPRING_SCRIPT: String = "res://scripts/spring_camera.gd"
const WALK_MASK: int = 1 << 2  # walk layer 3 (WalkboxManager.WALK_LAYER)
const OBSTACLE_MASK: int = 1 << 1  # click layer 2 — solid, carved out of the navmesh

const CAPTURE_PATH: String = "res://scenes/test_room_cinematic.png"
const FLOOR_HALF: float = 5.0
const BOX_CENTER: Vector3 = Vector3(1.05, 0.6, 0.9)
const BOX_SIZE: Vector3 = Vector3(1.6, 1.2, 1.6)
const PLAYER_COLOR: Color = Color(0.85, 0.75, 0.5)
const FLOOR_COLOR: Color = Color(0.35, 0.28, 0.22)
const BOX_COLOR: Color = Color(0.62, 0.38, 0.25)
const AUTO_CLICK_TARGET: Vector3 = Vector3(-1.6, 0, 0.4)
const AUTO_CLICK_FRAME: int = 30
const CAMERA_FOV: float = 50.0
const SETTLE_FRAMES: int = 30

var _toon: RefCounted
var _camera: Camera3D
var _spring: RefCounted
var _player: CharacterBody3D
var _movement: RefCounted
var _walkbox: RefCounted
var _frame: int = 0
var _auto_click_fired: bool = false


func _ready() -> void:
	_toon = RefCounted.new()
	_toon.set_script(load(TOON_SCRIPT))
	_build_environment()
	_build_floor()
	_build_obstacle()
	_build_player()
	_setup_navigation()

	_movement.arrived_at.connect(_on_arrived)
	print("[demo] player at %s — auto-clicking %s in %d frames"
			% [_player.position, AUTO_CLICK_TARGET, AUTO_CLICK_FRAME])


func _physics_process(delta: float) -> void:
	_movement.tick(delta)
	if _spring != null and _camera != null:
		_spring.tick(delta)
	_frame += 1
	if not _auto_click_fired and _frame >= AUTO_CLICK_FRAME:
		_auto_click_fired = true
		_auto_click()


func _unhandled_input(event: InputEvent) -> void:
	if event is InputEventMouseButton and event.pressed \
			and event.button_index == MOUSE_BUTTON_LEFT:
		_handle_click((event as InputEventMouseButton).position)


# ============================================================
# Scene construction
# ============================================================

func _build_environment() -> void:
	var cam := Camera3D.new()
	cam.name = "DemoCamera"
	cam.fov = CAMERA_FOV
	cam.keep_aspect = Camera3D.KEEP_WIDTH   # portrait window: keep the horizontal fov
	add_child(cam)
	_camera = cam
	cam.make_current()

	var light := DirectionalLight3D.new()
	light.rotation = Vector3(-0.9, -0.5, 0)
	light.light_energy = 1.2
	add_child(light)
	# The cel shader bands against the room's own key light.
	_toon.set_light_direction(-light.transform.basis.z)

	var world_env := WorldEnvironment.new()
	var env := Environment.new()
	env.ambient_light_source = Environment.AMBIENT_SOURCE_COLOR
	env.ambient_light_color = Color(0.35, 0.32, 0.4)
	env.ambient_light_energy = 0.7
	world_env.environment = env
	add_child(world_env)


func _build_floor() -> void:
	var mesh := MeshInstance3D.new()
	mesh.name = "FloorMesh"
	var quad := PlaneMesh.new()
	quad.size = Vector2(FLOOR_HALF * 2, FLOOR_HALF * 2)
	mesh.mesh = quad
	_toon.apply_to_mesh(mesh, FLOOR_COLOR)   # toon, no ink hull on a flat slab
	mesh.position = Vector3(0, -0.01, 0)
	add_child(mesh)

	# Collision slab (walk layer) — walk-raycast target for clicks.
	var body := StaticBody3D.new()
	body.name = "FloorBody"
	body.collision_layer = WALK_MASK
	body.collision_mask = 0
	var shape := CollisionShape3D.new()
	var box := BoxShape3D.new()
	box.size = Vector3(FLOOR_HALF * 2, 0.1, FLOOR_HALF * 2)
	shape.shape = box
	body.add_child(shape)
	body.position = Vector3(0, -0.05, 0)
	add_child(body)


func _build_obstacle() -> void:
	var body := StaticBody3D.new()
	body.name = "Obstacle"
	body.collision_layer = OBSTACLE_MASK
	body.collision_mask = 0
	var shape := CollisionShape3D.new()
	var box := BoxShape3D.new()
	box.size = BOX_SIZE
	shape.shape = box
	body.add_child(shape)
	body.position = BOX_CENTER
	add_child(body)

	var mesh := MeshInstance3D.new()
	var box_mesh := BoxMesh.new()
	box_mesh.size = BOX_SIZE
	mesh.mesh = box_mesh
	mesh.name = "ObstacleMesh"
	mesh.position = BOX_CENTER
	add_child(mesh)
	_toon.apply_to_mesh(mesh, BOX_COLOR)
	_toon.apply_outline(mesh, BOX_COLOR)


func _build_player() -> void:
	_player = CharacterBody3D.new()
	_player.name = "Player"
	_player.collision_layer = 0
	_player.collision_mask = 0  # the walkbox law constrains the actor

	var shape_node := CollisionShape3D.new()
	var capsule := CapsuleShape3D.new()
	capsule.radius = 0.3
	capsule.height = 1.0
	shape_node.shape = capsule
	_player.add_child(shape_node)

	var mesh_node := MeshInstance3D.new()
	var capsule_mesh := CapsuleMesh.new()
	capsule_mesh.radius = 0.3
	capsule_mesh.height = 1.0
	mesh_node.mesh = capsule_mesh
	mesh_node.position = Vector3(0, 0.5, 0)
	_player.add_child(mesh_node)
	_toon.apply_to_mesh(mesh_node, PLAYER_COLOR)
	_toon.apply_outline(mesh_node, PLAYER_COLOR)

	_player.position = Vector3(0, 0.55, 3.2)
	add_child(_player)

	# --- Spring-arm camera: above and behind, clamped into the room ---
	_spring = RefCounted.new()
	_spring.set_script(load(SPRING_SCRIPT))
	_spring.setup(_camera, _player)
	_spring.set_room_bounds(AABB(
			Vector3(-FLOOR_HALF + 0.5, 1.0, -FLOOR_HALF + 0.5),
			Vector3((FLOOR_HALF - 0.5) * 2.0, 10.0, (FLOOR_HALF - 0.5) * 2.0)))
	_spring.snap_to_target()

	_movement = RefCounted.new()
	_movement.set_script(load(MOVEMENT_SCRIPT))


func _setup_navigation() -> void:
	_walkbox = RefCounted.new()
	_walkbox.set_script(load(WALKBOX_SCRIPT))

	var polygon := PackedVector3Array([
		Vector3(-FLOOR_HALF + 0.5, 0, -FLOOR_HALF + 0.5),
		Vector3(FLOOR_HALF - 0.5, 0, -FLOOR_HALF + 0.5),
		Vector3(FLOOR_HALF - 0.5, 0, FLOOR_HALF - 0.5),
		Vector3(-FLOOR_HALF + 0.5, 0, FLOOR_HALF - 0.5),
	])
	_walkbox.setup_walkbox(self, polygon)
	var ok: bool = _walkbox.bake_navigation()
	print("[demo] navigation baked=%s regions=%d" % [ok, _walkbox.get_region_count()])
	_movement.setup(_player, _walkbox)
	await _walkbox.await_map_sync(get_tree())
	print("[demo] navigation map synced=%s" % _walkbox.is_map_ready())


# ============================================================
# Click-to-walk
# ============================================================

func _auto_click() -> void:
	var screen_pos: Vector2 = _camera.unproject_position(AUTO_CLICK_TARGET)
	print("[demo] auto-click at screen %s (world %s)" % [screen_pos, AUTO_CLICK_TARGET])
	_handle_click(screen_pos)


func _handle_click(screen_position: Vector2) -> void:
	var from: Vector3 = _camera.project_ray_origin(screen_position)
	var to: Vector3 = from + _camera.project_ray_normal(screen_position) * 50.0

	var space := get_world_3d().direct_space_state
	var query := PhysicsRayQueryParameters3D.create(from, to)
	query.collision_mask = WALK_MASK
	var hit: Dictionary = space.intersect_ray(query)
	var point: Vector3 = hit.get("position", to)
	if hit.is_empty():
		var plane_hit: Variant = Plane(Vector3.UP, 0.0).intersects_ray(from, to - from)
		if plane_hit != null:
			point = plane_hit

	var target: Vector3 = _walkbox.get_walk_target(point, _player.global_position)
	if not _walkbox.last_snap_valid:
		print("[demo] click %s is not walkable from here — ignored" % point)
		return
	if _movement.walk_to(target):
		print("[demo] walking %s → %s" % [_player.global_position, target])
	else:
		print("[demo] walk refused (unreachable) → %s" % target)


func _on_arrived(position: Vector3) -> void:
	print("[demo] ARRIVED at %s (target was %s)" % [position, _movement.get_position()])
	for i in SETTLE_FRAMES:  # let the spring camera settle on the follow pose
		await get_tree().physics_frame
	_spring.tick(1.0 / 60.0)
	_save_capture()


func _save_capture() -> void:
	await RenderingServer.frame_post_draw
	var img: Image = get_viewport().get_texture().get_image()
	var path := ProjectSettings.globalize_path(CAPTURE_PATH)
	var err := img.save_png(path)
	print("[demo] capture saved (%s): %s" % [error_string(err), path])
	get_tree().quit(0)
