shader_type spatial;
render_mode blend_add, depth_draw_never, cull_disabled, unshaded, shadows_disabled;

uniform int aura_style = 0; // 0 = Endurance (Green/Gold), 1 = Unholy (Toxic Green/Black), 2 = Devotion (Gold/Blue)
uniform float activate_t : hint_range(0.0, 1.0) = 1.0;
uniform float opacity : hint_range(0.0, 1.0) = 1.0;
uniform float is_ally_marker : hint_range(0.0, 1.0) = 0.0;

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
	vec2 p = UV * 2.0 - 1.0;
	float r = length(p);
	if (r > 1.0) {
		discard;
	}
	float ang = atan(p.y, p.x);

	// Activation burst shockwave ring expanding 0.0 -> 1.0 during first 0.55s
	float act_r = mix(0.12, 0.96, pow(activate_t, 0.6));
	float act_wave = exp(-abs(r - act_r) / 0.045) * (1.0 - activate_t) * 1.45;

	vec3 col = vec3(0.0);
	float alpha = 0.0;

	if (aura_style == 0) {
		// 1. ENDURANCE AURA: Green + Gold spinning wind vortex + clockwise double-chevron (>>) sprint arrows (1.0s beat)
		float beat = 0.78 + 0.22 * sin(TIME * 6.2831853); // 1.0s rhythm
		float rot = ang - TIME * 1.85;
		float outer_ring = exp(-abs(r - 0.84) / 0.024);
		float inner_ring = exp(-abs(r - 0.62) / 0.018) * 0.75;
		// Wind swirl streaks
		float swirl = pow(0.5 + 0.5 * sin(rot * 3.0 + r * 8.0), 3.0) * smoothstep(0.35, 0.85, r) * smoothstep(0.96, 0.80, r);
		// Clockwise double-chevron (>>) arrows around ring band r=0.65..0.82
		float u_a = fract((rot + 3.14159265) / 6.2831853 * 6.0);
		float v_r = (r - 0.64) / 0.19;
		float in_band = step(0.0, v_r) * step(v_r, 1.0);
		float chev_x = abs(v_r - 0.5) * 0.36;
		float chev1 = exp(-abs(u_a - (0.34 - chev_x)) / 0.028) * in_band;
		float chev2 = exp(-abs(u_a - (0.52 - chev_x)) / 0.028) * in_band;
		float arrows = (chev1 + chev2) * smoothstep(0.0, 0.15, v_r) * smoothstep(1.0, 0.85, v_r);

		vec3 green_c = vec3(0.24, 1.55, 0.42);
		vec3 gold_c = vec3(1.65, 1.45, 0.32);
		col = green_c * (outer_ring * 0.9 + swirl * 0.65 + act_wave);
		col += gold_c * (arrows * 1.25 + inner_ring * 0.75 + act_wave * 0.5);
		col *= beat;
		alpha = clamp((outer_ring + inner_ring * 0.7 + swirl * 0.55 + arrows + act_wave) * opacity, 0.0, 0.95);
	} else if (aura_style == 1) {
		// 2. UNHOLY AURA: Sickly green + eerie dark-green creeping corruption cracks & miasma (2.0s heavy beat)
		float beat = 0.72 + 0.28 * sin(TIME * 3.14159265); // 2.0s heavy slow rhythm
		float rot = ang + TIME * 0.45;
		vec2 dir = vec2(cos(rot), sin(rot));
		float n1 = noise2d(dir * 5.0 + vec2(r * 4.5 - TIME * 0.4, TIME * 0.25));
		float n2 = noise2d(p * 6.5 + vec2(TIME * 0.35, -TIME * 0.25));
		float cracks = pow(max(0.0, 1.0 - abs(n1 * 2.0 - 1.0)), 4.5) * smoothstep(0.95, 0.25, r);
		float miasma_ring = exp(-abs(r - (0.82 + (n1 - 0.5) * 0.09)) / 0.048);
		float inner_pool = smoothstep(0.88, 0.15, r) * (0.14 + 0.22 * n2);

		vec3 toxic_c = vec3(0.24, 1.65, 0.22);
		vec3 acid_c = vec3(0.75, 1.95, 0.28);
		vec3 dark_c = vec3(0.04, 0.35, 0.08);
		col = dark_c * inner_pool;
		col += toxic_c * (miasma_ring * 0.95 + cracks * 1.05 + act_wave);
		col += acid_c * (miasma_ring * miasma_ring * 0.65 + cracks * 0.45);
		col *= beat;
		alpha = clamp((miasma_ring + cracks * 0.8 + inner_pool + act_wave) * smoothstep(1.0, 0.88, r) * opacity, 0.0, 0.94);
	} else {
		// 3. DEVOTION AURA: Clean Sacred Gold + Royal Blue holy ring & protective runes (2.5s serene beat)
		float beat = 0.82 + 0.18 * sin(TIME * 2.51327); // 2.5s calm rhythm
		float rot = ang + TIME * 0.42;
		float outer_gold = exp(-abs(r - 0.85) / 0.020);
		float mid_blue = exp(-abs(r - 0.72) / 0.035) * 0.85;
		float inner_gold = exp(-abs(r - 0.56) / 0.015) * 0.85;
		// Sacred rune blocks between r=0.58 and r=0.82
		float band = smoothstep(0.58, 0.61, r) * smoothstep(0.83, 0.80, r);
		float seg = fract((rot + 3.14159265) / 6.2831853 * 16.0);
		float runes = band * step(0.22, seg) * step(seg, 0.78) * 0.55;
		// 4 sacred cross ticks at cardinal points
		float cross_rays = pow(abs(cos(rot * 2.0)), 22.0) * smoothstep(0.45, 0.88, r) * 0.75;

		vec3 gold_c = vec3(1.75, 1.32, 0.32);
		vec3 holy_blue = vec3(0.26, 0.78, 1.95);
		col = holy_blue * (mid_blue + runes * 0.65 + act_wave * 0.6);
		col += gold_c * (outer_gold * 1.15 + inner_gold + runes * 0.55 + cross_rays + act_wave);
		col *= beat;
		alpha = clamp((outer_gold + mid_blue * 0.75 + inner_gold + runes * 0.6 + cross_rays + act_wave) * opacity, 0.0, 0.95);
	}

	if (is_ally_marker > 0.5) {
		col *= 0.82;
	}
	if (alpha < 0.008) {
		discard;
	}
	ALBEDO = col;
	ALPHA = alpha;
}
