shader_type spatial;
render_mode blend_add, depth_draw_never, cull_disabled, unshaded, shadows_disabled;

uniform vec4 edge_white : source_color = vec4(1.42, 1.82, 2.55, 1.0);
uniform vec4 cyan_mid : source_color = vec4(0.24, 0.88, 2.25, 1.0);
uniform vec4 violet_tail : source_color = vec4(0.58, 0.22, 2.15, 0.92);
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

void fragment() {
	// UV.x = across crescent width (0..1, 0.5 center), UV.y = 0 at leading sharp edge -> 1 at trailing tail
	float edge_core = exp(-UV.y * 8.5);
	float mid_band = exp(-UV.y * 2.6);
	float side_fade = smoothstep(0.0, 0.14, UV.x) * smoothstep(1.0, 0.86, UV.x);
	float tail_fade = smoothstep(1.0, 0.55, UV.y);

	// High-speed wind/energy flow lines streaming back from the crescent edge
	float n = noise2d(vec2(UV.x * 14.0, UV.y * 5.0 - TIME * 11.0));
	float streaks = pow(n, 1.8) * mid_band;

	vec3 col = violet_tail.rgb * (mid_band * 0.72 + streaks * 1.05);
	col += cyan_mid.rgb * (edge_core * 0.9 + streaks * 0.65);
	col += edge_white.rgb * (edge_core * edge_core * 1.15);
	col *= side_fade * tail_fade * opacity;

	float alpha = clamp((edge_core + mid_band * 0.62 + streaks * 0.55) * side_fade * tail_fade * opacity, 0.0, 0.95);
	if (alpha < 0.008) {
		discard;
	}
	ALBEDO = col;
	ALPHA = alpha;
}
