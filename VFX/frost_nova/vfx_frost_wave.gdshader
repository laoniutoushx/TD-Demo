shader_type spatial;
render_mode blend_add, depth_draw_never, cull_disabled, unshaded, shadows_disabled;

uniform vec4 snow_core_color : source_color = vec4(1.05, 1.52, 2.02, 1.0);
uniform vec4 ice_blue_color : source_color = vec4(0.16, 0.58, 1.55, 1.0);
uniform vec4 deep_frost_color : source_color = vec4(0.05, 0.22, 0.92, 0.80);
uniform float wave_progress : hint_range(0.0, 1.0) = 0.5;
uniform float frost_persist : hint_range(0.0, 1.0) = 0.0;
uniform float opacity : hint_range(0.0, 1.0) = 1.0;

float hash21(vec2 p) {
	p = fract(p * vec2(127.1, 311.7));
	p += dot(p, p + 34.23);
	return fract(p.x * p.y);
}

float noise2d(vec2 p) {
	vec2 i = floor(p);
	vec2 f = fract(p);
	vec2 u = f * f * (3.0 - 2.0 * f);
	return mix(
		mix(hash21(i), hash21(i + vec2(1.0, 0.0)), u.x),
		mix(hash21(i + vec2(0.0, 1.0)), hash21(i + vec2(1.0, 1.0)), u.x),
		u.y
	);
}

float fbm(vec2 p) {
	float v = 0.0;
	float a = 0.5;
	for (int i = 0; i < 3; i++) {
		v += a * noise2d(p);
		p *= 2.12;
		a *= 0.5;
	}
	return v;
}

void fragment() {
	vec2 p = UV * 2.0 - 1.0;
	float r = length(p);
	if (r > 1.0) {
		discard;
	}
	vec2 dir = p / max(r, 0.001);
	float ang = atan(p.y, p.x);

	// 1. Expanding jagged circular frost shockwave ring
	float ring_r = mix(0.10, 0.88, pow(wave_progress, 0.62));
	float jagged = (fbm(dir * 9.0 + vec2(wave_progress * 1.5, 0.0)) - 0.5) * 0.085;
	float ring_dist = abs(r - (ring_r + jagged));
	float ring_core = exp(-ring_dist / 0.026) * (1.0 - frost_persist * 0.72);
	float ring_halo = exp(-ring_dist / 0.085) * 0.58 * (1.0 - frost_persist * 0.5);

	// 2. Radial crystalline frost needles & cracked ice sheet behind the shockwave
	float inside_mask = smoothstep(ring_r + 0.04, ring_r - 0.05, r);
	float radial_shards = pow(abs(sin(ang * 14.0 + fbm(dir * 5.0) * 3.0)), 6.0) * inside_mask * smoothstep(0.04, 0.35, r);
	float ice_cracks = pow(max(0.0, 1.0 - abs(fbm(dir * 8.0 + vec2(r * 6.5, 0.0)) * 2.0 - 1.0)), 5.8) * inside_mask;
	float frost_sheet = inside_mask * (0.05 + 0.14 * fbm(p * 6.5)) * smoothstep(0.95, 0.18, r);

	// 3. Center nova core burst (crisp flash at Stage 2 without washing out 3D ice spikes)
	float center_burst = exp(-r * 4.5) * pow(max(0.0, 1.0 - wave_progress * 1.35), 1.8) * (1.0 - frost_persist) * 0.72;

	float outer_fade = smoothstep(1.0, 0.90, r);
	vec3 col = deep_frost_color.rgb * (frost_sheet * 1.1 + ring_halo * 0.65);
	col += ice_blue_color.rgb * (ring_halo * 0.78 + radial_shards * 0.52 + ice_cracks * 0.78 + frost_sheet * 0.45);
	col += snow_core_color.rgb * (ring_core * 0.95 + center_burst * 0.95 + ice_cracks * 0.35);
	col *= outer_fade * opacity;

	float alpha = clamp((ring_core + ring_halo * 0.65 + radial_shards * 0.45 + ice_cracks * 0.6 + frost_sheet + center_burst) * outer_fade * opacity, 0.0, 0.95);
	if (alpha < 0.008) {
		discard;
	}
	ALBEDO = col;
	ALPHA = alpha;
}
