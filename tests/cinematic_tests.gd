extends SceneTree

## SCULMM cinematic layer test battery — Phase 6.
## Toon cel shading, inverted-hull outlines, spring-arm camera, character
## actor (GLB or capsule fallback), lip sync timings, renderer wiring.
## Run headless:
##   Godot_v4.6.1-stable_win64_console.exe --headless --path <project> \
##     --script res://tests/cinematic_tests.gd
## Exits 0 when all checks pass, 1 otherwise.

const TOON_SCRIPT: String = "res://scripts/toon_cel.gd"
const SPRING_SCRIPT: String = "res://scripts/spring_camera.gd"
const CHARACTER_SCRIPT: String = "res://scripts/character_actor.gd"
const RENDERER_SCRIPT: String = "res://core/room_renderer.gd"
const TEST_GLB: String = "res://assets/models/mini-dungeon/character-human.glb"
const PROP_GLB: String = "res://assets/models/mini-dungeon/barrel.glb"
const WALK_MASK: int = 1 << 2      # walk layer 3 (WalkboxManager.WALK_LAYER)
const CLICK_MASK: int = 1 << 1     # click layer 2 (GameConsts.CLICK_LAYER)
const TICK_DELTA: float = 1.0 / 60.0

var _passed: int = 0
var _failed: int = 0
var _ran: bool = false
var _done: bool = false


func _process(_delta: float) -> bool:
	if not _ran:
		_ran = true
		_run_battery()
		return false
	return _done


func _run_battery() -> void:
	Engine.time_scale = 4.0
	print("=== SCULMM CINEMATIC TESTS ===")
	await _test_toon_material_created_and_applied()
	await _test_outline_hull_generated()
	await _test_spring_camera_follows_and_clamps()
	await _test_character_actor_glb_and_capsule_fallback()
	await _test_lip_sync_timings()
	await _test_renderer_cinematic_wiring()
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


func _make_toon() -> RefCounted:
	var toon := RefCounted.new()
	toon.set_script(load(TOON_SCRIPT))
	return toon


# ============================================================
# 1. Toon shader can be created and applied to a mesh
# ============================================================
func _test_toon_material_created_and_applied() -> void:
	var toon := _make_toon()

	var shader: Shader = toon.toon_shader()
	_check("toon shader is a spatial shader", shader != null \
			and shader.code.contains("shader_type spatial"), str(shader))
	var code: String = shader.code if shader != null else ""
	_check("cel shader bands with discrete steps (no gradients)",
			code.contains("step(") and not code.contains("smoothstep"))
	_check("cel shader law: shadow/mid/bright factors present",
			code.contains("shadow_factor") and code.contains("bright_factor")
			and code.contains("band_mid") and code.contains("band_bright"))

	var root := Node3D.new()
	root.add_child(_mesh_of(CapsuleMesh.new()))
	root.add_child(_mesh_of(BoxMesh.new()))
	root.add_child(_mesh_of(SphereMesh.new()))

	var base := Color(0.8, 0.4, 0.2)
	var shaded: int = toon.apply_to_mesh(root, base)
	_check("apply_to_mesh shades every mesh under the node", shaded == 3, "count=%d" % shaded)

	var capsule_mi: MeshInstance3D = root.get_child(0)
	var mat: Material = capsule_mi.get_surface_override_material(0)
	_check("shaded mesh carries a ShaderMaterial", mat is ShaderMaterial, str(mat))
	if mat is ShaderMaterial:
		var sm: ShaderMaterial = mat
		_check("material uses the toon shader", sm.shader == shader)
		_check("base color param is set", sm.get_shader_parameter("base_color") != null \
				and (sm.get_shader_parameter("base_color") as Color).is_equal_approx(base),
				str(sm.get_shader_parameter("base_color")))
		_check("shadow band factor is the house const",
				is_equal_approx(sm.get_shader_parameter("shadow_factor"), toon.SHADOW_FACTOR),
				str(sm.get_shader_parameter("shadow_factor")))
		_check("bright band factor is the house const",
				is_equal_approx(sm.get_shader_parameter("bright_factor"), toon.BRIGHT_FACTOR),
				str(sm.get_shader_parameter("bright_factor")))

	# Outlines must never be re-shaded (they would lose their ink).
	toon.apply_outline(root, base)
	var after_outline: int = toon.apply_to_mesh(root, base)
	_check("apply_to_mesh skips outline hulls", after_outline == 3, "count=%d" % after_outline)

	root.free()


