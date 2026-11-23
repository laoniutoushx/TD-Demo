shader_type spatial;
render_mode blend_mix, depth_draw_opaque, cull_back, shadows_disabled;

uniform vec4 cloud_dark_color : source_color = vec4(0.018, 0.020, 0.026, 1.0);
uniform vec4 cloud_top_color : source_color = vec4(0.085, 0.092, 0.110, 1.0);
uniform vec4 lightning_scatter_color : source_color = vec4(2.8, 3.4, 4.8, 1.0);
uniform float flash_intensity : hint_range(0.0, 6.0) = 0.0;
uniform float opacity : hint_range(0.0, 1.0) = 0.96;
uniform float swirl_speed : hint_range(0.0, 3.0) = 0.28;
uniform float displace_amp : hint_range(0.0, 1.2) = 0.58;

varying vec3 v_local_pos;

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
	for (int i = 0; i < 4; i++) {
		v += a * noise3d(p);
		p = p * 2.04 + vec3(7.1, -3.4, 5.2);
		a *= 0.5;
	}
	return v;
}

void vertex() {
	float t = TIME * swirl_speed;
	vec3 sample_p = VERTEX * 1.15 + vec3(t, t * 0.22, -t * 0.55);
	float b = fbm3(sample_p);
	// Heavy cauliflower cumulonimbus billowing to break up sphere silhouette
	VERTEX += NORMAL * (b - 0.42) * displace_amp;
	v_local_pos = VERTEX;
}

void fragment() {
	float t = TIME;
	float density = fbm3(v_local_pos * 1.65 + vec3(t * 0.16, -t * 0.08, t * 0.12));

	// Oppressive dark charcoal thundercloud shading (almost neutral slate, very dark belly)
	float up_factor = clamp(NORMAL.y * 0.5 + 0.5, 0.0, 1.0);
	float shade = smoothstep(0.22, 0.92, up_factor * 0.72 + density * 0.32);
	vec3 base_col = mix(cloud_dark_color.rgb, cloud_top_color.rgb, shade);

	// Keep cloud dark & realistic when idle; erupt with dramatic subsurface silver-blue scatter ONLY during strikes
	float crevice = pow(clamp(1.12 - density, 0.05, 1.0), 1.8);
	float vein_n = abs(fbm3(v_local_pos * 3.4 + vec3(floor(t * 16.0) * 1.7, -t * 1.2, t * 0.9)) * 2.0 - 1.0);
	float internal_arcs = pow(max(0.0, 1.0 - vein_n), 6.5);

	// Subtle bottom-weighted scatter so lightning glows from deep inside the dark cloud belly
	float belly_weight = mix(1.25, 0.45, up_factor);
	float internal_glow = flash_intensity * (crevice * 0.48 + internal_arcs * 1.6) * belly_weight;

	float ndotv = abs(dot(normalize(NORMAL), normalize(VIEW)));
	float edge_alpha = smoothstep(0.08, 0.58, ndotv) * opacity;

	ALBEDO = base_col;
	ROUGHNESS = 1.0;
	SPECULAR = 0.0;
	EMISSION = lightning_scatter_color.rgb * internal_glow;
	ALPHA = clamp(edge_alpha, 0.0, 1.0);
}
