shader_type spatial;
render_mode blend_add, depth_draw_never, cull_disabled, unshaded, shadows_disabled;

uniform int emblem_type = 0; // 0 = Devotion Golden-Blue Shield, 1 = Unholy Ghostly Spectral Skull
uniform float opacity : hint_range(0.0, 1.0) = 1.0;

float hash21(vec2 p) {
	p = fract(p * vec2(127.1, 311.7));
	p += dot(p, p + 34.23);
	return fract(p.x * p.y);
}

float noise2d(vec2 p) {
	vec2 i = floor(p);
	vec2 f = fract(p);
	vec2 u = f * f * (3.0 - 2.0 * f);
	return mix(
		mix(hash21(i), hash21(i + vec2(1.0, 0.0)), u.x),
		mix(hash21(i + vec2(0.0, 1.0)), hash21(i + vec2(1.0, 1.0)), u.x),
		u.y
	);
}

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
		// Regal Translucent Golden-Blue Holographic Heraldic Shield (matching Devotion Aura Panel 2!)
		float y = -p.y; // +y up
		float half_w = mix(0.66, 0.03, pow(clamp((0.36 - y) / 1.18, 0.0, 1.0), 1.42));
		float top_curve = 0.72 + 0.08 * cos(p.x * 2.4);
		float top_cut = smoothstep(top_curve + 0.04, top_curve - 0.03, y);
		float bot_cut = smoothstep(-0.84, -0.76, y);
		float d_edge = abs(p.x) - half_w;
		float inside = smoothstep(0.02, -0.05, d_edge) * top_cut * bot_cut;
		float outer_rim = exp(-abs(d_edge) / 0.045) * top_cut * bot_cut
			+ exp(-abs(y - top_curve) / 0.045) * smoothstep(0.72, 0.62, abs(p.x));
		float inner_bevel = exp(-abs(d_edge + 0.11) / 0.022) * inside * 0.65;
		float soft_aura = exp(-length(p) * 2.2) * 0.28;

		// Radiant sacred cross with subtle flared center star
		float v_bar = exp(-abs(p.x) / 0.048) * smoothstep(-0.48, -0.36, y) * smoothstep(0.54, 0.42, y);
		float h_bar = exp(-abs(y - 0.15) / 0.048) * smoothstep(0.42, 0.30, abs(p.x));
		float star_c = exp(-length(vec2(p.x, y - 0.15)) * 5.5) * 0.85;
		float cross_s = clamp(v_bar + h_bar + star_c, 0.0, 1.35) * inside;

		vec3 royal_blue = vec3(0.24, 0.72, 1.85);
		vec3 gold_c = vec3(1.72, 1.30, 0.36);
		vec3 white_gold = vec3(2.05, 1.88, 1.15);

		col = royal_blue * (inside * 0.44 + soft_aura * 0.65);
		col += gold_c * (outer_rim * 0.95 + inner_bevel * 0.75 + cross_s * 0.95 + soft_aura * 0.35);
		col += white_gold * (outer_rim * outer_rim * 0.4 + star_c * 0.65);
		alpha = clamp((inside * 0.36 + outer_rim * 0.92 + inner_bevel * 0.45 + cross_s * 0.95 + soft_aura) * opacity, 0.0, 0.94);
	} else {
		// Eerie Spectral Smoky Skull Wisp (real hollow skull anatomy + rising ghostly smoke tail!)
		float y = -p.y;
		float sway = sin(TIME * 3.5 + y * 4.5) * 0.045 * smoothstep(0.3, -0.8, y);
		vec2 sp = vec2(p.x + sway, y);

		// Cranium + cheekbones + narrowed jaw with teeth gaps
		float cranium = length((sp - vec2(0.0, 0.26)) / vec2(0.48, 0.44));
		float cheek_l = length((sp - vec2(-0.24, 0.02)) / vec2(0.22, 0.18));
		float cheek_r = length((sp - vec2(0.24, 0.02)) / vec2(0.22, 0.18));
		float jaw = length((sp - vec2(0.0, -0.16)) / vec2(0.26, 0.24));
		float skull_sdf = min(min(cranium, jaw), min(cheek_l, cheek_r));

		float body = smoothstep(1.06, 0.82, skull_sdf);
		float rim = exp(-abs(skull_sdf - 0.95) / 0.09) * 0.85;

		// Deep angular dark eye sockets + nasal triangle + subtle teeth slits
		float eye_l = smoothstep(0.11, 0.16, length((sp - vec2(-0.17, 0.16)) / vec2(1.15, 0.92)));
		float eye_r = smoothstep(0.11, 0.16, length((sp - vec2(0.17, 0.16)) / vec2(1.15, 0.92)));
		float nose = smoothstep(0.06, 0.10, length((sp - vec2(0.0, 0.00)) / vec2(0.75, 1.25)));
		float teeth_band = smoothstep(-0.34, -0.26, sp.y) * smoothstep(-0.14, -0.20, sp.y) * step(abs(sp.x), 0.20);
		float teeth_cut = 1.0 - teeth_band * step(0.55, fract(sp.x * 16.0)) * 0.72;
		float skull_mask = body * eye_l * eye_r * nose * teeth_cut;

		// Wispy ghostly smoke tail trailing below the skull
		float n = noise2d(vec2(sp.x * 5.0, sp.y * 4.0 - TIME * 2.2));
		float tail_w = mix(0.32, 0.06, clamp((-0.15 - sp.y) / 0.82, 0.0, 1.0));
		float smoke_tail = exp(-abs(sp.x) / max(0.05, tail_w)) * smoothstep(-0.08, -0.28, sp.y) * smoothstep(-0.98, -0.35, sp.y) * (0.45 + 0.65 * n);
		float mist_halo = exp(-length(sp - vec2(0.0, 0.15)) * 2.4) * (0.3 + 0.35 * n);

		vec3 dark_miasma = vec3(0.08, 0.55, 0.12);
		vec3 ghost_green = vec3(0.28, 1.48, 0.28);
		vec3 eerie_core = vec3(0.78, 1.92, 0.52);

		col = dark_miasma * (smoke_tail * 0.95 + mist_halo * 0.85);
		col += ghost_green * (skull_mask * 0.78 + rim * 0.72 + smoke_tail * 0.65);
		col += eerie_core * (rim * 0.45 * eye_l * eye_r);
		alpha = clamp((skull_mask * 0.72 + rim * 0.68 + smoke_tail * 0.58 + mist_halo * 0.38) * opacity, 0.0, 0.86);
	}

	if (alpha < 0.01) {
		discard;
	}
	ALBEDO = col;
	ALPHA = alpha;
}
