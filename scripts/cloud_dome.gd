extends Node3D
## Stylized anime sunset cloud dome. Attach to an empty Node3D. No textures needed.
## Combines towering 3D procedural cumulus stacks (MultiMeshInstance3D) with a
## sweeping translucent cirrus-streak dome behind them for a painted sunset sky.

@export var sun_light: DirectionalLight3D ## Leave empty to auto-find the first DirectionalLight3D.
@export var dome_radius: float = 350.0    ## Keep well below the camera far plane.
@export var follow_camera: bool = true    ## Keeps clouds at effectively infinite distance.

@export_group("Clouds")
@export var cloud_seed: int = 42                       ## Deterministic layout seed; change to re-roll formations.
@export_range(0.3, 1.0) var coverage: float = 1.0      ## Scales how many cloud formations spawn around the sky.
@export_range(0.0, 1.0) var shadow_amount: float = 0.75 ## Depth of cool indigo-violet shadow zones.
@export var cloud_scale: float = 1.0                   ## Overall cumulus scale multiplier.
@export var drift_speed: float = 0.004                 ## Slow sky rotation speed in radians/sec.
@export_range(5, 11) var puff_subdivisions: int = 9    ## Cube-sphere subdivisions per face (smoothness vs poly count).
@export var hero_facing_yaw_deg: float = 0.0           ## Yaw offset (deg) for the main sky composition.
@export_range(0.0, 1.0) var wisp_opacity: float = 1.0 ## Opacity of sweeping cirrus streak clouds.

@export_group("Colors")
@export var deep_shadow_color: Color = Color("2f3a85")  ## Deep saturated indigo-blue shadow bases.
@export var mid_shadow_color: Color = Color("5a54b0")   ## Rich violet-purple mid-shadow.
@export var mauve_color: Color = Color("a95c93")        ## Rosy lavender-magenta transition band.
@export var coral_color: Color = Color("eb6b58")        ## Vibrant salmon-coral sunset lit side.
@export var lit_color: Color = Color("ffab45")          ## Rich tangerine-gold sunlit face.
@export var rim_color: Color = Color("ffed82")          ## Blazing golden-yellow sunward rim glow.
@export var horizon_tint: Color = Color("ff7a38")       ## Warm sunset horizon wash on low clouds.
@export_range(0.5, 2.0) var brightness: float = 1.00    ## Filmic tonemap brightness compensation.
@export_range(0.0, 1.0) var rim_strength: float = 1.0
@export_range(0.0, 1.0) var horizon_tint_strength: float = 0.50

const PUFF_VARIANT_COUNT := 3

