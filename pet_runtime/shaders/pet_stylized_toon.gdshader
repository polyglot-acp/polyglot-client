shader_type spatial;
render_mode cull_disabled, ambient_light_disabled, diffuse_lambert, specular_schlick_ggx;

// Character-agnostic wallpaper-proof anime/cel shader for crisp desktop pet rendering.
//   - Face: flat-wrap anime cel shading (zero harsh nose/cheek polygon shadows) + cheek blush
//   - Hair: dual-lobe Marschner/Kajiya-Kay silk shading (per-strand breakup + cuticle R + pigment-rich TRT scatter; zero metallic/plastic bar!)
//   - Cloth/Skin: matte velvet cel-shading with warm SSS terminator band; metallic specular ONLY where metallic > 0.25
//   - Eyes: clean luminous iris shading
//   - Anisotropic texture sampling keeps fine embroidery & lashes razor-sharp at compact sizes

uniform sampler2D albedo_tex : source_color, hint_default_white, filter_linear_mipmap_anisotropic, repeat_enable;
uniform sampler2D normal_tex : hint_normal, filter_linear_mipmap_anisotropic, repeat_enable;
uniform sampler2D orm_tex : hint_default_white, filter_linear_mipmap_anisotropic, repeat_enable;
uniform bool use_orm_tex = false;

uniform vec4 albedo_color : source_color = vec4(1.0);
uniform float normal_scale : hint_range(0.0, 2.0) = 0.50;
uniform float alpha_scissor : hint_range(0.0, 1.0) = 0.0;

uniform vec3 shadow_tint : source_color = vec3(0.79, 0.75, 0.85);
uniform vec3 sss_border_tint : source_color = vec3(1.04, 0.94, 0.92);
uniform float shadow_threshold : hint_range(-0.5, 0.5) = 0.04;
uniform float shadow_softness : hint_range(0.01, 0.45) = 0.09;
uniform float exposure_gain : hint_range(0.5, 1.4) = 0.98;

uniform float metal_spec_strength : hint_range(0.0, 1.5) = 0.65;
uniform float hair_spec_strength : hint_range(0.0, 1.0) = 0.22;

uniform vec3 rim_color : source_color = vec3(0.95, 0.97, 1.0);
uniform float rim_strength : hint_range(0.0, 1.0) = 0.20;
uniform float rim_power : hint_range(2.0, 8.0) = 4.2;

uniform bool is_face = false;
uniform bool is_eye = false;
uniform bool is_hair = false;
uniform vec3 face_center_local = vec3(0.0, 1.35, 0.0);
uniform float blush_strength : hint_range(0.0, 1.0) = 0.0;
uniform vec3 blush_color : source_color = vec3(0.98, 0.44, 0.52);
uniform float gloomy_strength : hint_range(0.0, 1.0) = 0.0;
uniform vec3 gloomy_color : source_color = vec3(0.56, 0.62, 0.80);

varying float v_blush_mask;
varying float v_gloomy_mask;
varying vec3 v_bitangent_v;

float _hair_hash11(float p) {
	p = fract(p * 0.1031);
	p *= p + 33.33;
	p *= p + p;
	return fract(p);
}

float _hair_hash21(vec2 p) {
	p = fract(p * vec2(127.1, 311.7));
	p += dot(p, p + 34.23);
	return fract(p.x * p.y);
}

// Column-staggered strand noise (breaks hair highlight into soft silk fibers instead of a solid metal bar)
float _hair_strand_noise(vec2 p) {
	float ix = floor(p.x);
	float fx = fract(p.x);
	float ux = fx * fx * (3.0 - 2.0 * fx);
	float y0 = p.y + _hair_hash11(ix) * 19.37;
	float y1 = p.y + _hair_hash11(ix + 1.0) * 19.37;
	float iy0 = floor(y0);
	float fy0 = fract(y0);
	float uy0 = fy0 * fy0 * (3.0 - 2.0 * fy0);
	float iy1 = floor(y1);
	float fy1 = fract(y1);
	float uy1 = fy1 * fy1 * (3.0 - 2.0 * fy1);
	float v0 = mix(_hair_hash21(vec2(ix, iy0)), _hair_hash21(vec2(ix, iy0 + 1.0)), uy0);
	float v1 = mix(_hair_hash21(vec2(ix + 1.0, iy1)), _hair_hash21(vec2(ix + 1.0, iy1 + 1.0)), uy1);
	return mix(v0, v1, ux);
}