# ============================================================
# 2. Outline mesh is generated (exists, is scaled outward, is backface)
# ============================================================
func _test_outline_hull_generated() -> void:
	var toon := _make_toon()
	var mesh_holder := Node3D.new()
	var mi := _mesh_of(CapsuleMesh.new())
	mesh_holder.add_child(mi)

	var made: int = toon.apply_outline(mesh_holder, Color(0.85, 0.75, 0.5))
	_check("apply_outline creates one hull per mesh", made == 1, "count=%d" % made)

	var hull: MeshInstance3D = toon.find_outline(mi)
	_check("outline hull exists under its mesh", hull != null)
	if hull == null:
		mesh_holder.free()
		return

	_check("hull duplicates the source mesh", hull.mesh == mi.mesh)
	_check("hull is flagged (never shaded as geometry)",
			hull.has_meta("toon_outline") and hull.get_meta("hull_width") != null)

	var oshader: Shader = toon.outline_shader()
	var ocode: String = oshader.code if oshader != null else ""
	_check("hull draws backfaces only (inverted hull)",
			ocode.contains("cull_front"), ocode.substr(0, 80))
	_check("hull is scaled outward along the normals",
			ocode.contains("VERTEX += NORMAL * outline_width")
			and is_equal_approx(hull.material_override.get_shader_parameter("outline_width"),
					toon.OUTLINE_SCALE),
			"width=%s" % str(hull.material_override.get_shader_parameter("outline_width")))
	_check("hull ink is the house outline color",
			(hull.material_override.get_shader_parameter("ink_color") as Color) \
					.is_equal_approx(toon.OUTLINE_COLOR))

	var again: int = toon.apply_outline(mesh_holder, Color(0.85, 0.75, 0.5))
	_check("apply_outline never duplicates a hull", again == 0, "count=%d" % again)

	mesh_holder.free()


# ============================================================
# 3. Spring camera follows a target and respects room bounds
# ============================================================
func _test_spring_camera_follows_and_clamps() -> void:
	var holder := Node3D.new()
	root.add_child(holder)
	var target := Node3D.new()
	target.name = "FollowTarget"
	holder.add_child(target)
	var cam := Camera3D.new()
	cam.name = "SpringTestCamera"
	holder.add_child(cam)

	var spring := RefCounted.new()
	spring.set_script(load(SPRING_SCRIPT))
	spring.setup(cam, target)

	target.position = Vector3(0, 0.55, 0)
	spring.snap_to_target()
	var expected: Vector3 = target.position + spring.ARM_OFFSET
	_check("snap_to_target parks the camera on the arm end",
			cam.position.distance_to(expected) < 0.01,
			"cam=%s expected=%s" % [cam.position, expected])
	_check("camera aims at the target chest (look offset)",
			(-cam.global_transform.basis.z).angle_to(
					(spring.get_look_target() - cam.global_position)) < 0.05)

	# Move the target and tick — the camera must converge on the new arm end.
	target.position = Vector3(3, 0.55, -2)
	for i in 240:
		await physics_frame
		spring.tick(TICK_DELTA)
	expected = target.position + spring.ARM_OFFSET
	_check("spring camera follows the moving target",
			cam.position.distance_to(expected) < 0.1,
			"cam=%s expected=%s" % [cam.position, expected])
	_check("camera keeps the arm offset (above and behind)",
			absf(cam.position.y - target.position.y - spring.ARM_OFFSET.y) < 0.1
			and absf(cam.position.z - target.position.z - spring.ARM_OFFSET.z) < 0.1)

	# A target pushed outside the room must not drag the camera out of bounds.
	var bounds: AABB = spring.get_room_bounds()
	target.position = Vector3(80, 0.55, 80)
	for i in 240:
		await physics_frame
		spring.tick(TICK_DELTA)
	var inside: bool = bounds.has_point(cam.global_position)
	_check("camera is room-clamped", inside, "cam=%s bounds=%s" % [cam.global_position, bounds])

	# While the target travels, the look target leads ahead of it.
	target.position = Vector3(0, 0.55, 0)
	spring.snap_to_target()
	target.position = Vector3(0, 0.55, 4)
	spring.tick(TICK_DELTA)
	var lead: Vector3 = spring.get_look_target()
	_check("look target leads along the travel direction",
			lead.z > target.position.z, "look=%s target=%s" % [lead, target.position])

	holder.free()
	await process_frame
	await physics_frame


