shader_type spatial;
render_mode blend_add, depth_draw_never, cull_disabled, unshaded, shadows_disabled;

uniform vec4 core_color : source_color = vec4(2.8, 4.4, 7.2, 1.0);
uniform vec4 blue_color : source_color = vec4(0.30, 0.92, 3.4, 0.85);
uniform vec4 violet_color : source_color = vec4(0.68, 0.25, 2.5, 0.75);
uniform float speed : hint_range(0.0, 20.0) = 8.0;
uniform float apex_boost : hint_range(0.0, 1.5) = 0.0;
uniform float opacity : hint_range(0.0, 1.0) = 0.85;

float hash21(vec2 p) {
	p = fract(p * vec2(127.1, 311.7));
	p += dot(p, p + 34.23);
	return fract(p.x * p.y);
}

float sharp_noise(vec2 p) {
	vec2 i = floor(p);
	vec2 f = fract(p);
	return mix(
		mix(hash21(i), hash21(i + vec2(1.0, 0.0)), f.x),
		mix(hash21(i + vec2(0.0, 1.0)), hash21(i + vec2(1.0, 1.0)), f.x),
		f.y
	);
}

float fbm(vec2 p) {
	float v = 0.0;
	float a = 0.5;
	for (int i = 0; i < 3; i++) {
		v += a * sharp_noise(p);
		p *= 2.12;
		a *= 0.5;
	}
	return v;
}

void fragment() {
	float ang = UV.x * 6.2831853;
	vec2 cyl_dir = vec2(cos(ang), sin(ang));
	float snap_t = floor(TIME * 22.0) * 0.37;

	// Sparse, crisp jumping vertical electric arcs rising from the ring rim
	float n1 = abs(fbm(cyl_dir * 7.5 + vec2(snap_t, UV.y * 4.5 + TIME * speed * 0.35)) * 2.0 - 1.0);
	float sharp_arc = pow(max(0.0, 1.0 - n1), 8.0 - apex_boost * 1.5);

	float n2 = abs(fbm(cyl_dir * 15.0 + vec2(-snap_t * 1.3, UV.y * 7.0 - TIME * speed * 0.5)) * 2.0 - 1.0);
	float micro_arc = pow(max(0.0, 1.0 - n2), 9.5) * 0.85;

	float v_fade = smoothstep(0.0, 0.52, UV.y) * smoothstep(1.0, 0.86, UV.y);
	float base_line = exp(-abs(UV.y - 0.86) * 16.0) * (0.42 + apex_boost * 0.35);

	float ndotv = abs(dot(normalize(NORMAL), normalize(VIEW)));
	float fresnel = pow(1.0 - ndotv, 1.5) * 0.78 + 0.32;

	float energy = (sharp_arc * 1.15 + micro_arc + base_line) * v_fade * fresnel * (1.0 + apex_boost * 0.5) * opacity;
	if (energy < 0.012) {
		discard;
	}

	vec3 rim_mix = mix(violet_color.rgb, blue_color.rgb, UV.y);
	vec3 col = mix(rim_mix, core_color.rgb, clamp(sharp_arc + micro_arc * 0.8, 0.0, 1.0)) * energy;
	ALBEDO = col;
	EMISSION = col * 1.08;
	ALPHA = clamp(energy, 0.0, 1.0);
}
