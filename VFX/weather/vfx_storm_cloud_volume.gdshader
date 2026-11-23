shader_type spatial;
render_mode unshaded, blend_mix, cull_front, depth_draw_never, depth_test_disabled, fog_disabled;

uniform sampler3D density_noise : repeat_enable, filter_linear;
uniform sampler2D depth_texture : hint_depth_texture, repeat_disable, filter_nearest;

uniform float effect_time = 0.0;
uniform vec3 box_half_size = vec3(5.6, 2.6, 5.6);
uniform float formation : hint_range(0.0, 1.0) = 1.0;
uniform float optical_density : hint_range(0.5, 10.0) = 5.6;
uniform int march_steps = 36;

uniform vec4 cloud_belly_color : source_color = vec4(0.032, 0.038, 0.052, 1.0);
uniform vec4 cloud_crown_color : source_color = vec4(0.24, 0.27, 0.34, 1.0);
uniform vec4 moon_rim_color : source_color = vec4(0.42, 0.48, 0.62, 1.0);
uniform vec4 lightning_core_color : source_color = vec4(1.35, 2.05, 3.6, 1.0);
uniform vec4 lightning_scatter_color : source_color = vec4(0.22, 0.58, 2.05, 1.0);

uniform vec3 internal_flash_pos = vec3(0.0, -0.35, 0.0);
uniform float internal_flash_energy : hint_range(0.0, 4.0) = 0.0;
uniform float ambient_charge : hint_range(0.0, 1.5) = 0.38;

varying vec3 local_position;
varying mat4 world_to_local;

void vertex() {
	local_position = VERTEX;
	world_to_local = inverse(MODEL_MATRIX);
}

// Multi-lobe cumulonimbus thunderhead density field (flat brooding base + cauliflower billowing crown)
float cloud_density(vec3 p) {
	if (formation <= 0.005) {
		return 0.0;
	}
	float scale_f = mix(0.42, 1.0, smoothstep(0.0, 1.0, formation));
	vec3 q = p / scale_f;

	// Gentle swirling vortex around Y axis
	float ang = effect_time * 0.14 - q.y * 0.12;
	float cs = cos(ang);
	float sn = sin(ang);
	vec3 rq = vec3(q.x * cs - q.z * sn, q.y, q.x * sn + q.z * cs);

	// 5 overlapping billowing cumulonimbus lobes (central towering dome + 4 asymmetric shoulders)
	float d0 = length((rq - vec3(0.0, 0.25, 0.0)) / vec3(2.85, 1.75, 2.75));
	float d1 = length((rq - vec3(2.05, -0.15, 0.75)) / vec3(2.25, 1.25, 2.05));
	float d2 = length((rq - vec3(-1.95, 0.05, -0.85)) / vec3(2.35, 1.35, 2.15));
	float d3 = length((rq - vec3(-0.75, -0.20, 1.85)) / vec3(2.10, 1.18, 1.95));
	float d4 = length((rq - vec3(0.95, 0.45, -1.65)) / vec3(1.95, 1.40, 1.85));
	float base_sdf = min(min(d0, d1), min(min(d2, d3), d4));

	// Flatten rain-laden storm belly smoothly around y = -1.25
	float belly_cut = smoothstep(-1.65, -0.55, q.y);
	float crown_cut = 1.0 - smoothstep(1.35, 2.35, q.y);

	// Three-octave 3D turbulence noise for dramatic cauliflower cumulonimbus silhouettes
	vec3 uvw1 = rq * 0.14 + vec3(effect_time * 0.028, -effect_time * 0.015, effect_time * 0.022);
	vec3 uvw2 = rq * 0.32 + vec3(-effect_time * 0.042, effect_time * 0.02, -effect_time * 0.035);
	vec3 uvw3 = rq * 0.62 + vec3(effect_time * 0.035, effect_time * 0.025, -effect_time * 0.04);
	float n1 = texture(density_noise, uvw1).r;
	float n2 = texture(density_noise, uvw2).r;
	float n3 = texture(density_noise, uvw3).r;
	float billow = n1 * 0.54 + n2 * 0.30 + n3 * 0.16;

	// Erode cloud edge as formation drops during Stage 1/4
	float erosion = mix(0.64, 0.28, formation);
	float shape = (1.0 - base_sdf) + (billow - 0.48) * 0.96;
	float dens = smoothstep(erosion, erosion + 0.42, shape) * belly_cut * crown_cut;
	return dens * smoothstep(0.0, 0.22, formation);
}

