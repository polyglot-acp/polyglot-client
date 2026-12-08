shader_type spatial;
render_mode cull_disabled, unshaded, blend_mix, depth_test_disabled, depth_draw_never, fog_disabled;

// Character-agnostic crisp billboard sprite shader for floating status/emoji bubbles.
// Uses strict alpha-floor discard so transparent window D3D12 premultiplied alpha never halos.

uniform sampler2D sprite_tex : source_color, filter_linear_mipmap, repeat_disable;
uniform vec4 modulate_color : source_color = vec4(1.0, 1.0, 1.0, 1.0);
uniform float opacity : hint_range(0.0, 1.0) = 1.0;
uniform float rot_rad = 0.0;

void vertex() {
	// Camera-facing billboard preserving scale + in-plane 2D tilt rotation
	float sx = length(MODEL_MATRIX[0].xyz);
	float sy = length(MODEL_MATRIX[1].xyz);
	float sz = length(MODEL_MATRIX[2].xyz);
	float c = cos(rot_rad);
	float s = sin(rot_rad);
	mat4 mv = VIEW_MATRIX * MODEL_MATRIX;
	mv[0] = vec4(sx * c, sx * s, 0.0, 0.0);
	mv[1] = vec4(-sy * s, sy * c, 0.0, 0.0);
	mv[2] = vec4(0.0, 0.0, sz, 0.0);
	MODELVIEW_MATRIX = mv;
}

void fragment() {
	if (opacity <= 0.02) {
		discard;
	}
	vec4 tex = texture(sprite_tex, UV) * modulate_color;
	float a = tex.a * opacity;
	// Discard ultra-faint halo fringes so premultiplied-alpha DWM compositing stays 100% halo-free
	if (a < 0.14) {
		discard;
	}
	ALBEDO = tex.rgb;
	ALPHA = clamp((a - 0.14) / 0.86 * 0.86 + 0.14, 0.14, 1.0);
}
