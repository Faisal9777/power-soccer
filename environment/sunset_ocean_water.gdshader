shader_type spatial;

render_mode unshaded, cull_back, fog_disabled;

// --- Anime sunset ocean palette ---
uniform vec4 ocean_color     : source_color = vec4(0.020, 0.400, 0.478, 1.0); // rich deep turquoise trough
uniform vec4 mid_color       : source_color = vec4(0.031, 0.659, 0.678, 1.0); // vivid luminous turquoise slope
uniform vec4 crest_color     : source_color = vec4(0.157, 0.949, 0.847, 1.0); // bright jewel aqua-turquoise crest
uniform vec4 foam_color      : source_color = vec4(0.920, 0.980, 1.000, 1.0); // crisp painted white foam
uniform vec4 foam_shadow     : source_color = vec4(0.320, 0.610, 0.785, 1.0); // cool marine-aqua foam shade
uniform vec4 sky_rose_color  : source_color = vec4(0.760, 0.380, 0.550, 1.0); // subtle sunset rose reflection
uniform vec4 horizon_color   : source_color = vec4(1.000, 0.505, 0.165, 1.0); // warm golden-orange horizon
uniform vec4 sun_color       : source_color = vec4(1.000, 0.760, 0.220, 1.0); // molten amber-gold path
uniform vec4 sun_core_color  : source_color = vec4(1.000, 0.960, 0.700, 1.0); // crisp golden-white glints
uniform vec3 sun_direction   = vec3(0.0, 0.105, -0.995);

// --- Wave parameters ---
uniform float wave_speed   : hint_range(0.0, 3.0)  = 0.62;
uniform float wave_height  : hint_range(0.0, 5.0)  = 1.55;
uniform float wave_scale   : hint_range(0.01, 0.3) = 0.082;
uniform float foam_amount  : hint_range(0.0, 1.5)  = 0.78;
uniform float sss_strength : hint_range(0.0, 2.0)  = 1.15;

// --- Specular ---
uniform float sun_intensity  : hint_range(0.0, 2.0)   = 1.05;
uniform float sun_path_width : hint_range(10.0, 400.0) = 135.0;

// --- Horizon fade ---
uniform float horizon_fade_start : hint_range(10.0, 1000.0) = 360.0;
uniform float horizon_fade_end   : hint_range(20.0, 1500.0) = 880.0;
uniform float brightness         : hint_range(0.5, 2.0)     = 1.00;

varying highp vec3 v_world_pos;

// Precision-safe hash & value noise (avoids mobile mediump grid seams from floor/fract mismatch).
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

// Single Gerstner wave contribution returning vec4(dx, dy, dz, crest_weight).
vec4 gerstner(vec2 p, vec2 dir, float freq, float amp, float steep, float spd, float t) {
	vec2 d = normalize(dir);
	float ph = dot(p, d) * freq + t * spd;
	float s = sin(ph);
	float c = cos(ph);
	float disp_y = s * amp;
	float disp_h = steep * amp * c;
	float crest = pow(max(s * 0.5 + 0.5, 0.0), 4.0) * amp;
	return vec4(d.x * disp_h, disp_y, d.y * disp_h, crest);
}

// Broad smooth swells for vertex displacement (wavelength >= 36m so 11.25m grid never aliases).
vec4 sample_vertex_swells(vec2 p, float t) {
	float s = wave_scale;
	float h = wave_height;
	vec4 w = vec4(0.0);
	w += gerstner(p, vec2( 0.42, -0.91), s * 1.00, h * 0.36, 0.48, 1.18, t);
	w += gerstner(p, vec2(-0.78, -0.62), s * 1.62, h * 0.24, 0.44, 1.46, t + 2.3);
	return w;
}

// Organic domain warp so waves curve and vary instead of lining up in straight parallel rows.
vec2 warp_wave_pos(highp vec2 p, float t) {
	float n1 = vnoise(p * 0.018 + vec2(t * 0.05, -t * 0.04)) - 0.5;
	float n2 = vnoise(p * 0.023 + vec2(17.3 - t * 0.04, 9.1 + t * 0.05)) - 0.5;
	float n3 = vnoise(p * 0.047 + vec2(-6.2 + t * 0.07, 13.7)) - 0.5;
	return p + vec2(n1 * 28.0 + n3 * 10.0, n2 * 26.0 - n3 * 9.0);
}