# Layer 1: Towering opaque 3D cumulus puffs with dramatic backlit & side-lit anime cel shading.
const CUMULUS_SHADER_CODE := """
shader_type spatial;
render_mode unshaded, cull_back, shadows_disabled, fog_disabled;

uniform vec3 sun_dir = vec3(0.0, 0.105, -0.995);
uniform vec4 deep_shadow_color : source_color = vec4(0.227, 0.275, 0.549, 1.0);
uniform vec4 mid_shadow_color : source_color = vec4(0.400, 0.329, 0.612, 1.0);
uniform vec4 mauve_color : source_color = vec4(0.663, 0.361, 0.576, 1.0);
uniform vec4 coral_color : source_color = vec4(0.922, 0.420, 0.345, 1.0);
uniform vec4 lit_color : source_color = vec4(1.0, 0.671, 0.271, 1.0);
uniform vec4 rim_color : source_color = vec4(1.0, 0.929, 0.510, 1.0);
uniform vec4 horizon_tint : source_color = vec4(1.0, 0.478, 0.220, 1.0);
uniform float brightness = 1.00;
uniform float shadow_amount = 0.75;
uniform float rim_strength = 1.0;
uniform float horizon_tint_strength = 0.50;

varying vec3 v_world_normal;
varying vec3 v_world_pos;
varying vec3 v_local_dir;
varying vec4 v_color;
varying vec4 v_custom;

highp float hash31(highp vec3 p) {
	p = fract(p * 0.1031);
	p += dot(p, p.yzx + 33.33);
	return fract((p.x + p.y) * p.z);
}

float noise3(highp vec3 p) {
	highp vec3 i = floor(p);
	highp vec3 f = p - i;
	f = f * f * (3.0 - 2.0 * f);
	float n000 = hash31(i);
	float n100 = hash31(i + vec3(1.0, 0.0, 0.0));
	float n010 = hash31(i + vec3(0.0, 1.0, 0.0));
	float n110 = hash31(i + vec3(1.0, 1.0, 0.0));
	float n001 = hash31(i + vec3(0.0, 0.0, 1.0));
	float n101 = hash31(i + vec3(1.0, 0.0, 1.0));
	float n011 = hash31(i + vec3(0.0, 1.0, 1.0));
	float n111 = hash31(i + vec3(1.0, 1.0, 1.0));
	float nx00 = mix(n000, n100, f.x);
	float nx10 = mix(n010, n110, f.x);
	float nx01 = mix(n001, n101, f.x);
	float nx11 = mix(n011, n111, f.x);
	return mix(mix(nx00, nx10, f.y), mix(nx01, nx11, f.y), f.z);
}

float painterly_step(float edge, float w, float x) {
	return smoothstep(edge - w, edge + w, x);
}

void vertex() {
	v_world_normal = normalize(MODEL_NORMAL_MATRIX * NORMAL);
	v_world_pos = (MODEL_MATRIX * vec4(VERTEX, 1.0)).xyz;
	v_local_dir = normalize(VERTEX);
	v_color = COLOR;
	v_custom = INSTANCE_CUSTOM;
}

void fragment() {
	vec3 N = normalize(v_world_normal);
	vec3 V = normalize(INV_VIEW_MATRIX[3].xyz - v_world_pos); // fragment -> camera
	vec3 view_dir = -V;                                        // camera -> fragment
	vec3 L = normalize(sun_dir);

	float elev = clamp(view_dir.y, -0.2, 1.0);
	float sun_align = dot(view_dir, L);
	float sun_facing = max(sun_align, 0.0);
	float sun_side = sun_align * 0.5 + 0.5;

	// Compute sky-tangent vector pointing laterally toward the sun across the camera's view.
	// This makes backlit clouds flanking the sunset glow fiery coral/gold on their sun-facing side
	// while keeping their opposite side in deep indigo-violet shadow!
	vec3 sun_proj = L - view_dir * sun_align;
	float proj_len = length(sun_proj);
	vec3 sun_tang = proj_len > 0.001 ? (sun_proj / proj_len) : vec3(0.0, 1.0, 0.0);
	float lateral_sun = dot(N, sun_tang); // +1 on lobe face pointing toward the sun disc!

	// Subtle procedural brushstroke breakup so anime shadow bands feel hand-painted without speckling.
	float brush = noise3(v_local_dir * 3.2 + vec3(v_custom.w * 11.7, v_custom.w * 5.3, 0.0));
	float brush_fine = noise3(v_local_dir * 7.8 + vec3(3.1, v_custom.w * 7.9, 1.4));
	float brush_off = (brush * 0.74 + brush_fine * 0.26 - 0.5) * 0.18;

	// Blend true 3D directional lighting (front/side/back views) with tangent wrap light (sun-facing backlit clouds).
	float front_sun = clamp(dot(N, L) * 0.68 + 0.42, 0.0, 1.0);
	float side_wrap = clamp(lateral_sun * 0.62 + 0.42, 0.0, 1.0);
	float top_light = clamp(N.y * 0.34 + 0.38, 0.0, 1.0);

	// Smoothly favor tangent wrap when looking toward the sun so big flanking towers get bold coral/gold flanks.
	float backlit_w = smoothstep(0.05, 0.85, sun_align) * (1.0 - smoothstep(0.96, 1.0, sun_align));
	float key_light = mix(front_sun, side_wrap, backlit_w * 0.85);
	float base_lit = key_light * 0.78 + top_light * 0.22;

	// Per-vertex baked crease shading (0 = tucked valley, 1 = convex puff crest).
	float crease = clamp(v_color.r, 0.0, 1.0);
	// Per-puff cluster height (0 = deep cool base, 1 = crown).
	float cluster_h = clamp(v_custom.x, 0.0, 1.0);
	// Per-puff side exposure facing toward the sun flank of its own cluster.
	float cluster_sun = clamp(v_custom.y, 0.0, 1.0);
	float outer_open = clamp(v_custom.z, 0.0, 1.0);

	// Strongly push the shaded flank & base into rich indigo-blue while lighting the sun-facing flank hot coral-gold!
	float lit = mix(base_lit, cluster_sun, 0.44);
	lit *= mix(0.90, 1.08, crease);
	lit += (cluster_h - 0.36) * 0.11;
	lit += (outer_open - 0.45) * 0.16 * cluster_sun;
	lit += brush_off;

	float shadow_bias = mix(0.20, -0.22, clamp(shadow_amount, 0.0, 1.0));
	// Warm golden lift for low clouds sitting right beside the setting sun.
	float low_sun_lift = (1.0 - smoothstep(0.03, 0.30, elev)) * smoothstep(0.35, 0.92, sun_align) * 0.38;
	lit = clamp(lit + shadow_bias + low_sun_lift, 0.0, 1.0);

	// Crisp-soft painterly 5-stop anime sunset ramp:
	// deep indigo -> violet-purple -> rosy mauve -> vibrant coral -> fiery tangerine-gold.
	float b1 = painterly_step(0.24, 0.032, lit);
	float b2 = painterly_step(0.43, 0.032, lit);
	float b3 = painterly_step(0.61, 0.032, lit);
	float b4 = painterly_step(0.79, 0.032, lit);

	vec3 col = deep_shadow_color.rgb;
	col = mix(col, mid_shadow_color.rgb, b1);
	col = mix(col, mauve_color.rgb, b2);
	col = mix(col, coral_color.rgb, b3);
	col = mix(col, lit_color.rgb, b4);

	// Keep shaded valleys cool without letting narrow creases become near-black pockets.
	float cool_pocket = (1.0 - b1) * (1.0 - crease) * 0.09;
	col = mix(col, deep_shadow_color.rgb * 0.72, cool_pocket);

	// Blazing golden-yellow anime rim-light wrapping around sunward lobes and tower flanks.
	float fresnel = pow(1.0 - max(dot(N, V), 0.0), 1.9);
	float sun_edge = smoothstep(-0.08, 0.65, max(lateral_sun, dot(N, L) * 0.85));
	float rim_mask = smoothstep(0.18, 0.66, fresnel + brush_off * 0.65) * sun_edge;
	float flank_glow = smoothstep(0.42, 0.95, cluster_sun) * smoothstep(0.35, 0.85, lit) * pow(fresnel, 1.15);
	float rim_amt = clamp((rim_mask * 0.92 + flank_glow * 0.72) * rim_strength * (0.48 + 0.62 * sun_side), 0.0, 0.96);
	col = mix(col, rim_color.rgb, rim_amt);

	// Fiery peach-gold backlight glow on clouds immediately flanking the sun disc.
	float sun_halo = pow(sun_facing, 4.0) * (1.0 - smoothstep(0.0, 0.34, elev));
	col = mix(col, mix(lit_color.rgb, rim_color.rgb, 0.42), sun_halo * (0.45 + 0.35 * b3));

	// Slight per-puff tonal separation so overlapping billows remain crisp.
	col *= 1.0 + (v_custom.w - 0.5) * 0.02;

	// Warm sunset horizon glow blended onto low cloud bases right above the ocean.
	float horiz_blend = (1.0 - smoothstep(0.02, 0.19, elev)) * horizon_tint_strength;
	float horiz_weight = horiz_blend * mix(0.55, 0.32, b3);
	vec3 h_col = mix(mauve_color.rgb, horizon_tint.rgb, smoothstep(0.18, 0.78, sun_side));
	col = mix(col, h_col, clamp(horiz_weight, 0.0, 0.60));

	ALBEDO = col * brightness;
}
"""

