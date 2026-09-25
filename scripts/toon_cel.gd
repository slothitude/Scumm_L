extends RefCounted
## ToonCel — the SCULMM cel-look material factory (Phase 6 cinematic layer).
##
## The toon law for ALL room geometry, built as one custom ShaderMaterial:
##   - 3 DISCRETE lighting bands (shadow / mid / bright) — step() thresholds,
##     never a gradient (the shader contains no smoothstep, by law)
##   - shadow = base * SHADOW_FACTOR, mid = base, bright = base * BRIGHT_FACTOR
##   - ink outline via the inverted hull method: a duplicate mesh whose
##     vertices are pushed outward along their normals (OUTLINE_SCALE) and
##     drawn backface-only (cull_front) — only the expanded silhouette shows
##
## OPAQUE BY LAW: neither shader writes ALPHA. Writing ALPHA drops the
## material into Godot's transparent pipeline (no depth write, sorted by AABB
## center), where a nearer-sorted surface — the floor slab — draws over room
## geometry and erases it. The cel look is opaque, always.
##
## apply_to_mesh() shades PER SURFACE so a GLB prop keeps its albedo texture
## (the texture is tinted by base_color, not replaced by it).

const SHADOW_FACTOR: float = 0.4        # shadow band: base darkened
const BRIGHT_FACTOR: float = 1.3        # bright band: base lightened
const OUTLINE_SCALE: float = 0.035      # inverted-hull push along normals (world units)
const OUTLINE_COLOR: Color = Color(0.05, 0.04, 0.08)   # house ink

const BAND_MID: float = 0.45            # NdotL threshold: shadow -> mid
const BAND_BRIGHT: float = 0.75         # NdotL threshold: mid -> bright
const AMBIENT_STRENGTH: float = 0.16    # floor under the shadow band
const LIGHT_TINT: Color = Color(1.0, 0.96, 0.88)
const DEFAULT_BASE_COLOR: Color = Color(1, 1, 1, 1)
const OUTLINE_NODE_NAME: String = "ToonOutline"

const TOON_SHADER_CODE: String = "
shader_type spatial;
render_mode unshaded, cull_back;

uniform vec4 base_color : source_color = vec4(1.0, 1.0, 1.0, 1.0);
uniform sampler2D albedo_texture : source_color, filter_linear_mipmap, repeat_enable;
uniform bool use_texture = false;
uniform float shadow_factor : hint_range(0.0, 2.0) = 0.4;
uniform float bright_factor : hint_range(0.0, 2.0) = 1.3;
uniform float band_mid : hint_range(0.0, 1.0) = 0.45;
uniform float band_bright : hint_range(0.0, 1.0) = 0.75;
uniform float ambient_strength : hint_range(0.0, 1.0) = 0.16;
uniform vec3 light_direction = vec3(-0.4319, -0.8639, -0.2592);
uniform vec3 light_tint : source_color = vec3(1.0, 0.96, 0.88);

void fragment() {
	vec3 n = normalize((INV_VIEW_MATRIX * vec4(normalize(NORMAL), 0.0)).xyz);
	float ndl = dot(n, normalize(light_direction));
	float band = shadow_factor;
	band = mix(band, 1.0, step(band_mid, ndl));
	band = mix(band, bright_factor, step(band_bright, ndl));
	vec4 albedo = base_color;
	if (use_texture) {
		albedo *= texture(albedo_texture, UV);
	}
	ALBEDO = albedo.rgb * (light_tint * band + vec3(ambient_strength));
}
"

const OUTLINE_SHADER_CODE: String = "
shader_type spatial;
render_mode unshaded, cull_front;

uniform vec4 ink_color : source_color = vec4(0.05, 0.04, 0.08, 1.0);
uniform float outline_width = 0.035;

void vertex() {
	VERTEX += NORMAL * outline_width;
}

void fragment() {
	ALBEDO = ink_color.rgb;
}
"

var _toon_shader: Shader
var _outline_shader: Shader
var _outline_material: ShaderMaterial
var _mat_cache: Dictionary = {}   # "<tex id>|<color html>" -> ShaderMaterial
var _light_direction: Vector3 = Vector3(-0.4319, -0.8639, -0.2592)


## Points the cel banding at the room's key light (world-space direction
## TOWARD the light). Updates every cached material and all later ones.
func set_light_direction(world_direction: Vector3) -> void:
	_light_direction = world_direction.normalized()
	for mat: ShaderMaterial in _mat_cache.values():
		mat.set_shader_parameter("light_direction", _light_direction)


## The 3-band cel shader (built once, shared).
func toon_shader() -> Shader:
	if _toon_shader == null:
		_toon_shader = Shader.new()
		_toon_shader.code = TOON_SHADER_CODE
	return _toon_shader