// Full 5 directional Gerstner swells evaluated per-pixel with varied angles & irrational ratios.
vec4 sample_gerstner_field(vec2 p, float t) {
	float s = wave_scale;
	float h = wave_height;
	vec4 w = sample_vertex_swells(p, t);
	w += gerstner(p, vec2( 0.89,  0.45), s * 2.37, h * 0.17, 0.46, 1.73, t + 4.1);
	w += gerstner(p, vec2(-0.31,  0.95), s * 3.49, h * 0.11, 0.42, 2.08, t + 6.7);
	w += gerstner(p, vec2( 0.96, -0.28), s * 4.91, h * 0.06, 0.38, 2.41, t + 1.9);
	return w;
}

// Crisp yet C-infinity smooth ridged wavelets (no abs(sin) slope-jump crease lines!).
float smooth_ridge(float ph) {
	float s = sin(ph);
	return 1.0 - sqrt(s * s + 0.16) * 0.928;
}

float detail_wave_h(highp vec2 p, float t) {
	float s = wave_scale;
	float warp = sin(p.x * 0.073 + p.y * 0.051 + t * 0.18) * 1.15
		+ cos(p.x * 0.047 - p.y * 0.089 - t * 0.14) * 0.95;
	float r1 = smooth_ridge(dot(p, vec2(0.18, -0.98)) * s * 2.6 + t * 1.35 + warp);
	float r2 = smooth_ridge(dot(p, vec2(-0.60, -0.80)) * s * 3.6 + t * 1.65 + warp * 0.8 + 1.9);
	float r3 = sin(p.x * 0.19 + p.y * 0.31 + t * 0.52) * 0.5 + 0.5;
	float r4 = sin(p.x * -0.37 + p.y * 0.62 - t * 0.78 + r3 * 1.4) * 0.5 + 0.5;
	float r5 = sin(p.x * 0.83 - p.y * 1.17 + t * 0.64) * 0.5 + 0.5;
	return r1 * r1 * 0.42 + r2 * r2 * 0.30 + r3 * 0.16 + r4 * 0.11 + r5 * 0.05;
}

void vertex() {
	vec3 world_base = (MODEL_MATRIX * vec4(VERTEX, 1.0)).xyz;
	float dist = length(world_base.xz);
	float horizon_damp = 1.0 - smoothstep(horizon_fade_start * 0.65, horizon_fade_end * 0.98, dist);

	float t = TIME * wave_speed;
	vec4 g = sample_vertex_swells(world_base.xz, t) * horizon_damp;
	VERTEX.x += g.x;
	VERTEX.y += g.y;
	VERTEX.z += g.z;

	v_world_pos = (MODEL_MATRIX * vec4(VERTEX, 1.0)).xyz;
}