# Layer 2: Sweeping thin painted cirrus/altocumulus streaks fanning outward from the horizon.
const WISP_SHADER_CODE := """
shader_type spatial;
render_mode unshaded, cull_disabled, depth_draw_never, shadows_disabled, fog_disabled;

uniform vec3 sun_dir = vec3(0.0, 0.105, -0.995);
uniform vec4 shadow_color : source_color = vec4(0.30, 0.28, 0.56, 1.0);
uniform vec4 magenta_color : source_color = vec4(0.84, 0.32, 0.50, 1.0);
uniform vec4 orange_color : source_color = vec4(1.0, 0.52, 0.24, 1.0);
uniform vec4 gold_color : source_color = vec4(1.0, 0.86, 0.44, 1.0);
uniform float wisp_opacity = 0.90;
uniform float brightness = 1.00;
uniform float drift_phase = 0.0;

varying vec3 v_dir;

highp float hash21(highp vec2 p) {
	highp vec3 p3 = fract(vec3(p.xyx) * 0.1031);
	p3 += dot(p3, p3.yzx + 33.33);
	return fract((p3.x + p3.y) * p3.z);
}

float vnoise(highp vec2 p) {
	highp vec2 i = floor(p);
	highp vec2 f = p - i;
	f = f * f * (3.0 - 2.0 * f);
	float a = hash21(i);
	float b = hash21(i + vec2(1.0, 0.0));
	float c = hash21(i + vec2(0.0, 1.0));
	float d = hash21(i + vec2(1.0, 1.0));
	return mix(mix(a, b, f.x), mix(c, d, f.x), f.y);
}

float fbm4(highp vec2 p) {
	float v = 0.0;
	float a = 0.5;
	mat2 r = mat2(vec2(0.80, -0.60), vec2(0.60, 0.80));
	for (int i = 0; i < 4; i++) {
		v += a * vnoise(p);
		p = r * p * 2.06 + vec2(11.3, 7.1);
		a *= 0.5;
	}
	return v;
}

void vertex() {
	v_dir = normalize(VERTEX);
}

void fragment() {
	vec3 d = normalize(v_dir);
	vec3 L = normalize(sun_dir);
	float elev = d.y;

	float elev_mask = smoothstep(0.02, 0.14, elev) * (1.0 - smoothstep(0.70, 0.97, elev));
	if (elev_mask < 0.005) {
		discard;
	}

	highp vec2 p = d.xz / (max(elev, 0.02) + 0.22) * 2.25 + vec2(drift_phase * 0.45, drift_phase * 0.12);

	highp vec2 warp = vec2(
		fbm4(p * vec2(0.65, 1.65) + vec2(2.4, 1.1)),
		fbm4(p * vec2(0.65, 1.65) + vec2(8.2, 4.7))
	);
	highp vec2 sp = p + (warp - 0.5) * vec2(0.88, 0.54);

	float streak_a = fbm4(vec2(sp.x * 0.46 + sp.y * 0.34, sp.y * 2.75 - sp.x * 0.52) + vec2(3.0, 1.0));
	float streak_b = fbm4(vec2(sp.x * 0.78 - sp.y * 0.24, sp.y * 3.90 + sp.x * 0.40) + vec2(14.5, 9.2));
	float density = streak_a * 0.68 + streak_b * 0.38;

	// Leave a clean golden sky opening around the setting sun disc.
	float sun_dot = max(dot(d, L), 0.0);
	float sun_clear = smoothstep(0.950, 0.994, sun_dot);
	float alpha = smoothstep(0.50, 0.620, density) * elev_mask * (1.0 - sun_clear * 0.80);

	// Crisp anime sunset streaks: cool violet-magenta interiors with glowing coral/gold sunward edges!
	float inner = smoothstep(0.63, 0.79, density);
	float sun_side = dot(d, L) * 0.5 + 0.5;
	float low_warm = 1.0 - smoothstep(0.08, 0.38, elev);

	vec3 col = mix(shadow_color.rgb, magenta_color.rgb, smoothstep(0.22, 0.78, sun_side + low_warm * 0.28));
	float rim_heat = clamp((1.0 - inner) * 0.72 + pow(sun_dot, 2.2) * 0.50 + low_warm * 0.38, 0.0, 1.0);
	col = mix(col, orange_color.rgb, smoothstep(0.38, 0.78, rim_heat * (0.42 + 0.58 * sun_side)));
	col = mix(col, gold_color.rgb, smoothstep(0.72, 0.96, rim_heat * (0.28 + 0.85 * pow(sun_dot, 1.8))));
	col = mix(col, shadow_color.rgb * 0.88, inner * (1.0 - sun_side * 0.65) * 0.58);

	ALBEDO = col * brightness;
	ALPHA = alpha * wisp_opacity;
}
"""

var _mat: ShaderMaterial
var _wisp_mat: ShaderMaterial
var _pivot: Node3D
var _rng := RandomNumberGenerator.new()
var _drift_phase: float = 0.0


