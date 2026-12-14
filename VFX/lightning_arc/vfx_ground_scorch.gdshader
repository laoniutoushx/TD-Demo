shader_type spatial;
render_mode blend_add, depth_draw_never, cull_disabled, unshaded, shadows_disabled;

uniform vec4 hot_color : source_color = vec4(4.0, 6.0, 10.0, 1.0);
uniform vec4 shock_color : source_color = vec4(0.35, 1.25, 4.5, 1.0);
uniform vec4 ember_color : source_color = vec4(0.65, 0.35, 1.8, 0.9);
instance uniform float progress : hint_range(0.0, 1.0) = 0.0;

float hash21(vec2 p) {
	p = fract(p * vec2(234.34, 435.345));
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

float fbm(vec2 p) {
	float v = 0.0;
	float a = 0.5;
	for (int i = 0; i < 3; i++) {
		v += a * noise2d(p);
		p *= 2.1;
		a *= 0.5;
	}
	return v;
}

uniform bool strike_instances = false;
uniform bool timed_scorch = false;
uniform float scorch_clock = 0.0;
varying flat float strike_state;
varying flat vec4 envelope;

void vertex() {
	float age = timed_scorch ? clamp((scorch_clock - INSTANCE_CUSTOM.x) / 1.15, 0.0, 1.0) : INSTANCE_CUSTOM.x;
	float t = strike_instances ? age : progress;
	strike_state = t;
	envelope = vec4(mix(0.08, 0.94, pow(t, 0.58)), mix(0.11, 0.025, t),
			pow(max(0.0, 1.0 - t), 1.35), pow(max(0.0, 1.0 - t * 2.2), 2.0));
}

void fragment() {
	vec2 p = UV * 2.0 - 1.0;
	float r = length(p);
	if (r > 1.0) {
		discard;
	}
	vec2 dir = p / max(r, 0.001);

	// 1. Expanding supersonic plasma shockwave ring
	float ring_r = envelope.x;
	float ring_w = envelope.y;
	float ring = exp(-abs(r - ring_r) / ring_w) * (1.0 - strike_state);

	// 2. Incandescent radial Lichtenberg lightning fissures on the ground
	float crack_n = abs(fbm(dir * 7.5 + vec2(r * 5.0, strike_state * 1.2)) * 2.0 - 1.0);
	float cracks = pow(max(0.0, 1.0 - crack_n), 4.8) * smoothstep(0.88, 0.08, r);
	float crack_fade = envelope.z;

	// 3. Central blinding flash core
	float center_flash = exp(-r * 4.5) * envelope.w;

	vec3 col = ember_color.rgb * cracks * crack_fade * 1.3;
	col += shock_color.rgb * ring * 1.8;
	col += hot_color.rgb * (center_flash * 1.6 + cracks * center_flash * 2.0);

	float alpha = clamp((ring + cracks * crack_fade * 0.85 + center_flash) * smoothstep(1.0, 0.85, r), 0.0, 1.0);
	if (alpha < 0.008) {
		discard;
	}

	ALBEDO = col;
	EMISSION = col * 1.3;
	ALPHA = alpha;
}
