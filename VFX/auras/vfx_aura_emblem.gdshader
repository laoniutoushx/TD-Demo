shader_type spatial;
render_mode blend_add, depth_draw_never, cull_disabled, unshaded, shadows_disabled;

uniform int emblem_type = 0; // 0 = Devotion Golden-Blue Shield, 1 = Unholy Ghostly Green Skull
uniform float opacity : hint_range(0.0, 1.0) = 1.0;

void vertex() {
	// Camera-facing billboard preserving scale
	mat4 mv = VIEW_MATRIX * MODEL_MATRIX;
	float sx = length(vec3(MODEL_MATRIX[0].xyz));
	float sy = length(vec3(MODEL_MATRIX[1].xyz));
	mv[0] = vec4(sx, 0.0, 0.0, 0.0);
	mv[1] = vec4(0.0, sy, 0.0, 0.0);
	mv[2] = vec4(0.0, 0.0, 1.0, 0.0);
	MODELVIEW_MATRIX = mv;
}

void fragment() {
	vec2 p = UV * 2.0 - 1.0;
	vec3 col = vec3(0.0);
	float alpha = 0.0;

	if (emblem_type == 0) {
		// Sacred Heraldic Shield silhouette + glowing cross
		float y = -p.y; // +y up
		float half_w = mix(0.68, 0.04, pow(clamp((0.38 - y) / 1.18, 0.0, 1.0), 1.45));
		float top_cut = smoothstep(0.78, 0.72, y);
		float bot_cut = smoothstep(-0.82, -0.74, y);
		float d_edge = abs(p.x) - half_w;
		float inside = smoothstep(0.03, -0.04, d_edge) * top_cut * bot_cut;
		float border = exp(-abs(d_edge) / 0.055) * top_cut * bot_cut + exp(-abs(y - 0.74) / 0.05) * step(abs(p.x), 0.70);

		// Glowing sacred cross inside the shield
		float v_bar = exp(-abs(p.x) / 0.055) * smoothstep(-0.48, -0.38, y) * smoothstep(0.55, 0.45, y);
		float h_bar = exp(-abs(y - 0.16) / 0.055) * smoothstep(0.42, 0.34, abs(p.x));
		float cross_s = clamp(v_bar + h_bar, 0.0, 1.0) * inside;

		vec3 gold_c = vec3(1.85, 1.42, 0.38);
		vec3 blue_c = vec3(0.28, 0.85, 2.05);
		col = blue_c * inside * 0.42 + gold_c * (border * 0.95 + cross_s * 1.15);
		alpha = clamp((inside * 0.38 + border * 0.9 + cross_s) * opacity, 0.0, 0.95);
	} else {
		// Ghostly Unholy Skull silhouette (cranium + jaw + hollow dark eye sockets!)
		float y = -p.y;
		float cranium = length((vec2(p.x, y - 0.16)) / vec2(0.56, 0.52));
		float jaw = length((vec2(p.x, y + 0.32)) / vec2(0.36, 0.30));
		float skull_sdf = min(cranium, jaw);
		float body = smoothstep(1.04, 0.86, skull_sdf);
		float rim = exp(-abs(skull_sdf - 0.96) / 0.08);
		// Hollow dark eye sockets & nose
		float eye_l = smoothstep(0.14, 0.18, length(vec2(p.x + 0.20, y - 0.12)));
		float eye_r = smoothstep(0.14, 0.18, length(vec2(p.x - 0.20, y - 0.12)));
		float nose = smoothstep(0.08, 0.12, length(vec2(p.x, y + 0.06)));
		float mask = body * eye_l * eye_r * nose;

		vec3 ghost_green = vec3(0.32, 1.75, 0.30);
		vec3 pale_core = vec3(0.85, 2.1, 0.55);
		col = ghost_green * (mask * 0.72 + rim * 0.85) + pale_core * (rim * 0.45);
		alpha = clamp((mask * 0.65 + rim * 0.8) * opacity, 0.0, 0.9);
	}

	if (alpha < 0.01) {
		discard;
	}
	ALBEDO = col;
	ALPHA = alpha;
}