func _ready() -> void:
	# Visual only: skip on dedicated server / headless without a renderer.
	if DisplayServer.get_name() == "headless" or OS.has_feature("dedicated_server"):
		queue_free()
		return
	top_level = true # Ignore parent transforms.

	var c_shader := Shader.new()
	c_shader.code = CUMULUS_SHADER_CODE
	_mat = ShaderMaterial.new()
	_mat.shader = c_shader

	var w_shader := Shader.new()
	w_shader.code = WISP_SHADER_CODE
	_wisp_mat = ShaderMaterial.new()
	_wisp_mat.shader = w_shader

	_apply_material_params()

	_pivot = Node3D.new()
	_pivot.name = "CloudPivot"
	_pivot.rotation.y = deg_to_rad(hero_facing_yaw_deg)
	add_child(_pivot)

	if sun_light == null:
		sun_light = _find_sun()
	_update_sun_dir()

	_build_wisp_dome()
	_build_clouds()


func _process(delta: float) -> void:
	if _mat == null:
		return
	if follow_camera:
		var cam := get_viewport().get_camera_3d()
		if cam:
			global_position = cam.global_position
	if _pivot and absf(drift_speed) > 0.00001:
		_pivot.rotate_y(drift_speed * delta)
		_drift_phase += drift_speed * delta
		if _wisp_mat:
			_wisp_mat.set_shader_parameter("drift_phase", _drift_phase)
	_update_sun_dir()


func _apply_material_params() -> void:
	_mat.set_shader_parameter("deep_shadow_color", deep_shadow_color)
	_mat.set_shader_parameter("mid_shadow_color", mid_shadow_color)
	_mat.set_shader_parameter("mauve_color", mauve_color)
	_mat.set_shader_parameter("coral_color", coral_color)
	_mat.set_shader_parameter("lit_color", lit_color)
	_mat.set_shader_parameter("rim_color", rim_color)
	_mat.set_shader_parameter("horizon_tint", horizon_tint)
	_mat.set_shader_parameter("brightness", brightness)
	_mat.set_shader_parameter("shadow_amount", shadow_amount)
	_mat.set_shader_parameter("rim_strength", rim_strength)
	_mat.set_shader_parameter("horizon_tint_strength", horizon_tint_strength)

	if _wisp_mat:
		_wisp_mat.set_shader_parameter("shadow_color", mid_shadow_color)
		_wisp_mat.set_shader_parameter("magenta_color", mauve_color.lerp(coral_color, 0.35))
		_wisp_mat.set_shader_parameter("orange_color", coral_color.lerp(lit_color, 0.65))
		_wisp_mat.set_shader_parameter("gold_color", rim_color)
		_wisp_mat.set_shader_parameter("wisp_opacity", wisp_opacity)
		_wisp_mat.set_shader_parameter("brightness", brightness)


func _update_sun_dir() -> void:
	var sdir := Vector3(0.0, 0.105, -0.995).normalized()
	if sun_light:
		# DirectionalLight3D emits along -Z; +Z points toward the sun (matches sunset_sky.gdshader).
		sdir = sun_light.global_transform.basis.z.normalized()
	_mat.set_shader_parameter("sun_dir", sdir)
	if _wisp_mat:
		_wisp_mat.set_shader_parameter("sun_dir", sdir)


func _find_sun() -> DirectionalLight3D:
	var found := get_tree().root.find_children("*", "DirectionalLight3D", true, false)
	return found[0] as DirectionalLight3D if found.size() > 0 else null


func _build_wisp_dome() -> void:
	var dome := SphereMesh.new()
	var wisp_r := dome_radius * 1.07
	dome.radius = wisp_r
	dome.height = wisp_r
	dome.is_hemisphere = true
	dome.radial_segments = 64
	dome.rings = 28
	dome.material = _wisp_mat

	var mi := MeshInstance3D.new()
	mi.name = "CirrusWispDome"
	mi.mesh = dome
	mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	_pivot.add_child(mi)


# ---------------------------------------------------------------------------
# Towering anime cumulus cloud formations (MultiMesh across 3 puff variants)
# ---------------------------------------------------------------------------

