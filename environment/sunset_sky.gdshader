shader_type sky;

uniform vec3 top_color : source_color = vec3(0.2, 0.29, 0.6);
uniform vec3 mid_color : source_color = vec3(0.75, 0.3, 0.4);
uniform vec3 horizon_color : source_color = vec3(1.0, 0.5, 0.1);
uniform vec3 below_color : source_color = vec3(0.1, 0.22, 0.45);
uniform vec3 sun_color : source_color = vec3(1.0, 0.95, 0.35);
uniform float sun_size : hint_range(0.005, 0.2) = 0.045;
uniform float glow_amount : hint_range(0.0, 1.0) = 0.6;
uniform float glow_spread : hint_range(1.0, 32.0) = 6.0;

void sky() {
	float h = EYEDIR.y;
	float t = clamp(h, 0.0, 1.0);

	// vertical gradient: horizon -> mid -> top
	vec3 col = mix(horizon_color, mid_color, smoothstep(0.0, 0.3, t));
	col = mix(col, top_color, smoothstep(0.2, 0.8, t));

	// below the horizon (mostly hidden by the ocean plane)
	col = mix(col, below_color, 1.0 - smoothstep(-0.15, 0.0, h));

	// glow around the sun, strongest near the horizon
	float sd = dot(EYEDIR, LIGHT0_DIRECTION);
	float glow = pow(max(sd, 0.0), glow_spread) * glow_amount;
	col = mix(col, sun_color, glow * (1.0 - smoothstep(0.0, 0.5, t)));

	// sun disc, cut off by the horizon
	float ang = acos(clamp(sd, -1.0, 1.0));
	float disc = 1.0 - smoothstep(sun_size, sun_size + 0.006, ang);
	disc *= smoothstep(-0.003, 0.003, h);
	col = mix(col, sun_color, disc);

	COLOR = col;
}
