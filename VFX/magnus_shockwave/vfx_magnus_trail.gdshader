shader_type spatial;
render_mode blend_mix, depth_draw_never, cull_disabled, unshaded, shadows_disabled;

uniform vec4 core_color : source_color = vec4(1.38, 1.88, 2.45, 1.0);
uniform vec4 blue_color : source_color = vec4(0.24, 0.78, 2.15, 1.0);
uniform vec4 violet_color : source_color = vec4(0.66, 0.22, 2.25, 1.0);
uniform float head_z : hint_range(0.0, 1.05) = 0.0;
uniform float fade_out : hint_range(0.0, 1.0) = 0.0;
uniform float opacity : hint_range(0.0, 1.0) = 1.0;
uniform float trail_aspect : hint_range(1.0, 8.0) = 3.8; // world length / width for isotropic Voronoi cells!

vec2 hash22(vec2 p) {
	p = vec2(dot(p, vec2(127.1, 311.7)), dot(p, vec2(269.5, 183.3)));
	return fract(sin(p) * 43758.5453);
}

// True isotropic Euclidean Voronoi cell-edge cracks (ZERO square grid artifacts!)
float voronoi_edge(vec2 x) {
	vec2 n = floor(x);
	vec2 f = fract(x);
	float d1 = 8.0;
	float d2 = 8.0;
	for (int j = -1; j <= 1; j++) {
		for (int i = -1; i <= 1; i++) {
			vec2 g = vec2(float(i), float(j));
			vec2 o = hash22(n + g);
			vec2 r = g + (0.14 + 0.72 * o) - f;
			float d = dot(r, r);
			if (d < d1) {
				d2 = d1;
				d1 = d;
			} else if (d < d2) {
				d2 = d;
			}
		}
	}
	return sqrt(d2) - sqrt(d1);
}

float noise2d(vec2 p) {
	vec2 i = floor(p);
	vec2 f = fract(p);
	vec2 u = f * f * (3.0 - 2.0 * f);
	return mix(
		mix(hash22(i).x, hash22(i + vec2(1.0, 0.0)).x, u.x),
		mix(hash22(i + vec2(0.0, 1.0)).x, hash22(i + vec2(1.0, 1.0)).x, u.x),
		u.y
	);
}

void fragment() {
	if (UV.y > head_z) {
		discard;
	}
	float cross_d = abs(UV.x - 0.5) * 2.0;
	// Organic ragged corridor edge
	vec2 wp = vec2((UV.x - 0.5) * 2.6, UV.y * 2.6 * trail_aspect);
	float edge_jitter = (noise2d(wp * 1.4) - 0.5) * 0.22;
	float width_mask = smoothstep(1.0, 0.22, cross_d + edge_jitter);
	float start_fade = smoothstep(0.0, 0.05, UV.y);
	float head_boost = exp(-max(0.0, head_z - UV.y) * 8.5);

	// Razor-sharp domain-warped shattered stone Voronoi cracks glowing blue-violet!
	vec2 crack_warp = vec2(noise2d(wp * 2.8), noise2d(wp * 2.8 + vec2(5.7, 2.1))) - 0.5;
	vec2 cwp = wp * 1.35 + crack_warp * 0.78;
	float v_major = voronoi_edge(cwp);
	float v_minor = voronoi_edge(cwp * 2.15 + vec2(4.1, 1.7));
	float cracks = exp(-v_major / 0.048) + exp(-v_minor / 0.040) * 0.48;

	// High-speed kinetic energy streaks streaming toward the wavefront
	float streaks = pow(noise2d(vec2(UV.x * 16.0, UV.y * 12.0 - TIME * 11.0)), 3.2) * (1.0 - fade_out) * exp(-cross_d * 1.8);
	float scorch_bed = smoothstep(0.95, 0.12, cross_d) * 0.62 * (1.0 - fade_out * 0.7);
	float center_energy = exp(-cross_d * 2.8) * (0.22 + 0.65 * head_boost) * (1.0 - fade_out * 0.85);

	vec3 dark_scar = vec3(0.04, 0.03, 0.09);
	vec3 glow_col = violet_color.rgb * (cracks * 1.05 + center_energy * 0.65 + streaks * 0.72);
	glow_col += blue_color.rgb * (cracks * 0.68 + streaks * 0.95 + center_energy * 0.78);
	glow_col += core_color.rgb * (cracks * (0.35 + 0.75 * head_boost) + center_energy * head_boost * 0.85);

	float em = clamp(cracks * 0.85 + streaks * 0.75 + center_energy, 0.0, 1.0);
	vec3 col = mix(dark_scar, glow_col, em);
	float alpha = clamp((scorch_bed + cracks * 0.88 + streaks * 0.55 + center_energy * 0.65) * width_mask * start_fade * opacity * (1.0 - fade_out * 0.92), 0.0, 0.94);
	if (alpha < 0.008) {
		discard;
	}
	ALBEDO = col;
	ALPHA = alpha;
}
