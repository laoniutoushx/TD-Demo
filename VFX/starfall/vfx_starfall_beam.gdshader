shader_type spatial;
render_mode blend_add, depth_draw_never, cull_disabled, unshaded, shadows_disabled;

uniform vec4 core_color : source_color = vec4(2.15, 2.35, 2.95, 1.0);
uniform vec4 tail_blue : source_color = vec4(0.35, 0.85, 2.45, 1.0);
uniform vec4 tail_violet : source_color = vec4(0.75, 0.36, 2.35, 0.9);
uniform float opacity : hint_range(0.0, 1.0) = 1.0;

void fragment() {
	// UV.x across width (0..1, 0.5 center), UV.y along meteor/beam (0 = blazing head, 1 = fading tail)
	float cx = abs(UV.x - 0.5) * 2.0;
	float core = exp(-cx * cx * 16.0);
	float halo = exp(-cx * 3.2) * 0.65;
	float len_fade = pow(clamp(1.0 - UV.y, 0.0, 1.0), 1.35) * smoothstep(0.0, 0.06, UV.y);

	vec3 tail_tint = mix(tail_blue.rgb, tail_violet.rgb, UV.y);
	vec3 col = tail_tint * halo + core_color.rgb * (core * (1.25 - UV.y * 0.5));
	col *= len_fade * opacity;

	float alpha = clamp((core + halo * 0.7) * len_fade * opacity, 0.0, 0.95);
	if (alpha < 0.008) {
		discard;
	}
	ALBEDO = col;
	ALPHA = alpha;
}
