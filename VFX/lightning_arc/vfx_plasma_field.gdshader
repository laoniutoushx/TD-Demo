shader_type spatial;
render_mode blend_add, depth_draw_never, cull_disabled, unshaded, shadows_disabled;

uniform vec4 core_color : source_color = vec4(1.05, 1.65, 2.65, 1.0);
uniform vec4 blue_color : source_color = vec4(0.20, 0.56, 1.95, 1.0);
uniform vec4 violet_color : source_color = vec4(0.56, 0.20, 1.85, 0.88);
uniform float ring_width : hint_range(0.01, 0.16) = 0.036;
uniform float apex_boost : hint_range(0.0, 1.5) = 0.0;
uniform float trail_strength : hint_range(0.0, 1.0) = 0.65;
uniform float violet_shift : hint_range(0.0, 1.0) = 0.0;
uniform float dissolve : hint_range(0.0, 1.0) = 0.0;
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
		p *= 2.08;
		a *= 0.5;
	}
	return v;
}

void fragment() {
	vec2 p = UV * 2.0 - 1.0;
	float r = length(p);
	if (r > 1.0 || r < 0.02) {
		discard;
	}
	vec2 dir = p / r;
	float t = TIME * 2.2;

	// Stage 4 fragmentation dissolve
	float frag_n = fbm(dir * 5.2 + vec2(r * 2.5, t * 0.35));
	float frag_mask = smoothstep(dissolve - 0.10, dissolve + 0.18, frag_n);
	if (frag_mask < 0.015) {
		discard;
	}

	float target_r = 0.85;
	float w = ring_width * (1.0 + apex_boost * 0.75);
	float wobble = (fbm(dir * 6.0 + vec2(t, -t * 0.8)) - 0.5) * 0.032;
	float dist = abs(r - (target_r + wobble));

	// 1. Primary energy shockwave band (underlies the 3D fractal lightning ribbons)
	float shock_core = exp(-dist / (w * 0.24)) * 0.78;
	float outer_violet = exp(-abs(r - (target_r + 0.025 + wobble * 0.6)) / (w * 1.15)) * (0.58 + apex_boost * 0.35);

	// 2. Secondary translucent inner shockwave ripple
	float sub_ripple = exp(-abs(r - (target_r - 0.095)) / (w * 0.26)) * 0.38 * trail_strength;

	// 3. Translucent energy membrane + radial ground luminous sweep streaks (Stage 2/3 signature!)
	float membrane_zone = smoothstep(0.32, target_r - 0.02, r) * smoothstep(target_r + 0.02, target_r - 0.04, r);
	float radial_streaks = pow(noise2d(vec2(atan(dir.y, dir.x) * 9.0, r * 4.5 - TIME * 2.4)), 2.4);
	float ground_cracks = pow(max(0.0, 1.0 - abs(fbm(dir * 9.5 + vec2(r * 6.5, t * 0.4)) * 2.0 - 1.0)), 6.5);
	float membrane = membrane_zone * (0.08 + 0.20 * radial_streaks + 0.28 * ground_cracks) * trail_strength;

	float outer_edge = smoothstep(1.0, 0.92, r);
	float boost = 1.0 + apex_boost * 0.28;

	vec3 mid_tint = mix(blue_color.rgb, violet_color.rgb, violet_shift * 0.72);
	vec3 col = violet_color.rgb * (outer_violet + membrane * 0.75);
	col += mid_tint * (shock_core * 0.75 + sub_ripple + membrane * 0.72);
	col += core_color.rgb * (shock_core * shock_core * 0.55 + ground_cracks * membrane_zone * 0.32 * trail_strength);
	col *= outer_edge * frag_mask * boost * opacity;

	float alpha = clamp((shock_core * 0.68 + outer_violet * 0.58 + sub_ripple * 0.45 + membrane) * outer_edge * frag_mask * opacity, 0.0, 0.92);
	if (alpha < 0.008) {
		discard;
	}
	ALBEDO = col;
	ALPHA = alpha;
}
