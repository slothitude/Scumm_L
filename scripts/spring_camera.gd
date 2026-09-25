extends RefCounted
## SpringCamera — damped follow camera for the room (Phase 6 cinematic layer).
##
## The camera hangs on a spring arm above and behind the actor (ARM_OFFSET in
## WORLD space — the room keeps one fixed viewing side, no orbiting), and the
## position converges on the arm end with an exponential damp (frame-rate
## independent). The look target leads the actor along its travel direction so
## we see where we are going. The arm end is clamped into the room's bounds so
## the camera never leaves the set.
##
## Drive with tick(delta) once per physics frame (the room renderer does this).

const DAMPING: float = 5.0                       # exponential damp factor (1/s)
const ARM_OFFSET: Vector3 = Vector3(0, 4.0, -6.0)  # above and behind the actor
const LOOK_OFFSET: Vector3 = Vector3(0, 1.0, 0)  # aim at the chest, not the feet
const LOOK_FORWARD_DISTANCE: float = 0.75        # lead distance along travel
const TRAVEL_SMOOTHING: float = 6.0              # travel-direction lerp factor (1/s)
const DEFAULT_BOUNDS: AABB = AABB(Vector3(-9.5, 1.2, -9.5), Vector3(19.0, 12.0, 19.0))
const LOOK_EPSILON: float = 0.01
const MIN_TRAVEL_SPEED: float = 0.1              # below this the camera stops leading

var _camera: Camera3D
var _target: Node3D
var _bounds: AABB = DEFAULT_BOUNDS
var _use_bounds: bool = true
var _snapped: bool = false
var _last_target_pos: Vector3 = Vector3.ZERO
var _travel: Vector3 = Vector3.ZERO


func setup(camera: Camera3D, target: Node3D) -> void:
	_camera = camera
	_target = target
	_snapped = false
	_travel = Vector3.ZERO


## Constrains the arm end to the room's set. An empty AABB disables clamping.
func set_room_bounds(bounds: AABB) -> void:
	_bounds = bounds
	_use_bounds = bounds.size.length_squared() > 0.0


func get_room_bounds() -> AABB:
	return _bounds


## Jumps straight to the follow pose (no damp-in across the room on load).
func snap_to_target() -> void:
	if not _valid():
		_snapped = false   # retry on the first in-tree tick
		return
	var pos: Vector3 = _target.global_position
	_last_target_pos = pos
	_place(arm_end(pos), _look_target(pos), 1.0)
	_snapped = true


## The actor's travel direction, as observed by the camera (world space).
func get_travel_direction() -> Vector3:
	return _travel


## Where the camera is currently aiming.
func get_look_target() -> Vector3:
	if not _valid():
		return Vector3.ZERO
	return _look_target(_target.global_position)


## Call once per physics frame.
func tick(delta: float) -> void:
	if not _valid():
		return
	var pos: Vector3 = _target.global_position
	if not _snapped:
		_last_target_pos = pos
		_place(arm_end(pos), _look_target(pos), 1.0)
		_snapped = true
		return

	var dt := maxf(delta, 0.0001)
	var observed := (pos - _last_target_pos) / dt
	observed.y = 0.0
	_travel = _travel.lerp(observed, clampf(TRAVEL_SMOOTHING * dt, 0.0, 1.0))
	_last_target_pos = pos

	var weight := 1.0 - exp(-DAMPING * dt)
	_place(arm_end(pos), _look_target(pos), weight)


# ============================================================
# Internals
# ============================================================

func _valid() -> bool:
	return _camera != null and _target != null \
			and _camera.is_inside_tree() and _target.is_inside_tree()


## Arm end in world space, clamped into the room bounds.
func arm_end(from_position: Vector3) -> Vector3:
	var end := from_position + ARM_OFFSET
	if _use_bounds:
		end.x = clampf(end.x, _bounds.position.x, _bounds.end.x)
		end.y = clampf(end.y, _bounds.position.y, _bounds.end.y)
		end.z = clampf(end.z, _bounds.position.z, _bounds.end.z)
	return end


## Actor position + a chest-height offset + a lead along the travel direction.
func _look_target(from_position: Vector3) -> Vector3:
	var look := from_position + LOOK_OFFSET
	var flat := Vector2(_travel.x, _travel.z)
	if flat.length() > MIN_TRAVEL_SPEED:
		var dir := Vector3(_travel.x, 0, _travel.z).normalized()
		look += dir * LOOK_FORWARD_DISTANCE
	return look


func _place(position: Vector3, look_target: Vector3, weight: float) -> void:
	_camera.global_position = _camera.global_position.lerp(position, weight)
	if _camera.global_position.distance_to(look_target) > LOOK_EPSILON:
		_camera.look_at(look_target, Vector3.UP)
