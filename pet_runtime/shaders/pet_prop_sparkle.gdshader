shader_type spatial;
render_mode unshaded, depth_draw_opaque, cull_disabled, fog_disabled, shadows_disabled;

// Character-agnostic billboard sparkle particle shader for prop materialize/dissolve VFX.
// Uses MSAA-smoothed alpha scissor in the opaque pass so Godot Forward Mobile writes
// matched RGB + Alpha (zero RGB bleed into A=0 pixels on D3D12/Metal transparent windows).

uniform sampler2D sprite_tex : source_color, hint_default_white, filter_linear_mipmap;
uniform vec3 sprite_color : source_color = vec3(1.0, 0.70, 0.24);
uniform float hdr_intensity : hint_range(0.5, 10.0) = 2.6;

varying float v_age;
varying float v_phase;
varying float v_star_mix;
varying float v_alpha_mul;

void vertex() {
	v_age = INSTANCE_CUSTOM.x;
	v_phase = INSTANCE_CUSTOM.y;
	v_star_mix = INSTANCE_CUSTOM.z;
	v_alpha_mul = COLOR.a;

	vec3 scl = vec3(length(MODEL_MATRIX[0].xyz), length(MODEL_MATRIX[1].xyz), length(MODEL_MATRIX[2].xyz));
	mat4 bb = VIEW_MATRIX * mat4(
		INV_VIEW_MATRIX[0] * scl.x,
		INV_VIEW_MATRIX[1] * scl.y,
		INV_VIEW_MATRIX[2] * scl.z,
		MODEL_MATRIX[3]
	);
	MODELVIEW_MATRIX = bb;
}

void fragment() {
	vec2 p = UV * 2.0 - 1.0;
	float r = length(p);
	if (r > 1.0) {
		discard;
	}
	float tex_a = texture(sprite_tex, UV).a;
	float orb = smoothstep(1.0, 0.12, r) * mix(0.55, 1.0, tex_a);
	float halo = exp(-r * r * 3.8);
	float core = exp(-r * r * 14.0);
	float ax = exp(-abs(p.y) * 15.0) * smoothstep(1.0, 0.0, abs(p.x));
	float ay = exp(-abs(p.x) * 15.0) * smoothstep(1.0, 0.0, abs(p.y));
	float star = (ax + ay) * 0.78 * v_star_mix;

	float twinkle = 0.76 + 0.24 * sin(TIME * 11.0 + v_phase);
	float life_fade = smoothstep(0.0, 0.08, v_age) * (1.0 - smoothstep(0.50, 1.0, v_age));
	float mask = clamp(orb * 0.48 + halo * 0.52 + core * 0.75 + star, 0.0, 1.2) * life_fade * v_alpha_mul * twinkle;
	if (mask < 0.08) {
		discard;
	}

	vec3 deep_gold = vec3(1.0, 0.54, 0.12);
	vec3 col = mix(deep_gold, sprite_color, smoothstep(0.0, 0.55, halo));
	col = mix(col, vec3(1.0, 0.96, 0.80), clamp(core * 0.90 + star * 0.45, 0.0, 1.0));
	ALBEDO = clamp(col * min(hdr_intensity, 1.15), vec3(0.0), vec3(1.0));
	ALPHA = clamp(mask, 0.0, 1.0);
	ALPHA_SCISSOR_THRESHOLD = 0.28;
}
