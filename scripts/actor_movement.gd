extends RefCounted
## ActorMovement — walk-to controller for a player/NPC actor (SCULMM Phase 2).
##
## Wraps a NavigationAgent3D parented to the actor's CharacterBody3D. The
## walkbox law rules: walk_to() refuses targets the navmesh cannot reach, so an
## actor never teleports or leaves a walkbox island. The actor faces its
## direction of travel via a simple Y-rotation lerp.
##
## Drive with tick(delta) once per physics frame (the room renderer does this).

signal arrived_at(position: Vector3)
signal walk_failed(target: Vector3)

const WALK_SPEED: float = 3.0            # units / second
const PATH_DESIRED_DISTANCE: float = 0.25
const TARGET_DESIRED_DISTANCE: float = 0.3
const FACE_LERP_WEIGHT: float = 10.0     # Y-rotation lerp factor (per second)
const PATH_GRACE_TICKS: int = 60         # physics ticks to wait for the nav path to appear

var _actor: CharacterBody3D
var _agent: NavigationAgent3D
var _walkbox: RefCounted
var _walking: bool = false
var _path_seen: bool = false
var _grace_ticks: int = 0
var _target: Vector3 = Vector3.ZERO


func setup(actor: CharacterBody3D, walkbox_manager: RefCounted = null) -> void:
	_actor = actor
	_walkbox = walkbox_manager
	_agent = NavigationAgent3D.new()
	_agent.name = "NavAgent"
	_agent.path_desired_distance = PATH_DESIRED_DISTANCE
	_agent.target_desired_distance = TARGET_DESIRED_DISTANCE
	_agent.path_max_distance = 1.0
	_agent.radius = 0.3
	_actor.add_child(_agent)


## Orders the actor to walk to a world position. Returns false (and emits
## walk_failed) when the target is unreachable from the actor's island —
## the actor stays put.
func walk_to(target: Vector3) -> bool:
	if _actor == null or not _actor.is_inside_tree():
		return false
	if _walkbox != null and not _walkbox.is_reachable(_actor.global_position, target):
		_walking = false
		walk_failed.emit(target)
		return false
	_target = target
	_agent.set_target_position(target)
	_walking = true
	_path_seen = false
	_grace_ticks = PATH_GRACE_TICKS
	return true


func is_walking() -> bool:
	return _walking


func get_position() -> Vector3:
	if _actor == null:
		return Vector3.ZERO
	return _actor.global_position


## Halts the actor where it stands.
func stop() -> void:
	_walking = false


## Call once per physics frame.
func tick(delta: float) -> void:
	if not _walking or _actor == null or not _actor.is_inside_tree():
		return

	# NavigationAgent3D computes its path lazily — the cached path stays empty
	# until something asks for a path position, so the grace window forces the
	# query each tick instead of passively polling for it to appear.
	if not _path_seen:
		_agent.get_next_path_position()
		if _agent.get_current_navigation_path().size() > 0:
			_path_seen = true
		else:
			_grace_ticks -= 1
			if _grace_ticks <= 0:
				_walking = false
				walk_failed.emit(_target)
			return

	if _agent.is_navigation_finished():
		_walking = false
		arrived_at.emit(_actor.global_position)
		return

	var next := _agent.get_next_path_position()
	var dir := next - _actor.global_position
	dir.y = 0.0
	var velocity := Vector3.ZERO
	if dir.length() > 0.001:
		dir = dir.normalized()
		velocity = dir * WALK_SPEED
		_face_travel_direction(dir, delta)
	_actor.velocity = velocity
	_actor.move_and_slide()


# ============================================================
# Internals
# ============================================================

func _face_travel_direction(dir: Vector3, delta: float) -> void:
	var target_yaw := atan2(dir.x, dir.z)
	_actor.rotation.y = lerp_angle(_actor.rotation.y, target_yaw, minf(FACE_LERP_WEIGHT * delta, 1.0))
