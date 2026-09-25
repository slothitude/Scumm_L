extends RefCounted
## WalkboxManager — Escoria-style walkable areas for one room's 3D scene.
##
## SCULMM ENGINE LAW #3: Walkboxes constrain movement — NavigationRegion3D is the law.
##
## A room registers one or more walkable polygons (walkboxes). Each becomes a
## NavigationRegion3D whose navmesh is baked from source geometry built by this
## manager: the walkable surface IS the walkbox polygon (so the navmesh can
## never leak outside it), and every CollisionObject3D on the obstacle layer in
## the room is added as blocking geometry so recast carves it out. Disconnected
## walkboxes stay disconnected islands: walking to one fails gracefully instead
## of teleporting the actor.
##
## Geometry law for a room:
##   - walkbox polygons (y = floor height) are the walkable surface
##   - WALK_LAYER bodies are walk-raycast targets (the visual floor slab)
##   - CLICK_LAYER hitboxes are solid — the actor walks around them
##
## Room flow: click → get_walk_target() → actor walks → interact on arrival.

signal navigation_baked(region_count: int)

const WALK_LAYER: int = 3              # physics layer carrying the visual floor slab (walk raycasts)
const WALK_MASK: int = 1 << (WALK_LAYER - 1)
const SNAP_MAX_DISTANCE: float = 4.0   # clicks farther than this from any walkbox never snap
const REACH_EPSILON: float = 0.6       # path end must land this close to the target to count
const NAV_AGENT_RADIUS: float = 0.25
const NAV_AGENT_HEIGHT: float = 1.0
const NAV_AGENT_MAX_CLIMB: float = 0.25
const NAV_CELL_SIZE: float = 0.25      # voxel-aligned with the default nav map cell size
const NAV_CELL_HEIGHT: float = 0.25
const MAP_SYNC_TIMEOUT_FRAMES: int = 40

## Set by get_walk_target() — false when the click could not be snapped to a
## walkable point reachable from the actor (off-walkbox click, other island).
var last_snap_valid: bool = false

var _room_node: Node3D
var _entries: Array[Dictionary] = []   # {"region": NavigationRegion3D, "polygon": PackedVector3Array}
var _baked: bool = false


## Registers a walkable polygon for the room and creates its NavigationRegion3D.
## Call once per walkbox (islands included), then bake_navigation() once.
## Polygons are triangulated as fans — keep them convex and non-self-intersecting.
func setup_walkbox(room_node: Node3D, walkable_polygon: PackedVector3Array) -> NavigationRegion3D:
	_room_node = room_node
	var region := NavigationRegion3D.new()
	region.name = "WalkboxRegion%d" % _entries.size()
	region.navigation_mesh = NavigationMesh.new()
	room_node.add_child(region)
	_entries.append({"region": region, "polygon": walkable_polygon})
	_baked = false
	return region


## Bakes every registered region's navmesh — walkbox polygon as walkable
## surface, room obstacles carved out — then force-syncs the nav map so path
## queries work as soon as it is ready. Returns true when every region ended up
## with at least one navigable polygon.
func bake_navigation() -> bool:
	_baked = false
	if _entries.is_empty():
		return false
	var ok := true
	for entry in _entries:
		if not _bake_region(entry):
			ok = false
	_baked = ok
	if ok:
		NavigationServer3D.map_force_update(_map_rid())
		navigation_baked.emit(_entries.size())
	return ok


func is_baked() -> bool:
	return _baked


func get_region_count() -> int:
	return _entries.size()


## Waits until the room's nav map actually answers queries. The server only
## commits region data (and honours map_force_update()) from inside a physics
## frame, so this polls across frames with an occasional forced nudge.
## Call after bake_navigation() before the first get_walk_target()/get_path().
func await_map_sync(tree: SceneTree) -> bool:
	for i in MAP_SYNC_TIMEOUT_FRAMES:
		await tree.physics_frame
		if is_map_ready():
			return true
		if _map_alive() and i % 4 == 3:
			NavigationServer3D.map_force_update(_map_rid())
	return false


