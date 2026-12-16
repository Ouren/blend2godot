shader_type spatial;
render_mode unshaded, cull_disabled, depth_draw_opaque;

uniform float cutscene_time = 0.0;
uniform sampler2D atlas_tex : source_color, filter_linear, repeat_disable;
uniform vec4 albedo_tint : source_color = vec4(1.0, 1.0, 1.0, 1.0);
uniform vec4 haze_color : source_color = vec4(0.0, 0.0, 0.0, 1.0);
uniform float haze_mix : hint_range(0.0, 1.0) = 0.0;
uniform float bob_amplitude = 0.35;
uniform float bob_frequency = 2.2;
uniform float wave_spatial_freq = 0.15;
uniform vec2 atlas_grid = vec2(4.0, 3.0);
uniform float alpha_scissor = 0.20;

varying flat float v_cell_idx;
varying flat float v_flip_x;

void vertex() {
	v_cell_idx = INSTANCE_CUSTOM.w;
	v_flip_x = step(3.1, INSTANCE_CUSTOM.x);

	float phase = INSTANCE_CUSTOM.x;
	float amp = bob_amplitude * INSTANCE_CUSTOM.y;
	float freq = bob_frequency * max(INSTANCE_CUSTOM.z, 0.25);
	float world_phase = (MODEL_MATRIX[3].x + MODEL_MATRIX[3].z) * wave_spatial_freq;
	float bob = sin(cutscene_time * freq + phase + world_phase) * amp;

	vec3 scl = vec3(
		length(MODEL_MATRIX[0].xyz),
		length(MODEL_MATRIX[1].xyz),
		length(MODEL_MATRIX[2].xyz)
	);
	vec3 bob_view = (VIEW_MATRIX * vec4(0.0, bob * scl.y, 0.0, 0.0)).xyz;
	MODELVIEW_MATRIX[0] = vec4(scl.x, 0.0, 0.0, 0.0);
	MODELVIEW_MATRIX[1] = vec4(0.0, scl.y, 0.0, 0.0);
	MODELVIEW_MATRIX[2] = vec4(0.0, 0.0, scl.z, 0.0);
	MODELVIEW_MATRIX[3].xyz += bob_view;
}

void fragment() {
	float idx = floor(v_cell_idx + 0.5);
	float col = mod(idx, atlas_grid.x);
	float row = floor(idx / atlas_grid.x);
	vec2 local_uv = clamp(UV, vec2(0.01), vec2(0.99));
	local_uv.x = mix(local_uv.x, 1.0 - local_uv.x, v_flip_x);
	vec2 cell_uv = (vec2(col, row) + local_uv) / atlas_grid;
	vec4 tex = texture(atlas_tex, cell_uv);
	ALPHA = tex.a;
	ALPHA_SCISSOR_THRESHOLD = alpha_scissor;
	ALBEDO = mix(tex.rgb * albedo_tint.rgb, haze_color.rgb, haze_mix);
}
