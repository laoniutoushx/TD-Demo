shader_type spatial;
render_mode blend_add, depth_draw_never, cull_disabled, unshaded, shadows_disabled;

uniform vec4 silver_core : source_color = vec4(1.75, 2.05, 2.65, 1.0);
uniform vec4 moon_blue : source_color = vec4(0.32, 0.78, 2.25, 1.0);
uniform vec4 lavender_violet : source_color = vec4(0.68, 0.36, 2.15, 0.9);
uniform float mode : hint_range(0.0, 2.0) = 0.0; // 0 = Caster Moon Circle, 1 = Target Area Ring, 2 = Impact Shockwave + Scar
uniform float progress : hint_range(0.0, 1.0) = 0.5;
uniform float opacity : hint_range(0.0, 1.0) = 1.0;

void fragment() {
	vec2 p = UV * 2.0 - 1.0;
	float r = length(p);
	if (r > 1.0) {
		discard;
	}
	float ang = atan(p.y, p.x);

	if (mode < 0.5) {
		// Caster Crescent Moon + Star-Orbit Magic Circle
		float rot = ang + TIME * 0.65;
		float outer_r = exp(-abs(r - 0.86) / 0.018);
		float inner_r = exp(-abs(r - 0.58) / 0.016);
		// Crescent moon SDF near center
		float d_moon_a = length(p - vec2(0.0, 0.0)) - 0.38;
		float d_moon_b = length(p - vec2(0.14, 0.08)) - 0.34;
		float crescent = smoothstep(0.03, -0.02, max(d_moon_a, -d_moon_b));
		// 8 orbiting star pips around ring
		float star_ang = abs(sin(rot * 4.0));
		float star_pips = pow(star_ang, 18.0) * exp(-abs(r - 0.72) / 0.055);
		float glow = exp(-r * 2.8) * 0.35;

		vec3 col = lavender_violet.rgb * (outer_r * 0.6 + glow);
		col += moon_blue.rgb * (inner_r * 0.9 + star_pips * 0.9 + outer_r * 0.5);
		col += silver_core.rgb * (crescent * 0.95 + outer_r * outer_r * 0.8 + star_pips * 0.65);
		float a = clamp((outer_r + inner_r + crescent + star_pips + glow) * opacity, 0.0, 0.95);
		if (a < 0.008) { discard; }
		ALBEDO = col * opacity;
		ALPHA = a;
	} else if (mode < 1.5) {
		// Stage 2 Target Zone Soft Moon-Blue Ring + Cardinal Star Ticks + Central Lock Star
		float rot = ang - TIME * 0.45;
		float outer_r = exp(-abs(r - 0.90) / 0.016);
		float dashed = step(0.35, fract((rot + 3.14159265) / 6.2831853 * 24.0)) * exp(-abs(r - 0.82) / 0.012) * 0.65;
		float cardinal_stars = pow(abs(cos(rot * 2.0)), 24.0) * exp(-abs(r - 0.90) / 0.065);
		// 4-point central target lock star
		float cross_star = (exp(-abs(p.x) * 28.0) * exp(-abs(p.y) * 5.5) + exp(-abs(p.y) * 28.0) * exp(-abs(p.x) * 5.5)) * 0.85;
		float soft_fill = smoothstep(0.92, 0.1, r) * 0.10;

		vec3 col = lavender_violet.rgb * (soft_fill + outer_r * 0.5);
		col += moon_blue.rgb * (outer_r * 0.9 + dashed + cardinal_stars * 0.8);
		col += silver_core.rgb * (cross_star + cardinal_stars * 0.7);
		float a = clamp((outer_r + dashed + cardinal_stars + cross_star + soft_fill) * opacity, 0.0, 0.92);
		if (a < 0.008) { discard; }
		ALBEDO = col * opacity;
		ALPHA = a;
	} else {
		// Stage 3-4 Starfall Impact Shockwave + Fading Celestial Star Scar
		float ring_r = mix(0.10, 0.94, pow(progress, 0.55));
		float ring = exp(-abs(r - ring_r) / 0.042) * (1.0 - progress * 0.85);
		float sub_ring = exp(-abs(r - ring_r * 0.68) / 0.028) * (1.0 - progress) * 0.65;
		float star_rays = pow(abs(cos(ang * 4.0)), 14.0) * exp(-r * 2.4) * (1.0 - progress * 0.6);
		float center_glow = exp(-r * 3.4) * (1.0 - progress * 0.75);

		vec3 col = lavender_violet.rgb * (ring * 0.85 + sub_ring + center_glow * 0.7);
		col += moon_blue.rgb * (ring * 0.8 + star_rays * 0.95);
		col += silver_core.rgb * (ring * ring * 0.9 + star_rays * 0.85 + center_glow * 0.9);
		float a = clamp((ring + sub_ring * 0.7 + star_rays * 0.8 + center_glow * 0.8) * smoothstep(1.0, 0.88, r) * opacity, 0.0, 0.95);
		if (a < 0.008) { discard; }
		ALBEDO = col * opacity;
		ALPHA = a;
	}
}