## True when the nav map has committed this room's regions and path/closest
## queries are usable right now. Probes the map functionally — the iteration
## counter alone goes positive one sync before region data is queryable.
func is_map_ready() -> bool:
	if not _map_alive():
		return false
	var map: RID = _map_rid()
	if NavigationServer3D.map_get_iteration_id(map) <= 0:
		return false
	var probe := _probe_point()
	if probe == Vector3.INF:
		return false
	var closest := NavigationServer3D.map_get_closest_point(map, probe)
	if not closest.is_finite():
		return false
	# An uncommitted map answers every query with Vector3.ZERO.
	if closest == Vector3.ZERO and probe.length() > 0.5:
		return false
	# Closest-point queries come online one server sync before path queries —
	# hold out until both answer, since pathing is what the agent needs.
	var second := _probe_point_last()
	if second == Vector3.INF:
		return true
	return NavigationServer3D.map_get_path(map, probe, second, true).size() >= 2


## Releases references — the regions themselves die with the room node.
func clear() -> void:
	_room_node = null
	_entries.clear()
	_baked = false


## Snaps a click position to the nearest walkable point on the navmesh.
## With from_position given, a snap that is unreachable from there (another
## island, an off-walkbox click) is rejected and the click is returned
## unchanged with last_snap_valid = false.
func get_walk_target(click_position: Vector3, from_position: Vector3 = Vector3(INF, INF, INF)) -> Vector3:
	last_snap_valid = false
	if not is_map_ready():
		return click_position
	var snapped := NavigationServer3D.map_get_closest_point(_map_rid(), click_position)
	if not snapped.is_finite():
		return click_position
	if snapped.distance_to(click_position) > SNAP_MAX_DISTANCE:
		return click_position
	if from_position.x != INF and not is_reachable(from_position, snapped):
		return click_position
	last_snap_valid = true
	return snapped


## Full navmesh path between two points (funnel-simplified). Empty when the
## walkboxes are not baked and synced yet.
func get_path(from_position: Vector3, to_position: Vector3) -> PackedVector3Array:
	if not is_map_ready():
		return PackedVector3Array()
	return NavigationServer3D.map_get_path(_map_rid(), from_position, to_position, true)


## True when a navmesh path exists between the two points — i.e. they share a
## connected walkbox island. A path that does not actually end at the target
## (Godot's partial-path fallback) counts as unreachable.
func is_reachable(from_position: Vector3, to_position: Vector3) -> bool:
	var path := get_path(from_position, to_position)
	if path.size() < 2:
		return false
	return path[path.size() - 1].distance_to(to_position) <= REACH_EPSILON


# ============================================================
# Internals
# ============================================================

func _bake_region(entry: Dictionary) -> bool:
	var region: NavigationRegion3D = entry.region
	var polygon: PackedVector3Array = entry.polygon
	if polygon.size() < 3:
		region.navigation_mesh = NavigationMesh.new()
		return false

	var nav_mesh := NavigationMesh.new()
	_apply_nav_params(nav_mesh)

	var source := NavigationMeshSourceGeometryData3D.new()
	_add_walkbox_faces(source, polygon)
	_add_obstacle_geometry(source)
	NavigationServer3D.bake_from_source_geometry_data(nav_mesh, source)

	region.navigation_mesh = nav_mesh
	return nav_mesh.get_polygon_count() > 0


func _apply_nav_params(nav_mesh: NavigationMesh) -> void:
	nav_mesh.agent_radius = NAV_AGENT_RADIUS
	nav_mesh.agent_height = NAV_AGENT_HEIGHT
	nav_mesh.agent_max_climb = NAV_AGENT_MAX_CLIMB
	nav_mesh.cell_size = NAV_CELL_SIZE
	nav_mesh.cell_height = NAV_CELL_HEIGHT


## The walkbox polygon triangulated as a fan — the only walkable surface the
## bake is given, which is what confines the navmesh to the walkbox.
func _add_walkbox_faces(source: NavigationMeshSourceGeometryData3D, polygon: PackedVector3Array) -> void:
	var faces := PackedVector3Array()
	for i in range(1, polygon.size() - 1):
		faces.append(polygon[0])
		faces.append(polygon[i])
		faces.append(polygon[i + 1])
	source.add_faces(faces, Transform3D.IDENTITY)


## Every CollisionObject3D on the obstacle layer becomes blocking geometry, so
## recast carves the actor-sized hole around hitboxes and props.
func _add_obstacle_geometry(source: NavigationMeshSourceGeometryData3D) -> void:
	if _room_node == null or not _room_node.is_inside_tree():
		return
	var obstacle_mask := 1 << (GameConsts.CLICK_LAYER - 1)
	_collect_obstacles(_room_node, source, obstacle_mask)


