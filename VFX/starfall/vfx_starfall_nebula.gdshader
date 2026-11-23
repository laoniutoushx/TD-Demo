shader_type spatial;
render_mode blend_add, depth_draw_never, cull_disabled, unshaded, shadows_disabled;

uniform vec4 silver_core : source_color = vec4(1.85, 2.15, 2.75, 1.0);
uniform vec4 nebula_blue : source_color = vec4(0.28, 0.72, 2.35, 1.0);
uniform vec4 nebula_violet : source_color = vec4(0.72, 0.32, 2.25, 0.9);
uniform float intensity : hint_range(0.0, 1.5) = 1.0;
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
	for (int i = 0; i < 4; i++) {
		v += a * noise2d(p);
		p *= 2.08;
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

	// Logarithmic spiral galaxy arms swirling overhead
	float swirl_ang = ang + r * 5.2 - TIME * 1.15;
	float arms = pow(0.5 + 0.5 * sin(swirl_ang * 2.0), 2.4);
	float cloud_n = fbm(vec2(cos(swirl_ang), sin(swirl_ang)) * (1.8 + r * 2.4) + vec2(TIME * 0.25, -TIME * 0.18));
	float galaxy = (arms * 0.65 + 0.35) * cloud_n * smoothstep(1.0, 0.18, r);

	// Bright silver-white galactic vortex core + twinkling stars inside nebula
	float core = exp(-r * 4.4);
	float twinkle = pow(noise2d(p * 26.0 + vec2(floor(TIME * 8.0) * 0.1, 0.0)), 14.0) * smoothstep(0.95, 0.2, r) * 2.2;

	vec3 col = nebula_violet.rgb * galaxy * 0.95;
	col += nebula_blue.rgb * (galaxy * arms * 1.1 + core * 0.8);
	col += silver_core.rgb * (core * 1.25 + twinkle);
	col *= intensity * opacity;

	float alpha = clamp((galaxy * 0.85 + core + twinkle * 0.6) * smoothstep(1.0, 0.72, r) * opacity, 0.0, 0.95);
	if (alpha < 0.008) {
		discard;
	}
	ALBEDO = col;
	ALPHA = alpha;
}
