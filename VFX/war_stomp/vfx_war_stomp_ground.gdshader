shader_type spatial;
render_mode blend_add, depth_draw_never, cull_disabled, unshaded, shadows_disabled;

uniform vec4 gold_core : source_color = vec4(2.15, 1.48, 0.42, 1.0);
uniform vec4 amber_mid : source_color = vec4(1.65, 0.72, 0.14, 1.0);
uniform vec4 earth_ember : source_color = vec4(0.85, 0.32, 0.06, 0.9);
uniform float stage_mode : hint_range(0.0, 2.0) = 1.0; // 0 = Charge swirl, 1 = Stomp shockwave + cracks
uniform float wave_progress : hint_range(0.0, 1.0) = 0.0;
uniform float crack_cool : hint_range(0.0, 1.0) = 0.0;
uniform float opacity : hint_range(0.0, 1.0) = 1.0;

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

float fbm(vec2 p) {
	float v = 0.0;
	float a = 0.5;
	for (int i = 0; i < 3; i++) {
		v += a * noise2d(p);
		p *= 2.15;
		a *= 0.5;
	}
	return v;
}

void fragment() {
	vec2 p = UV * 2.0 - 1.0;
	float r = length(p);
	if (r > 1.0) {
		discard;
	}
	float ang = atan(p.y, p.x);

	if (stage_mode < 0.5) {
		// Stage 1: Inward gathering golden-amber earth charge swirl beneath caster
		float swirl = pow(0.5 + 0.5 * sin(ang * 5.0 + r * 10.0 + TIME * 6.5), 3.0);
		float ring = exp(-abs(r - mix(0.85, 0.25, wave_progress)) / 0.06) * 0.85;
		float center = exp(-r * 3.5) * (0.45 + 0.55 * wave_progress);
		vec3 col = amber_mid.rgb * (swirl * smoothstep(0.95, 0.15, r) * 0.75 + ring);
		col += gold_core.rgb * (center + ring * 0.6);
		float a = clamp((swirl * 0.5 + ring + center) * opacity, 0.0, 0.92);
		if (a < 0.008) { discard; }
		ALBEDO = col * opacity;
		ALPHA = a;
	} else {
		// Stages 2-4: Heavy golden-orange circular shockwave + radiating molten earth cracks
		float ring_r = mix(0.12, 0.90, pow(wave_progress, 0.55));
		float ring_w = mix(0.065, 0.028, wave_progress);
		float ring = exp(-abs(r - ring_r) / ring_w) * (1.0 - crack_cool * 0.92);
		float ring_halo = exp(-abs(r - ring_r) / (ring_w * 2.6)) * 0.55 * (1.0 - crack_cool);

		// Radiating fractured earth cracks across the stomp zone
		float inside = smoothstep(ring_r + 0.04, ring_r - 0.04, r);
		float radial_c = pow(max(0.0, 1.0 - abs(fbm(vec2(cos(ang), sin(ang)) * 5.5 + vec2(r * 4.5, 0.0)) * 2.0 - 1.0)), 6.0);
		float web_c = pow(max(0.0, 1.0 - abs(fbm(p * 6.8) * 2.0 - 1.0)), 6.5);
		float cracks = clamp(radial_c + web_c * 0.85, 0.0, 1.3) * inside * smoothstep(0.96, 0.12, r);
		float crack_heat = 1.0 - crack_cool * 0.82;

		// Instant impact center flash (Stage 2)
		float impact_flash = exp(-r * 3.6) * pow(max(0.0, 1.0 - wave_progress * 1.5), 1.8) * (1.0 - crack_cool);

		vec3 col = earth_ember.rgb * (cracks * 1.1 + ring_halo * 0.75);
		col += amber_mid.rgb * (cracks * crack_heat * 1.05 + ring * 1.15 + ring_halo * 0.8);
		col += gold_core.rgb * (ring * ring * 0.88 + impact_flash * 0.92 + cracks * crack_heat * 0.52);
		col *= smoothstep(1.0, 0.90, r) * opacity;

		float a = clamp((ring + ring_halo * 0.65 + cracks * 0.85 + impact_flash) * smoothstep(1.0, 0.90, r) * opacity, 0.0, 0.95);
		if (a < 0.008) { discard; }
		ALBEDO = col;
		ALPHA = a;
	}
}
