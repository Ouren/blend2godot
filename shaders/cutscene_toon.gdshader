shader_type spatial;
render_mode cull_back, depth_draw_opaque, ambient_light_disabled;

uniform sampler2D albedo_tex : source_color, filter_nearest, repeat_enable;
uniform vec2 uv_scale = vec2(1.0, 1.0);
uniform vec2 uv_offset = vec2(0.0, 0.0);
uniform float uv_clip : hint_range(0.0, 1.0) = 0.0;
uniform float hyper_iris_mode : hint_range(0.0, 1.0) = 0.0;
uniform float unshaded_iris_mode : hint_range(0.0, 1.0) = 0.0;
uniform vec4 iris_uv_rect = vec4(0.27, 0.50, 0.35, 0.58);
uniform vec4 sclera_uv_rect = vec4(0.875, 0.558, 0.920, 0.608);
uniform vec3 iris_recolor_rgb = vec3(0.10, 0.85, 1.0);
uniform vec4 albedo_tint : source_color = vec4(1.0, 1.0, 1.0, 1.0);
uniform vec4 shadow_color = vec4(0.001, 0.002, 0.065, 1.0);
uniform float shadow_mix : hint_range(0.0, 1.0) = 0.50;
uniform float shadow_threshold : hint_range(-1.0, 2.0) = 0.523;
uniform float shadow_smoothness : hint_range(0.001, 0.5) = 0.015;
uniform float unshaded_mix : hint_range(0.0, 1.0) = 0.0;

uniform vec4 rim_color = vec4(0.275, 0.313, 0.353, 1.0);
uniform float rim_power : hint_range(0.5, 12.0) = 7.5;
uniform float rim_threshold : hint_range(0.0, 1.0) = 0.78;
uniform float rim_strength : hint_range(0.0, 4.0) = 0.0;

uniform vec4 flash_color : source_color = vec4(1.0, 1.0, 1.0, 1.0);
uniform float flash_amount : hint_range(0.0, 1.0) = 0.0;
uniform float emission_strength : hint_range(0.0, 8.0) = 0.0;
uniform float alpha_scissor : hint_range(0.0, 1.0) = 0.5;
uniform float silhouette_mode : hint_range(0.0, 1.0) = 0.0;

uniform float cutscene_time = 0.0;
uniform sampler2D noise_tex : filter_linear_mipmap, repeat_enable;
uniform float use_noise_ramp : hint_range(0.0, 1.0) = 0.0;
uniform float ocean_steps : hint_range(0.0, 1.0) = 0.0;
uniform vec2 noise_scale = vec2(28.0, 28.0);
uniform vec2 noise_scroll = vec2(0.015, 0.022);
uniform vec4 ramp_color_b : source_color = vec4(0.10, 0.68, 1.0, 1.0);
uniform float ramp_power : hint_range(0.1, 8.0) = 1.4;
uniform float variant_atlas : hint_range(0.0, 1.0) = 0.0;

varying vec3 v_shadow_mult;
varying float v_eff_unshaded;
varying float v_variant_idx;

void vertex() {
	if (variant_atlas > 0.5) {
		v_variant_idx = INSTANCE_CUSTOM.w;
	} else {
		v_variant_idx = 0.0;
	}
}

