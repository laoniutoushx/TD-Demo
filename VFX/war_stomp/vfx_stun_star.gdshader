shader_type spatial;
render_mode blend_add, depth_draw_never, cull_disabled, unshaded, shadows_disabled, fog_disabled;

uniform vec4 gold_core : source_color = vec4(2.15, 1.85, 0.65, 1.0);
uniform vec4 amber_glow : source_color = vec4(1.65, 0.95, 0.18, 1.0);
uniform float mode : hint_range(0.0, 1.0) = 0.0; // 0 = Crisp 5-point golden star billboard, 1 = Orbital golden halo ring

void vertex() {
	if (mode < 0.5) {
		mat4 mv = VIEW_MATRIX * MODEL_MATRIX;
		float sx = length(vec3(MODEL_MATRIX[0].xyz));
		float sy = length(vec3(MODEL_MATRIX[1].xyz));
		mv[0] = vec4(sx, 0.0, 0.0, 0.0);
		mv[1] = vec4(0.0, sy, 0.0, 0.0);
		mv[2] = vec4(0.0, 0.0, 1.0, 0.0);
		MODELVIEW_MATRIX = mv;
	}
}

void fragment() {
	vec2 p = UV * 2.0 - 1.0;
	float r = length(p);
	if (r > 1.0) {
		discard;
	}

	if (mode < 0.5) {
		// Crisp 5-point golden stun star (matching War Stomp bottom-right reference card!)
		float ang = atan(p.y, p.x) + 1.5707963;
		float a = mod(ang, 1.256637) - 0.6283185; // 5 sectors
		vec2 q = r * vec2(cos(abs(a)), sin(abs(a)));
		// Classic star bevel distance
		float star_r = mix(0.32, 0.82, pow(max(0.0, cos(a * 2.5)), 1.6));
		float inside = smoothstep(star_r + 0.05, star_r - 0.08, r);
		float glow = exp(-r * 2.6) * 0.55;
		vec3 col = amber_glow.rgb * (glow + inside * 0.72) + gold_core.rgb * (inside * 0.95);
		float alpha = clamp(inside * 0.95 + glow * 0.65, 0.0, 0.96);
		if (alpha < 0.01) { discard; }
		ALBEDO = col;
		ALPHA = alpha;
	} else {
		// Spinning golden stun orbital halo ring
		float ring = exp(-abs(r - 0.84) / 0.045);
		float glow = exp(-abs(r - 0.84) / 0.14) * 0.45;
		float dash = 0.75 + 0.25 * sin(atan(p.y, p.x) * 3.0 - TIME * 6.0);
		vec3 col = (amber_glow.rgb * (glow + ring * 0.75) + gold_core.rgb * (ring * 0.85)) * dash;
		float alpha = clamp((ring * 0.88 + glow * 0.45) * dash, 0.0, 0.90);
		if (alpha < 0.01) { discard; }
		ALBEDO = col;
		ALPHA = alpha;
	}
}
