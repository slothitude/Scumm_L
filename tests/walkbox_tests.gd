extends SceneTree

## SCULMM walkbox + movement test battery — Phase 2.
## Run headless:
##   Godot_v4.6.1-stable_win64_console.exe --headless --path <project> \
##     --script res://tests/walkbox_tests.gd
## Exits 0 when all checks pass, 1 otherwise.

const WALKBOX_SCRIPT: String = "res://scripts/walkbox_manager.gd"
const MOVEMENT_SCRIPT: String = "res://scripts/actor_movement.gd"
const RENDERER_SCRIPT: String = "res://core/room_renderer.gd"
const WALK_MASK: int = 1 << 2   # walk layer 3 (WalkboxManager.WALK_LAYER)
const OBSTACLE_MASK: int = 1 << 1   # click layer 2 — solid hitboxes the nav bake carves out
const TICK_DELTA: float = 1.0 / 60.0
const MAX_WALK_TICKS: int = 1800

var _passed: int = 0
var _failed: int = 0
var _ran: bool = false
var _done: bool = false


## Autoloads and node _ready only exist once the tree is running, so the
## battery starts on the first process frame instead of _initialize().
func _process(_delta: float) -> bool:
	if not _ran:
		_ran = true
		_run_battery()
		return false
	return _done


func _run_battery() -> void:
	Engine.time_scale = 4.0
	print("=== SCULMM WALKBOX TESTS ===")
	await _test_region_created_from_polygon()
	await _test_actor_walks_to_clicked_position()
	await _test_actor_walks_around_obstacle()
	await _test_disconnected_islands_fail_gracefully()
	await _test_arrival_signal_fires()
	await _test_renderer_walk_first_then_interact()
	print("=== RESULTS: %d passed, %d failed ===" % [_passed, _failed])
	Engine.time_scale = 1.0
	_done = true
	quit(1 if _failed > 0 else 0)


func _check(name: String, ok: bool, detail: String = "") -> void:
	if ok:
		_passed += 1
		print("PASS: %s" % name)
	else:
		_failed += 1
		print("FAIL: %s %s" % [name, ("— " + detail) if detail != "" else ""])


# ============================================================
# 1. NavigationRegion3D can be created from a polygon
# ============================================================
func _test_region_created_from_polygon() -> void:
	# (async: awaits map sync and cleanup between tests)
	var room := _make_room(6.0)
	var wb: RefCounted = await _make_manager(room, [_square_polygon(5.0)])

	_check("setup_walkbox registers a walkbox", wb.get_region_count() == 1,
			"regions=%d" % wb.get_region_count())
	var region: NavigationRegion3D = room.get_node_or_null("WalkboxRegion0")
	_check("NavigationRegion3D is parented to the room", region != null)
	if region == null:
		room.queue_free()
		await physics_frame
		return
	_check("region carries a NavigationMesh", region.navigation_mesh != null)

	_check("bake_navigation() succeeds", wb.is_baked())
	_check("baked navmesh has polygons", region.navigation_mesh.get_polygon_count() > 0,
			"polygons=%d" % region.navigation_mesh.get_polygon_count())

	var snapped: Vector3 = wb.get_walk_target(Vector3(1.5, 0.0, 2.5))
	# Navmesh vertices quantize to the cell grid, so the y sits ~0.4 above the
	# polygon — compare the floor-plane (XZ) distance only.
	var snap_flat := Vector2(snapped.x - 1.5, snapped.z - 2.5).length()
	_check("click inside walkbox snaps to walkable point",
			wb.last_snap_valid and snap_flat < 0.5,
			"%s flat=%.3f" % [str(snapped), snap_flat])

	var outside: Vector3 = wb.get_walk_target(Vector3(50.0, 0.0, 50.0))
	_check("far off-walkbox click is rejected", not wb.last_snap_valid \
			and outside == Vector3(50.0, 0.0, 50.0), str(outside))

	room.queue_free()
	await process_frame  # let the deferred deletion flush before the next test
	await physics_frame