## The inverted-hull outline shader (built once, shared).
func outline_shader() -> Shader:
	if _outline_shader == null:
		_outline_shader = Shader.new()
		_outline_shader.code = OUTLINE_SHADER_CODE
	return _outline_shader


## Toon material for one surface: base color multiplied by an optional albedo
## texture. Cached — props sharing a colormap share one material.
func get_toon_material(base_color: Color = DEFAULT_BASE_COLOR,
		albedo_texture: Texture2D = null) -> ShaderMaterial:
	var tex_id: int = albedo_texture.get_instance_id() if albedo_texture != null else 0
	var key := "%d|%s" % [tex_id, base_color.to_html()]
	if _mat_cache.has(key):
		return _mat_cache[key]

	var mat := ShaderMaterial.new()
	mat.shader = toon_shader()
	mat.set_shader_parameter("base_color", base_color)
	mat.set_shader_parameter("light_tint", LIGHT_TINT)
	mat.set_shader_parameter("ambient_strength", AMBIENT_STRENGTH)
	mat.set_shader_parameter("shadow_factor", SHADOW_FACTOR)
	mat.set_shader_parameter("bright_factor", BRIGHT_FACTOR)
	mat.set_shader_parameter("band_mid", BAND_MID)
	mat.set_shader_parameter("band_bright", BAND_BRIGHT)
	mat.set_shader_parameter("light_direction", _light_direction)
	if albedo_texture != null:
		mat.set_shader_parameter("use_texture", true)
		mat.set_shader_parameter("albedo_texture", albedo_texture)
	_mat_cache[key] = mat
	return mat


## The shared ink outline material (one for every hull — no per-object state).
func get_outline_material() -> ShaderMaterial:
	if _outline_material == null:
		_outline_material = ShaderMaterial.new()
		_outline_material.shader = outline_shader()
		_outline_material.set_shader_parameter("ink_color", OUTLINE_COLOR)
		_outline_material.set_shader_parameter("outline_width", OUTLINE_SCALE)
	return _outline_material


## Recursively applies the 3-band toon material to every MeshInstance3D under
## `node` (per surface, preserving albedo textures). Returns meshes touched.
func apply_to_mesh(node: Node3D, base_color: Color = DEFAULT_BASE_COLOR) -> int:
	return _shade_recursive(node, base_color)


## Recursively builds inverted-hull outline meshes under `node`. Returns the
## number of outlines created (existing outlines are never duplicated).
func apply_outline(node: Node3D, base_color: Color = DEFAULT_BASE_COLOR) -> int:
	return _outline_recursive(node, base_color)


## The outline hull for one mesh instance, or null when it has none.
func find_outline(mesh_instance: MeshInstance3D) -> MeshInstance3D:
	if mesh_instance == null:
		return null
	return mesh_instance.get_node_or_null(NodePath(OUTLINE_NODE_NAME)) as MeshInstance3D


# ============================================================
# Internals
# ============================================================

func _shade_recursive(node: Node3D, base_color: Color) -> int:
	var count := 0
	if node is MeshInstance3D and not node.has_meta("toon_outline"):
		count += _shade_mesh(node, base_color)
	for child in node.get_children():
		if child is Node3D and not child.has_meta("toon_outline"):
			count += _shade_recursive(child, base_color)
	return count


func _shade_mesh(mesh_instance: MeshInstance3D, base_color: Color) -> int:
	var mesh: Mesh = mesh_instance.mesh
	if mesh == null:
		return 0
	for i in mesh.get_surface_count():
		var existing: Material = mesh_instance.get_surface_override_material(i)
		if existing == null:
			existing = mesh.surface_get_material(i)
		var tex: Texture2D = null
		var color := base_color
		if existing is BaseMaterial3D:
			var bm: BaseMaterial3D = existing
			tex = bm.albedo_texture
			if bm.albedo_color != Color(1, 1, 1, 1):
				color = base_color * bm.albedo_color
		mesh_instance.set_surface_override_material(i, get_toon_material(color, tex))
	return 1


func _outline_recursive(node: Node3D, base_color: Color) -> int:
	var count := 0
	if node is MeshInstance3D and not node.has_meta("toon_outline") and node.mesh != null:
		count += _build_outline(node, base_color)
	for child in node.get_children():
		if child is Node3D and not child.has_meta("toon_outline"):
			count += _outline_recursive(child, base_color)
	return count


func _build_outline(mesh_instance: MeshInstance3D, base_color: Color) -> int:
	if find_outline(mesh_instance) != null:
		return 0
	var outline := MeshInstance3D.new()
	outline.name = OUTLINE_NODE_NAME
	outline.mesh = mesh_instance.mesh
	outline.material_override = get_outline_material()
	outline.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	outline.set_meta("toon_outline", true)
	outline.set_meta("hull_width", OUTLINE_SCALE)
	outline.set_meta("toon_base_color", base_color)
	mesh_instance.add_child(outline)
	return 1
