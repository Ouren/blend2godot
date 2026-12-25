shader_type spatial;
render_mode unshaded, cull_disabled, depth_draw_opaque;

uniform sampler2D space_tex : source_color, filter_linear_mipmap, repeat_enable;
uniform float use_baked_tex : hint_range(0.0, 1.0) = 0.0;
uniform vec3 ambient_lift = vec3(0.0, 0.0, 0.0);

varying vec3 v_dir;

float hash3(vec3 p) {
	p = fract(p * vec3(0.1031, 0.1030, 0.0973));
	p += dot(p, p.yxz + 33.33);
	return fract((p.x + p.y) * p.z);
}

vec3 star_layer(vec3 d, float grid_scale, float threshold) {
	vec3 gp = d * grid_scale;
	vec3 cell = floor(gp);
	vec3 f = fract(gp) - vec3(0.5);
	float rnd = hash3(cell);
	if (rnd < threshold) {
		return vec3(0.0);
	}
	vec3 jitter = vec3(hash3(cell + 1.3), hash3(cell + 7.1), hash3(cell + 13.7)) - vec3(0.5);
	float dist = length(f - jitter * 0.55);
	float dot_mask = 1.0 - smoothstep(0.06, 0.17, dist);
	// Blender Color Ramp.002: blue tint [0.12, 0.27, 1.0] vs crisp white
	vec3 tint = (hash3(cell + 29.4) > 0.76) ? vec3(0.18, 0.36, 1.0) : vec3(0.92, 0.95, 1.0);
	return tint * dot_mask * smoothstep(threshold, 1.0, rnd);
}

void vertex() {
	v_dir = normalize(VERTEX);
}

void fragment() {
	if (use_baked_tex > 0.5) {
		ALBEDO = clamp(texture(space_tex, UV).rgb + ambient_lift, vec3(0.0), vec3(1.0));
	} else {
		vec3 d = normalize(v_dir);
		// Blender Space background: dark zenith with deep blue-violet nebula glow toward horizon & lower hemisphere
		float neb = 0.5 + 0.5 * sin(d.x * 3.4 + d.y * 2.6) * cos(d.z * 3.1 - d.x * 1.4);
		float horizon_glow = smoothstep(0.45, -0.55, d.y);
		vec3 deep_sky = vec3(0.001, 0.004, 0.016);
		vec3 indigo_neb = mix(vec3(0.008, 0.004, 0.042), vec3(0.022, 0.008, 0.088), smoothstep(0.25, 0.95, neb));
		vec3 bg = mix(deep_sky, indigo_neb, clamp(horizon_glow * 0.85 + smoothstep(0.45, 1.0, neb) * 0.35, 0.0, 1.0));
		vec3 stars = star_layer(d, 68.0, 0.905) + star_layer(d + vec3(0.37, 0.19, 0.53), 120.0, 0.935) * 0.85;
		ALBEDO = clamp(bg + stars, vec3(0.0), vec3(1.0));
	}
}
