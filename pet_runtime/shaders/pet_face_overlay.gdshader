shader_type spatial;
render_mode cull_back, unshaded, blend_mix, depth_draw_never, fog_disabled;

// Character-agnostic 3D curved face-overlay shader (blush lines, sweat drops, gloom lines, decals).
// - Shifts vertices slightly toward the camera along the view ray to clear the nose/cheeks
//   without distorting screen-space XY, while still depth-testing naturally behind hair bangs.
// - Supports UV scale/offset (uv_st = vec4(sx, sy, ox, oy)) with strict [0,1] bounds clipping.
// - Discards near-zero alpha to stay 100% clean under premultiplied-alpha desktop composition.

uniform sampler2D overlay_tex : source_color, filter_linear_mipmap, repeat_disable;
uniform vec4 uv_st = vec4(1.0, 1.0, 0.0, 0.0);
uniform vec4 tint_color : source_color = vec4(1.0, 1.0, 1.0, 1.0);
uniform float overlay_alpha : hint_range(0.0, 1.0) = 1.0;
uniform float depth_bias : hint_range(0.0, 0.03) = 0.0065;
uniform bool flip_v_uv = true;

void vertex() {
	vec3 v_pos = (MODELVIEW_MATRIX * vec4(VERTEX, 1.0)).xyz;
	float dist = max(length(v_pos), 0.001);
	float pull = min(depth_bias, dist * 0.25);
	v_pos -= (v_pos / dist) * pull;
	POSITION = PROJECTION_MATRIX * vec4(v_pos, 1.0);
}

void fragment() {
	if (overlay_alpha <= 0.01) {
		discard;
	}
	vec2 uv_src = flip_v_uv ? vec2(UV.x, 1.0 - UV.y) : UV;
	vec2 tex_uv_src = uv_src * uv_st.xy + uv_st.zw;
	if (tex_uv_src.x <= 0.002 || tex_uv_src.x >= 0.998 || tex_uv_src.y <= 0.002 || tex_uv_src.y >= 0.998) {
		discard;
	}
	vec2 tex_uv = flip_v_uv ? vec2(tex_uv_src.x, 1.0 - tex_uv_src.y) : tex_uv_src;
	vec4 tex = texture(overlay_tex, tex_uv);
	float a = tex.a * overlay_alpha * tint_color.a;
	if (a < 0.04) {
		discard;
	}
	ALBEDO = tex.rgb * tint_color.rgb;
	ALPHA = a;
}
