shader_type spatial;
render_mode blend_add, depth_draw_never, cull_disabled, unshaded, shadows_disabled;

uniform vec4 core_silver : source_color = vec4(1.30, 1.65, 2.15, 1.0);
uniform vec4 moon_blue : source_color = vec4(0.32, 0.85, 2.05, 1.0);
uniform vec4 star_violet : source_color = vec4(0.82, 0.26, 2.48, 1.0);
uniform float intensity : hint_range(0.0, 2.0) = 1.0;
uniform float tail_progress : hint_range(0.0, 1.0) = 1.0;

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
		p *= 2.08;
		a *= 0.5;
	}
	return v;
}

void fragment() {
	// UV.x in [0..1] across ribbon width (0.5 center), UV.y = 0 at blazing comet head -> 1 at trailing tail tip
	float y = UV.y;
	if (y > tail_progress) {
		discard;
	}
	float ny = y / max(tail_progress, 0.02);

	// Realistic teardrop comet silhouette: wider blazing head smoothly tapering to wispy flame tail
	float half_w = mix(0.46, 0.14, pow(ny, 0.65));
	float dx = abs(UV.x - 0.5) / max(half_w, 0.02);

	// Dual-octave turbulent plasma fire streaming backward along the comet tail
	float turb = fbm(vec2(UV.x * 5.2, ny * 6.5 - TIME * 14.0));
	float wisps = fbm(vec2(UV.x * 10.5 + 1.7, ny * 11.0 - TIME * 22.0));
	float edge_wobble = (turb - 0.5) * 0.42 * smoothstep(0.04, 0.45, ny);
	float dist = max(0.0, dx + edge_wobble);

	// Blazing silver-white comet core + moonlight-blue sheath + rich starry-violet outer flame
	float head_bulb = exp(-((UV.x - 0.5) * (UV.x - 0.5) * 34.0 + ny * ny * 38.0));
	float core_beam = exp(-dist * dist * 13.5) * exp(-ny * 2.15);
	float mid_sheath = exp(-dist * dist * 3.8) * smoothstep(1.0, 0.08, ny);
	float violet_flame = exp(-dist * 1.12) * (0.62 + 0.85 * wisps) * smoothstep(1.0, 0.02, ny);

	// Sparkling star flecks embedded in the comet wake
	float spark_n = noise2d(vec2(UV.x * 22.0, ny * 26.0 - TIME * 18.0));
	float sparks = pow(max(0.0, spark_n), 8.5) * smoothstep(1.0, 0.12, ny) * smoothstep(1.2, 0.15, dist) * 1.75;

	float nose_clip = smoothstep(0.0, 0.035, ny);
	vec3 col = star_violet.rgb * (violet_flame * 1.25 + mid_sheath * 0.55);
	col += moon_blue.rgb * (mid_sheath * 0.72 + core_beam * 0.65 + sparks * 0.55);
	col += core_silver.rgb * (head_bulb * 1.35 + core_beam * 0.85 + sparks * 0.9);
	col *= nose_clip * intensity;

	float alpha = clamp((head_bulb * 1.2 + core_beam * 0.92 + mid_sheath * 0.65 + violet_flame * 0.52 + sparks * 0.7) * nose_clip * intensity, 0.0, 0.96);
	if (alpha < 0.008) {
		discard;
	}
	ALBEDO = col;
	ALPHA = alpha;
}
