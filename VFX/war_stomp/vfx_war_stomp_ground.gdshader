shader_type spatial;
render_mode blend_mix, depth_draw_never, cull_disabled, unshaded, shadows_disabled;

uniform vec4 gold_core : source_color = vec4(1.85, 1.35, 0.42, 1.0);
uniform vec4 amber_mid : source_color = vec4(1.55, 0.65, 0.12, 1.0);
uniform vec4 earth_ember : source_color = vec4(0.75, 0.24, 0.05, 1.0);
uniform float stage_mode : hint_range(0.0, 2.0) = 1.0; // 0 = Charge swirl, 1 = Stomp shockwave + Voronoi molten cracks
uniform float wave_progress : hint_range(0.0, 1.0) = 0.0;
uniform float crack_cool : hint_range(0.0, 1.0) = 0.0;
uniform float opacity : hint_range(0.0, 1.0) = 1.0;

vec2 hash22(vec2 p) {
	p = vec2(dot(p, vec2(127.1, 311.7)), dot(p, vec2(269.5, 183.3)));
	return fract(sin(p) * 43758.5453);
}

// True Euclidean Voronoi cell-edge distance for photoreal shattered earth fissures (ZERO square blocks!)
float voronoi_edge(vec2 x) {
	vec2 n = floor(x);
	vec2 f = fract(x);
	float d1 = 8.0;
	float d2 = 8.0;
	for (int j = -1; j <= 1; j++) {
		for (int i = -1; i <= 1; i++) {
			vec2 g = vec2(float(i), float(j));
			vec2 o = hash22(n + g);
			vec2 r = g + (0.12 + 0.76 * o) - f;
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
	return mix(
		mix(hash22(i).x, hash22(i + vec2(1.0, 0.0)).x, u.x),
		mix(hash22(i + vec2(0.0, 1.0)).x, hash22(i + vec2(1.0, 1.0)).x, u.x),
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

	if (stage_mode < 0.5) {
		// Stage 1: Inward gathering warm golden-amber earth charge swirl beneath hooves
		float swirl = pow(0.5 + 0.5 * sin(ang * 5.0 + r * 11.0 + TIME * 7.0), 3.2);
		float ring = exp(-abs(r - mix(0.88, 0.24, wave_progress)) / 0.055) * 0.90;
		float center = exp(-r * 3.8) * (0.45 + 0.55 * wave_progress);
		vec3 col = amber_mid.rgb * (swirl * smoothstep(0.95, 0.15, r) * 0.8 + ring);
		col += gold_core.rgb * (center * 0.95 + ring * 0.55);
		float a = clamp((swirl * 0.48 + ring * 0.85 + center * 0.85) * opacity, 0.0, 0.90);
		if (a < 0.008) { discard; }
		ALBEDO = col;
		ALPHA = a;
	} else {
		// Stages 2-4: Heavy earthy shockwave ring + DARK fractured soil + razor-sharp Voronoi molten fissures!
		float ring_r = mix(0.14, 0.88, pow(wave_progress, 0.56));
		float ring_w = mix(0.055, 0.026, wave_progress);
		float ring_jitter = (noise2d(vec2(cos(ang), sin(ang)) * 6.0) - 0.5) * 0.032;
		float d_ring = abs(r - (ring_r + ring_jitter));
		float ring = exp(-d_ring / ring_w) * (1.0 - crack_cool * 0.92);
		float ring_halo = exp(-d_ring / (ring_w * 2.8)) * 0.52 * (1.0 - crack_cool);

		// Domain-warped Voronoi shattered earth network (jagged photoreal rocky cracks, zero honeycomb!)
		float inside = smoothstep(ring_r + 0.04, ring_r - 0.04, r);
		vec2 earth_warp = vec2(noise2d(p * 8.5), noise2d(p * 8.5 + vec2(6.1, 2.4))) - 0.5;
		vec2 ewp = p * 4.6 + earth_warp * 0.85;
		float v_major = voronoi_edge(ewp);
		float v_minor = voronoi_edge(ewp * 2.15 + vec2(2.3, -1.9));
		// Radial fault lines emanating from stomp epicenter
		float radial_f = exp(-abs(sin(ang * 6.0 + noise2d(p * 3.5) * 1.4)) / 0.055) * smoothstep(0.82, 0.06, r) * 0.72;
		float cracks_hot = clamp(exp(-v_major / 0.044) + exp(-v_minor / 0.035) * 0.45 + radial_f * 0.65, 0.0, 1.35) * inside * smoothstep(0.94, 0.10, r);
		float dark_cracks = clamp(exp(-v_major / 0.085) + exp(-v_minor / 0.062) * 0.55 + radial_f * 0.75, 0.0, 1.0) * inside * smoothstep(0.96, 0.14, r);
		float crater_scorch = inside * smoothstep(0.92, 0.08, r) * (0.42 + 0.25 * noise2d(p * 6.0));
		float crack_heat = 1.0 - crack_cool * 0.84;

		// Crisp impact burst flash at epicenter (Stage 2)
		float impact_flash = exp(-r * 4.2) * pow(max(0.0, 1.0 - wave_progress * 1.6), 1.8) * (1.0 - crack_cool) * 0.92;

		vec3 charred_earth = vec3(0.06, 0.04, 0.025);
		vec3 molten_col = earth_ember.rgb * (cracks_hot * 0.95 + ring_halo * 0.75);
		molten_col += amber_mid.rgb * (cracks_hot * crack_heat * 1.15 + ring * 1.05 + ring_halo * 0.72);
		molten_col += gold_core.rgb * (ring * ring * 0.75 + impact_flash * 0.95 + cracks_hot * cracks_hot * crack_heat * 0.68);

		float heat_mix = clamp(cracks_hot * crack_heat * 0.95 + ring * 1.05 + ring_halo * 0.55 + impact_flash, 0.0, 1.0);
		vec3 col = mix(charred_earth, molten_col, heat_mix);

		float edge_fade = smoothstep(1.0, 0.90, r);
		float a = clamp((crater_scorch * 0.62 + dark_cracks * 0.82 + cracks_hot * 0.88 + ring * 0.94 + ring_halo * 0.52 + impact_flash) * edge_fade * opacity, 0.0, 0.95);
		if (a < 0.008) { discard; }
		ALBEDO = col;
		ALPHA = a;
	}
}
