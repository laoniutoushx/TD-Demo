shader_type spatial;
render_mode blend_add, depth_draw_never, cull_disabled, unshaded, shadows_disabled;

uniform int aura_style = 0; // 0 = Endurance swirling wind ribbons, 1 = Unholy rising dark-green miasma, 2 = Devotion golden divine light shafts
uniform float opacity : hint_range(0.0, 1.0) = 0.85;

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
	// UV.x = around cylinder circumference (0..1), UV.y = 0 at ground -> 1 at top
	float v_fade = smoothstep(0.0, 0.15, UV.y) * smoothstep(1.0, 0.18, UV.y);
	float ndotv = abs(dot(normalize(NORMAL), normalize(VIEW)));
	float edge_soft = smoothstep(0.05, 0.55, ndotv);

	vec3 col = vec3(0.0);
	float alpha = 0.0;

	if (aura_style == 0) {
		// Endurance: Flowing spiral green-gold wind ribbons & rising breeze streaks
		float u = UV.x * 6.2831853;
		float ribbon1 = pow(0.5 + 0.5 * sin(u * 2.0 - UV.y * 7.0 - TIME * 5.2), 7.0);
		float ribbon2 = pow(0.5 + 0.5 * sin(u * 3.0 - UV.y * 10.0 - TIME * 3.8 + 1.5), 10.0) * 0.72;
		float shafts = pow(noise2d(vec2(UV.x * 16.0, UV.y * 1.5 - TIME * 1.8)), 3.2) * 0.45;
		float m = (ribbon1 + ribbon2 + shafts) * v_fade * edge_soft;
		col = mix(vec3(0.22, 1.32, 0.42), vec3(1.55, 1.58, 0.48), clamp(ribbon1 * 0.75 + shafts, 0.0, 1.0)) * m;
		alpha = clamp(m * 0.62 * opacity, 0.0, 0.72);
	} else if (aura_style == 1) {
		// Unholy: Rising eerie toxic-green miasma wisps & smoky corruption tendrils
		float n1 = noise2d(vec2(UV.x * 8.0 + sin(UV.y * 3.0) * 0.4, UV.y * 3.5 - TIME * 0.85));
		float n2 = noise2d(vec2(UV.x * 14.0 - TIME * 0.25, UV.y * 5.5 - TIME * 1.3));
		float wisps = pow(n1 * 0.65 + n2 * 0.55, 2.2) * v_fade * edge_soft;
		col = mix(vec3(0.06, 0.48, 0.08), vec3(0.32, 1.52, 0.24), wisps) * wisps * 1.1;
		alpha = clamp(wisps * 0.58 * opacity, 0.0, 0.68);
	} else {
		// Devotion: Regal vertical golden divine light rays rising gently around the caster
		float ray1 = pow(0.5 + 0.5 * sin(UV.x * 6.2831853 * 8.0 + TIME * 0.6), 6.0);
		float ray2 = pow(noise2d(vec2(UV.x * 20.0, UV.y * 0.8 - TIME * 0.45)), 2.4);
		float m = (ray1 * 0.55 + ray2 * 0.65) * v_fade * edge_soft;
		col = mix(vec3(0.28, 0.72, 1.65), vec3(1.72, 1.38, 0.48), clamp(0.45 + ray1 * 0.55, 0.0, 1.0)) * m;
		alpha = clamp(m * 0.55 * opacity, 0.0, 0.68);
	}

	if (alpha < 0.008) {
		discard;
	}
	ALBEDO = col;
	ALPHA = alpha;
}