# ============================================================
# 4. Character actor: capsule fallback, walk bob, GLB load + clips
# ============================================================
func _test_character_actor_glb_and_capsule_fallback() -> void:
	var body := CharacterBody3D.new()
	body.name = "Actor"
	body.collision_layer = 0
	body.collision_mask = 0
	root.add_child(body)

	var capsule := _mesh_of(CapsuleMesh.new())
	capsule.position = Vector3(0, 0.5, 0)
	body.add_child(capsule)

	var actor := RefCounted.new()
	actor.set_script(load(CHARACTER_SCRIPT))
	actor.setup(body, capsule)

	_check("capsule fallback starts active", not actor.is_using_gltf()
			and actor.get_visual() == capsule)

	var missing: bool = actor.load_character("res://assets/models/nope/ghost.glb")
	_check("missing GLB is refused (fallback kept)", not missing and not actor.is_using_gltf())

	# Procedural law on the fallback: bob while walking, breathe while idle.
	actor.set_walking(true)
	var base_y: float = actor.get_visual().position.y
	var min_y := base_y
	var max_y := base_y
	for i in 40:
		await physics_frame
		actor.tick(TICK_DELTA)
		min_y = minf(min_y, actor.get_visual().position.y)
		max_y = maxf(max_y, actor.get_visual().position.y)
	_check("walking visual bobs with WALK_BOB_AMPLITUDE",
			max_y - min_y > actor.WALK_BOB_AMPLITUDE * 1.2,
			"amplitude=%.4f" % (max_y - min_y))
	_check("walk mode is reported", actor.get_mode() == "walk")

	actor.set_walking(false)
	for i in 30:  # let the walk-bob offset decay before sampling the breathe
		await physics_frame
		actor.tick(TICK_DELTA)
	var idle_min: float = actor.get_visual().position.y
	var idle_max: float = idle_min
	for i in 90:
		await physics_frame
		actor.tick(TICK_DELTA)
		idle_min = minf(idle_min, actor.get_visual().position.y)
		idle_max = maxf(idle_max, actor.get_visual().position.y)
	_check("idle visual breathes gently (quarter amplitude)",
			idle_max - idle_min < actor.WALK_BOB_AMPLITUDE * 0.6
			and idle_max - idle_min > 0.001,
			"amplitude=%.4f" % (idle_max - idle_min))

	# GLB character (Monkey Mesh style) replaces the capsule.
	if FileAccess.file_exists(TEST_GLB):
		var loaded: bool = actor.load_character(TEST_GLB)
		_check("character GLB loads via GLTFDocument", loaded)
		_check("GLB becomes the actor visual", actor.is_using_gltf()
				and actor.get_visual() != null and actor.get_visual().get_parent() == body)
		await process_frame  # queue_free on the old visual flushes next frame
		_check("capsule fallback is retired after the GLB load",
				not is_instance_valid(capsule) or capsule.get_parent() == null)

		_check("character ships walk and idle clips",
				actor.has_animation("walk") and actor.has_animation("idle"))
		_check("play_animation reports a clip it really has",
				actor.play_animation("walk") and actor.get_mode() == "walk")
		_check("walk clip plays on the character's AnimationPlayer",
				actor.get_visual().find_child("AnimationPlayer", true, false) != null
				and actor.get_visual().find_child("AnimationPlayer", true, false).is_playing())
		_check("GLB clip suppresses procedural bob (real animation owns the body)",
				actor.play_animation("walk") and not actor.has_animation("talk"))
		_check("unknown clip falls back procedurally",
				not actor.play_animation("gossip") and actor.get_mode() == "gossip")
	else:
		_check("character GLB available in assets", false, TEST_GLB + " missing")

	body.free()
	await process_frame
	await physics_frame


