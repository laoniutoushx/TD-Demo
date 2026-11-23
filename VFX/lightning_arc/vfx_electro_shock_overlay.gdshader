shader_type spatial;
render_mode blend_add, depth_draw_never, cull_back, unshaded, shadows_disabled;

uniform vec4 thread_color : source_color = vec4(0.85, 1.45, 2.35, 1.0);
uniform vec4 rim_color : source_color = vec4(0.12, 0.36, 0.92, 1.0);
uniform vec4 skeleton_color : source_color = vec4(1.1, 1.7, 2.5, 1.0);
uniform float intensity : hint_range(0.0, 2.0) = 1.0;
uniform float skeleton_flash : hint_range(0.0, 1.0) = 0.0;
uniform float spasm_amp : hint_range(0.0, 0.03) = 0.005;

varying vec3 v_obj_pos;

float hash31(vec3 p) {
	p = fract(p * 0.1031);
	p += dot(p, p.yzx + 33.33);
	return fract((p.x + p.y) * p.z);
}

float noise3d(vec3 p) {
	vec3 i = floor(p);
	vec3 f = fract(p);
	f = f * f * (3.0 - 2.0 * f);
	float n000 = hash31(i + vec3(0.0, 0.0, 0.0));
	float n100 = hash31(i + vec3(1.0, 0.0, 0.0));
	float n010 = hash31(i + vec3(0.0, 1.0, 0.0));
	float n110 = hash31(i + vec3(1.0, 1.0, 0.0));
	float n001 = hash31(i + vec3(0.0, 0.0, 1.0));
	float n101 = hash31(i + vec3(1.0, 0.0, 1.0));
	float n011 = hash31(i + vec3(0.0, 1.0, 1.0));
	float n111 = hash31(i + vec3(1.0, 1.0, 1.0));
	return mix(
		mix(mix(n000, n100, f.x), mix(n010, n110, f.x), f.y),
		mix(mix(n001, n101, f.x), mix(n011, n111, f.x), f.y),
		f.z
	);
}

float fbm3(vec3 p) {
	float v = 0.0;
	float a = 0.5;
	for (int i = 0; i < 3; i++) {
		v += a * noise3d(p);
		p = p * 2.15 + vec3(9.3, -4.7, 6.1);
		a *= 0.5;
	}
	return v;
}

void vertex() {
	v_obj_pos = VERTEX;
	// Subtle micro-spasm offset (keeps surface crisp, not bloated)
	float t = TIME * 85.0;
	float jitter = sin(t + VERTEX.y * 36.0 + VERTEX.x * 22.0);
	VERTEX += NORMAL * (0.003 + abs(jitter) * spasm_amp * intensity);
}

void fragment() {
	float t = TIME;
	// 20Hz stepped arc jump so individual fine sparks visibly skitter over the body
	float snap_t = floor(t * 20.0) * 1.73;

	// Razor-thin micro-filaments crawling across the body (leaves 90%+ of real texture visible)
	float n1 = abs(fbm3(v_obj_pos * 5.2 + vec3(snap_t, t * 3.2, -snap_t * 0.6)) * 2.0 - 1.0);
	float fine_arc_a = pow(max(0.0, 1.0 - n1), 11.5);

	float n2 = abs(fbm3(v_obj_pos * 10.5 + vec3(-t * 4.8, snap_t * 1.1, t * 2.4)) * 2.0 - 1.0);
	float fine_arc_b = pow(max(0.0, 1.0 - n2), 13.0) * 0.75;

	// Localized sparse mask so arcs appear in delicate patches rather than covering the whole mesh
	float patch_mask = smoothstep(0.42, 0.72, noise3d(v_obj_pos * 2.4 + vec3(0.0, snap_t * 0.5, 0.0)));
	float micro_arcs = (fine_arc_a + fine_arc_b) * (0.45 + 0.55 * patch_mask);

	// Very subtle, tasteful edge static rim (not glaring!)
	float ndotv = abs(dot(normalize(NORMAL), normalize(VIEW)));
	float soft_rim = pow(1.0 - ndotv, 3.2) * 0.24;

	// Brief initial X-ray skeletal pulse: crisp internal spine/rib-like horizontal + vertical core lines
	float spine = exp(-abs(v_obj_pos.x) * 9.0) * exp(-abs(v_obj_pos.z) * 5.0);
	float ribs = pow(max(0.0, sin(v_obj_pos.y * 26.0)), 6.0) * exp(-abs(v_obj_pos.x) * 2.8);
	float x_ray_core = (spine * 0.65 + ribs * 0.45 + pow(1.0 - ndotv, 1.8) * 0.35) * skeleton_flash;

	// Delicate 40Hz flicker
	float flicker = 0.78 + 0.22 * sin(t * 82.0);

	vec3 col = rim_color.rgb * soft_rim * intensity;
	col += thread_color.rgb * micro_arcs * intensity * 1.35;
	col += skeleton_color.rgb * x_ray_core;
	col *= flicker;

	float alpha = clamp((micro_arcs * 0.95 + soft_rim) * intensity + x_ray_core * 0.75, 0.0, 0.92);
	if (alpha < 0.01) {
		discard;
	}

	ALBEDO = col;
	ALPHA = alpha;
}