# ============================================================
# 2. Actor walks to a clicked position
# ============================================================
func _test_actor_walks_to_clicked_position() -> void:
	var room := _make_room(6.0)
	var wb: RefCounted = await _make_manager(room, [_square_polygon(5.0)])
	var mv: RefCounted = _make_actor(room, Vector3(0, 0.55, 3.0), wb)

	var target: Vector3 = wb.get_walk_target(Vector3(-3.0, 0.0, -3.0), mv.get_position())
	_check("walk target snaps valid", wb.last_snap_valid, str(target))
	_check("actor walk_to starts", mv.walk_to(target))
	_check("is_walking() true after walk_to", mv.is_walking())

	var result: Dictionary = await _walk_until_done(mv)
	var pos: Vector3 = mv.get_position()
	var flat := Vector2(pos.x - target.x, pos.z - target.z).length()
	_check("actor walks to the clicked position", result.arrived and flat <= 0.35,
			"arrived=%s dist=%.3f ticks=%d" % [result.arrived, flat, result.ticks])
	_check("actor stays on the floor plane", absf(pos.y - 0.55) < 0.2, "y=%.3f" % pos.y)

	room.queue_free()
	await process_frame  # let the deferred deletion flush before the next test
	await physics_frame


# ============================================================
# 3. Actor walks AROUND an obstacle (the path curves)
# ============================================================
func _test_actor_walks_around_obstacle() -> void:
	var room := _make_room(6.0)
	_add_obstacle(room, Vector3(0, 0.6, 0), Vector3(1.6, 1.2, 1.6))
	var wb: RefCounted = await _make_manager(room, [_square_polygon(5.0)])
	var mv: RefCounted = _make_actor(room, Vector3(0, 0.55, 3.0), wb)

	var start := Vector3(0, 0.55, 3.0)
	var goal := Vector3(0, 0, -3.0)

	var nav_path: PackedVector3Array = wb.get_path(start, goal)
	var nav_dev := _max_lateral_deviation(nav_path, start, goal)
	_check("nav path bends around the obstacle", nav_path.size() >= 3 and nav_dev > 0.4,
			"points=%d deviation=%.3f" % [nav_path.size(), nav_dev])

	_check("walk_to starts through the obstacle field", mv.walk_to(goal))
	var result: Dictionary = await _walk_until_done(mv)
	var pos: Vector3 = mv.get_position()
	var flat := Vector2(pos.x - goal.x, pos.z - goal.z).length()
	_check("actor arrives on the far side of the obstacle", result.arrived and flat <= 0.35,
			"arrived=%s dist=%.3f" % [result.arrived, flat])

	var traj: PackedVector3Array = result.path
	var traj_dev := _max_lateral_deviation(traj, start, goal)
	_check("trajectory curves around the obstacle", traj_dev > 0.4, "deviation=%.3f" % traj_dev)
	_check("trajectory never passes through the obstacle", not _trajectory_hits_box(traj),
			"points=%d" % traj.size())

	room.queue_free()
	await process_frame  # let the deferred deletion flush before the next test
	await physics_frame


# ============================================================
# 4. Walking between disconnected walkable areas fails gracefully
# ============================================================
func _test_disconnected_islands_fail_gracefully() -> void:
	var room := _make_room(6.0)
	var wb: RefCounted = await _make_manager(room, [
		_square_polygon_offset(2.5, Vector3(-3.5, 0, 0)),   # left island: x -6..-1
		_square_polygon_offset(2.5, Vector3(3.5, 0, 0)),    # right island: x 1..6
	])
	_check("two walkbox regions registered", wb.get_region_count() == 2)
	_check("islands baked", wb.is_baked())

	var mv: RefCounted = _make_actor(room, Vector3(-3.5, 0.55, 0), wb)
	var failures := {"fired": false, "target": Vector3.ZERO}
	var arrivals := {"count": 0}
	mv.walk_failed.connect(func(t: Vector3) -> void:
		failures.fired = true
		failures.target = t
	)
	mv.arrived_at.connect(func(_p: Vector3) -> void:
		arrivals.count += 1
	)

	wb.get_walk_target(Vector3(3.5, 0, 0), mv.get_position())
	_check("click on the other island is not snapped as walkable", not wb.last_snap_valid)
	_check("other island is unreachable per is_reachable",
			not wb.is_reachable(mv.get_position(), Vector3(3.5, 0, 0)))

	var before: Vector3 = mv.get_position()
	_check("walk_to across islands is refused", not mv.walk_to(Vector3(3.5, 0, 0)))

	for i in 10:
		await physics_frame
		mv.tick(TICK_DELTA)

	_check("actor stays put on its island", mv.get_position().distance_to(before) < 0.01,
			"moved %.4f" % mv.get_position().distance_to(before))
	_check("walk_failed fired", failures.fired, "target=%s" % str(failures.target))
	_check("no arrival fired", arrivals.count == 0)

	# ...but a walk inside its own island still works.
	var own_target: Vector3 = wb.get_walk_target(Vector3(-5.0, 0, 0), mv.get_position())
	_check("click on own island snaps valid", wb.last_snap_valid, str(own_target))
	_check("walk inside own island starts", mv.walk_to(own_target))
	var result: Dictionary = await _walk_until_done(mv)
	_check("walk inside own island arrives", result.arrived)

	room.queue_free()
	await process_frame  # let the deferred deletion flush before the next test
	await physics_frame


