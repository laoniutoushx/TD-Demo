shader_type spatial;
render_mode blend_add, depth_draw_never, cull_disabled, unshaded, shadows_disabled, fog_disabled;

uniform vec4 core_silver : source_color = vec4(1.45, 1.85, 2.25, 1.0);
uniform vec4 moon_blue : source_color = vec4(0.38, 1.02, 2.15, 1.0);
uniform vec4 star_violet : source_color = vec4(0.76, 0.30, 2.40, 1.0);
uniform float mode : hint_range(0.0, 1.0) = 0.0; // 0 = Delicate starlight lock / sky star, 1 = Impact starburst burst
uniform float intensity : hint_range(0.0, 2.0) = 1.0;
uniform float clock = 0.0;

void vertex() {
	// Camera-facing billboard preserving local uniform scale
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
	float r = length(p);
	if (r > 1.0) {
		discard;
	}
	float ang = atan(p.y, p.x);

	if (mode < 0.5) {
		// Mode 0: Crisp celestial 4-point + subtle diagonal 8-point starlight gather / sky ignition star
		float core = exp(-r * r * 26.0);
		float halo = exp(-r * 4.2) * 0.62;
		float spike_main = exp(-abs(p.x) * 26.0) * exp(-abs(p.y) * 2.8) + exp(-abs(p.y) * 26.0) * exp(-abs(p.x) * 2.8);
		vec2 d = vec2(p.x + p.y, p.x - p.y) * 0.7071;
		float spike_diag = (exp(-abs(d.x) * 32.0) * exp(-abs(d.y) * 4.5) + exp(-abs(d.y) * 32.0) * exp(-abs(d.x) * 4.5)) * 0.52;
		float twinkle = 0.86 + 0.14 * sin(clock * 16.0 + ang * 4.0);

		vec3 col = star_violet.rgb * (halo * 0.55);
		col += moon_blue.rgb * (halo * 0.85 + (spike_main + spike_diag) * 0.75);
		col += core_silver.rgb * (core * 1.35 + spike_main * 0.72 + spike_diag * 0.35);
		col *= smoothstep(1.0, 0.72, r) * twinkle * intensity;

		float alpha = clamp((core + halo * 0.65 + (spike_main + spike_diag) * 0.72) * smoothstep(1.0, 0.72, r) * intensity, 0.0, 0.95);
		if (alpha < 0.008) {
			discard;
		}
		ALBEDO = col;
		ALPHA = alpha;
	} else {
		// Mode 1: Dramatic Starfall Impact Starburst Flash (silver-blue-violet optical burst matching Cards C & D!)
		float core = exp(-r * r * 18.0);
		float corona = exp(-r * 3.4) * 0.72;
		float rot = ang + clock * 0.35;
		float rays8 = pow(abs(cos(rot * 4.0)), 14.0) * exp(-r * 1.55) * 1.18;
		float rays16 = pow(abs(cos((rot + 0.196) * 8.0)), 16.0) * exp(-r * 2.05) * 0.88;
		float rays_fine = pow(0.5 + 0.5 * sin(ang * 24.0 + clock * 4.0), 7.0) * exp(-r * 2.45) * 0.55;

		vec3 col = star_violet.rgb * (corona * 0.78 + rays16 * 1.15 + rays_fine * 0.95);
		col += moon_blue.rgb * (corona * 0.85 + rays8 * 0.95 + rays16 * 0.55);
		col += core_silver.rgb * (core * 1.38 + rays8 * 0.78);
		col *= smoothstep(1.0, 0.78, r) * intensity;

		float alpha = clamp((core * 1.12 + corona * 0.68 + rays8 * 0.85 + rays16 * 0.65 + rays_fine * 0.42) * smoothstep(1.0, 0.78, r) * intensity, 0.0, 0.96);
		if (alpha < 0.008) {
			discard;
		}
		ALBEDO = col;
		ALPHA = alpha;
	}
}
