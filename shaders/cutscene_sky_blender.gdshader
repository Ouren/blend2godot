shader_type spatial;
render_mode unshaded, cull_disabled, depth_draw_opaque;

uniform sampler2D sky_tex : source_color, filter_linear_mipmap, repeat_enable;
// 0 = Day (Milestone_01 / JourneyMode), 1 = Evening (Milestone_02), 2 = Night (Milestone_03), 3 = Baked Equirectangular
uniform int sky_preset = 0;
uniform float flip_v = 0.0;
uniform float saturation = 1.15;

varying vec3 v_sky_dir;

void vertex() {
	v_sky_dir = normalize(VERTEX);
}

vec3 adjust_saturation(vec3 c, float sat) {
	float luma = dot(c, vec3(0.2126, 0.7152, 0.0722));
	return clamp(mix(vec3(luma), c, sat), vec3(0.0), vec3(1.0));
}

float hash21(vec2 p) {
	p = fract(p * vec2(127.1, 311.7));
	p += dot(p, p + 45.32);
	return fract(p.x * p.y);
}

float vnoise(vec2 p) {
	vec2 i = floor(p);
	vec2 f = fract(p);
	f = f * f * (3.0 - 2.0 * f);
	float a = hash21(i);
	float b = hash21(i + vec2(1.0, 0.0));
	float c = hash21(i + vec2(0.0, 1.0));
	float d = hash21(i + vec2(1.0, 1.0));
	return mix(mix(a, b, f.x), mix(c, d, f.x), f.y);
}

void fragment() {
	if (sky_preset == 3) {
		vec3 d = normalize(v_sky_dir);
		float u = fract(atan(d.z, d.x) / 6.28318530718 + 0.5);
		float v = clamp(acos(clamp(d.y, -1.0, 1.0)) / 3.14159265359, 0.001, 0.999);
		vec2 eq_uv = vec2(u, v);
		vec2 eq_uv_alt = vec2(fract(u + 0.5), v);
		vec2 dx1 = dFdx(eq_uv);
		vec2 dx2 = dFdx(eq_uv_alt);
		vec2 dy1 = dFdy(eq_uv);
		vec2 dy2 = dFdy(eq_uv_alt);
		vec2 ddx = (abs(dx1.x) < abs(dx2.x)) ? dx1 : dx2;
		vec2 ddy = (abs(dy1.x) < abs(dy2.x)) ? dy1 : dy2;
		ALBEDO = textureGrad(sky_tex, eq_uv, ddx, ddy).rgb;
	} else {
		vec2 uv = vec2(UV.x * 2.0, flip_v > 0.5 ? (1.0 - UV.y) : UV.y);
		vec3 tex_lin = texture(sky_tex, uv).rgb;
		// v_bl = 0 at horizon/bottom, 1 at zenith (Eniroment_Sky.glb has UV.y=0.98 bottom, 0.12 zenith)
		float v_bl = clamp(1.0 - UV.y, 0.0, 1.0);
		// Convert linear luminance back to perceptual ~0..1 for Blender ColorRamp matching
		float tex_luma = clamp(pow(max(dot(tex_lin, vec3(0.299, 0.587, 0.114)), 0.0), 1.0 / 2.2), 0.0, 1.0);

		vec3 col = tex_lin;
		if (sky_preset == 0) {
			// Milestone_01 / JourneyMode_Start: preserve crisp Fading_Sky-Blue_04 cloud shapes + soft powder-blue sky & horizon haze
			float horizon_band = 1.0 - smoothstep(0.0, 0.28, v_bl);
			vec3 sky_soft = adjust_saturation(tex_lin, 0.78);
			sky_soft = mix(sky_soft, vec3(0.42, 0.72, 0.90), horizon_band * 0.25);
			col = mix(sky_soft, vec3(0.82, 0.90, 0.95), smoothstep(0.74, 0.90, tex_luma) * 0.35);
		} else if (sky_preset == 1) {
			// Milestone_02: MAT_ENV_Sky_01 Evening node graph (Color Ramp.001 + .002 + wispy procedural cloud contrast)
			float g_mid = clamp((v_bl - 0.08) / 0.36, 0.0, 1.0);
			float g_top = clamp((v_bl - 0.38) / 0.52, 0.0, 1.0);
			vec3 sky_ramp = mix(vec3(0.95, 0.46, 0.46), vec3(0.32, 0.32, 0.96), smoothstep(0.0, 1.0, g_mid));
			sky_ramp = mix(sky_ramp, vec3(0.08, 0.07, 0.42), smoothstep(0.0, 1.0, g_top));

			float wisp = vnoise(uv * vec2(7.0, 4.0)) * 0.65 + vnoise(uv * vec2(16.0, 9.0) + vec2(3.1, 1.7)) * 0.35;
			float cloud_density = clamp(tex_luma * 0.72 + wisp * 0.36 - 0.12, 0.0, 1.0);
			float cloud_mask = smoothstep(0.42, 0.78, cloud_density);
			vec3 cloud_col = mix(vec3(1.0, 0.58, 0.35), vec3(0.90, 0.96, 0.42), smoothstep(0.66, 0.90, cloud_density));

			vec3 base_eve = mix(sky_ramp, mix(tex_lin, sky_ramp, 0.45), 0.52);
			col = mix(base_eve, cloud_col, cloud_mask * (0.45 + 0.35 * (1.0 - g_top)));
		} else {
			// Milestone_03: MAT_ENV_Sky_01 Night node graph + streaked Cloud_Shader-style storm clouds
			float cloud_tex = smoothstep(0.16, 0.38, tex_luma);
			vec2 s_uv1 = uv * vec2(2.5, 11.0);
			vec2 s_uv2 = uv * vec2(6.0, 22.0) + vec2(2.3, 4.1);
			float s_comb = vnoise(s_uv1) * vnoise(s_uv2);
			float s_mask = smoothstep(0.20, 0.44, s_comb);
			vec2 s_off = vec2(-0.015, 0.012);
			float s_shad = smoothstep(0.20, 0.44, vnoise(s_uv1 - s_off * vec2(2.5, 11.0)) * vnoise(s_uv2 - s_off * vec2(6.0, 22.0)));
			float active_sh = s_shad * (1.0 - s_mask);

			vec3 base_night = mix(vec3(0.025, 0.025, 0.038), vec3(0.085, 0.085, 0.115), clamp(v_bl * 1.35, 0.0, 1.0));
			vec3 storm_streak = mix(vec3(0.015, 0.015, 0.025), mix(vec3(0.11, 0.105, 0.125), vec3(0.22, 0.21, 0.23), s_mask), s_mask / max(s_mask + active_sh, 0.001));
			float storm_fac = clamp(max(s_mask, s_shad * 0.55) * 0.72 + cloud_tex * 0.28, 0.0, 1.0);
			col = mix(base_night, max(tex_lin * 0.75, storm_streak), storm_fac);
		}

		ALBEDO = adjust_saturation(col, saturation);
	}
}