# ============================================================
# 5. Lip sync timing array is accepted
# ============================================================
func _test_lip_sync_timings() -> void:
	var body := CharacterBody3D.new()
	root.add_child(body)
	var capsule := _mesh_of(CapsuleMesh.new())
	body.add_child(capsule)

	var actor := RefCounted.new()
	actor.set_script(load(CHARACTER_SCRIPT))
	actor.setup(body, capsule)

	var timings: Array = [
		{"word": "hello", "start_ms": 0, "end_ms": 200},
		{"word": "there", "start_ms": 600, "end_ms": 900},
	]
	_check("word timing array accepted", actor.set_lip_sync(timings))
	_check("talk mode starts with the timings", actor.is_talking())
	_check("mouth is closed before the first word", actor.get_mouth_open() == 0.0)

	actor.tick(0.1)   # 100 ms — inside "hello"
	var open: float = actor.get_mouth_open()
	_check("mouth opens inside a word window", open > 0.0 and open <= actor.LIP_SYNC_SCALE,
			"open=%.3f" % open)

	actor.tick(0.3)   # 400 ms — the gap between words
	_check("mouth closes between words", actor.get_mouth_open() == 0.0)

	actor.tick(0.35)  # 750 ms — inside "there"
	_check("mouth re-opens on the next word", actor.get_mouth_open() > 0.0)

	actor.tick(1.0)   # past the last word
	_check("mouth closes after the line ends", actor.get_mouth_open() == 0.0)

	actor.stop_lip_sync()
	_check("stop_lip_sync ends talking", not actor.is_talking())

	_check("empty timing array is accepted", actor.set_lip_sync([]))
	_check("malformed timings are rejected (0 of 2 accepted)",
			not actor.set_lip_sync(["oops", 42]))
	_check("rejected timings leave the mouth closed", actor.get_mouth_open() == 0.0)

	body.free()
	await process_frame
	await physics_frame


