shader_type spatial;
render_mode blend_mix, depth_draw_never, cull_disabled, unshaded, shadows_disabled;

uniform int aura_style = 0; // 0 = Endurance (Green/Gold), 1 = Unholy (Toxic Green/Black), 2 = Devotion (Gold/Blue)
uniform float activate_t : hint_range(0.0, 1.0) = 1.0;
uniform float opacity : hint_range(0.0, 1.0) = 1.0;
uniform float is_ally_marker : hint_range(0.0, 1.0) = 0.0;

vec2 hash22(vec2 p) {
	p = vec2(dot(p, vec2(127.1, 311.7)), dot(p, vec2(269.5, 183.3)));
	return fract(sin(p) * 43758.5453);
}

// True Euclidean Voronoi cell-edge distance (ZERO square grid artifacts!)
float voronoi_edge(vec2 x) {
	vec2 n = floor(x);
	vec2 f = fract(x);
	float d1 = 8.0;
	float d2 = 8.0;
	for (int j = -1; j <= 1; j++) {
		for (int i = -1; i <= 1; i++) {
			vec2 g = vec2(float(i), float(j));
			vec2 o = hash22(n + g);
			vec2 r = g + (0.15 + 0.70 * o) - f;
			float d = dot(r, r);
			if (d < d1) {
				d2 = d1;
				d1 = d;
			} else if (d < d2) {
				d2 = d;
			}
		}
	}
	return sqrt(d2) - sqrt(d1);
}

float noise2d(vec2 p) {
	vec2 i = floor(p);
	vec2 f = fract(p);
	vec2 u = f * f * (3.0 - 2.0 * f);
	float a = hash22(i).x;
	float b = hash22(i + vec2(1.0, 0.0)).x;
	float c = hash22(i + vec2(0.0, 1.0)).x;
	float d = hash22(i + vec2(1.0, 1.0)).x;
	return mix(mix(a, b, u.x), mix(c, d, u.x), u.y);
}

