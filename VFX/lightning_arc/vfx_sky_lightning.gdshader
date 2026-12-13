shader_type spatial;
render_mode blend_add, depth_draw_never, cull_disabled, unshaded, shadows_disabled;

instance uniform vec4 core_color : source_color = vec4(4.2, 5.8, 9.2, 1.0);
instance uniform vec4 glow_color : source_color = vec4(0.24, 0.82, 3.4, 1.0);
uniform vec4 leader_color : source_color = vec4(1.4, 2.4, 4.5, 1.0);
instance uniform float head_progress : hint_range(0.0, 1.05) = 1.0;
instance uniform float channel_thickness : hint_range(0.15, 2.0) = 1.0;
instance uniform float intensity : hint_range(0.0, 4.0) = 0.0;

uniform bool strike_instances = false;
varying flat vec3 strike_state;

void vertex() {
	strike_state = strike_instances ? INSTANCE_CUSTOM.xyz : vec3(head_progress, channel_thickness, intensity);
}

void fragment() {
	// UV.y = 0 at sky top, 1 at ground impact. Clip anything below advancing stepped-leader head!
	if (UV.y > strike_state.x) {
		discard;
	}

	float dist_center = abs(UV.x - 0.5) * 2.0 / max(0.15, strike_state.y);
	float core = exp(-dist_center * 8.2);
	float corona = exp(-dist_center * 2.4) * 0.55;

	// Bright ionizing leader tip while descending (strike_state.x < 0.99)
	float is_descending = step(strike_state.x, 0.99);
	float tip_dist = max(0.0, strike_state.x - UV.y);
	float tip_glow = exp(-tip_dist * 16.0) * is_descending;

	// Natural stepped-leader shimmer along ionized plasma channel
	float shimmer = 0.86 + 0.14 * sin(UV.y * 58.0 + TIME * 72.0);
	float top_fade = smoothstep(0.0, 0.06, UV.y);

	vec3 base_col = glow_color.rgb * corona + core_color.rgb * (core * core);
	vec3 desc_col = leader_color.rgb * (core * 0.9 + corona * 0.5 + tip_glow * 1.4);
	vec3 col = mix(base_col, desc_col, is_descending) * strike_state.z * shimmer * top_fade;

	float alpha = clamp((core + corona + tip_glow * 0.6) * strike_state.z * top_fade, 0.0, 1.0);
	if (alpha < 0.006) {
		discard;
	}

	ALBEDO = col;
	EMISSION = col * 1.15;
	ALPHA = alpha;
}