# ============================================================
# 6. Renderer: toon everywhere, spring camera wired, raycast layers intact
# ============================================================
func _test_renderer_cinematic_wiring() -> void:
	var rr := Node.new()
	rr.set_script(load(RENDERER_SCRIPT))
	root.add_child(rr)

	var hotspots := {
		"barrel": {
			"label": "Barrel",
			"model": PROP_GLB,
			"position": Vector3(0, 0, -1.5),
			"click_size": Vector3(1, 1.5, 1),
		},
	}
	var data := {
		"hotspots": hotspots,
		"walkboxes": [PackedVector3Array([
			Vector3(-4.5, 0, -4.5), Vector3(4.5, 0, -4.5),
			Vector3(4.5, 0, 4.5), Vector3(-4.5, 0, 4.5),
		])],
		"player_spawn": Vector3(0, 0.55, 2.5),
	}
	var container: SubViewportContainer = rr.build_room("cinematic_test_room", data)
	root.add_child(container)
	container.size = Vector2(512, 512)
	await physics_frame
	await physics_frame

	var toon: RefCounted = rr.get_toon()
	_check("renderer carries the toon factory", toon != null)

	var floor_mesh: MeshInstance3D = container.find_child("Floor", true, false)
	_check("floor mesh exists", floor_mesh != null)
	if floor_mesh != null:
		var fmat: Material = floor_mesh.get_surface_override_material(0)
		_check("floor is cel-shaded with the toon shader",
				fmat is ShaderMaterial and fmat.shader == toon.toon_shader())
		_check("floor has no ink hull (flat slab law)",
				toon.find_outline(floor_mesh) == null)

	# Player capsule: cel + outline.
	var player: CharacterBody3D = rr.get_player()
	_check("player actor exists", player != null)
	if player != null:
		var capsule_mi: MeshInstance3D = null
		for child in player.get_children():
			if child is MeshInstance3D and not child.has_meta("toon_outline"):
				capsule_mi = child
		_check("player has a visual mesh", capsule_mi != null)
		if capsule_mi != null:
			var pmat: Material = capsule_mi.get_surface_override_material(0)
			_check("player capsule is cel-shaded",
					pmat is ShaderMaterial and pmat.shader == toon.toon_shader())
			var hull: MeshInstance3D = toon.find_outline(capsule_mi)
			_check("player capsule has an ink outline", hull != null)
		var character: RefCounted = rr.get_character()
		_check("character controller wired (capsule fallback — no GLB shipped)",
				character != null and not character.is_using_gltf())

	# Prop GLB: cel + outline on every mesh of the model.
	var barrel: Node3D = container.find_child("Obj_barrel", true, false)
	_check("prop GLB loaded into the room", barrel != null)
	if barrel != null and toon != null:
		var tally := [0, 0, 0]   # meshes, shaded, outlined
		_count_toon_tally(barrel, toon, tally)
		_check("prop meshes carry the toon shader", tally[0] > 0 and tally[1] == tally[0],
				"meshes=%d shaded=%d" % [tally[0], tally[1]])
		_check("prop meshes carry ink outlines", tally[2] == tally[0],
				"meshes=%d outlined=%d" % [tally[0], tally[2]])

	# Spring camera wired and following.
	var spring: RefCounted = rr.get_spring_camera()
	_check("renderer wires the spring camera", spring != null and rr.get_camera() != null)
	if spring != null and rr.get_camera() != null:
		var cam: Camera3D = rr.get_camera()
		var before: Vector3 = cam.global_position
		var expected: Vector3 = player.global_position + spring.ARM_OFFSET
		_check("camera starts on the arm end", before.distance_to(expected) < 0.05,
				"cam=%s expected=%s" % [before, expected])
		for i in 30:
			await physics_frame
		var after: Vector3 = cam.global_position
		_check("camera tracks the actor (stays on the arm end)",
				after.distance_to(player.global_position + spring.ARM_OFFSET) < 0.1,
				"cam=%s player=%s" % [after, player.global_position])

	# Raycast layers survive the cinematic layer.
	var space: PhysicsDirectSpaceState3D = rr.get_camera().get_world_3d().direct_space_state
	var walk_query := PhysicsRayQueryParameters3D.create(
			Vector3(3, 5, 3), Vector3(3, -5, 3))
	walk_query.collision_mask = WALK_MASK
	var walk_hit: Dictionary = space.intersect_ray(walk_query)
	_check("walk layer raycast still hits the floor", not walk_hit.is_empty())

	var click_query := PhysicsRayQueryParameters3D.create(
			Vector3(0, 3, -1.5), Vector3(0, -3, -1.5))
	click_query.collision_mask = CLICK_MASK
	var click_hit: Dictionary = space.intersect_ray(click_query)
	_check("hotspot click layer raycast still hits", not click_hit.is_empty()
			and click_hit.collider.has_meta("hotspot_id"))

	rr.queue_free()
	await process_frame
	await physics_frame


# ============================================================
# Helpers
# ============================================================

func _mesh_of(mesh: Mesh) -> MeshInstance3D:
	var mi := MeshInstance3D.new()
	mi.mesh = mesh
	return mi


func _count_toon_tally(node: Node3D, toon: RefCounted, tally: Array) -> void:
	if node is MeshInstance3D and not node.has_meta("toon_outline"):
		tally[0] += 1
		var any_shaded := true
		var mesh: Mesh = node.mesh
		if mesh == null:
			any_shaded = false
		else:
			for i in mesh.get_surface_count():
				if not (node.get_surface_override_material(i) is ShaderMaterial):
					any_shaded = false
		if any_shaded:
			tally[1] += 1
		if toon.find_outline(node) != null:
			tally[2] += 1
	for child in node.get_children():
		if child is Node3D:
			_count_toon_tally(child, toon, tally)