func _collect_obstacles(node: Node, source: NavigationMeshSourceGeometryData3D, mask: int) -> void:
	if node is CollisionObject3D:
		var body: CollisionObject3D = node
		if body.collision_layer & mask != 0:
			for child in body.get_children():
				if child is CollisionShape3D and (child as CollisionShape3D).shape != null:
					_add_shape_faces(source, body, child as CollisionShape3D)
	for child in node.get_children():
		_collect_obstacles(child, source, mask)


func _add_shape_faces(source: NavigationMeshSourceGeometryData3D,
		body: CollisionObject3D, shape_node: CollisionShape3D) -> void:
	var xform: Transform3D = body.global_transform * shape_node.transform
	var shape: Shape3D = shape_node.shape
	if shape is BoxShape3D:
		source.add_faces(_box_faces((shape as BoxShape3D).size), xform)
		return
	# Conservative fallback: any other shape blocks as its world-space AABB.
	var mesh: Mesh = shape.get_debug_mesh()
	if mesh == null:
		return
	var aabb: AABB = xform * mesh.get_aabb()
	source.add_faces(_box_faces(aabb.size), Transform3D(Basis.IDENTITY, aabb.get_center()))


## The 12 triangles of an axis-aligned box of the given size, centred on origin.
func _box_faces(size: Vector3) -> PackedVector3Array:
	var h := size * 0.5
	var v := [
		Vector3(-h.x, -h.y, -h.z), Vector3(h.x, -h.y, -h.z), Vector3(h.x, -h.y, h.z), Vector3(-h.x, -h.y, h.z),
		Vector3(-h.x, h.y, -h.z), Vector3(h.x, h.y, -h.z), Vector3(h.x, h.y, h.z), Vector3(-h.x, h.y, h.z),
	]
	var quads := [
		[0, 1, 2, 3], [5, 4, 7, 6], [4, 0, 3, 7], [1, 5, 6, 2], [3, 2, 6, 7], [4, 5, 1, 0],
	]
	var faces := PackedVector3Array()
	for q: Array in quads:
		faces.append(v[q[0]])
		faces.append(v[q[1]])
		faces.append(v[q[2]])
		faces.append(v[q[0]])
		faces.append(v[q[2]])
		faces.append(v[q[3]])
	return faces


func _map_rid() -> RID:
	if _entries.is_empty():
		return RID()
	return _entries[0].region.get_navigation_map()


func _map_alive() -> bool:
	if _entries.is_empty():
		return false
	var region: NavigationRegion3D = _entries[0].region
	return is_instance_valid(region) and region.is_inside_tree()


## Centroid of the first baked navmesh polygon — a point that must lie on the
## committed navmesh, used by is_map_ready() as a functional probe.
func _probe_point() -> Vector3:
	return _polygon_centroid(0)


## Centroid of the last navmesh polygon of the last region — the second probe
## point for the path query in is_map_ready().
func _probe_point_last() -> Vector3:
	if _entries.is_empty():
		return Vector3.INF
	var region: NavigationRegion3D = _entries[_entries.size() - 1].region
	if not is_instance_valid(region) or region.navigation_mesh == null:
		return Vector3.INF
	var nm: NavigationMesh = region.navigation_mesh
	if nm.get_polygon_count() == 0:
		return Vector3.INF
	return _mesh_polygon_centroid(nm, nm.get_polygon_count() - 1)


func _polygon_centroid(entry_index: int) -> Vector3:
	if entry_index >= _entries.size():
		return Vector3.INF
	var region: NavigationRegion3D = _entries[entry_index].region
	if not is_instance_valid(region) or region.navigation_mesh == null:
		return Vector3.INF
	var nm: NavigationMesh = region.navigation_mesh
	if nm.get_polygon_count() == 0:
		return Vector3.INF
	return _mesh_polygon_centroid(nm, 0)


func _mesh_polygon_centroid(nm: NavigationMesh, polygon_index: int) -> Vector3:
	var verts: PackedVector3Array = nm.get_vertices()
	if verts.is_empty():
		return Vector3.INF
	var idxs: PackedInt32Array = nm.get_polygon(polygon_index)
	var centroid := Vector3.ZERO
	for idx in idxs:
		centroid += verts[idx]
	return centroid / float(idxs.size())