# ============================================================
# 5. Actor arrives and fires the signal
# ============================================================
func _test_arrival_signal_fires() -> void:
	var room := _make_room(6.0)
	var wb: RefCounted = await _make_manager(room, [_square_polygon(5.0)])
	var mv: RefCounted = _make_actor(room, Vector3(2, 0.55, 2), wb)

	var target := Vector3(-2.0, 0, -2.0)
	var arrival := {"fired": false, "position": Vector3.ZERO}
	mv.arrived_at.connect(func(p: Vector3) -> void:
		arrival.fired = true
		arrival.position = p
	)

	_check("walk_to accepts the order", mv.walk_to(target))
	var result: Dictionary = await _walk_until_done(mv)
	var pos: Vector3 = mv.get_position()
	var flat := Vector2(pos.x - target.x, pos.z - target.z).length()

	_check("actor arrives and fires the signal", arrival.fired and result.arrived)
	_check("signal payload matches the actor position", arrival.position.distance_to(pos) < 0.01,
			"signal=%s actor=%s" % [arrival.position, pos])
	_check("actor landed on the target", flat <= 0.35, "dist=%.3f" % flat)
	_check("is_walking() false after arrival", not mv.is_walking())

	room.queue_free()
	await process_frame  # let the deferred deletion flush before the next test
	await physics_frame


# ============================================================
# 6. Renderer: hotspot click walks first, interacts on arrival (SCUMM law)
# ============================================================
func _test_renderer_walk_first_then_interact() -> void:
	var rr := Node.new()
	rr.set_script(load(RENDERER_SCRIPT))
	root.add_child(rr)

	var data := {
		"hotspots": {
			"crate": {
				"label": "Crate",
				"position": Vector3(0, 0, -1.5),
				"click_size": Vector3(1, 1.5, 1),
			},
		},
		"walkboxes": [_square_polygon(4.5)],
		"player_spawn": Vector3(0, 0.55, 2.5),
	}
	var container: SubViewportContainer = rr.build_room("walkbox_test_room", data)
	root.add_child(container)
	container.size = Vector2(512, 512)
	await physics_frame
	await physics_frame

	var wb: RefCounted = rr.get_walkbox()
	_check("renderer bakes walkboxes on room build", wb != null and wb.is_baked())
	var movement: RefCounted = rr.get_movement()
	_check("renderer wires actor movement", movement != null and rr.get_player() != null)
	if wb == null or movement == null:
		rr.queue_free()
		await process_frame
		return
	await wb.await_map_sync(self)

	var emitted := {"id": "", "count": 0}
	rr.hotspot_clicked.connect(func(hotspot_id: String) -> void:
		emitted.count += 1
		emitted.id = hotspot_id
	)

	# Click the crate — the interaction must be queued, not fired.
	var cam: Camera3D = rr.get_camera()
	rr.handle_click(cam.unproject_position(Vector3(0, 0.5, -1.5)))
	_check("hotspot click does not fire immediately (walk first)",
			emitted.count == 0 and rr.get_pending_interaction() == "crate",
			"emitted=%d pending=%s" % [emitted.count, rr.get_pending_interaction()])

	var arrived: bool = await _await_idle(movement)
	_check("actor walked to the hotspot", arrived, "pos=%s" % str(movement.get_position()))
	_check("queued interaction fires on arrival",
			emitted.count == 1 and emitted.id == "crate" and rr.get_pending_interaction() == "",
			"count=%d id=%s pending=%s" % [emitted.count, emitted.id, rr.get_pending_interaction()])

	rr.queue_free()
	await process_frame  # let the deferred deletion flush before exiting