func _build_clouds() -> void:
	_rng.seed = cloud_seed

	var buckets: Array[Array] = []
	for i in PUFF_VARIANT_COUNT:
		buckets.append([])

	var sun_dir := Vector3(0.0, 0.105, -0.995).normalized()
	if sun_light:
		sun_dir = sun_light.global_transform.basis.z.normalized()

	var formations: Array[Dictionary] = _define_formations()
	var cov := clampf(coverage, 0.3, 1.0)

	for i in formations.size():
		var f: Dictionary = formations[i]
		if not f.get("always", false) and _rng.randf() > cov:
			continue
		var kind: String = f["kind"]
		var azim: float = deg_to_rad(f["yaw"])
		var elev: float = deg_to_rad(f["elev"])
		var dist: float = dome_radius * f.get("dist_mul", 1.0)
		var scale_mul: float = f.get("scale", 1.0) * cloud_scale

		var dir := Vector3(sin(azim) * cos(elev), sin(elev), -cos(azim) * cos(elev))
		var center := dir * dist

		var right := Vector3(cos(azim), 0.0, sin(azim)).normalized()
		var up := Vector3.UP
		var radial := Vector3(sin(azim), 0.0, -cos(azim)).normalized()

		var to_sun_r := signf(sun_dir.dot(right))
		if absf(sun_dir.dot(right)) < 0.08:
			to_sun_r = 0.0

		match kind:
			"tower_left":
				_spawn_cumulus_tower(buckets, center, right, up, radial, scale_mul, 1.18, 1.28, 24, sun_dir, 1.0)
			"tower_right":
				_spawn_cumulus_tower(buckets, center, right, up, radial, scale_mul, 1.12, 1.20, 22, sun_dir, -1.0)
			"horizon_tower":
				_spawn_cumulus_tower(buckets, center, right, up, radial, scale_mul, 0.96, 0.86, 16, sun_dir, to_sun_r)
			"horizon_bank":
				_spawn_horizon_bank(buckets, center, right, up, radial, scale_mul, 13, 17, sun_dir, to_sun_r)
			"upper_anvil":
				_spawn_upper_anvil(buckets, center, right, up, radial, scale_mul, sun_dir, to_sun_r)
			"mid_puff":
				_spawn_mid_puff(buckets, center, right, up, radial, scale_mul, sun_dir, to_sun_r)

	var aabb_extent := dome_radius * 1.7
	var dome_aabb := AABB(
		Vector3(-aabb_extent, -dome_radius * 0.4, -aabb_extent),
		Vector3(aabb_extent * 2.0, dome_radius * 2.2, aabb_extent * 2.0)
	)

	for v in PUFF_VARIANT_COUNT:
		var list: Array = buckets[v]
		if list.is_empty():
			continue
		var mm := MultiMesh.new()
		mm.transform_format = MultiMesh.TRANSFORM_3D
		mm.use_custom_data = true
		mm.instance_count = list.size()
		mm.mesh = _build_puff_mesh(puff_subdivisions, cloud_seed + 211 + v * 43)
		for i in list.size():
			var item: Dictionary = list[i]
			mm.set_instance_transform(i, item["xform"])
			mm.set_instance_custom_data(i, item["custom"])

		var mmi := MultiMeshInstance3D.new()
		mmi.name = "CloudPuffs_%d" % v
		mmi.multimesh = mm
		mmi.material_override = _mat
		mmi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		mmi.custom_aabb = dome_aabb
		_pivot.add_child(mmi)


func _define_formations() -> Array[Dictionary]:
	# Grounded horizon cumulus stacks flanking an open golden sun path, matching the painted reference.
	return [
		# --- Sun-facing hero vista (yaw roughly -55..+55) ---
		{"kind": "tower_left",    "yaw": -43.0, "elev": 14.0, "scale": 1.05, "dist_mul": 0.99, "always": true},
		{"kind": "horizon_tower", "yaw": -23.0, "elev": 6.0,  "scale": 0.72, "dist_mul": 1.05, "always": true},
		{"kind": "horizon_bank",  "yaw": -13.0, "elev": 2.8,  "scale": 0.62, "dist_mul": 1.09, "always": true},
		{"kind": "horizon_tower", "yaw": 26.5,  "elev": 6.0,  "scale": 0.76, "dist_mul": 1.04, "always": true},
		{"kind": "tower_right",   "yaw": 52.0,  "elev": 11.0, "scale": 0.90, "dist_mul": 0.99, "always": true},
		{"kind": "horizon_bank",  "yaw": 41.0,  "elev": 3.0,  "scale": 0.72, "dist_mul": 1.09, "always": true},
		{"kind": "upper_anvil",   "yaw": 35.0,  "elev": 34.0, "scale": 0.85, "dist_mul": 0.97, "always": true},
		{"kind": "upper_anvil",   "yaw": -30.0, "elev": 38.0, "scale": 0.80, "dist_mul": 0.97, "always": true},
		{"kind": "mid_puff",      "yaw": -8.0,  "elev": 30.0, "scale": 0.60, "dist_mul": 0.98, "always": true},

		# --- Right flank (yaw 65..135) ---
		{"kind": "horizon_bank",  "yaw": 82.0,  "elev": 7.0,  "scale": 1.02, "dist_mul": 1.04},
		{"kind": "horizon_bank",  "yaw": 106.0, "elev": 3.0,  "scale": 0.90, "dist_mul": 1.09},
		{"kind": "upper_anvil",   "yaw": 122.0, "elev": 29.0, "scale": 0.84, "dist_mul": 0.99},

		# --- Back sky opposite sun (yaw 145..225) ---
		{"kind": "horizon_bank",  "yaw": 156.0, "elev": 7.0,  "scale": 1.08, "dist_mul": 1.04},
		{"kind": "horizon_tower", "yaw": 182.0, "elev": 4.8,  "scale": 0.85, "dist_mul": 1.05},
		{"kind": "horizon_bank",  "yaw": 210.0, "elev": 6.5,  "scale": 1.08, "dist_mul": 1.04},
		{"kind": "mid_puff",      "yaw": 186.0, "elev": 29.5, "scale": 0.92, "dist_mul": 0.99},

		# --- Left flank (yaw 240..305) ---
		{"kind": "horizon_bank",  "yaw": 248.0, "elev": 3.0,  "scale": 0.92, "dist_mul": 1.09},
		{"kind": "horizon_bank",  "yaw": 274.0, "elev": 6.5,  "scale": 1.06, "dist_mul": 1.04},
		{"kind": "upper_anvil",   "yaw": 298.0, "elev": 31.0, "scale": 0.86, "dist_mul": 0.98},
	]