void vertex() {
	v_blush_mask = 0.0;
	v_gloomy_mask = 0.0;
	if (is_face) {
		vec3 rel = VERTEX - face_center_local;
		float front_w = smoothstep(0.22, 0.72, NORMAL.z);
		float dx = (abs(rel.x) - 0.036) / 0.024;
		float dy = (rel.y + 0.012) / 0.022;
		float side_w = exp(-(dx * dx));
		float height_w = exp(-(dy * dy));
		v_blush_mask = clamp(front_w * side_w * height_w, 0.0, 1.0);
		float brow_w = smoothstep(-0.015, 0.065, rel.y);
		v_gloomy_mask = clamp(front_w * brow_w, 0.0, 1.0);
	}
	vec3 bv = (MODELVIEW_MATRIX * vec4(BINORMAL, 0.0)).xyz;
	float bl2 = dot(bv, bv);
	v_bitangent_v = bl2 > 1e-6 ? bv * inversesqrt(bl2) : vec3(0.0, -1.0, 0.0);
}

void fragment() {
	vec4 tex = texture(albedo_tex, UV) * albedo_color;
	if (alpha_scissor > 0.001 && tex.a < alpha_scissor) {
		discard;
	}
	vec3 base_col = tex.rgb;
	if (is_face && blush_strength > 0.001) {
		float mask = max(v_blush_mask, smoothstep(0.35, 0.95, tex.a) * step(UV.y, 0.84) * v_blush_mask);
		base_col = mix(base_col, blush_color, clamp(mask * blush_strength * 0.58, 0.0, 0.72));
	}
	if (is_face && gloomy_strength > 0.001) {
		base_col = mix(base_col, base_col * gloomy_color, clamp(v_gloomy_mask * gloomy_strength * 0.65, 0.0, 0.55));
	}
	vec3 orm = use_orm_tex ? texture(orm_tex, UV).rgb : vec3(1.0, 0.78, 0.0);
	// Subtle baked AO adds crisp garment depth without muddying skin or hair
	float ao_val = (is_face || is_eye) ? 1.0 : mix(1.0, orm.r, is_hair ? 0.24 : 0.38);
	ALBEDO = base_col * ao_val;
	// Strictly non-metallic on hair, face, and eyes!
	ROUGHNESS = (is_hair || is_face || is_eye) ? 0.92 : clamp(orm.g, 0.18, 0.96);
	METALLIC = (is_hair || is_face || is_eye) ? 0.0 : clamp(orm.b, 0.0, 0.95);
	if (normal_scale > 0.001 && !is_face && !is_eye) {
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

	if (is_eye) {
		// Keep anime irises luminous even if hair bangs cast directional shadows on High preset.
		float eye_att = mix(0.88, 1.0, atten);
		vec3 col = ALBEDO * (0.94 + 0.06 * max(ndl, 0.0)) * exposure_gain;
		DIFFUSE_LIGHT += col * LIGHT_COLOR * eye_att;
	} else if (is_face) {
		float wrap_ndl = ndl * 0.45 + 0.55;
		float face_att = mix(0.76, 1.0, atten);
		float band = smoothstep(0.34, 0.56, wrap_ndl * face_att);
		vec3 lit_col = mix(ALBEDO * shadow_tint, ALBEDO, band);
		DIFFUSE_LIGHT += lit_col * LIGHT_COLOR * exposure_gain;
	} else if (is_hair) {
		// Soft wrapped silk hair diffuse (warm multi-scatter, never hard metallic/plastic cel step!)
		float wrap_h = clamp((ndl + 0.44) / 1.44, 0.0, 1.0);
		float hair_att = mix(0.62, 1.0, atten);
		float band_h = smoothstep(0.14, 0.84, wrap_h * hair_att);
		vec3 hair_sh = mix(ALBEDO * mix(shadow_tint, vec3(0.84, 0.72, 0.79), 0.55), ALBEDO, band_h);
		DIFFUSE_LIGHT += hair_sh * LIGHT_COLOR * exposure_gain;

		if (hair_spec_strength > 0.001) {
			// Orthonormal along-strand tangent projected onto surface plane
			vec3 t_fb = abs(n.y) < 0.9 ? vec3(0.0, -1.0, 0.0) : vec3(1.0, 0.0, 0.0);
			vec3 t_proj = v_bitangent_v - n * dot(v_bitangent_v, n);
			vec3 t_strand = dot(t_proj, t_proj) > 1e-5 ? normalize(t_proj) : normalize(t_fb - n * dot(t_fb, n));

			// Fine procedural silk fiber shift & glint breakup (generic across any hair UV!)
			vec2 sp = vec2(UV.x * 260.0, UV.y * 14.0);
			float shift_n = (_hair_strand_noise(sp) - 0.5) * 2.0;
			float glint_n = _hair_strand_noise(vec2(UV.x * 420.0 + 17.3, UV.y * 22.0 + 5.1));
			float fiber_break = 0.25 + 0.75 * smoothstep(0.28, 0.86, glint_n);

			vec3 hv_raw = l + v;
			vec3 h_vec = dot(hv_raw, hv_raw) > 1e-6 ? normalize(hv_raw) : n;
			float lit_vis = smoothstep(-0.10, 0.52, ndl) * mix(0.35, 1.0, atten);

			// Primary cuticle lobe (R): delicate silky micro-glints (NO hard foil step!)
			vec3 t_r = normalize(t_strand + n * (-0.08 + shift_n * 0.20));
			float tdh_r = clamp(dot(t_r, h_vec), -1.0, 1.0);
			float sin_r = sqrt(max(0.0, 1.0 - tdh_r * tdh_r));
			float spec_r = pow(max(sin_r, 1e-5), 88.0) * fiber_break * lit_vis;
			vec3 r_col = mix(ALBEDO * 1.15 + vec3(0.14, 0.11, 0.13), vec3(1.0, 0.97, 0.96), 0.42);

			// Secondary internal scatter lobe (TRT): soft warm pigment-rich silk glow!
			vec3 t_trt = normalize(t_strand + n * (0.14 + shift_n * 0.22));
			float tdh_trt = clamp(dot(t_trt, h_vec), -1.0, 1.0);
			float sin_trt = sqrt(max(0.0, 1.0 - tdh_trt * tdh_trt));
			float spec_trt = pow(max(sin_trt, 1e-5), 20.0) * (0.55 + 0.45 * glint_n) * smoothstep(-0.20, 0.50, ndl) * mix(0.45, 1.0, atten);
			vec3 trt_col = ALBEDO * ALBEDO * 1.35 + ALBEDO * 0.40;

			float s_gain = hair_spec_strength * exposure_gain;
			DIFFUSE_LIGHT += (r_col * spec_r * 0.42 + trt_col * spec_trt * 0.34) * LIGHT_COLOR * s_gain;
		}
	} else {
		float body_att = mix(0.45, 1.0, atten);
		float lit_term = ndl * body_att;
		float band = smoothstep(shadow_threshold - shadow_softness, shadow_threshold + shadow_softness, lit_term);
		float td = (lit_term - shadow_threshold) / max(shadow_softness * 1.4, 0.06);
		float term_glow = exp(-(td * td));
		vec3 lit_col = mix(ALBEDO * shadow_tint, ALBEDO, band);
		lit_col *= mix(vec3(1.0), sss_border_tint, term_glow * 0.35);
		DIFFUSE_LIGHT += lit_col * LIGHT_COLOR * exposure_gain;

		if (METALLIC > 0.22 && metal_spec_strength > 0.001) {
			vec3 hv_m = l + v;
			vec3 h = dot(hv_m, hv_m) > 1e-6 ? normalize(hv_m) : n;
			float ndh = max(dot(n, h), 0.0);
			float gloss = mix(24.0, 96.0, 1.0 - ROUGHNESS);
			float spec_v = pow(max(ndh, 1e-5), gloss) * metal_spec_strength * METALLIC * band;
			SPECULAR_LIGHT += mix(vec3(1.0), ALBEDO, 0.5) * LIGHT_COLOR * spec_v * exposure_gain;
		}
	}

	// Clean narrow Fresnel rim light (pigment-warmed on hair so it never looks silver/metallic!)
	float fres = pow(max(1.0 - clamp(dot(n, v), 0.0, 1.0), 1e-5), rim_power);
	float rim_mask = smoothstep(-0.20, 0.60, ndl);
	vec3 eff_rim_col = is_hair ? mix(ALBEDO * 1.15, rim_color, 0.35) : rim_color;
	float eff_rim_str = is_hair ? rim_strength * 0.55 : rim_strength;
	SPECULAR_LIGHT += eff_rim_col * fres * eff_rim_str * (0.35 + 0.65 * rim_mask) * atten;
}
