shader_type spatial;
render_mode cull_disabled, depth_draw_opaque;

// Generic character-agnostic prop/weapon shader with directional materialize wipe,
// noisy erosion dissolve, and luminous HDR rim (D3D12 / Metal / Vulkan / OpenGL3 safe).

uniform sampler2D albedo_tex : source_color, hint_default_white, filter_linear_mipmap_anisotropic, repeat_enable;
uniform sampler2D orm_tex : hint_default_white, filter_linear_mipmap_anisotropic, repeat_enable;
uniform sampler2D normal_tex : hint_normal, filter_linear_mipmap_anisotropic, repeat_enable;
uniform bool use_normal_tex = false;
uniform sampler2D dissolve_noise_tex : hint_default_white, filter_linear_mipmap, repeat_enable;
uniform sampler2D emission_noise_tex : hint_default_white, filter_linear_mipmap, repeat_enable;

uniform vec4 albedo_color : source_color = vec4(1.0);
uniform float normal_strength : hint_range(0.0, 1.5) = 0.72;
uniform float rim_strength : hint_range(0.0, 1.5) = 0.24;
uniform vec3 sun_color : source_color = vec3(1.0, 0.97, 0.94);

uniform float uv_dissolve : hint_range(0.0, 1.0) = 0.0;
uniform float tex_dissolve : hint_range(0.0, 1.0) = 0.0;
uniform float emission_intensity : hint_range(0.0, 5.0) = 0.0;
uniform float uv_dissolve_range : hint_range(0.01, 0.35) = 0.09;
uniform float uv_noise_intensity : hint_range(0.0, 0.5) = 0.20;
uniform float tex_dissolve_range : hint_range(0.02, 0.45) = 0.24;
uniform vec3 dissolve_color : source_color = vec3(1.0, 0.623, 0.25);
uniform float dissolve_hdr : hint_range(0.0, 8.0) = 4.0;
uniform vec3 emission_color : source_color = vec3(1.0, 0.519, 0.125);

void fragment() {
	vec4 base = texture(albedo_tex, UV) * albedo_color;
	vec3 orm = texture(orm_tex, UV).rgb;

	float edge_glow = 0.0;
	float dissolve_active = max(step(0.0005, uv_dissolve), step(0.0005, tex_dissolve));
	float n_dis = 0.5;
	if (dissolve_active > 0.5 || emission_intensity > 0.001) {
		n_dis = texture(dissolve_noise_tex, UV * 2.0 + vec2(0.0, TIME * 0.12)).r;
	}

	if (uv_dissolve > 0.0005) {
		float wipe_coord = clamp(UV2.y, 0.0, 1.0) + (n_dis - 0.5) * uv_noise_intensity;
		float cutoff = mix(-uv_noise_intensity * 0.55 - uv_dissolve_range, 1.0 + uv_noise_intensity * 0.55, uv_dissolve);
		float diff_uv = wipe_coord - cutoff;
		if (diff_uv < 0.0) {
			discard;
		}
		float e_uv = 1.0 - smoothstep(0.0, uv_dissolve_range, diff_uv);
		edge_glow = max(edge_glow, e_uv);
	}

	if (tex_dissolve > 0.0005) {
		float n_erode = texture(dissolve_noise_tex, UV * 2.2 + vec2(UV2.y * 0.35, -TIME * 0.18)).r;
		float t_cut = tex_dissolve * (1.0 + tex_dissolve_range) - 0.001;
		float diff_t = n_erode - t_cut;
		if (diff_t < 0.0) {
			discard;
		}
		float e_t = 1.0 - smoothstep(0.0, tex_dissolve_range, diff_t);
		edge_glow = max(edge_glow, e_t);
	}

	float metal_raw = smoothstep(0.24, 0.72, orm.b);
	float solid_metal = smoothstep(0.55, 0.75, orm.b);
	float r_metal = mix(clamp(mix(0.42, 0.62, orm.g), 0.38, 0.62), clamp((orm.g - 0.20) * 0.52 + 0.16, 0.16, 0.40), solid_metal);
	float r_diel = clamp(mix(0.42, 0.86, orm.g), 0.38, 0.88);
	float pbr_rough = mix(r_diel, r_metal, metal_raw);
	float pbr_ao = mix(1.0, clamp(orm.r, 0.45, 1.0), 0.52);

	ALBEDO = base.rgb;
	METALLIC = metal_raw;
	ROUGHNESS = pbr_rough;
	SPECULAR = mix(0.42, 0.52, metal_raw);
	AO = pbr_ao;
	if (use_normal_tex && normal_strength > 0.001) {
		NORMAL_MAP = texture(normal_tex, UV).rgb;
		NORMAL_MAP_DEPTH = normal_strength;
	}

	float n2 = dot(NORMAL, NORMAL);
	vec3 nn = n2 > 1e-6 ? NORMAL * inversesqrt(n2) : vec3(0.0, 0.0, 1.0);
	float ndv = clamp(dot(nn, normalize(VIEW)), 0.0, 1.0);
	float one_m = max(1.0 - ndv, 1e-5);
	float fres = pow(one_m, 3.0);
	vec3 em = vec3(0.0);
	if (edge_glow > 0.001) {
		vec3 edge_tint = mix(dissolve_color, vec3(1.0, 0.94, 0.78), smoothstep(0.55, 1.0, edge_glow));
		em += edge_tint * (dissolve_hdr * pow(max(edge_glow, 1e-5), 1.25));
	}
	if (emission_intensity > 0.001) {
		float em_n = texture(emission_noise_tex, UV * 1.8 + vec2(TIME * 0.35, -TIME * 0.60)).r;
		float veins = smoothstep(0.32, 0.85, em_n);
		float wash = (0.12 + 0.52 * veins) * (0.35 + 0.95 * fres);
		em += emission_color * (emission_intensity * wash * 0.52);
	}
	em += sun_color * (pow(one_m, 3.6) * rim_strength * 0.14 * (0.4 + 0.6 * metal_raw));
	EMISSION = em;
}
