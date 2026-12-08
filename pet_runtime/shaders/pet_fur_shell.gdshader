shader_type spatial;
render_mode cull_disabled, ambient_light_disabled, depth_prepass_alpha, diffuse_lambert;

// Lightweight procedural fur-shell layer for stylized fluffy tails/trims.
// Automatically capped in count by Polyglot's generic Multi-Pass Material Cap.

uniform sampler2D albedo_tex : source_color, filter_linear_mipmap_anisotropic, repeat_enable;
uniform vec4 albedo_color : source_color = vec4(1.0);
uniform float shell_t : hint_range(0.0, 1.0) = 0.5;
uniform float fur_length_m : hint_range(0.002, 0.030) = 0.014;
uniform float fur_density : hint_range(20.0, 260.0) = 135.0;
uniform float gravity_droop : hint_range(0.0, 0.015) = 0.004;
uniform vec3 tip_tint : source_color = vec3(1.06, 1.04, 1.08);
uniform vec3 shadow_tint : source_color = vec3(0.78, 0.74, 0.84);
uniform vec3 rim_color : source_color = vec3(1.0, 0.96, 0.98);
uniform float rim_strength : hint_range(0.0, 1.0) = 0.28;

float hash21(vec2 p) {
	p = fract(p * vec2(123.34, 456.21));
	p += dot(p, p + 45.32);
	return fract(p.x * p.y);
}

void vertex() {
	float h = shell_t * fur_length_m;
	float n2 = dot(NORMAL, NORMAL);
	vec3 nn = n2 > 1e-6 ? NORMAL * inversesqrt(n2) : vec3(0.0, 1.0, 0.0);
	VERTEX += nn * h;
	VERTEX.y -= (shell_t * shell_t) * gravity_droop;
}

void fragment() {
	vec2 cell = UV * fur_density;
	vec2 gid = floor(cell);
	vec2 local = fract(cell) - 0.5;
	float rnd = hash21(gid);
	float strand_h = 0.25 + 0.75 * rnd;
	float taper = mix(0.48, 0.08, shell_t);
	float dist = length(local);
	if (shell_t > strand_h || dist > taper) {
		discard;
	}
	vec4 base = texture(albedo_tex, UV) * albedo_color;
	float ao = mix(0.72, 1.0, shell_t);
	ALBEDO = base.rgb * mix(vec3(ao), tip_tint, shell_t * 0.65);
	ALPHA = smoothstep(taper, taper * 0.45, dist) * mix(0.88, 0.42, shell_t);
	if (ALPHA < 0.04) {
		discard;
	}
	ROUGHNESS = 0.78;
}

void light() {
	float ndl = dot(NORMAL, LIGHT);
	float band = smoothstep(-0.15, 0.25, ndl * ATTENUATION);
	DIFFUSE_LIGHT += mix(ALBEDO * shadow_tint, ALBEDO, band) * LIGHT_COLOR * 0.56;
	float fres = pow(max(1.0 - clamp(dot(NORMAL, VIEW), 0.0, 1.0), 1e-5), 2.8);
	SPECULAR_LIGHT += rim_color * fres * rim_strength * (0.4 + 0.6 * shell_t) * ATTENUATION;
}
