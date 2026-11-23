shader_type spatial;
render_mode blend_add, depth_draw_never, cull_disabled, unshaded, shadows_disabled;

uniform vec4 gold_core_color : source_color = vec4(2.15, 1.35, 0.35, 1.0);
uniform vec4 flame_orange_color : source_color = vec4(1.85, 0.45, 0.08, 1.0);
uniform vec4 crimson_color : source_color = vec4(1.15, 0.08, 0.04, 0.9);
uniform float pulse_t : hint_range(0.0, 1.0) = 0.0;
uniform float burst_t : hint_range(0.0, 1.0) = 0.0;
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
	float rot = ang + TIME * 0.85;

	// Fiery barbarian ground rune ring + radiating war-spikes
	float outer_ring = exp(-abs(r - 0.82) / 0.022);
	float inner_ring = exp(-abs(r - 0.62) / 0.016) * 0.72;
	float band = smoothstep(0.64, 0.68, r) * smoothstep(0.80, 0.76, r);
	float u_a = (rot + 3.14159265) / 6.2831853 * 20.0;
	float glyphs = band * step(0.22, fract(u_a)) * step(fract(u_a), 0.78) * step(0.35, hash11(floor(u_a) * 11.7));

	// Periodic expanding combat pulse ring (Stage 3 sustained rhythm!)
	float pr = mix(0.20, 0.95, pulse_t);
	float pulse_ring = exp(-abs(r - pr) / 0.032) * (1.0 - pulse_t) * 0.95;

	// Stage 2 explosive radial pressure wave rays
	float rays = pow(abs(sin(ang * 14.0 + TIME * 2.5)), 6.0) * smoothstep(0.15, 0.85, r) * smoothstep(1.0, 0.65, r) * burst_t;
	float center_heat = exp(-r * 3.0) * (0.35 + 0.55 * burst_t);

	vec3 col = crimson_color.rgb * (center_heat + outer_ring * 0.6 + rays * 0.8);
	col += flame_orange_color.rgb * (outer_ring * 0.95 + glyphs * 0.95 + pulse_ring + rays * 1.15);
	col += gold_core_color.rgb * (outer_ring * outer_ring * 0.85 + inner_ring * 0.65 + pulse_ring * 0.6);
	col *= opacity;

	float alpha = clamp((outer_ring + inner_ring * 0.65 + glyphs * 0.8 + pulse_ring + rays * 0.7 + center_heat) * opacity, 0.0, 0.95);
	if (alpha < 0.008) {
		discard;
	}
	ALBEDO = col;
	ALPHA = alpha;
}
