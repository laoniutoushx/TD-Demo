shader_type spatial;
render_mode blend_add, depth_draw_never, cull_disabled, unshaded, shadows_disabled;

uniform vec4 core_color : source_color = vec4(1.45, 2.15, 2.85, 1.0);
uniform vec4 ice_color : source_color = vec4(0.24, 0.88, 2.25, 1.0);
uniform vec4 deep_color : source_color = vec4(0.10, 0.35, 1.35, 0.85);
uniform float progress : hint_range(0.0, 1.0) = 0.5;
uniform float opacity : hint_range(0.0, 1.0) = 1.0;

float hash11(float p) {
	p = fract(p * 0.1031);
	p *= p + 33.33;
	p *= p + p;
	return fract(p);
}

void fragment() {
	vec2 p = UV * 2.0 - 1.0;
	float r = length(p);
	if (r > 1.0) {
		discard;
	}
	float ang = atan(p.y, p.x);
	float rot_a = ang + TIME * 1.1;
	float rot_b = ang - TIME * 1.5;

	// Concentric frost rune circle + 6-point snowflake symmetry
	float outer_ring = exp(-abs(r - 0.85) / 0.016);
	float inner_ring = exp(-abs(r - 0.62) / 0.014);
	float hex_spoke = pow(abs(cos(rot_b * 3.0)), 18.0) * smoothstep(0.06, 0.25, r) * smoothstep(0.84, 0.72, r);
	float snow_tips = pow(abs(cos(rot_b * 3.0)), 10.0) * exp(-abs(r - 0.50) / 0.045) * 0.7;

	// Frost rune glyphs along outer ring band
	float rune_band = smoothstep(0.64, 0.68, r) * smoothstep(0.83, 0.79, r);
	float u_ang = (rot_a + 3.14159265) / 6.2831853 * 24.0;
	float seg_i = floor(u_ang);
	float seg_f = fract(u_ang);
	float glyph = rune_band * step(0.18, seg_f) * step(seg_f, 0.82) * step(0.36, hash11(seg_i * 19.3 + floor(r * 22.0)));

	float center_frost = exp(-r * 3.2) * (0.35 + 0.55 * progress);

	vec3 col = deep_color.rgb * (center_frost + outer_ring * 0.4);
	col += ice_color.rgb * (glyph * 0.95 + inner_ring * 0.9 + hex_spoke * 0.85 + snow_tips);
	col += core_color.rgb * (outer_ring * 0.95 + hex_spoke * 0.45 + center_frost * 0.55);
	col *= opacity * (0.55 + 0.55 * progress);

	float alpha = clamp((outer_ring + inner_ring + glyph + hex_spoke + snow_tips + center_frost) * opacity, 0.0, 0.95);
	if (alpha < 0.008) {
		discard;
	}
	ALBEDO = col;
	ALPHA = alpha;
}
