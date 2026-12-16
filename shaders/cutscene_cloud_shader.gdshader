shader_type spatial;
render_mode blend_mix, depth_draw_never, cull_disabled, unshaded;

// Sandboxed GL Compatibility / WebGL2 port of res://Assets/Shaders/Cloud_Shader.gdshader
// Uses deterministic cutscene_time and drops Vulkan depth_texture fade for clean WebGL2 parity.

uniform float cutscene_time = 0.0;
uniform sampler2D noise_texture1 : repeat_enable, filter_linear_mipmap;
uniform sampler2D noise_texture2 : repeat_enable, filter_linear_mipmap;

uniform vec2 noise1_scale = vec2(2.0, 6.0);
uniform vec2 noise2_scale = vec2(5.0, 14.0);
uniform vec2 noise1_pan_speed = vec2(0.004, 0.001);
uniform vec2 noise2_pan_speed = vec2(0.010, -0.002);

uniform float cloud_threshold : hint_range(0.0, 1.0) = 0.30;
uniform float cloud_smoothness : hint_range(0.01, 1.0) = 0.16;
uniform vec2 shadow_offset = vec2(-0.015, 0.012);
uniform vec4 shadow_color : source_color = vec4(0.18, 0.30, 0.45, 0.45);
uniform vec4 color_a : source_color = vec4(0.68, 0.88, 0.98, 1.0);
uniform vec4 color_b : source_color = vec4(0.95, 0.98, 1.0, 1.0);
uniform float opacity : hint_range(0.0, 1.0) = 0.45;
uniform sampler2D baked_tex : source_color, filter_linear_mipmap, repeat_enable;
uniform float use_baked_tex : hint_range(0.0, 1.0) = 0.0;

void fragment() {
	if (use_baked_tex > 0.5) {
		vec4 c_b = texture(baked_tex, UV + vec2(cutscene_time * 0.004, 0.0));
		ALBEDO = c_b.rgb;
		ALPHA = clamp(c_b.a * opacity, 0.0, 1.0);
	} else {
	vec2 uv1 = UV * noise1_scale + cutscene_time * noise1_pan_speed;
	vec2 uv2 = UV * noise2_scale + cutscene_time * noise2_pan_speed;
	float combined_noise = texture(noise_texture1, uv1).r * texture(noise_texture2, uv2).r;
	float alpha_mask = smoothstep(cloud_threshold, cloud_threshold + cloud_smoothness, combined_noise);

	vec2 uv1_s = (UV - shadow_offset) * noise1_scale + cutscene_time * noise1_pan_speed;
	vec2 uv2_s = (UV - shadow_offset) * noise2_scale + cutscene_time * noise2_pan_speed;
	float combined_s = texture(noise_texture1, uv1_s).r * texture(noise_texture2, uv2_s).r;
	float shadow_mask = smoothstep(cloud_threshold, cloud_threshold + cloud_smoothness, combined_s);

	vec3 ramp_col = mix(color_a.rgb, color_b.rgb, smoothstep(cloud_threshold, min(1.0, cloud_threshold + cloud_smoothness * 2.2), combined_noise));
	float active_shadow = shadow_mask * (1.0 - alpha_mask);
	vec3 final_col = mix(shadow_color.rgb, ramp_col, alpha_mask / max(alpha_mask + active_shadow, 0.001));
	float final_alpha = clamp(max(alpha_mask, shadow_mask * shadow_color.a) * opacity, 0.0, 1.0);

	ALBEDO = final_col;
	ALPHA = final_alpha;
	}
}
