shader_type spatial;
render_mode blend_mix, depth_draw_never, cull_back, unshaded;

// Translucent luminous spirit / water-glass shader for character-agnostic scene companion props.
// Strict Apple Silicon Metal (MSL) hygiene: pow(max(..., 1e-5), ...), safe normalize, blend_mix alpha.

uniform sampler2D noise_tex : source_color, filter_linear_mipmap, repeat_enable;
uniform vec4 core_color : source_color = vec4(0.08, 0.34, 0.88, 0.46);
uniform vec4 rim_color : source_color = vec4(0.46, 0.90, 1.00, 0.95);
uniform vec4 edge_color : source_color = vec4(0.84, 0.97, 1.00, 1.0);
uniform float rim_power : hint_range(0.5, 5.0) = 1.65;
uniform float rim_strength : hint_range(0.0, 4.0) = 1.45;
uniform float shimmer_speed : hint_range(0.0, 3.0) = 0.40;
uniform float shimmer_strength : hint_range(0.0, 1.0) = 0.24;
uniform float appear_alpha : hint_range(0.0, 1.0) = 1.0;

void fragment() {
	vec3 n = NORMAL;
	float n_len = length(n);
	n = (n_len > 1e-4) ? (n / n_len) : vec3(0.0, 0.0, 1.0);

	vec3 v = VIEW;
	float v_len = length(v);
	v = (v_len > 1e-4) ? (v / v_len) : vec3(0.0, 0.0, 1.0);

	float ndotv = clamp(abs(dot(n, v)), 0.0, 1.0);
	float fresnel = pow(max(1.0 - ndotv, 1e-5), rim_power);
	float sharp_edge = pow(max(1.0 - ndotv, 1e-5), rim_power * 2.4);

	// Soft flowing water-spirit caustics / shimmer
	vec2 uv_a = UV * 2.2 + vec2(TIME * shimmer_speed * 0.18, -TIME * shimmer_speed * 0.32);
	vec2 uv_b = UV * 3.1 + vec2(-TIME * shimmer_speed * 0.14, -TIME * shimmer_speed * 0.22);
	float n1 = texture(noise_tex, uv_a).r;
	float n2 = texture(noise_tex, uv_b).r;
	float caustic = smoothstep(0.32, 0.85, (n1 + n2) * 0.5);

	// Smooth noise-eroded materialization/dissolve when appear_alpha transitions 0 <-> 1
	float dissolve_mask = 1.0;
	float dissolve_glow = 0.0;
	if (appear_alpha < 0.995) {
		float thresh = 1.0 - appear_alpha;
		float edge_w = 0.16;
		dissolve_mask = smoothstep(thresh - edge_w, thresh + edge_w * 0.35, n1 * 0.72 + 0.14 + appear_alpha * 0.16);
		float band = smoothstep(thresh - edge_w, thresh, n1 * 0.72 + 0.14) * (1.0 - smoothstep(thresh, thresh + edge_w * 0.8, n1 * 0.72 + 0.14));
		dissolve_glow = band * (1.0 - appear_alpha) * 2.4;
		if (dissolve_mask < 0.01) {
			discard;
		}
	}

	vec3 col = mix(core_color.rgb, rim_color.rgb * rim_strength, fresnel);
	col += edge_color.rgb * sharp_edge * 0.72;
	col += rim_color.rgb * caustic * shimmer_strength * (0.45 + 0.55 * fresnel);
	col += edge_color.rgb * dissolve_glow;

	float alpha = mix(core_color.a, rim_color.a, fresnel * 0.88);
	alpha = clamp(alpha + sharp_edge * 0.28 + dissolve_glow * 0.35, 0.0, 0.94);
	alpha *= dissolve_mask * smoothstep(0.0, 0.18, appear_alpha);

	ALBEDO = clamp(col, vec3(0.0), vec3(1.0));
	ALPHA = alpha;
}
