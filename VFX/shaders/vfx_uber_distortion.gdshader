shader_type spatial;
render_mode blend_add, cull_back, unshaded, depth_draw_never, shadows_disabled;

uniform float distortion_strength : hint_range(0.0, 0.15) = 0.04;
uniform float rim_power : hint_range(0.5, 6.0) = 3.0;
uniform vec4 rim_color : source_color = vec4(1.2, 1.5, 2.0, 1.0);
uniform sampler2D noise_texture : filter_linear_mipmap, repeat_enable;

float fresnel(float amount, vec3 normal, vec3 view) {
	return pow((1.0 - clamp(dot(normalize(normal), normalize(view)), 0.0, 1.0)), amount);
}

void fragment() {
	vec2 noise = (texture(noise_texture, UV + TIME * 0.2).xy * 2.0 - 1.0) * distortion_strength;
	float rim = fresnel(rim_power, NORMAL, VIEW);
	float shimmer = 0.22 + rim * 1.35 + (abs(noise.x) + abs(noise.y)) * 3.5;
	ALBEDO = rim_color.rgb * shimmer * COLOR.rgb;
	ALPHA = clamp(COLOR.a * (0.20 + rim * 0.75), 0.0, 1.0);
}
