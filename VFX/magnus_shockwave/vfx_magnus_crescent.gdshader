shader_type spatial;
render_mode blend_add, depth_draw_never, cull_disabled, unshaded, shadows_disabled;

uniform vec4 edge_white : source_color = vec4(1.08, 1.48, 2.15, 1.0);
uniform vec4 cyan_mid : source_color = vec4(0.20, 0.78, 2.05, 1.0);
uniform vec4 violet_tail : source_color = vec4(0.68, 0.20, 2.25, 0.92);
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
	// UV.x = across crescent width (0..1), UV.y = 0 at leading razor tusk arc -> 1 at trailing wind tail
	float edge_razor = exp(-UV.y * 13.5);
	float cyan_band = exp(-abs(UV.y - 0.14) / 0.12) * 0.95;
	float violet_body = exp(-UV.y * 2.2) * smoothstep(0.02, 0.22, UV.y);
	float side_fade = smoothstep(0.0, 0.10, UV.x) * smoothstep(1.0, 0.90, UV.x);
	float tail_fade = smoothstep(1.0, 0.52, UV.y);

	// Crisp aerodynamic wind/energy flow streamlines streaming backward from the crescent blade
	float n1 = noise2d(vec2(UV.x * 16.0, UV.y * 6.5 - TIME * 15.0));
	float n2 = noise2d(vec2(UV.x * 28.0 + 3.1, UV.y * 10.0 - TIME * 22.0));
	float streamlines = pow(n1 * 0.65 + n2 * 0.55, 2.6) * exp(-UV.y * 1.4) * 1.35;

	vec3 col = violet_tail.rgb * (violet_body * 0.92 + streamlines * 1.15);
	col += cyan_mid.rgb * (cyan_band * 0.95 + edge_razor * 0.72 + streamlines * 0.75);
	col += edge_white.rgb * (edge_razor * 1.05 + edge_razor * edge_razor * 0.45);
	col *= side_fade * tail_fade * opacity;

	float alpha = clamp((edge_razor * 0.96 + cyan_band * 0.65 + violet_body * 0.52 + streamlines * 0.65) * side_fade * tail_fade * opacity, 0.0, 0.94);
	if (alpha < 0.008) {
		discard;
	}
	ALBEDO = col;
	ALPHA = alpha;
}
