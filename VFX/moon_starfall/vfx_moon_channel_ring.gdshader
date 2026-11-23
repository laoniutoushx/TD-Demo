shader_type spatial;
render_mode blend_add, depth_draw_never, cull_disabled, unshaded, shadows_disabled;

uniform vec4 core_silver : source_color = vec4(1.45, 1.85, 2.25, 1.0);
uniform vec4 moon_blue : source_color = vec4(0.38, 1.05, 1.95, 1.0);
uniform vec4 star_violet : source_color = vec4(0.48, 0.30, 1.95, 0.85);
uniform float mode : hint_range(0.0, 1.0) = 0.0; // 0 = Outer range circle, 1 = Soft caster moonlight halo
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

	if (mode < 0.5) {
		// Subtle ethereal WC3-inspired Moon Priestess Starfall range boundary
		float main_ring = exp(-abs(r - 0.945) / 0.0065);
		float soft_glow = exp(-abs(r - 0.945) / 0.032) * 0.28;
		float inner_hair = exp(-abs(r - 0.91) / 0.0035) * 0.24;

		// Gentle orbiting moonlight highlights & starlight beads along the rim
		float orb1 = pow(0.5 + 0.5 * cos(ang * 2.0 - TIME * 0.85), 6.0) * main_ring * 0.65;
		float orb2 = pow(0.5 + 0.5 * cos(ang * 8.0 + TIME * 0.45), 16.0) * main_ring * 0.75;
		float rim_fade_in = smoothstep(0.68, 0.945, r) * smoothstep(1.0, 0.945, r) * 0.09;

		vec3 col = star_violet.rgb * (soft_glow * 0.42 + rim_fade_in * 0.55);
		col += moon_blue.rgb * (main_ring * 0.72 + soft_glow * 0.65 + inner_hair + rim_fade_in);
		col += core_silver.rgb * (main_ring * main_ring * 0.48 + orb1 * 0.65 + orb2 * 0.72);
		col *= opacity;

		float alpha = clamp((main_ring * 0.65 + soft_glow * 0.34 + inner_hair * 0.28 + rim_fade_in + orb1 * 0.35) * opacity, 0.0, 0.70);
		if (alpha < 0.005) {
			discard;
		}
		ALBEDO = col;
		ALPHA = alpha;
	} else {
		// Double concentric moonlight halo around the channeling caster (Card A reference)
		float halo = exp(-r * 2.4) * 0.36;
		float outer_ring = exp(-abs(r - 0.88) / 0.022) * 0.92;
		float outer_glow = exp(-abs(r - 0.88) / 0.075) * 0.42;
		float inner_ring = exp(-abs(r - 0.62) / 0.018) * 0.76;
		float twinkle = 0.85 + 0.15 * sin(TIME * 4.5 + ang * 4.0);
		float stars = pow(0.5 + 0.5 * cos(ang * 8.0 - TIME * 1.4), 12.0) * outer_ring * 0.95;

		vec3 col = star_violet.rgb * (halo * 0.65 + outer_glow * 0.65 + inner_ring * 0.45);
		col += moon_blue.rgb * (halo * 0.85 + outer_ring * 0.95 + outer_glow * 0.72 + inner_ring * 0.85);
		col += core_silver.rgb * (outer_ring * 0.55 + inner_ring * 0.38 + stars * 1.15);
		col *= twinkle * opacity;

		float alpha = clamp((halo + outer_ring * 0.82 + outer_glow * 0.45 + inner_ring * 0.62 + stars * 0.55) * opacity, 0.0, 0.90);
		if (alpha < 0.005) {
			discard;
		}
		ALBEDO = col;
		ALPHA = alpha;
	}
}
