shader_type spatial;
render_mode blend_add, depth_draw_never, cull_disabled, unshaded, shadows_disabled;

uniform vec4 core_color : source_color = vec4(1.7, 2.4, 3.5, 1.0);
uniform vec4 blue_color : source_color = vec4(0.22, 0.68, 2.15, 1.0);
uniform float progress : hint_range(0.0, 1.0) = 0.0;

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

void fragment() {
	vec2 p = UV * 2.0 - 1.0;
	float r = length(p);
	if (r > 1.0) {
		discard;
	}
	float ang = atan(p.y, p.x);

	// 1. Expanding crisp electric ground shock ring
	float ring_r = mix(0.12, 0.92, pow(progress, 0.52));
	float ring_w = mix(0.09, 0.022, progress);
	float wobble = (noise2d(vec2(cos(ang), sin(ang)) * 5.5 + vec2(progress * 4.0, 0.0)) - 0.5) * 0.07;
	float ring = exp(-abs(r - (ring_r + wobble)) / ring_w) * (1.0 - progress);

	// 2. Wet-ground shimmering electric current reflections (horizontal ripple bands matching ref tile!)
	float ripple_wave = pow(0.5 + 0.5 * sin(r * 24.0 - progress * 14.0 + noise2d(p * 6.0) * 3.0), 4.0);
	float ground_arcs = pow(max(0.0, 1.0 - abs(noise2d(vec2(cos(ang), sin(ang)) * 8.0 + vec2(r * 5.0, progress * 3.0)) * 2.0 - 1.0)), 5.5);
	float reflection = (ripple_wave * 0.35 + ground_arcs * 0.85) * smoothstep(0.95, 0.08, r) * pow(max(0.0, 1.0 - progress), 1.35);

	// 3. Instant bright center starburst flash
	float rays = pow(abs(sin(ang * 5.0 + 0.4)), 6.0) * 0.5 + 0.5;
	float flash = exp(-r * 4.2) * rays * pow(max(0.0, 1.0 - progress * 2.1), 2.0);

	vec3 col = blue_color.rgb * (ring * 1.45 + reflection * 1.35);
	col += core_color.rgb * (flash * 1.65 + ring * ring * 0.9);

	float alpha = clamp((ring + reflection * 0.8 + flash) * smoothstep(1.0, 0.86, r), 0.0, 1.0);
	if (alpha < 0.008) {
		discard;
	}
	ALBEDO = col;
	ALPHA = alpha;
}
