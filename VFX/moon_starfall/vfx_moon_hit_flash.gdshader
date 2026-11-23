shader_type spatial;
render_mode blend_add, depth_draw_never, cull_back, unshaded, shadows_disabled;

uniform vec4 flash_silver : source_color = vec4(1.45, 1.85, 2.25, 1.0);
uniform vec4 flash_blue : source_color = vec4(0.45, 1.15, 2.05, 1.0);
uniform float intensity : hint_range(0.0, 1.5) = 0.0;

void vertex() {
	VERTEX += NORMAL * 0.003;
}

void fragment() {
	if (intensity <= 0.01) {
		discard;
	}
	float ndotv = abs(dot(normalize(NORMAL), normalize(VIEW)));
	float rim = pow(1.0 - ndotv, 1.6);
	vec3 col = mix(flash_blue.rgb * 0.55, flash_silver.rgb, clamp(0.45 + rim * 0.65, 0.0, 1.0)) * intensity;
	float alpha = clamp((0.35 + rim * 0.65) * intensity, 0.0, 0.92);
	ALBEDO = col;
	ALPHA = alpha;
}
