shader_type spatial;
render_mode unshaded, cull_back, depth_draw_opaque;

uniform float cutscene_time = 0.0;
uniform sampler2D planet_tex : source_color, filter_linear_mipmap, repeat_enable;
uniform float use_baked_tex : hint_range(0.0, 1.0) = 0.0;

varying vec3 v_local_pos;

float hash3(vec3 p) {
	p = fract(p * vec3(0.1031, 0.1030, 0.0973));
	p += dot(p, p.yxz + 33.33);
	return fract((p.x + p.y) * p.z);
}

float noise3(vec3 p) {
	vec3 i = floor(p);
	vec3 f = fract(p);
	f = f * f * (3.0 - 2.0 * f);
	float n000 = hash3(i + vec3(0.0, 0.0, 0.0));
	float n100 = hash3(i + vec3(1.0, 0.0, 0.0));
	float n010 = hash3(i + vec3(0.0, 1.0, 0.0));
	float n110 = hash3(i + vec3(1.0, 1.0, 0.0));
	float n001 = hash3(i + vec3(0.0, 0.0, 1.0));
	float n101 = hash3(i + vec3(1.0, 0.0, 1.0));
	float n011 = hash3(i + vec3(0.0, 1.0, 1.0));
	float n111 = hash3(i + vec3(1.0, 1.0, 1.0));
	float nx00 = mix(n000, n100, f.x);
	float nx10 = mix(n010, n110, f.x);
	float nx01 = mix(n001, n101, f.x);
	float nx11 = mix(n011, n111, f.x);
	float nxy0 = mix(nx00, nx10, f.y);
	float nxy1 = mix(nx01, nx11, f.y);
	return mix(nxy0, nxy1, f.z);
}

float fbm3(vec3 p) {
	float v = 0.0;
	float a = 0.5;
	for (int i = 0; i < 4; i++) {
		v += a * noise3(p);
		p = p * 2.03 + vec3(1.7, 9.2, 4.3);
		a *= 0.5;
	}
	return v;
}

vec3 planet_ramp(float t) {
	// Calibrated Milestone_04 Planet ocean/continent ramp (linear RGB matching Standard MP4 cerulean/cyan Earth)
	vec3 c0 = vec3(0.08, 0.44, 0.88);
	vec3 c1 = vec3(0.12, 0.52, 0.92);
	vec3 c2 = vec3(0.18, 0.60, 0.94);
	vec3 c3 = vec3(0.24, 0.68, 0.94);
	vec3 c4 = vec3(0.26, 0.66, 0.78);
	vec3 c5 = vec3(0.38, 0.74, 0.84);
	vec3 c6 = vec3(0.56, 0.84, 0.92);
	vec3 c7 = vec3(0.80, 0.94, 0.99);
	if (t < 0.08) return mix(c0, c1, smoothstep(0.02, 0.08, t));
	if (t < 0.10) return mix(c1, c2, smoothstep(0.08, 0.10, t));
	if (t < 0.16) return mix(c2, c3, smoothstep(0.10, 0.16, t));
	if (t < 0.17) return mix(c3, c4, smoothstep(0.16, 0.17, t));
	if (t < 0.21) return mix(c4, c5, smoothstep(0.17, 0.21, t));
	if (t < 0.27) return mix(c5, c6, smoothstep(0.21, 0.27, t));
	return mix(c6, c7, smoothstep(0.27, 0.40, t));
}

void vertex() {
	v_local_pos = normalize(VERTEX);
}

void fragment() {
	if (use_baked_tex > 0.5) {
		vec3 surf_tex = texture(planet_tex, UV + vec2(cutscene_time * 0.002, 0.0)).rgb;
		float ndv_b = clamp(dot(normalize(NORMAL), normalize(VIEW)), 0.0, 1.0);
		float lw_b = pow(1.0 - ndv_b, 1.8);
		float rim_b = smoothstep(0.186, 0.295, lw_b);
		vec3 lit_b = mix(surf_tex, vec3(0.26, 0.74, 0.94), 0.26);
		vec3 col_b = lit_b + vec3(0.0, 0.45, 0.98) * (rim_b * 0.65);
		ALBEDO = clamp(col_b, vec3(0.0), vec3(1.0));
	} else {
	vec3 p = v_local_pos;
	// Broad continent mask
	float cont_mask = smoothstep(0.34, 0.64, fbm3(p * 2.4 + vec3(0.2, 0.0, 0.0)));
	// Detailed landmass height mapped into 0.02..0.40
	float detail_n = fbm3(p * 5.2 + vec3(1.1, 0.4, 2.3));
	float h = detail_n * 0.40 * mix(0.25, 1.0, cont_mask);
	vec3 ground = planet_ramp(h);

	// Soft pastel cyan atmospheric cloud bands across surface (horizontal latitude streaks matching Blender Scale [1, 2.48, 1] in glTF)
	vec3 p_cloud = p * vec3(1.0, 1.0, 2.48) + vec3(cutscene_time * 0.008, 0.0, 0.0);
	float streak_mask = smoothstep(0.36, 0.54, fbm3(p_cloud * 1.48 - vec3(0.76, 0.0, 0.0)));
	float streak_n = fbm3(p_cloud * 7.5);
	vec3 wisp_col = mix(vec3(0.46, 0.78, 0.90), vec3(0.76, 0.93, 0.98), smoothstep(0.42, 0.68, streak_n));
	float wisp_fac = smoothstep(0.38, 0.62, streak_n) * mix(0.35, 1.0, streak_mask);
	vec3 surf = mix(ground, wisp_col, clamp(wisp_fac * 0.72, 0.0, 1.0));

	// Layer Weight atmospheric rim glow
	float ndv = clamp(dot(normalize(NORMAL), normalize(VIEW)), 0.0, 1.0);
	float lw = pow(1.0 - ndv, 2.2);
	float rim = smoothstep(0.18, 0.48, lw);
	vec3 col = mix(surf, vec3(0.48, 0.84, 0.96), rim * 0.65);
	col = mix(col, vec3(0.78, 0.95, 1.0), smoothstep(0.45, 0.85, lw) * 0.35);

	ALBEDO = col;
	}
}
