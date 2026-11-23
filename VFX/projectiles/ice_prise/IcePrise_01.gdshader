shader_type spatial;
render_mode blend_mix, depth_draw_opaque, cull_back, diffuse_burley, specular_schlick_ggx;

uniform sampler2D screen_texture : hint_screen_texture, filter_linear_mipmap;
uniform sampler2D over_texture : hint_default_white, filter_linear_mipmap, repeat_enable;
uniform sampler2D under_texture : hint_default_white, filter_linear_mipmap, repeat_enable;
uniform sampler2D surface_normalmap : hint_normal, filter_linear_mipmap, repeat_enable;
uniform sampler2D roughness_map : hint_default_white, filter_linear_mipmap, repeat_enable;
uniform sampler2D ao_map : hint_default_white, filter_linear_mipmap, repeat_enable;
uniform sampler2D translucency_map : hint_default_white, filter_linear_mipmap, repeat_enable;

uniform vec4 top_color : source_color = vec4(0.76, 0.90, 0.98, 1.0);
uniform vec4 deep_color : source_color = vec4(0.18, 0.44, 0.68, 1.0);
uniform vec4 rim_color : source_color = vec4(0.92, 0.98, 1.0, 1.0);

uniform float depth : hint_range(0.0, 0.3) = 0.10;
uniform float normal_depth : hint_range(0.0, 2.0) = 1.15;
uniform float roughness : hint_range(0.0, 1.0) = 0.08;
uniform float metallic : hint_range(0.0, 1.0) = 0.0;
uniform float specular_strength : hint_range(0.0, 1.0) = 0.95;
uniform float refractive_index : hint_range(0.0, 0.2) = 0.055;
uniform float transparency : hint_range(0.0, 1.0) = 0.84;
uniform float fresnel_power : hint_range(0.5, 8.0) = 2.6;
uniform float frost_amount : hint_range(0.0, 1.0) = 0.24;
uniform float subsurface_strength : hint_range(0.0, 1.5) = 0.72;

varying vec3 local_pos;
varying vec3 view_dir_ts;

float blendOverlay_f(float base, float blend) {
	float branchless = step(base, 0.5);
	return (2.0 * base * blend) * branchless + (1.0 - 2.0 * (1.0 - base) * (1.0 - blend)) * (1.0 - branchless);
}

vec3 blendOverlay(vec3 base, vec3 blend) {
	return vec3(blendOverlay_f(base.r, blend.r), blendOverlay_f(base.g, blend.g), blendOverlay_f(base.b, blend.b));
}

void vertex() {
	local_pos = VERTEX;
	vec3 cam_pos_os = (inverse(MODELVIEW_MATRIX) * vec4(0.0, 0.0, 0.0, 1.0)).xyz;
	vec3 view_os = normalize(cam_pos_os - VERTEX);
	vec3 bitangent = cross(NORMAL, TANGENT);
	view_dir_ts = normalize(vec3(dot(view_os, TANGENT), dot(view_os, bitangent), dot(view_os, NORMAL)));
}

void fragment() {
	vec3 nm_sample = texture(surface_normalmap, UV).xyz;
	vec3 normal_ts = nm_sample * 2.0 - 1.0;
	NORMAL_MAP = nm_sample;
	NORMAL_MAP_DEPTH = normal_depth;

	// Parallax internal ice cracks (2-layer depth)
	vec2 parallax_uv_1 = UV + view_dir_ts.xy * (depth * 0.55) + normal_ts.xy * 0.035;
	vec2 parallax_uv_2 = UV + view_dir_ts.xy * depth + normal_ts.xy * 0.07;
	float crack_1 = texture(under_texture, parallax_uv_1).r;
	float crack_2 = texture(under_texture, parallax_uv_2).r;
	float internal_cracks = clamp(mix(crack_1, crack_2, 0.5), 0.0, 1.0);
	float sharp_cracks = smoothstep(0.35, 0.85, internal_cracks);

	// Screen-space refraction
	vec2 refract_uv = clamp(SCREEN_UV + normal_ts.xy * refractive_index, vec2(0.001), vec2(0.999));
	vec3 refracted_bg = texture(screen_texture, refract_uv).rgb;

	// Surface albedo & frost transition (sharp crystal tip, frosted tail)
	vec3 over_color = texture(over_texture, UV).rgb;
	float ao = texture(ao_map, UV).r;
	float rough_tex = texture(roughness_map, UV).r;
	float translucency = texture(translucency_map, UV).r;

	float view_dot = clamp(dot(normalize(NORMAL), normalize(VIEW)), 0.0, 1.0);
	float fresnel = pow(1.0 - view_dot, fresnel_power);
	float tail_frost = clamp((local_pos.y * 0.22 + 0.15) * frost_amount, 0.0, 1.0);
	float frost_mask = clamp(tail_frost + (1.0 - sharp_cracks) * 0.18, 0.0, 1.0);

	// Rich glacial core vs bright ice facet
	vec3 glacial_core = mix(deep_color.rgb, top_color.rgb, sharp_cracks * 0.75 + 0.25);
	vec3 ice_tint = blendOverlay(over_color, glacial_core) * mix(0.68, 1.05, ao);

	// Crisp refraction with strong crystal body readability
	vec3 crystal_body = mix(refracted_bg * mix(vec3(0.85), top_color.rgb, 0.55), ice_tint, 0.54 + frost_mask * 0.28);
	crystal_body = mix(crystal_body, rim_color.rgb, fresnel * 0.78);

	ALBEDO = crystal_body;
	ROUGHNESS = clamp(mix(roughness, 0.42, frost_mask) * mix(0.65, 1.15, rough_tex), 0.03, 0.75);
	METALLIC = metallic;
	SPECULAR = specular_strength;
	BACKLIGHT = deep_color.rgb * translucency * subsurface_strength;
	EMISSION = rim_color.rgb * (fresnel * 0.38 + sharp_cracks * 0.12) + deep_color.rgb * 0.08;

	ALPHA = clamp(mix(transparency, 0.98, fresnel * 0.8 + frost_mask * 0.3), 0.25, 0.99);
}
