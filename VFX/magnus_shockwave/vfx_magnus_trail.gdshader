shader_type spatial;
render_mode blend_add, depth_draw_never, cull_disabled, unshaded, shadows_disabled;

uniform vec4 core_color : source_color = vec4(1.45, 2.05, 2.85, 1.0);
uniform vec4 blue_color : source_color = vec4(0.28, 0.78, 2.35, 1.0);
uniform vec4 violet_color : source_color = vec4(0.62, 0.22, 2.25, 0.9);
uniform float head_z : hint_range(0.0, 1.05) = 0.0;
uniform float fade_out : hint_range(0.0, 1.0) = 0.0;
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
		p *= 2.1;
		a *= 0.5;
	}
	return v;
}

void fragment() {
	// UV.y = 0 at caster origin -> 1 at max range; UV.x = 0..1 across corridor width
	if (UV.y > head_z) {
		discard;
	}
	float cross_d = abs(UV.x - 0.5) * 2.0;
	float width_mask = smoothstep(1.0, 0.18, cross_d);
	float start_fade = smoothstep(0.0, 0.06, UV.y);
	float head_boost = exp(-max(0.0, head_z - UV.y) * 9.0);

	// Glowing violet-blue cracked energy scar carved along the ground behind the shockwave
	float crack_n = abs(fbm(vec2(UV.x * 5.5, UV.y * 18.0)) * 2.0 - 1.0);
	float cracks = pow(max(0.0, 1.0 - crack_n), 5.2);
	float flow_lines = pow(noise2d(vec2(UV.x * 12.0, UV.y * 10.0 - TIME * 6.5)), 2.2) * (1.0 - fade_out);
	float center_beam = exp(-cross_d * 3.2) * (0.28 + 0.55 * head_boost) * (1.0 - fade_out * 0.8);

	vec3 col = violet_color.rgb * (cracks * 1.15 + center_beam * 0.65 + flow_lines * 0.55);
	col += blue_color.rgb * (flow_lines * 0.75 + center_beam * 0.85 + cracks * 0.55);
	col += core_color.rgb * (cracks * head_boost * 0.9 + center_beam * head_boost * 0.75);
	col *= width_mask * start_fade * opacity * (1.0 - fade_out);

	float alpha = clamp((cracks * 0.85 + flow_lines * 0.5 + center_beam) * width_mask * start_fade * opacity * (1.0 - fade_out), 0.0, 0.92);
	if (alpha < 0.008) {
		discard;
	}
	ALBEDO = col;
	ALPHA = alpha;
}
