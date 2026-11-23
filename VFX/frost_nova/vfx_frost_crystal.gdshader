shader_type spatial;
render_mode blend_mix, depth_draw_opaque, cull_back, shadows_disabled;

uniform vec4 deep_ice_color : source_color = vec4(0.03, 0.18, 0.58, 1.0);
uniform vec4 rim_ice_color : source_color = vec4(0.48, 1.25, 2.15, 1.0);
uniform vec4 tip_snow_color : source_color = vec4(1.25, 1.75, 2.25, 1.0);
uniform float glow_intensity : hint_range(0.0, 2.0) = 0.78;
uniform float opacity : hint_range(0.0, 1.0) = 0.96;

varying float v_height;

void vertex() {
	v_height = clamp(VERTEX.y, 0.0, 1.0);
}

void fragment() {
	float ndotv = abs(dot(normalize(NORMAL), normalize(VIEW)));
	float fresnel = pow(1.0 - ndotv, 2.2);
	float tip = smoothstep(0.45, 1.0, v_height);

	vec3 base = mix(deep_ice_color.rgb, rim_ice_color.rgb, clamp(fresnel * 0.85 + tip * 0.45, 0.0, 1.0));
	vec3 emis = (rim_ice_color.rgb * fresnel * 0.75 + tip_snow_color.rgb * tip * 0.65) * glow_intensity;

	ALBEDO = base;
	ROUGHNESS = 0.14;
	SPECULAR = 0.85;
	EMISSION = emis;
	ALPHA = clamp(opacity * (0.78 + 0.22 * fresnel), 0.0, 1.0);
}
