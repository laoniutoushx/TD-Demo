shader_type spatial;
render_mode blend_add, depth_draw_never, cull_disabled, unshaded, shadows_disabled;

uniform vec4 core_silver : source_color = vec4(1.50, 1.88, 2.30, 1.0);
uniform vec4 moon_blue : source_color = vec4(0.42, 1.12, 2.10, 1.0);
uniform vec4 star_violet : source_color = vec4(0.54, 0.34, 2.10, 0.90);
uniform float progress : hint_range(0.0, 1.0) = 0.0;
uniform float opacity : hint_range(0.0, 1.0) = 1.0;

void fragment() {
	vec2 p = UV * 2.0 - 1.0;
	float r = length(p);
	if (r > 1.0) {
		discard;
	}
	float ang = atan(p.y, p.x);

	// Crisp expanding moonlight shock halo ring (环形光晕)
	float ring_r = mix(0.16, 0.90, pow(progress, 0.58));
	float ring_w = mix(0.055, 0.022, progress);
	float d = abs(r - ring_r);
	float ring_core = exp(-d / ring_w);
	float ring_glow = exp(-d / (ring_w * 3.0)) * 0.58;
	float ripple2 = exp(-abs(r - ring_r * 0.68) / 0.024) * 0.42 * (1.0 - progress);
	float shimmer = 0.85 + 0.15 * sin(ang * 10.0 - progress * 8.0);

	// Brief radial ground sheen at center right at impact
	float sheen = exp(-r * 3.8) * pow(max(0.0, 1.0 - progress * 1.8), 1.6) * 0.72;

	float edge_fade = smoothstep(1.0, 0.90, r);
	vec3 col = star_violet.rgb * (ring_glow * 0.62 + ripple2 * 0.85);
	col += moon_blue.rgb * (ring_glow * 0.88 + ring_core * 0.85 + sheen * 0.75);
	col += core_silver.rgb * (ring_core * ring_core * 0.95 + sheen * 0.85);
	col *= shimmer * edge_fade * opacity;

	float alpha = clamp((ring_core * 0.92 + ring_glow * 0.55 + ripple2 * 0.42 + sheen * 0.65) * edge_fade * opacity, 0.0, 0.95);
	if (alpha < 0.008) {
		discard;
	}
	ALBEDO = col;
	ALPHA = alpha;
}
