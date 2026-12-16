shader_type spatial;
render_mode unshaded, cull_disabled, depth_draw_never, blend_premul_alpha;

uniform float cutscene_time = 0.0;

uniform sampler2D base_tex : source_color, filter_linear_mipmap, repeat_enable;
uniform sampler2D noise_tex : filter_linear_mipmap, repeat_enable;
uniform float use_base_tex : hint_range(0.0, 1.0) = 0.0;
uniform float use_noise_tex : hint_range(0.0, 1.0) = 0.0;
uniform float invert_noise : hint_range(0.0, 1.0) = 0.0;
uniform float noise_contrast : hint_range(0.0, 1.0) = 0.0;

uniform vec2 uv_scale = vec2(1.0, 1.0);
uniform vec2 uv_scroll = vec2(0.0, 0.0);
uniform vec2 noise_scale = vec2(1.0, 1.0);
uniform vec2 noise_scroll = vec2(0.0, 0.0);
uniform float noise_distort : hint_range(0.0, 1.0) = 0.0;

uniform vec4 color_a : source_color = vec4(1.0, 0.85, 0.25, 1.0);
uniform vec4 color_b : source_color = vec4(1.0, 0.45, 0.05, 1.0);
uniform float ramp_power : hint_range(0.1, 8.0) = 1.0;

uniform float dissolve_cutoff : hint_range(-0.2, 1.2) = -0.2;
uniform float dissolve_softness : hint_range(0.001, 0.5) = 0.1;

uniform float fresnel_power : hint_range(0.1, 10.0) = 2.0;
uniform float fresnel_strength : hint_range(0.0, 4.0) = 0.0;
uniform float fresnel_invert : hint_range(0.0, 1.0) = 0.0;
uniform float fresnel_to_emission : hint_range(0.0, 1.0) = 0.0;
uniform float fresnel_base_alpha : hint_range(0.0, 1.0) = 0.0;
uniform float front_only : hint_range(0.0, 1.0) = 0.0;

uniform float radial_mode : hint_range(0.0, 1.0) = 0.0;
uniform float radial_twist : hint_range(-10.0, 10.0) = 0.0;
uniform float radial_inner : hint_range(0.0, 1.0) = 0.0;
uniform float radial_outer : hint_range(0.0, 1.0) = 1.0;
uniform float aura_mode : hint_range(0.0, 1.0) = 0.0;
uniform float uv_grad_alpha : hint_range(0.0, 1.0) = 0.0;

uniform float emission_boost : hint_range(0.0, 8.0) = 1.0;
uniform float opacity : hint_range(0.0, 1.0) = 1.0;
// 0.0 = standard alpha blend; 1.0 = pure additive (via blend_premul_alpha with ALPHA=0)
uniform float additive_mix : hint_range(0.0, 1.0) = 0.0;

// Rain streak mode (Milestone_03): wraps Y inside camera box using INSTANCE_CUSTOM
uniform float rain_speed = 0.0;
uniform float rain_box_height = 24.0;

void vertex() {
	if (rain_speed > 0.0) {
		float fall = mod(cutscene_time * rain_speed * max(INSTANCE_CUSTOM.y, 0.4) + INSTANCE_CUSTOM.x * rain_box_height, rain_box_height);
		VERTEX.y += (rain_box_height * 0.5) - fall;
	}
}

void fragment() {
	if (front_only > 0.5 && !FRONT_FACING) {
		discard;
	}
	vec2 uv = UV * uv_scale + uv_scroll * cutscene_time;
	if (radial_mode > 0.5) {
		vec2 p = UV - vec2(0.5);
		float r = length(p) * 2.0;
		float ang = atan(p.y, p.x) + r * radial_twist - cutscene_time * uv_scroll.x * 6.28318;
		uv = vec2(ang / 6.28318, r) * uv_scale + vec2(0.0, uv_scroll.y * cutscene_time);
	}

	float n = 1.0;
	if (use_noise_tex > 0.5) {
		vec2 nuv = UV * noise_scale + noise_scroll * cutscene_time;
		n = texture(noise_tex, nuv).r;
		if (noise_contrast > 0.5) {
			n = clamp((n - 0.36) / 0.32, 0.0, 1.0);
		}
		if (invert_noise > 0.5) {
			n = 1.0 - n;
		}
		uv += vec2(n - 0.5) * noise_distort;
	}

	vec4 btex = vec4(1.0);
	if (use_base_tex > 0.5) {
		btex = texture(base_tex, uv);
	}

	float grad_val = clamp(pow(use_noise_tex > 0.5 ? n : (use_base_tex > 0.5 ? btex.r : 0.5), ramp_power), 0.0, 1.0);
	vec3 col = mix(color_a.rgb, color_b.rgb, grad_val);
	if (use_base_tex > 0.5) {
		col *= btex.rgb;
	}

	float alpha = opacity * btex.a;
	if (use_noise_tex > 0.5 && dissolve_cutoff > -0.1) {
		alpha *= smoothstep(dissolve_cutoff, dissolve_cutoff + dissolve_softness, n);
	}

	if (fresnel_strength > 0.001) {
		float f = 1.0 - clamp(dot(normalize(NORMAL), normalize(VIEW)), 0.0, 1.0);
		f = pow(f, fresnel_power);
		if (fresnel_invert > 0.5) {
			f = 1.0 - f;
		}
		if (fresnel_to_emission > 0.5) {
			col += color_b.rgb * clamp(f * fresnel_strength, 0.0, 1.5);
		} else {
			alpha *= (fresnel_base_alpha + f * fresnel_strength);
		}
	}

	if (uv_grad_alpha > 0.5) {
		alpha *= smoothstep(0.027, 0.095, UV.x) * (1.0 - smoothstep(0.095, 1.0, UV.x));
	}

	if (aura_mode > 0.5) {
		float d = clamp(1.0 - length(UV - vec2(0.5)) * 2.0, 0.0, 1.0);
		float outer = pow(smoothstep(0.08, 0.64, d), 1.00);
		float core = pow(smoothstep(0.24, 0.86, d), 1.0) * 0.70;
		float n1 = smoothstep(0.30, 0.72, texture(noise_tex, UV * 7.89 + vec2(0.0, cutscene_time * 0.45)).r);
		float n2 = smoothstep(0.30, 0.72, texture(noise_tex, UV * 11.78 + vec2(0.0, cutscene_time * 0.72)).r);
		float n3 = smoothstep(0.20, 0.72, texture(noise_tex, (UV - vec2(0.5)) * 3.0).r);
		float n_mix = mix(0.84, 1.0, clamp(n1 * 0.55 + n2 * 0.25 + n3 * 0.20, 0.0, 1.0));
		alpha *= clamp(outer * n_mix * 0.88 + core, 0.0, 0.94);
	} else if (radial_mode > 0.5) {
		float r = length(UV - vec2(0.5)) * 2.0;
		float edge = pow(1.0 - smoothstep(0.18, radial_outer, r), 2.2) * smoothstep(0.0, max(radial_inner, 0.001), r + 0.001);
		alpha *= edge;
	}

	alpha = clamp(alpha, 0.0, 1.0);
	ALBEDO = col * emission_boost * alpha;
	ALPHA = alpha * (1.0 - additive_mix);
}
