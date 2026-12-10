shader_type spatial;
render_mode cull_front, unshaded, shadows_disabled;

// Resolution-aware, albedo-pigment-tinted inverted-hull anime outline.
// Tinting from the surface albedo keeps pale hair/skin crisp & hand-drawn instead of muddy black.

uniform sampler2D albedo_tex : source_color, filter_linear_mipmap_anisotropic, repeat_enable;
uniform vec4 outline_color : source_color = vec4(0.18, 0.14, 0.22, 1.0);
uniform float pigment_tint : hint_range(0.0, 1.0) = 0.72;
uniform float outline_width_mm : hint_range(0.0, 6.0) = 1.25;
uniform float distance_scale : hint_range(0.0, 2.0) = 0.65;

void vertex() {
	vec4 clip_pos = PROJECTION_MATRIX * MODELVIEW_MATRIX * vec4(VERTEX, 1.0);
	float cam_dist = max(clip_pos.w, 0.25);
	float vp_scale = clamp(VIEWPORT_SIZE.y / 720.0, 0.62, 1.15);
	float world_off = (outline_width_mm * 0.001) * mix(1.0, cam_dist * 0.55, distance_scale) * vp_scale;
	float n2 = dot(NORMAL, NORMAL);
	vec3 nn = n2 > 1e-6 ? NORMAL * inversesqrt(n2) : vec3(0.0, 1.0, 0.0);
	VERTEX += nn * world_off;
}

void fragment() {
	vec3 base = texture(albedo_tex, UV).rgb;
	// Darken & slightly enrich saturation like hand-inked anime lineart
	vec3 inked = base * base * vec3(0.42, 0.36, 0.44) + base * vec3(0.16, 0.13, 0.18);
	ALBEDO = mix(outline_color.rgb, inked, pigment_tint);
	ALPHA = outline_color.a;
}