void fragment() {
	vec2 uv = UV * uv_scale + uv_offset;
	if (variant_atlas > 0.5) {
		float vi = clamp(floor(v_variant_idx + 0.5), 0.0, 3.0);
		vec2 q_off = vec2(mod(vi, 2.0), floor(vi * 0.5));
		uv = (clamp(fract(uv), vec2(0.002), vec2(0.998)) + q_off) * 0.5;
	}
	vec4 tex = texture(albedo_tex, uv);
	vec3 col = tex.rgb * albedo_tint.rgb;
	if (hyper_iris_mode > 0.5 && uv.x >= iris_uv_rect.x && uv.x <= iris_uv_rect.z && uv.y >= iris_uv_rect.y && uv.y <= iris_uv_rect.w) {
		// Recolor alternate-form iris pixels to configured glowing color
		if (tex.r > 0.14 && tex.r < 0.65 && tex.g < 0.22 && tex.b < 0.22 && tex.r > tex.g * 1.4) {
			col = iris_recolor_rgb;
		}
	}
	float out_alpha = tex.a;
	if (uv_clip > 0.5 && (uv.x < 0.0 || uv.x > 1.0 || uv.y < 0.0 || uv.y > 1.0)) {
		out_alpha = 0.0;
	}
	if (use_noise_ramp > 0.5) {
		if (ocean_steps > 0.5) {
			vec2 ouv = UV * (noise_scale * 2.2);
			float n1 = texture(noise_tex, ouv + noise_scroll * cutscene_time).r;
			float n2 = texture(noise_tex, ouv * 1.07 - noise_scroll * 0.7 * cutscene_time + vec2(0.37, 0.61)).r;
			float diff = abs(n1 - n2);
			// Blender MAT_ENV_Ocean 4-stop stepped Voronoi difference using scene ocean palette (Day/Night/Evening)
			float band = step(0.10, diff) * 0.30 + step(0.22, diff) * 0.35 + step(0.36, diff) * 0.35;
			col = mix(albedo_tint.rgb, ramp_color_b.rgb, clamp(band, 0.0, 1.0));
		} else {
			float n = texture(noise_tex, UV * noise_scale + noise_scroll * cutscene_time).r;
			col = mix(albedo_tint.rgb, ramp_color_b.rgb, clamp(pow(n, ramp_power), 0.0, 1.0));
		}
		out_alpha = 1.0;
	}
	col = mix(col, flash_color.rgb, flash_amount);

	float eff_unshaded = unshaded_mix;
	if (unshaded_iris_mode > 0.5) {
		bool in_pupil_box = (uv.x >= iris_uv_rect.x && uv.x <= iris_uv_rect.z && uv.y >= iris_uv_rect.y && uv.y <= iris_uv_rect.w);
		bool in_sclera_box = (uv.x >= sclera_uv_rect.x && uv.x <= sclera_uv_rect.z && uv.y >= sclera_uv_rect.y && uv.y <= sclera_uv_rect.w);
		if (in_pupil_box || in_sclera_box) {
			eff_unshaded = 1.0;
		}
	}
	v_eff_unshaded = eff_unshaded;

#if CURRENT_RENDERER == RENDERER_COMPATIBILITY
	vec3 col_lin = pow(max(col, vec3(0.0)), vec3(2.2));
	vec3 target_shadow_lin = mix(col_lin, shadow_color.rgb, shadow_mix);
	// DIFFUSE_LIGHT is accumulated in linear space in GL Compatibility, so Godot
	// encodes pow(col_lin * DIFFUSE_LIGHT, 1/2.2) back to sRGB automatically.
	v_shadow_mult = clamp(target_shadow_lin / max(col_lin, vec3(0.0005)), vec3(0.0), vec3(8.0));
	vec3 rim_col_out = pow(max(rim_color.rgb, vec3(0.0)), vec3(1.0 / 2.2));
#else
	vec3 col_lin = max(col, vec3(0.0));
	vec3 target_shadow_lin = mix(col_lin, shadow_color.rgb, shadow_mix);
	v_shadow_mult = clamp(target_shadow_lin / max(col_lin, vec3(0.0005)), vec3(0.0), vec3(8.0));
	vec3 rim_col_out = rim_color.rgb;
#endif

	float ndv = clamp(dot(normalize(NORMAL), normalize(VIEW)), 0.0, 1.0);
	float fresnel = pow(1.0 - ndv, rim_power);
	float rim_mask = smoothstep(rim_threshold, 1.0, fresnel);
	vec3 rim_emit = rim_col_out * (rim_mask * rim_strength);

	ALBEDO = mix(col, vec3(0.0), silhouette_mode);
	float emit_unshaded = (use_noise_ramp > 0.5) ? max(eff_unshaded, 1.0) : eff_unshaded;
	vec3 base_emit = col * (emit_unshaded + emission_strength);
	EMISSION = mix(base_emit + rim_emit, flash_color.rgb * max(1.0, emission_strength), silhouette_mode);
	ROUGHNESS = 1.0;
	SPECULAR = 0.0;
	ALPHA = out_alpha;
	ALPHA_SCISSOR_THRESHOLD = use_noise_ramp > 0.5 ? 0.0 : alpha_scissor;
}

void light() {
	float l_strength = max(LIGHT_COLOR.r, max(LIGHT_COLOR.g, LIGHT_COLOR.b)) / 3.14159265;
	float irradiance = max(dot(NORMAL, LIGHT), 0.0) * l_strength * ATTENUATION + 0.041;
	float lit = smoothstep(shadow_threshold - shadow_smoothness, shadow_threshold + shadow_smoothness, irradiance);
	vec3 mult = mix(v_shadow_mult, vec3(1.0), lit);
	vec3 contrib = mult * (1.0 - v_eff_unshaded) * (1.0 - silhouette_mode);
	DIFFUSE_LIGHT = max(DIFFUSE_LIGHT, contrib);
}
