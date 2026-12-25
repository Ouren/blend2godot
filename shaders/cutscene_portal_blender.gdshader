shader_type spatial;
render_mode unshaded, cull_disabled, depth_draw_never, blend_premul_alpha;

uniform float cutscene_time = 0.0;
// 0 = Portal_Main, 1 = Portal_Spiral, 2 = Portal_Spiral.001, 3 = Portal_Spiral.002
uniform int portal_layer = 0;
uniform sampler2D noise_tex : filter_linear_mipmap, repeat_enable;
uniform sampler2D portal_tex : source_color, filter_linear_mipmap, repeat_enable;
uniform float use_baked_tex : hint_range(0.0, 1.0) = 0.0;
uniform float opacity : hint_range(0.0, 1.0) = 1.0;
uniform float emission_boost : hint_range(0.0, 4.0) = 1.0;

float hash2(vec2 p) {
	p = fract(p * vec2(123.34, 456.21));
	p += dot(p, p + 45.32);
	return fract(p.x * p.y);
}

float voronoi_dist(vec2 uv) {
	vec2 n = floor(uv);
	vec2 f = fract(uv);
	float md = 8.0;
	for (int j = -1; j <= 1; j++) {
		for (int i = -1; i <= 1; i++) {
			vec2 g = vec2(float(i), float(j));
			float h1 = hash2(n + g);
			float h2 = hash2(n + g + vec2(17.1, 31.7));
			vec2 r = g + vec2(h1, h2) - f;
			float d = dot(r, r);
			md = min(md, d);
		}
	}
	return sqrt(md);
}

void fragment() {
	if (use_baked_tex > 0.5) {
		if (portal_layer == 0) {
			vec4 tb = texture(portal_tex, UV);
			float rad_b = clamp(1.0 - length(UV - vec2(0.5)), 0.0, 1.0);
			float ab = clamp(opacity * smoothstep(0.05, 0.45, rad_b), 0.0, 1.0);
			ALBEDO = clamp(tb.rgb * emission_boost, vec3(0.0), vec3(1.0)) * ab;
			ALPHA = ab;
		} else {
			vec4 ts = texture(portal_tex, UV);
			float ab_s = clamp(ts.a * opacity, 0.0, 1.0);
			ALBEDO = clamp(ts.rgb * emission_boost, vec3(0.0), vec3(1.0)) * ab_s;
			ALPHA = ab_s;
		}
	} else {
	vec2 p = UV - vec2(0.5);
	float rad = clamp(1.0 - length(p), 0.0, 1.0);

	if (portal_layer == 0) {
		// Blender Portal_Main: deep sapphire-indigo eye rimmed by magenta plasma
		vec3 core_col = vec3(0.04, 0.03, 0.22);
		if (rad < 0.45) {
			core_col = mix(vec3(0.02, 0.04, 0.22), vec3(0.24, 0.025, 0.28), smoothstep(0.10, 0.45, rad));
		} else if (rad < 0.78) {
			core_col = mix(vec3(0.24, 0.025, 0.28), vec3(0.62, 0.06, 0.48), smoothstep(0.45, 0.78, rad));
		} else {
			core_col = mix(vec3(0.62, 0.06, 0.48), vec3(0.84, 0.44, 0.78), smoothstep(0.78, 1.0, rad));
		}

		float v1 = voronoi_dist(UV * 15.0);
		float s1 = 1.0 - smoothstep(0.01, 0.17, v1);
		float ring = smoothstep(0.65, 0.93, rad) * 0.08;
		float v2 = voronoi_dist(UV * 3.7);
		float s2 = 1.0 - smoothstep(0.18, 0.48, v2);
		vec3 stars = vec3(0.75, 0.28, 0.78) * s1 * ring * 6.0 + core_col * (0.45 + 0.55 * s2);

		float alpha = clamp(opacity * smoothstep(0.05, 0.45, rad), 0.0, 1.0);
		ALBEDO = (core_col + stars * 0.55) * alpha;
		ALPHA = alpha;
	} else {
		// Disc UVs on Cylinder* have UV.y in [0.0 (inner r=0.27) .. 0.5 (outer r=1.0)]
		float rad_u = clamp(UV.y * 2.0, 0.0, 1.0);
		float scl = (portal_layer == 1) ? 1.0 : ((portal_layer == 2) ? 1.8 : 2.6);
		float speed = (portal_layer == 1) ? 0.12 : ((portal_layer == 2) ? -0.18 : 0.24);
		vec2 nuv = vec2(UV.x * scl * 2.5 + rad_u * 1.6 - cutscene_time * speed, rad_u * scl * 2.0 - cutscene_time * speed * 0.5);
		float n1 = texture(noise_tex, nuv).r;
		float n2 = texture(noise_tex, nuv * 1.8 + vec2(-cutscene_time * 0.08, cutscene_time * 0.06)).r;
		float nf = clamp(n1 * 0.65 + n2 * 0.35, 0.0, 1.0);

		float band = 0.0;
		float n_alpha = 0.0;
		float alpha_scale = 0.85;
		vec3 col = vec3(0.0);

		if (portal_layer == 1) {
			band = smoothstep(0.0, 0.12, rad_u) * (1.0 - smoothstep(0.45, 0.98, rad_u));
			n_alpha = smoothstep(0.10, 0.52, nf);
			alpha_scale = 0.86;
			if (nf < 0.54) {
				col = mix(vec3(0.06, 0.025, 0.28), vec3(0.68, 0.06, 0.58), smoothstep(0.20, 0.54, nf));
			} else {
				col = mix(vec3(0.68, 0.06, 0.58), vec3(0.94, 0.68, 0.92), smoothstep(0.54, 0.80, nf));
			}
		} else if (portal_layer == 2) {
			band = smoothstep(0.02, 0.16, rad_u) * (1.0 - smoothstep(0.48, 0.98, rad_u));
			n_alpha = smoothstep(0.14, 0.58, nf);
			alpha_scale = 0.80;
			if (nf < 0.56) {
				col = mix(vec3(0.05, 0.02, 0.26), vec3(0.44, 0.08, 0.54), smoothstep(0.22, 0.56, nf));
			} else {
				col = mix(vec3(0.44, 0.08, 0.54), vec3(0.84, 0.52, 0.90), smoothstep(0.56, 0.82, nf));
			}
		} else {
			band = smoothstep(0.04, 0.20, rad_u) * (1.0 - smoothstep(0.52, 0.98, rad_u));
			n_alpha = smoothstep(0.16, 0.64, nf);
			alpha_scale = 0.74;
			col = mix(vec3(0.04, 0.015, 0.22), vec3(0.20, 0.05, 0.44), smoothstep(0.30, 0.72, nf));
		}

		float a = clamp(opacity * n_alpha * band, 0.0, 1.0);
		ALBEDO = col * a;
		ALPHA = a * alpha_scale;
	}
	}
}
