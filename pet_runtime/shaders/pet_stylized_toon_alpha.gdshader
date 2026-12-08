shader_type spatial;
render_mode cull_disabled, ambient_light_disabled, depth_prepass_alpha, diffuse_lambert, specular_schlick_ggx;

// Translucent / alpha-blended variant of the matte anime cel shader.

uniform sampler2D albedo_tex : source_color, hint_default_white, filter_linear_mipmap_anisotropic, repeat_enable;
uniform sampler2D normal_tex : hint_normal, filter_linear_mipmap_anisotropic, repeat_enable;
uniform sampler2D orm_tex : hint_default_white, filter_linear_mipmap_anisotropic, repeat_enable;
uniform bool use_orm_tex = false;

uniform vec4 albedo_color : source_color = vec4(1.0);
uniform float normal_scale : hint_range(0.0, 2.0) = 0.45;
uniform vec3 shadow_tint : source_color = vec3(0.79, 0.75, 0.85);
uniform float shadow_threshold : hint_range(-0.5, 0.5) = 0.04;
uniform float shadow_softness : hint_range(0.01, 0.45) = 0.10;
uniform float exposure_gain : hint_range(0.5, 1.4) = 0.98;
uniform float metal_spec_strength : hint_range(0.0, 1.5) = 0.55;
uniform vec3 rim_color : source_color = vec3(0.95, 0.97, 1.0);
uniform float rim_strength : hint_range(0.0, 1.0) = 0.20;
uniform float rim_power : hint_range(2.0, 8.0) = 4.2;

void fragment() {
	vec4 tex = texture(albedo_tex, UV) * albedo_color;
	if (tex.a < 0.04) {
		discard;
	}
	vec3 orm = use_orm_tex ? texture(orm_tex, UV).rgb : vec3(1.0, 0.78, 0.0);
	ALBEDO = tex.rgb * mix(1.0, orm.r, 0.35);
	ALPHA = tex.a;
	ROUGHNESS = clamp(orm.g, 0.18, 0.96);
	METALLIC = clamp(orm.b, 0.0, 0.95);
	if (normal_scale > 0.001) {
		NORMAL_MAP = texture(normal_tex, UV).rgb;
		NORMAL_MAP_DEPTH = normal_scale;
	}
}

void light() {
	float n2 = dot(NORMAL, NORMAL);
	vec3 n = n2 > 1e-6 ? NORMAL * inversesqrt(n2) : vec3(0.0, 0.0, 1.0);
	vec3 v = normalize(VIEW);
	vec3 l = normalize(LIGHT);
	float ndl = dot(n, l);
	float atten = ATTENUATION;
	float band = smoothstep(shadow_threshold - shadow_softness, shadow_threshold + shadow_softness, ndl * atten);
	vec3 lit_col = mix(ALBEDO * shadow_tint, ALBEDO, band);
	DIFFUSE_LIGHT += lit_col * LIGHT_COLOR * exposure_gain;
	if (METALLIC > 0.22 && metal_spec_strength > 0.001) {
		vec3 hv = l + v;
		vec3 h = dot(hv, hv) > 1e-6 ? normalize(hv) : n;
		float spec_v = pow(max(dot(n, h), 1e-5), mix(24.0, 96.0, 1.0 - ROUGHNESS)) * metal_spec_strength * METALLIC * band;
		SPECULAR_LIGHT += mix(vec3(1.0), ALBEDO, 0.5) * LIGHT_COLOR * spec_v;
	}
	float fres = pow(max(1.0 - clamp(dot(n, v), 0.0, 1.0), 1e-5), rim_power);
	SPECULAR_LIGHT += rim_color * fres * rim_strength * (0.35 + 0.65 * smoothstep(-0.20, 0.60, ndl)) * atten;
}
