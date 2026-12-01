shader_type spatial;
render_mode blend_mix, depth_draw_never, cull_disabled, unshaded, shadows_disabled;

uniform vec4 snow_core_color : source_color = vec4(1.38, 1.82, 2.25, 1.0);
uniform vec4 ice_blue_color : source_color = vec4(0.22, 0.78, 1.75, 1.0);
uniform vec4 deep_frost_color : source_color = vec4(0.05, 0.20, 0.58, 0.90);
uniform float wave_progress : hint_range(0.0, 1.0) = 0.5;
uniform float frost_persist : hint_range(0.0, 1.0) = 0.0;
uniform float opacity : hint_range(0.0, 1.0) = 1.0;

vec2 hash22(vec2 p) {
	p = vec2(dot(p, vec2(127.1, 311.7)), dot(p, vec2(269.5, 183.3)));
	return fract(sin(p) * 43758.5453);
}

// True Euclidean Voronoi cell-edge distance for crisp shattered ice plates (ZERO grid artifacts!)
float voronoi_edge(vec2 x) {
	vec2 n = floor(x);
	vec2 f = fract(x);
	float d1 = 8.0;
	float d2 = 8.0;
	for (int j = -1; j <= 1; j++) {
		for (int i = -1; i <= 1; i++) {
			vec2 g = vec2(float(i), float(j));
			vec2 o = hash22(n + g);
			vec2 r = g + (0.12 + 0.76 * o) - f;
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
	vec2 p = UV * 2.0 - 1.0;
	float r = length(p);
	if (r > 1.0) {
		discard;
	}
	vec2 dir = p / max(r, 0.001);
	float ang = atan(p.y, p.x);

	// 1. Expanding jagged shattered-ice frost shockwave ring
	float ring_r = mix(0.14, 0.88, pow(wave_progress, 0.58));
	float jagged = (noise2d(dir * 7.5 + vec2(wave_progress * 1.4, 0.0)) - 0.5) * 0.095 + sin(ang * 12.0) * 0.022;
	float ring_dist = abs(r - (ring_r + jagged));
	float ring_core = exp(-ring_dist / 0.022) * (1.0 - frost_persist * 0.78);
	float ring_halo = exp(-ring_dist / 0.078) * 0.55 * (1.0 - frost_persist * 0.55);

	// 2. Domain-warped Voronoi shattered ice fissures (jagged organic ice fractures, zero straight honeycomb!)
	float inside = smoothstep(ring_r + jagged + 0.04, ring_r + jagged - 0.05, r);
	vec2 ice_warp = vec2(noise2d(p * 9.0), noise2d(p * 9.0 + vec2(5.2, 1.7))) - 0.5;
	vec2 wp = p * 5.2 + ice_warp * 0.82;
	float v1 = voronoi_edge(wp);
	float v2 = voronoi_edge(wp * 2.1 + vec2(3.7, -2.1));
	float cracks_major = exp(-v1 / 0.042) * inside;
	float cracks_fine = exp(-v2 / 0.036) * 0.55 * inside;
	float radial_fractures = pow(abs(sin(ang * 10.0 + noise2d(p * 4.0) * 2.2)), 14.0) * inside * smoothstep(0.05, 0.42, r) * 0.65;
	float frost_plates = inside * (0.28 + 0.24 * noise2d(p * 6.5)) * smoothstep(0.95, 0.10, r);

	// 3. Stage 2 detonation center burst (dims cleanly in Stage 3-4 so 3D central ice spikes pop!)
	float center_burst = exp(-r * 4.2) * pow(max(0.0, 1.0 - wave_progress * 1.35), 1.7) * (1.0 - frost_persist) * 0.85;

	float outer_fade = smoothstep(1.0, 0.90, r);
	vec3 ice_bed = deep_frost_color.rgb * (0.65 + 0.55 * noise2d(p * 8.0));
	vec3 bright_ice = ice_blue_color.rgb * (ring_halo * 0.85 + cracks_major * 0.95 + cracks_fine * 0.65 + radial_fractures * 0.72);
	bright_ice += snow_core_color.rgb * (ring_core * 0.98 + cracks_major * cracks_major * 0.82 + center_burst * 1.05);

	float energy_mix = clamp(ring_core + ring_halo * 0.65 + cracks_major * 0.9 + cracks_fine * 0.45 + radial_fractures * 0.5 + center_burst, 0.0, 1.0);
	vec3 col = mix(ice_bed, bright_ice, energy_mix);

	float alpha = clamp((frost_plates * 0.68 + ring_core * 0.92 + ring_halo * 0.52 + cracks_major * 0.88 + cracks_fine * 0.42 + radial_fractures * 0.45 + center_burst) * outer_fade * opacity, 0.0, 0.94);
	if (alpha < 0.008) {
		discard;
	}
	ALBEDO = col;
	ALPHA = alpha;
}