void fragment() {
	vec2 p = v_world_pos.xz;
	float t = TIME * wave_speed;
	vec3 cam_pos = INV_VIEW_MATRIX[3].xyz;
	vec3 to_cam = cam_pos - v_world_pos;
	float cam_dist = length(to_cam);
	vec3 V = to_cam / max(cam_dist, 0.001);
	vec3 view_dir = -V;
	vec3 L = normalize(sun_direction);

	float horizon_dist = length(p);
	float horizon_fade = smoothstep(horizon_fade_start, horizon_fade_end, horizon_dist);
	float detail_fade = 1.0 - smoothstep(85.0, 500.0, cam_dist);
	float mid_fade = 1.0 - smoothstep(210.0, 760.0, cam_dist);

	// Domain-warped coordinates break up repeating parallel wave rows & polka-dot crests.
	vec2 wp = warp_wave_pos(p, t);

	// Per-pixel wave height & crest mask (zero polygon seam artifacts!).
	vec4 gf = sample_gerstner_field(wp, t) * mid_fade;
	float wave_norm_h = clamp((gf.y / max(wave_height, 0.05)) * 0.56 + 0.50, 0.0, 1.0);
	float frag_crest = clamp(gf.w / max(wave_height * 0.58, 0.05), 0.0, 1.0);

	// --- Analytical swell + sculpted ridged wavelet normal ---
	float eps = mix(0.40, 1.85, smoothstep(30.0, 420.0, cam_dist));
	float h_x = sample_gerstner_field(wp + vec2(eps, 0.0), t).y * mid_fade;
	float h_z = sample_gerstner_field(wp + vec2(0.0, eps), t).y * mid_fade;

	float d_c = detail_wave_h(wp, t);
	float d_x = detail_wave_h(wp + vec2(eps * 0.42, 0.0), t);
	float d_z = detail_wave_h(wp + vec2(0.0, eps * 0.42), t);
	float detail_amp = 1.25 * detail_fade + 0.22 * mid_fade;

	vec3 N = normalize(vec3(
		(gf.y - h_x) * 1.60 + (d_c - d_x) * detail_amp,
		eps * 1.05,
		(gf.y - h_z) * 1.60 + (d_c - d_z) * detail_amp
	));

	float ndotv = max(dot(N, V), 0.0);
	float fresnel = pow(1.0 - ndotv, 3.6);
	float steepness = clamp(1.0 - N.y, 0.0, 1.0);

	// Break up smooth bands with directional ripple facets so every wave slope reads painterly!
	float body_h = clamp(wave_norm_h * 0.68 + d_c * 0.32 * detail_fade, 0.0, 1.0);
	vec3 col = mix(ocean_color.rgb, mid_color.rgb, smoothstep(0.10, 0.54, body_h));

	// Darken deep valleys very gently so waves stay sculptural while remaining lush turquoise.
	float trough_shade = (1.0 - smoothstep(0.14, 0.44, body_h)) * 0.15;
	col = mix(col, ocean_color.rgb * 0.80, trough_shade);

	// Jewel-like backlit turquoise subsurface glow sweeping generously through wave crests!
	float sun_dot_view = max(dot(view_dir, L), 0.0);
	float sun_backlit = pow(sun_dot_view, 1.4) * 0.55 + 0.45;
	float curl_shape = frag_crest * 0.78 + smoothstep(0.46, 0.88, body_h) * 0.56 + steepness * 0.36;
	float sss = smoothstep(0.38, 0.86, curl_shape + (d_c - 0.5) * 0.26) * sun_backlit * sss_strength;
	sss = clamp(sss * (0.50 + 0.50 * mid_fade), 0.0, 1.0);
	col = mix(col, crest_color.rgb, sss * 0.88);
	// Bright emerald-aqua core glow inside the curling lip.
	float sss_lip = smoothstep(0.70, 1.06, curl_shape) * sun_backlit * mid_fade;
	col += crest_color.rgb * sss_lip * 0.30;

	// --- Cool turquoise-aqua & subtle sunset rose sky reflections (NO muddy brown wash!) ---
	vec3 R_norm = normalize(reflect(-V, N));
	float sky_h = clamp(R_norm.y, 0.0, 1.0);
	float r_sun = max(dot(R_norm, L), 0.0);
	// Keep reflections bright aqua-turquoise off the sun path, warming to rose/amber only near the sun!
	vec3 cool_refl = mix(vec3(0.05, 0.56, 0.66), vec3(0.12, 0.62, 0.72), sky_h);
	vec3 warm_refl = mix(horizon_color.rgb, sky_rose_color.rgb, smoothstep(0.04, 0.34, sky_h));
	float warm_zone = smoothstep(0.18, 0.88, pow(r_sun, 1.4));
	vec3 refl_col = mix(cool_refl, warm_refl, warm_zone * 0.78);
	float refl_amt = fresnel * mix(0.24, 0.40, warm_zone) * mix(1.0, 0.25, sss) * (0.45 + 0.55 * mid_fade);
	col = mix(col, refl_col, clamp(refl_amt, 0.0, 0.42));

	// --- Crisp thin painted white breaking foam lips & irregular organic lace ---
	float foam_patch = vnoise(p * 0.032 + vec2(-t * 0.08, t * 0.06));
	float lace_a = vnoise(wp * vec2(0.22, 0.34) + vec2(t * 0.28, -t * 0.45));
	float lace_b = vnoise(wp * vec2(0.65, 1.05) + vec2(-t * 0.42, t * 0.68));
	float lace_c = vnoise(wp * vec2(1.45, 2.10) + vec2(t * 0.60, t * 0.35));
	float lace = lace_a * 0.46 + lace_b * 0.34 + lace_c * 0.20;

	// Randomize foam patch placement so whitecaps never line up in a repeating grid.
	float foam_driver = (frag_crest * 0.78 + smoothstep(0.68, 0.98, wave_norm_h) * 0.44 + steepness * 0.26)
		* smoothstep(0.22, 0.78, foam_patch + 0.18);
	float f_thresh = 1.24 - foam_amount * 0.24;
	float foam_cap = smoothstep(f_thresh, f_thresh + 0.09, foam_driver + (lace - 0.50) * 0.38);
	float foam_web = smoothstep(f_thresh - 0.14, f_thresh - 0.03, foam_driver + lace_a * 0.18)
		* smoothstep(0.57, 0.78, lace_b * 0.62 + lace_c * 0.38) * 0.65;
	float foam = clamp(max(foam_cap, foam_web) * (0.28 + 0.72 * detail_fade), 0.0, 1.0);
	foam *= 1.0 - smoothstep(horizon_fade_start * 0.85, horizon_fade_end * 0.85, horizon_dist) * 0.78;

	vec3 f_col = mix(foam_shadow.rgb, foam_color.rgb, smoothstep(0.28, 0.76, foam + d_c * 0.28));
	float foam_sun = pow(sun_dot_view, 2.4) * (0.45 + 0.55 * max(dot(N, L), 0.0));
	f_col = mix(f_col, mix(sun_color.rgb, foam_color.rgb, 0.55), foam_sun * 0.42);
	col = mix(col, f_col, foam * 0.92);

	// --- Blazing molten-gold sun reflection path dancing across deep sapphire ripples ---
	vec2 sun_xz = normalize(L.xz);
	vec2 side_xz = vec2(-sun_xz.y, sun_xz.x);
	float sun_fwd = dot(p, sun_xz);
	float path_hw = mix(12.0, sun_path_width, smoothstep(0.0, 740.0, max(sun_fwd, 0.0)));
	float path_off = abs(dot(p, side_xz));
	float path_mask = (1.0 - smoothstep(0.0, path_hw, path_off)) * smoothstep(0.0, 70.0, sun_fwd);

	float spec_dot = max(dot(R_norm, L), 0.0);
	float ripple_break = vnoise(p * vec2(0.62, 1.35) + vec2(t * 0.85, -t * 1.10));
	float micro_spark = vnoise(p * vec2(1.85, 2.95) + vec2(-t * 0.95, t * 1.35));

	float gold_ribbon = smoothstep(0.75, 0.95, spec_dot + (ripple_break - 0.5) * 0.16) * path_mask;
	float wide_amber = pow(spec_dot, 22.0) * path_mask * (0.45 + 0.55 * d_c);
	float glint = smoothstep(0.945, 0.988, spec_dot + (micro_spark - 0.5) * 0.10) * (0.25 + 0.75 * path_mask);
	float horizon_pool = pow(sun_dot_view, 12.0) * smoothstep(0.18, 0.92, horizon_fade) * 0.65;

	vec3 sun_refl = sun_color.rgb * (gold_ribbon * 1.15 + wide_amber * 0.82 + horizon_pool) * sun_intensity;
	sun_refl += sun_core_color.rgb * glint * 1.05 * sun_intensity * (0.45 + 0.55 * mid_fade);
	col = mix(col, min(col + sun_refl, vec3(1.26, 0.94, 0.46)), clamp(0.94 - foam * 0.38, 0.0, 1.0));

	// --- Seamless sunset horizon fade (deep magenta-blue away from sun, blazing orange-gold toward sun) ---
	vec3 h_blend_col = mix(sky_rose_color.rgb * 0.78, horizon_color.rgb, 0.40 + 0.60 * pow(sun_dot_view, 1.3));
	h_blend_col = mix(h_blend_col, sun_color.rgb, pow(sun_dot_view, 6.0) * 0.62);
	col = mix(col, h_blend_col, horizon_fade * 0.94);

	ALBEDO = col * brightness;
}