func _spawn_cumulus_tower(
	buckets: Array[Array],
	center: Vector3,
	right: Vector3,
	up: Vector3,
	radial: Vector3,
	scale_mul: float,
	width_mul: float,
	height_mul: float,
	puff_count: int,
	sun_dir: Vector3,
	sun_edge_sign: float
) -> void:
	# Stage 1: organized overlapping tiers keep a broad base while building a clear crown.
	var half_w := 64.0 * width_mul * scale_mul
	var max_h := 66.0 * height_mul * scale_mul
	var instance_limit := mini(puff_count, 14)
	var base_x := [-0.72, -0.24, 0.24, 0.72]
	var mid_x := [-0.62, -0.20, 0.25, 0.66]
	var crown_x := [-0.44, 0.02, 0.43]
	var tier_y := [-0.18, 0.20, 0.58]
	var tier_x: Array = [base_x, mid_x, crown_x]
	var tier_r := [26.0, 24.0, 22.0]
	var tier_width := [1.40, 1.34, 1.28]
	var tier_height := [0.78, 0.90, 0.94]
	var tier_depth := [1.12, 1.08, 1.04]

	for tier in tier_x.size():
		var x_positions: Array = tier_x[tier]
		for i in x_positions.size():
			if i + tier * 4 >= instance_limit:
				break
			var x_u: float = x_positions[i]
			var h_norm := clampf(0.20 + float(tier) * 0.30 + _rng.randf_range(-0.04, 0.05), 0.0, 1.0)
			var x := x_u * half_w + _rng.randf_range(-4.0, 4.0) * scale_mul
			x += sun_edge_sign * maxf(float(tier), 0.0) * half_w * 0.035
			var y = (tier_y[tier] + _rng.randf_range(-0.05, 0.05)) * max_h
			var z := _rng.randf_range(-7.0, 7.0) * scale_mul
			var radius := _rng.randf_range(float(tier_r[tier]) - 2.0, float(tier_r[tier]) + 2.0) * scale_mul
			var pos = center + right * x + up * y + radial * z
			var side_u := clampf(x_u * sun_edge_sign * 0.48 + 0.52, 0.0, 1.0) if absf(sun_edge_sign) > 0.1 else 0.68
			var cluster_sun := lerpf(clampf((pos - center).normalized().dot(sun_dir) * 0.5 + 0.5, 0.0, 1.0), side_u, 0.62)
			var puff_scale := Vector3(radius * tier_width[tier], radius * tier_height[tier], radius * tier_depth[tier])
			_push_puff(buckets, pos, puff_scale, _random_rotation(), h_norm, cluster_sun, 0.82, _rng.randf())


func _spawn_horizon_bank(
	buckets: Array[Array],
	center: Vector3,
	right: Vector3,
	up: Vector3,
	radial: Vector3,
	scale_mul: float,
	min_puffs: int,
	max_puffs: int,
	sun_dir: Vector3,
	sun_edge_sign: float
) -> void:
	# Stage 1: three close-spaced structural tiers replace the old shallow random row.
	var half_w := 60.0 * scale_mul
	var max_h := 66.0 * scale_mul
	var base_x := [-0.62, 0.0, 0.62]
	var mid_x := [-0.52, 0.04, 0.58]
	var crown_x := [-0.60, -0.20, 0.24, 0.62]
	var tier_x: Array = [base_x, mid_x, crown_x]
	var tier_y := [-0.20, 0.16, 0.51]
	var tier_r := [27.0, 25.0, 21.0]
	var tier_width := [1.56, 1.42, 1.24]
	var tier_height := [0.82, 1.02, 1.14]
	var tier_depth := [1.16, 1.10, 1.04]
	var instance_limit := mini(min_puffs, max_puffs)
	var placed := 0

	for tier in tier_x.size():
		var x_positions: Array = tier_x[tier]
		for i in x_positions.size():
			if placed >= instance_limit:
				break
			placed += 1
			var x_u: float = x_positions[i]
			var x := x_u * half_w + _rng.randf_range(-2.5, 2.5) * scale_mul
			var y = (tier_y[tier] + _rng.randf_range(-0.035, 0.035)) * max_h
			var z := _rng.randf_range(-5.0, 5.0) * scale_mul
			var radius := _rng.randf_range(float(tier_r[tier]) - 2.0, float(tier_r[tier]) + 2.0) * scale_mul
			var pos = center + right * x + up * y + radial * z
			var h_norm := clampf(0.20 + float(tier) * 0.30 + _rng.randf_range(-0.04, 0.05), 0.0, 1.0)
			var side_u := clampf(x_u * sun_edge_sign * 0.5 + 0.55, 0.0, 1.0) if absf(sun_edge_sign) > 0.1 else 0.70
			var cluster_sun := lerpf(clampf((pos - center).normalized().dot(sun_dir) * 0.5 + 0.55, 0.0, 1.0), side_u, 0.58)
			var puff_scale := Vector3(radius * tier_width[tier], radius * tier_height[tier], radius * tier_depth[tier])
			var level_basis := Basis(right, up, -radial).orthonormalized() * Basis(Vector3.UP, _rng.randf_range(-0.12, 0.12))
			_push_puff(buckets, pos, puff_scale, level_basis, h_norm, cluster_sun, 0.80, _rng.randf())


func _spawn_upper_anvil(
	buckets: Array[Array],
	center: Vector3,
	right: Vector3,
	up: Vector3,
	radial: Vector3,
	scale_mul: float,
	sun_dir: Vector3,
	sun_edge_sign: float
) -> void:
	var count := 16
	var half_w := 58.0 * scale_mul
	var max_h := 28.0 * scale_mul
	for i in count:
		var u := (float(i) / float(count - 1)) * 2.0 - 1.0
		var x := u * half_w + _rng.randf_range(-8.0, 8.0) * scale_mul
		var y := _rng.randf_range(-0.42, 0.72) * max_h * (1.0 - absf(u) * 0.42)
		var z := _rng.randf_range(-10.0, 10.0) * scale_mul
		var r := _rng.randf_range(12.0, 22.0) * scale_mul * (1.05 - absf(u) * 0.28)
		var pos := center + right * x + up * y + radial * z
		var h_norm := clampf((y + max_h * 0.4) / maxf(max_h * 1.25, 0.01), 0.0, 1.0)
		var under_lit := 1.0 - h_norm * 0.72
		var side_lit := clampf(u * sun_edge_sign * 0.45 + 0.5, 0.0, 1.0) if absf(sun_edge_sign) > 0.1 else 0.5
		var cluster_sun := clampf(under_lit * 0.55 + side_lit * 0.45 + (pos - center).normalized().dot(sun_dir) * 0.15, 0.0, 1.0)
		var puff_scale := Vector3(r * _rng.randf_range(1.15, 1.48), r * _rng.randf_range(0.66, 0.94), r * 0.9)
		_push_puff(buckets, pos, puff_scale, _random_rotation(), 1.0 - h_norm * 0.40, cluster_sun, 0.88, _rng.randf())