# ============================================================
# Helpers
# ============================================================

func _make_room(floor_half: float) -> Node3D:
	var room := Node3D.new()
	room.name = "TestRoom"
	root.add_child(room)

	var body := StaticBody3D.new()
	body.name = "Floor"
	body.collision_layer = WALK_MASK
	body.collision_mask = 0
	var shape := CollisionShape3D.new()
	var box := BoxShape3D.new()
	box.size = Vector3(floor_half * 2, 0.1, floor_half * 2)
	shape.shape = box
	body.add_child(shape)
	body.position = Vector3(0, -0.05, 0)
	room.add_child(body)
	return room


func _add_obstacle(room: Node3D, center: Vector3, size: Vector3) -> void:
	var body := StaticBody3D.new()
	body.name = "Obstacle"
	body.collision_layer = OBSTACLE_MASK
	body.collision_mask = 0
	var shape := CollisionShape3D.new()
	var box := BoxShape3D.new()
	box.size = size
	shape.shape = box
	body.add_child(shape)
	body.position = center
	room.add_child(body)


func _make_manager(room: Node3D, polygons: Array) -> RefCounted:
	var wb := RefCounted.new()
	wb.set_script(load(WALKBOX_SCRIPT))
	for poly in polygons:
		wb.setup_walkbox(room, poly)
	wb.bake_navigation()
	await wb.await_map_sync(self)
	return wb


func _make_actor(room: Node3D, spawn: Vector3, wb: RefCounted) -> RefCounted:
	var body := CharacterBody3D.new()
	body.name = "Actor"
	body.collision_layer = 0
	body.collision_mask = 0
	var shape := CollisionShape3D.new()
	var capsule := CapsuleShape3D.new()
	capsule.radius = 0.3
	capsule.height = 1.0
	shape.shape = capsule
	body.add_child(shape)
	body.position = spawn
	room.add_child(body)

	var mv := RefCounted.new()
	mv.set_script(load(MOVEMENT_SCRIPT))
	mv.setup(body, wb)
	return mv


func _square_polygon(half: float) -> PackedVector3Array:
	return _square_polygon_offset(half, Vector3.ZERO)


func _square_polygon_offset(half: float, offset: Vector3) -> PackedVector3Array:
	var poly := PackedVector3Array()
	for corner: Vector3 in [Vector3(-1, 0, -1), Vector3(1, 0, -1), Vector3(1, 0, 1), Vector3(-1, 0, 1)]:
		poly.append(corner * half + offset)
	return poly


## Steps the actor one physics tick at a time until it stops walking,
## recording its trajectory.
func _walk_until_done(mv: RefCounted, max_ticks: int = MAX_WALK_TICKS) -> Dictionary:
	var ticks := 0
	var trajectory := PackedVector3Array()
	trajectory.append(mv.get_position())
	while mv.is_walking() and ticks < max_ticks:
		await physics_frame
		mv.tick(TICK_DELTA)
		trajectory.append(mv.get_position())
		ticks += 1
	return {"arrived": not mv.is_walking(), "ticks": ticks, "path": trajectory}


## Waits (without ticking — the renderer's _physics_process drives the actor)
## until the movement controller goes idle.
func _await_idle(movement: RefCounted, max_ticks: int = MAX_WALK_TICKS) -> bool:
	var ticks := 0
	while movement.is_walking() and ticks < max_ticks:
		await physics_frame
		ticks += 1
	return not movement.is_walking()


## Largest perpendicular XZ distance of the recorded points from the a→b line.
func _max_lateral_deviation(points: PackedVector3Array, a: Vector3, b: Vector3) -> float:
	if points.size() < 3:
		return 0.0
	var ab := Vector2(b.x - a.x, b.z - a.z)
	var len := ab.length()
	if len < 0.001:
		return 0.0
	var max_dev := 0.0
	for p in points:
		var ap := Vector2(p.x - a.x, p.z - a.z)
		max_dev = maxf(max_dev, absf(ab.cross(ap)) / len)
	return max_dev


func _trajectory_hits_box(traj: PackedVector3Array) -> bool:
	var half: float = 0.85  # obstacle half-width 0.8 + small tolerance
	for p in traj:
		if absf(p.x) < half and absf(p.z) < half:
			return true
	return false
