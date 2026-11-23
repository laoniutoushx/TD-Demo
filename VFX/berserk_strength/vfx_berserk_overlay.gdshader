shader_type spatial;
render_mode blend_add, depth_draw_never, cull_back, unshaded, shadows_disabled;

uniform vec4 gold_core : source_color = vec4(1.95, 1.15, 0.25, 1.0);
uniform vec4 fire_orange : source_color = vec4(1.65, 0.36, 0.06, 1.0);
uniform vec4 deep_red : source_color = vec4(0.95, 0.06, 0.02, 1.0);
uniform float intensity : hint_range(0.0, 1.6) = 1.0;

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
	float n000 = hash31(i);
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

void vertex() {
	v_obj_pos = VERTEX;
	VERTEX += NORMAL * 0.004;
}

void fragment() {
	float t = TIME * 2.4;
	// Rising blazing magma veins across body + muscular fire rim
	float n1 = abs(noise3d(v_obj_pos * 4.5 + vec3(0.0, -t, 0.0)) * 2.0 - 1.0);
	float veins = pow(max(0.0, 1.0 - n1), 7.5);

	float ndotv = abs(dot(normalize(NORMAL), normalize(VIEW)));
	float rim = pow(1.0 - ndotv, 2.2);
	float flame_flicker = 0.82 + 0.18 * sin(TIME * 14.0 + v_obj_pos.y * 8.0);

	vec3 col = deep_red.rgb * rim * 0.85;
	col += fire_orange.rgb * (rim * 0.72 + veins * 1.15);
	col += gold_core.rgb * (veins * veins * 1.1);
	col *= intensity * flame_flicker;

	float alpha = clamp((rim * 0.65 + veins * 0.85) * intensity * flame_flicker, 0.0, 0.88);
	if (alpha < 0.01) {
		discard;
	}
	ALBEDO = col;
	ALPHA = alpha;
}