void fragment() {
	vec3 camera_local = (world_to_local * vec4(CAMERA_POSITION_WORLD, 1.0)).xyz;
	vec3 direction = normalize(local_position - camera_local);
	if (PROJECTION_MATRIX[3][3] > 0.5) {
		direction = normalize((world_to_local * vec4(-INV_VIEW_MATRIX[2].xyz, 0.0)).xyz);
		camera_local = local_position - direction * 24.0;
	}

	vec3 inv_ray = 1.0 / (direction + vec3(1e-6));
	vec3 t0 = (-box_half_size - camera_local) * inv_ray;
	vec3 t1 = (box_half_size - camera_local) * inv_ray;
	vec3 lo = min(t0, t1);
	vec3 hi = max(t0, t1);
	float start = max(max(lo.x, lo.y), max(lo.z, 0.0));
	float finish = min(min(hi.x, hi.y), hi.z);

	// Depth-buffer intersection so cloud clips cleanly against solid scene geometry
	float depth = texture(depth_texture, SCREEN_UV).r;
	vec4 scene_view = INV_PROJECTION_MATRIX * vec4(SCREEN_UV * 2.0 - 1.0, depth, 1.0);
	scene_view /= max(scene_view.w, 1e-5);
	vec3 scene_local = (world_to_local * INV_VIEW_MATRIX * scene_view).xyz;
	finish = min(finish, dot(scene_local - camera_local, direction));

	if (finish <= start) {
		discard;
	}

	float step_size = (finish - start) / float(march_steps);
	float jitter = fract(sin(dot(FRAGCOORD.xy, vec2(12.9898, 78.233))) * 43758.5453);
	vec3 moon_dir = normalize(vec3(0.35, 0.88, -0.32));

	// Two drifting ambient internal electric charge pockets inside the cloud belly
	vec3 amb_pos_a = vec3(sin(effect_time * 1.9) * 1.6, -0.35, cos(effect_time * 1.5) * 1.4);
	vec3 amb_pos_b = vec3(cos(effect_time * 2.3 + 2.1) * 1.8, -0.15, sin(effect_time * 1.7 + 1.2) * 1.5);
	float amb_pulse_a = 0.45 + 0.55 * pow(max(0.0, sin(effect_time * 9.5) * sin(effect_time * 4.3)), 2.0);
	float amb_pulse_b = 0.40 + 0.60 * pow(max(0.0, cos(effect_time * 11.2 + 1.4) * sin(effect_time * 5.7)), 2.0);

	vec3 accum_color = vec3(0.0);
	float transmittance = 1.0;

	for (int i = 0; i < 48; i++) {
		if (i >= march_steps || transmittance < 0.02) {
			break;
		}
		vec3 p = camera_local + direction * (start + (float(i) + jitter) * step_size);
		float d = cloud_density(p);
		if (d > 0.004) {
			// 1. Directional moonlight & Beer-Lambert top-down self-shadowing
			float up_shadow = cloud_density(p + moon_dir * 0.95) * 0.65 + cloud_density(p + moon_dir * 2.0) * 0.35;
			float height_grad = smoothstep(-1.3, 1.5, p.y);
			float lit_top = exp(-up_shadow * optical_density * 1.35);
			vec3 base_cloud = mix(cloud_belly_color.rgb, cloud_crown_color.rgb, height_grad * 0.72 + lit_top * 0.35);
			base_cloud += moon_rim_color.rgb * lit_top * height_grad * 0.22;

			// 2. Dramatic localized 3D internal volumetric lightning scattering through dark cloud crevices
			vec3 to_flash = internal_flash_pos - p;
			float flash_dist = length(to_flash);
			vec3 flash_dir = to_flash / max(flash_dist, 0.001);
			float flash_shadow = cloud_density(p + flash_dir * min(flash_dist * 0.45, 0.85));
			float flash_att = exp(-flash_dist * 0.72) * exp(-flash_shadow * 1.45);
			vec3 strike_light = mix(lightning_scatter_color.rgb, lightning_core_color.rgb, exp(-flash_dist * 1.1)) * internal_flash_energy * flash_att;

			// 3. Subtle continuous internal storm-belly blue-white electric churn in deep crevices
			float d_amb_a = length(p - amb_pos_a);
			float d_amb_b = length(p - amb_pos_b);
			float amb_glow = (exp(-d_amb_a * 1.35) * amb_pulse_a + exp(-d_amb_b * 1.35) * amb_pulse_b) * ambient_charge;
			vec3 churn_light = lightning_scatter_color.rgb * amb_glow * 0.48;

			vec3 sample_radiance = base_cloud + strike_light + churn_light;
			float alpha = 1.0 - exp(-d * step_size * optical_density);
			accum_color += transmittance * alpha * sample_radiance;
			transmittance *= (1.0 - alpha);
		}
	}

	float final_alpha = clamp(1.0 - transmittance, 0.0, 1.0);
	if (final_alpha < 0.006) {
		discard;
	}
	vec3 out_col = accum_color / max(final_alpha, 0.001);
	ALBEDO = out_col;
	ALPHA = final_alpha;
}
