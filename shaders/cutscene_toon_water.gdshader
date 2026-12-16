shader_type spatial;
render_mode unshaded, depth_draw_opaque;

// Sandboxed GL Compatibility / WebGL2 port of res://Assets/Shaders/ToonWater.gdshader
// Uses the exact repo water textures & panning/mixing formula with deterministic
// cutscene_time, fixed UV.y * plane_scale.y, and opaque depth draw (avoiding Vulkan
// depth_texture NDC [0,1] shore_mask=1.0 overflow and per-frame depth copies).

uniform float cutscene_time = 0.0;
uniform sampler2D water_texture : repeat_enable, source_color, hint_default_white;
uniform sampler2D deep_water_texture : repeat_enable, source_color, hint_default_white;
uniform sampler2D wave_displacement_map : repeat_enable, hint_default_white;

uniform float deep_scale = 1.0;
uniform float foam_scale = 1.0;

uniform vec4 base_water_color : source_color;
uniform vec4 deep_water_color : source_color;
uniform vec4 foam_color : source_color;

uniform float wave_scale = 0.05;
uniform float wave_speed = 0.01;
uniform vec2 foam_pan_speed = vec2(0.0, 0.05);
uniform vec2 deep_pan_speed = vec2(0.02, 0.02);
uniform vec3 plane_scale = vec3(1.0, 1.0, 1.0);
uniform float topdown_darken : hint_range(0.0, 1.0) = 0.0;

void fragment() {
	vec2 scaledUV = vec2(UV.x * plane_scale.x, UV.y * plane_scale.y);

	vec2 distortionUV = scaledUV;
	distortionUV.y += cutscene_time * wave_speed;
	vec2 wave_offset = texture(wave_displacement_map, distortionUV).rg * wave_scale;

	vec2 foamUV = (scaledUV + wave_offset) * foam_scale + cutscene_time * foam_pan_speed;
	float foam_mix_value = texture(water_texture, foamUV).r;
	vec4 water_and_foam_color = mix(base_water_color, foam_color, foam_mix_value);

	vec2 deepUV = (scaledUV + wave_offset) * deep_scale + cutscene_time * deep_pan_speed;
	float deep_noise = texture(deep_water_texture, deepUV).r;
	vec4 base_color = mix(water_and_foam_color, deep_water_color, deep_noise);
	float ndv = abs(dot(normalize(NORMAL), normalize(VIEW)));
	float td = smoothstep(0.42, 0.70, ndv) * topdown_darken;
	vec3 td_mult = clamp(vec3(1.0 - td * 0.45, 1.0 - td * 0.85, 1.0 - td * 0.65), vec3(0.0), vec3(1.0));

	ALBEDO = base_color.rgb * td_mult;
}