func _spawn_mid_puff(
	buckets: Array[Array],
	center: Vector3,
	right: Vector3,
	up: Vector3,
	radial: Vector3,
	scale_mul: float,
	sun_dir: Vector3,
	sun_edge_sign: float
) -> void:
	for i in 7:
		var u := (float(i) / 6.0) * 2.0 - 1.0
		var x := u * 30.0 * scale_mul + _rng.randf_range(-5.0, 5.0) * scale_mul
		var y := _rng.randf_range(-7.0, 9.0) * scale_mul
		var z := _rng.randf_range(-6.0, 6.0) * scale_mul
		var r := _rng.randf_range(8.5, 15.5) * scale_mul * (1.05 - absf(u) * 0.32)
		var pos := center + right * x + up * y + radial * z
		var side_lit := clampf(u * sun_edge_sign * 0.5 + 0.5, 0.0, 1.0) if absf(sun_edge_sign) > 0.1 else 0.52
		var cluster_sun := lerpf(clampf((pos - center).normalized().dot(sun_dir) * 0.5 + 0.5, 0.0, 1.0), side_lit, 0.65)
		var puff_scale := Vector3(r * _rng.randf_range(1.1, 1.4), r * _rng.randf_range(0.65, 0.9), r)
		_push_puff(buckets, pos, puff_scale, _random_rotation(), 0.52, cluster_sun, 0.88, _rng.randf())


func _push_puff(
	buckets: Array[Array],
	pos: Vector3,
	puff_scale: Vector3,
	rot_basis: Basis,
	cluster_h: float,
	cluster_sun: float,
	outer_open: float,
	seed_val: float
) -> void:
	# Stage 2: separate MultiMesh instances are visually softened through close overlap and restrained tint.
	var variant := _rng.randi_range(0, PUFF_VARIANT_COUNT - 1)
	var xform := Transform3D(rot_basis.scaled_local(puff_scale), pos)
	buckets[variant].append({
		"xform": xform,
		"custom": Color(cluster_h, cluster_sun, outer_open, seed_val),
	})


func _random_rotation() -> Basis:
	var b := Basis(Vector3.UP, _rng.randf_range(0.0, TAU))
	b = b * Basis(Vector3.RIGHT, _rng.randf_range(-0.45, 0.45))
	b = b * Basis(Vector3.BACK, _rng.randf_range(-0.35, 0.35))
	return b


static func smoothstep_f(e0: float, e1: float, x: float) -> float:
	var t := clampf((x - e0) / maxf(e1 - e0, 0.0001), 0.0, 1.0)
	return t * t * (3.0 - 2.0 * t)


# ---------------------------------------------------------------------------
# Stage 2: procedural puff relief with broad, softly blended billows.
# ---------------------------------------------------------------------------