void fragment() {
	vec2 p = UV * 2.0 - 1.0;
	float r = length(p);
	if (r > 1.0) {
		discard;
	}
	float ang = atan(p.y, p.x);

	float act_r = mix(0.14, 0.95, pow(activate_t, 0.6));
	float act_wave = exp(-abs(r - act_r) / 0.042) * (1.0 - activate_t) * 1.35;

	vec3 col = vec3(0.0);
	float alpha = 0.0;

	if (aura_style == 0) {
		// 1. ENDURANCE AURA: Flowing green-gold swirling wind streams + crisp clockwise (>>) sprint chevrons (1.0s brisk beat)
		float beat = 0.84 + 0.16 * sin(TIME * 6.2831853);
		float rot = ang - TIME * 2.15;

		// Soft translucent glowing emerald wind cushion + sweeping spiral gusts
		float wind_a = sin(rot * 2.0 - r * 7.5) * 0.5 + 0.5;
		float wind_b = sin(rot * 3.0 - r * 11.0 + 1.2) * 0.5 + 0.5;
		float gusts = (pow(wind_a, 3.2) * 0.72 + pow(wind_b, 4.5) * 0.62) * smoothstep(0.28, 0.72, r) * smoothstep(0.98, 0.78, r);
		float outer_stream = exp(-abs(r - (0.86 + sin(rot * 2.0) * 0.025)) / 0.028);
		float inner_stream = exp(-abs(r - 0.62) / 0.018) * 0.70;

		// Crisp luminous clockwise double-chevron (>>) speed arrows in band r = 0.65..0.85
		float u_a = fract((rot + 3.14159265) / 6.2831853 * 6.0);
		float v_r = (r - 0.64) / 0.20;
		float in_band = smoothstep(0.0, 0.12, v_r) * smoothstep(1.0, 0.88, v_r);
		float chev_x = abs(v_r - 0.5) * 0.34;
		float chev1 = exp(-abs(u_a - (0.34 - chev_x)) / 0.024) * in_band;
		float chev2 = exp(-abs(u_a - (0.50 - chev_x)) / 0.024) * in_band;
		float arrows = (chev1 + chev2) * 1.15;

		vec3 emerald = vec3(0.20, 1.38, 0.42);
		vec3 lime_gold = vec3(1.15, 1.55, 0.36);
		vec3 bright_gold = vec3(1.85, 1.65, 0.55);

		col = emerald * (outer_stream * 0.88 + gusts * 0.95 + act_wave);
		col += lime_gold * (inner_stream * 0.78 + gusts * 0.55 + arrows * 0.85);
		col += bright_gold * (arrows * 0.85 + outer_stream * outer_stream * 0.45 + act_wave * 0.5);
		col *= beat;
		alpha = clamp((outer_stream * 0.85 + inner_stream * 0.6 + gusts * 0.68 + arrows * 0.92 + act_wave) * opacity, 0.0, 0.92);
	} else if (aura_style == 1) {
		// 2. UNHOLY AURA: Dark corrupted scorched earth + branching Voronoi toxic-green fissures + creeping miasma (2.0s heavy beat)
		float beat = 0.78 + 0.22 * sin(TIME * 3.14159265);
		float rot = ang + TIME * 0.28;
		vec2 rp = vec2(cos(rot), sin(rot)) * r;

		// Organic domain-warped Voronoi corruption cracks radiating across darkened soil
		vec2 warp = vec2(noise2d(rp * 7.5), noise2d(rp * 7.5 + vec2(4.7, 2.3))) - 0.5;
		float v_edge = voronoi_edge(rp * 4.4 + warp * 0.65 + vec2(0.0, TIME * 0.08));
		float cracks = exp(-v_edge / 0.055) * smoothstep(0.95, 0.18, r);
		float n_mist = noise2d(rp * 5.2 + vec2(TIME * 0.35, -TIME * 0.28));
		float dark_soil = smoothstep(0.96, 0.42, r) * (0.58 + 0.25 * n_mist);

		// Wavy creeping toxic miasma perimeter
		float rim_wobble = (n_mist - 0.5) * 0.095 + sin(rot * 5.0) * 0.025;
		float miasma_rim = exp(-abs(r - (0.83 + rim_wobble)) / 0.042);
		float miasma_glow = exp(-abs(r - (0.83 + rim_wobble)) / 0.11) * 0.55;

		vec3 scorched = vec3(0.02, 0.06, 0.025);
		vec3 toxic_green = vec3(0.18, 1.38, 0.18);
		vec3 acid_core = vec3(0.68, 1.85, 0.26);

		float glow_mask = clamp(cracks * 1.1 + miasma_rim * 1.05 + miasma_glow * 0.55 + act_wave, 0.0, 1.5);
		vec3 glow_col = toxic_green * (miasma_rim * 0.95 + miasma_glow * 0.72 + cracks * 1.05 + act_wave);
		glow_col += acid_core * (cracks * cracks * 0.85 + miasma_rim * miasma_rim * 0.55);
		glow_col *= beat;

		// Dark scorched corruption base with bright glowing acid cracks carved into it!
		col = mix(scorched, glow_col, clamp(glow_mask * 0.88, 0.0, 1.0));
		alpha = clamp((dark_soil * 0.78 + miasma_rim * 0.85 + cracks * 0.85 + miasma_glow * 0.45 + act_wave) * smoothstep(1.0, 0.88, r) * opacity, 0.0, 0.94);
	} else {
		// 3. DEVOTION AURA: Clean, regal Sacred Gold + Royal Blue double luminous ring (ZERO harsh zebra stripes! 2.5s serene beat)
		float beat = 0.86 + 0.14 * sin(TIME * 2.51327);
		float rot = ang + TIME * 0.32;

		float outer_gold = exp(-abs(r - 0.87) / 0.020);
		float outer_halo = exp(-abs(r - 0.87) / 0.075) * 0.45;
		float inner_gold = exp(-abs(r - 0.62) / 0.014) * 0.82;
		float blue_band = smoothstep(0.60, 0.70, r) * smoothstep(0.89, 0.76, r) * 0.55;
		float inner_blue = smoothstep(0.64, 0.10, r) * 0.16;

		// Delicate sacred gold filigree arcs & 4 luminous cardinal cross anchors
		float filigree = pow(0.5 + 0.5 * cos(rot * 8.0), 8.0) * smoothstep(0.64, 0.72, r) * smoothstep(0.84, 0.76, r) * 0.55;
		float cross_anchors = pow(abs(cos(rot * 2.0)), 28.0) * exp(-abs(r - 0.87) / 0.08) * 0.95;

		vec3 royal_blue = vec3(0.20, 0.68, 1.75);
		vec3 warm_gold = vec3(1.65, 1.24, 0.34);
		vec3 pale_gold = vec3(2.05, 1.78, 0.88);

		col = royal_blue * (blue_band * 0.95 + inner_blue + outer_halo * 0.55 + act_wave * 0.55);
		col += warm_gold * (outer_gold * 1.15 + outer_halo * 0.65 + inner_gold * 0.9 + filigree * 0.85 + act_wave);
		col += pale_gold * (outer_gold * outer_gold * 0.55 + cross_anchors * 0.9);
		col *= beat;
		alpha = clamp((outer_gold * 0.92 + outer_halo * 0.52 + inner_gold * 0.78 + blue_band * 0.52 + inner_blue + filigree * 0.55 + cross_anchors * 0.7 + act_wave) * opacity, 0.0, 0.93);
	}

	if (is_ally_marker > 0.5) {
		col *= 0.84;
		alpha *= 0.86;
	}
	if (alpha < 0.008) {
		discard;
	}
	ALBEDO = col;
	ALPHA = alpha;
}
