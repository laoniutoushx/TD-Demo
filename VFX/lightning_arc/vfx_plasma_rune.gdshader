shader_type spatial;
render_mode blend_add, depth_draw_never, cull_disabled, unshaded, shadows_disabled;

uniform vec4 core_color : source_color = vec4(1.35, 1.95, 2.75, 1.0);
uniform vec4 blue_color : source_color = vec4(0.24, 0.68, 2.05, 1.0);
uniform vec4 violet_color : source_color = vec4(0.58, 0.22, 1.85, 0.85);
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
	float rot_b = ang - TIME * 1.7;

	// Triple concentric precision arcane rings matching Stage 1 reference sheet
	float ring_outer = exp(-abs(r - 0.86) / 0.015);
	float ring_mid = exp(-abs(r - 0.68) / 0.013);
	float ring_inner = exp(-abs(r - 0.44) / 0.014);
	float center_disc = exp(-r * 3.4) * (0.45 + 0.55 * progress);

	// Crisp geometric rune band between r=0.70 and r=0.84
	float rune_band = smoothstep(0.69, 0.72, r) * smoothstep(0.85, 0.82, r);
	float u_ang = (rot_a + 3.14159265) / 6.2831853 * 28.0;
	float seg_idx = floor(u_ang);
	float seg_local = fract(u_ang);
	float glyph_cell = step(0.16, seg_local) * step(seg_local, 0.84);
	float glyph_shape = step(0.32, hash11(seg_idx * 17.3 + floor((r - 0.70) * 28.0)));
	float runes = rune_band * glyph_cell * glyph_shape * 1.05;

	// Inner geometric hex/octagon spokes
	float inner_band = smoothstep(0.45, 0.48, r) * smoothstep(0.67, 0.64, r);
	float u_in = (rot_b + 3.14159265) / 6.2831853 * 16.0;
	float spoke = pow(max(0.0, 1.0 - abs(fract(u_in) - 0.5) * 2.0), 8.0) * inner_band * 0.72;

	// Subtle outer radial air distortion ripple
	float air_r = mix(0.95, 0.88, fract(TIME * 2.2));
	float air_wave = exp(-abs(r - air_r) / 0.032) * 0.28 * progress;

	// Inward-converging electric streams along the ground
	float stream_rays = pow(abs(sin(ang * 6.0 + TIME * 2.4)), 14.0);
	float inward = smoothstep(0.08, 0.86, r) * (0.35 + 0.65 * fract(r * 2.5 + TIME * 3.6));
	float streams = stream_rays * inward * 0.75;

	vec3 col = violet_color.rgb * (ring_outer * 0.5 + air_wave * 0.9);
	col += blue_color.rgb * (runes + ring_mid * 0.9 + spoke + streams);
	col += core_color.rgb * (ring_outer * 0.95 + ring_inner * 0.85 + center_disc * 0.9);
	col *= opacity * (0.65 + 0.55 * progress);

	float alpha = clamp((ring_outer + ring_mid + ring_inner + runes + spoke + streams + center_disc + air_wave) * opacity, 0.0, 1.0);
	if (alpha < 0.008) {
		discard;
	}
	ALBEDO = col;
	ALPHA = alpha;
}