func _build_puff_mesh(subdiv: int, variant_seed: int) -> ArrayMesh:
	var lrng := RandomNumberGenerator.new()
	lrng.seed = variant_seed

	var primary_count := 8
	var primary_dirs: Array[Vector3] = []
	var primary_rads: Array[float] = []
	var primary_amps: Array[float] = []
	var golden_angle := PI * (3.0 - sqrt(5.0))
	for i in primary_count:
		var y := 1.0 - (float(i) / float(primary_count - 1)) * 2.0
		var ring_r := sqrt(maxf(0.0, 1.0 - y * y))
		var theta := golden_angle * float(i) + lrng.randf_range(-0.28, 0.28)
		var d := Vector3(cos(theta) * ring_r, y + lrng.randf_range(-0.18, 0.18), sin(theta) * ring_r).normalized()
		primary_dirs.append(d)
		primary_rads.append(lrng.randf_range(0.72, 0.98))
		primary_amps.append(lrng.randf_range(0.20, 0.32))

	var secondary_count := 9
	var secondary_dirs: Array[Vector3] = []
	var secondary_rads: Array[float] = []
	var secondary_amps: Array[float] = []
	for i in secondary_count:
		var y := 1.0 - (float(i) / float(secondary_count - 1)) * 2.0
		var ring_r := sqrt(maxf(0.0, 1.0 - y * y))
		var theta := golden_angle * float(i + 7) + lrng.randf_range(-0.4, 0.4)
		var d := Vector3(cos(theta) * ring_r, y + lrng.randf_range(-0.2, 0.2), sin(theta) * ring_r).normalized()
		secondary_dirs.append(d)
		secondary_rads.append(lrng.randf_range(0.28, 0.46))
		secondary_amps.append(lrng.randf_range(0.06, 0.10))

	var unit_dirs: Array[Vector3] = []
	var key_to_idx: Dictionary = {}
	var indices := PackedInt32Array()

	var face_normals: Array[Vector3] = [
		Vector3.RIGHT, Vector3.LEFT,
		Vector3.UP, Vector3.DOWN,
		Vector3.BACK, Vector3.FORWARD,
	]
	var face_u: Array[Vector3] = [
		Vector3.FORWARD, Vector3.BACK,
		Vector3.RIGHT, Vector3.RIGHT,
		Vector3.RIGHT, Vector3.LEFT,
	]
	var face_v: Array[Vector3] = [
		Vector3.UP, Vector3.UP,
		Vector3.FORWARD, Vector3.BACK,
		Vector3.UP, Vector3.UP,
	]

	var add_vertex := func(d: Vector3) -> int:
		var key := Vector3i(roundi(d.x * 2048.0), roundi(d.y * 2048.0), roundi(d.z * 2048.0))
		if key_to_idx.has(key):
			return key_to_idx[key]
		var idx := unit_dirs.size()
		unit_dirs.append(d)
		key_to_idx[key] = idx
		return idx

	for f in 6:
		var fn := face_normals[f]
		var ax_u := face_u[f]
		var ax_v := face_v[f]
		var grid: Array[int] = []
		grid.resize((subdiv + 1) * (subdiv + 1))

		for iy in subdiv + 1:
			var v := (float(iy) / float(subdiv)) * 2.0 - 1.0
			for ix in subdiv + 1:
				var u := (float(ix) / float(subdiv)) * 2.0 - 1.0
				var d := (fn + ax_u * u + ax_v * v).normalized()
				grid[iy * (subdiv + 1) + ix] = add_vertex.call(d)

		for iy in subdiv:
			for ix in subdiv:
				var i00 := grid[iy * (subdiv + 1) + ix]
				var i10 := grid[iy * (subdiv + 1) + (ix + 1)]
				var i11 := grid[(iy + 1) * (subdiv + 1) + (ix + 1)]
				var i01 := grid[(iy + 1) * (subdiv + 1) + ix]

				_append_outward_cw_tri(indices, unit_dirs, i00, i10, i11)
				_append_outward_cw_tri(indices, unit_dirs, i00, i11, i01)

	var vcount := unit_dirs.size()
	var verts := PackedVector3Array()
	verts.resize(vcount)
	var radii := PackedFloat32Array()
	radii.resize(vcount)
	var min_r := 99.0
	var max_r := -99.0

	for i in vcount:
		var d := unit_dirs[i]
		var primary_h := 0.0
		for k in primary_count:
			var cd := d.distance_to(primary_dirs[k])
			var kr := primary_rads[k]
			if cd < kr:
				var q := 1.0 - (cd * cd) / (kr * kr)
				var dome := q * q * (3.0 - 2.0 * q) * primary_amps[k]
				var blend := maxf(0.055 - absf(primary_h - dome), 0.0)
				primary_h = maxf(primary_h, dome) + blend * blend * (0.25 / 0.055)

		var secondary_h := 0.0
		for k in secondary_count:
			var cd := d.distance_to(secondary_dirs[k])
			var kr := secondary_rads[k]
			if cd < kr:
				var q := 1.0 - (cd * cd) / (kr * kr)
				var dome := q * q * (3.0 - 2.0 * q) * secondary_amps[k]
				var blend := maxf(0.035 - absf(secondary_h - dome), 0.0)
				secondary_h = maxf(secondary_h, dome) + blend * blend * (0.25 / 0.035)

		var r := 0.72 + primary_h + secondary_h
		radii[i] = r
		if r < min_r:
			min_r = r
		if r > max_r:
			max_r = r
		verts[i] = d * r

	var normals := PackedVector3Array()
	normals.resize(vcount)
	normals.fill(Vector3.ZERO)
	var nbr_sum := PackedFloat32Array()
	nbr_sum.resize(vcount)
	nbr_sum.fill(0.0)
	var nbr_cnt := PackedInt32Array()
	nbr_cnt.resize(vcount)
	nbr_cnt.fill(0)

	var t := 0
	while t < indices.size():
		var a := indices[t]
		var b := indices[t + 1]
		var c := indices[t + 2]
		var va := verts[a]
		var vb := verts[b]
		var vc := verts[c]
		var fn := (vc - va).cross(vb - va)
		if fn.dot((va + vb + vc) / 3.0) < 0.0:
			fn = -fn
		normals[a] += fn
		normals[b] += fn
		normals[c] += fn

		nbr_sum[a] += radii[b] + radii[c]
		nbr_cnt[a] += 2
		nbr_sum[b] += radii[a] + radii[c]
		nbr_cnt[b] += 2
		nbr_sum[c] += radii[a] + radii[b]
		nbr_cnt[c] += 2
		t += 3

	var colors := PackedColorArray()
	colors.resize(vcount)
	var r_span := maxf(max_r - min_r, 0.001)
	for i in vcount:
		normals[i] = normals[i].normalized()
		var h_norm := clampf((radii[i] - min_r) / r_span, 0.0, 1.0)
		var avg_r := nbr_sum[i] / maxf(float(nbr_cnt[i]), 1.0)
		var convexity := clampf((radii[i] - avg_r) * 16.0 + 0.60, 0.0, 1.0)
		var crease_ao := clampf(lerpf(h_norm, convexity, 0.25), 0.0, 1.0)
		colors[i] = Color(crease_ao, h_norm, 0.0, 1.0)

	var arrays: Array = []
	arrays.resize(Mesh.ARRAY_MAX)
	arrays[Mesh.ARRAY_VERTEX] = verts
	arrays[Mesh.ARRAY_NORMAL] = normals
	arrays[Mesh.ARRAY_COLOR] = colors
	arrays[Mesh.ARRAY_INDEX] = indices

	var mesh := ArrayMesh.new()
	mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays)
	return mesh


static func _append_outward_cw_tri(indices: PackedInt32Array, dirs: Array[Vector3], a: int, b: int, c: int) -> void:
	var center := (dirs[a] + dirs[b] + dirs[c]) / 3.0
	var cross_n := (dirs[b] - dirs[a]).cross(dirs[c] - dirs[a])
	if cross_n.dot(center) > 0.0:
		indices.append(a)
		indices.append(c)
		indices.append(b)
	else:
		indices.append(a)
		indices.append(b)
		indices.append(c)
