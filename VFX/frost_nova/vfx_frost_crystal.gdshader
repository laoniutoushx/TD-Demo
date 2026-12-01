shader_type spatial;
render_mode blend_mix, depth_draw_opaque, cull_back, shadows_disabled;

uniform vec4 deep_ice_color : source_color = vec4(0.03, 0.16, 0.52, 1.0);
uniform vec4 mid_ice_color : source_color = vec4(0.14, 0.58, 1.25, 1.0);
uniform vec4 rim_ice_color : source_color = vec4(0.65, 1.38, 2.10, 1.0);
uniform vec4 tip_snow_color : source_color = vec4(1.32, 1.72, 2.15, 1.0);
uniform float glow_intensity : hint_range(0.0, 2.0) = 0.82;
uniform float opacity : hint_range(0.0, 1.0) = 0.94;

varying float v_height;
varying vec3 v_obj_pos;

void vertex() {
	v_height = clamp(VERTEX.y, 0.0, 1.0);
	v_obj_pos = VERTEX;
}

void fragment() {
	vec3 n = normalize(NORMAL);
	vec3 v = normalize(VIEW);
	float ndotv = abs(dot(n, v));
	float fresnel = pow(1.0 - ndotv, 2.0);
	// Strong directional facet contrast so every hexagonal crystal plane reads crisply!
	float facet_light = clamp(dot(n, normalize(vec3(0.45, 0.78, 0.42))) * 0.5 + 0.5, 0.0, 1.0);
	float tip = smoothstep(0.42, 1.0, v_height);
	float base_frost = smoothstep(0.28, 0.0, v_height) * 0.45;

	vec3 core_col = mix(deep_ice_color.rgb, mid_ice_color.rgb, facet_light * 0.85 + tip * 0.35);
	vec3 base = mix(core_col, rim_ice_color.rgb, clamp(fresnel * 0.78 + base_frost, 0.0, 1.0));
	vec3 emis = (mid_ice_color.rgb * (0.28 + 0.32 * facet_light) + rim_ice_color.rgb * fresnel * 0.72 + tip_snow_color.rgb * tip * 0.58) * glow_intensity;

	ALBEDO = base;
	ROUGHNESS = 0.12;
	SPECULAR = 0.92;
	EMISSION = emis;
	ALPHA = clamp(opacity * (0.82 + 0.18 * fresnel), 0.0, 1.0);
}
