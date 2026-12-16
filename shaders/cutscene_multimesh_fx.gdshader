shader_type spatial;
render_mode unshaded, cull_back, depth_draw_opaque;

uniform float cutscene_time = 0.0;
uniform sampler2D albedo_tex : source_color, filter_nearest, repeat_disable;
uniform vec4 albedo_tint : source_color = vec4(1.0, 1.0, 1.0, 1.0);
uniform vec4 haze_color : source_color = vec4(0.0, 0.0, 0.0, 1.0);
uniform float haze_mix : hint_range(0.0, 1.0) = 0.0;
uniform float bob_amplitude = 0.0;
uniform float bob_frequency = 2.2;
uniform float wave_spatial_freq = 0.15;
uniform float variant_atlas : hint_range(0.0, 1.0) = 0.0;

varying float v_variant_idx;

void vertex() {
	if (variant_atlas > 0.5) {
		v_variant_idx = INSTANCE_CUSTOM.w;
	} else {
		v_variant_idx = 0.0;
	}
	float phase = INSTANCE_CUSTOM.x;
	float amp = bob_amplitude * INSTANCE_CUSTOM.y;
	float freq = bob_frequency * max(INSTANCE_CUSTOM.z, 0.25);
	float world_phase = (MODEL_MATRIX[3].x + MODEL_MATRIX[3].z) * wave_spatial_freq;
	VERTEX.y += sin(cutscene_time * freq + phase + world_phase) * amp;
}

void fragment() {
	vec2 uv = UV;
	if (variant_atlas > 0.5) {
		float vi = clamp(floor(v_variant_idx + 0.5), 0.0, 3.0);
		vec2 q_off = vec2(mod(vi, 2.0), floor(vi * 0.5));
		uv = (clamp(fract(uv), vec2(0.002), vec2(0.998)) + q_off) * 0.5;
	}
	vec4 tex = texture(albedo_tex, uv);
	ALBEDO = mix(tex.rgb * albedo_tint.rgb, haze_color.rgb, haze_mix);
}
