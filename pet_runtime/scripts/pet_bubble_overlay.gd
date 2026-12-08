extends Node3D

## Character-agnostic floating animated emoji/status bubble overlay.
## - Supports pack-supplied PNG bubble frames & icons via pet.json ("bubbles")
## - Provides crisp built-in procedural vector-rasterized fallback icons for pets
##   without custom textures (e.g. Sample Fox or raw .glb files)
## - Anchors cleanly beside the character's head (Head bone or top-right AABB)
##   and auto-clamps inside the active camera viewport so it is never cropped
##   in either Full-Body or Upper-Body portrait framing!

const SHADER_BUBBLE := preload("res://shaders/pet_bubble_sprite.gdshader")

var _camera: Camera3D
var _skel: Skeleton3D
var _head_bone_idx: int = -1
var _model_root: Node3D
var _model_bounds: AABB = AABB(Vector3(-0.35, 0.0, -0.35), Vector3(0.7, 1.4, 0.7))
var _pack_dir: String = ""

var _bubble_defs: Dictionary = {}   # id -> Dictionary
var _tex_cache: Dictionary = {}     # key/path -> ImageTexture
var _proc_cache: Dictionary = {}    # icon_id -> ImageTexture

var _enabled: bool = true
var _state_bubble_id: String = ""
var _transient_bubble_id: String = ""
var _transient_timer: float = 0.0
var _active_id: String = ""
var _cur_def: Dictionary = {}

# Smooth spring pop-in & animation phase
var _pop_val: float = 0.0
var _pop_vel: float = 0.0
var _anim_t: float = 0.0
var _smooth_world_pos: Vector3 = Vector3.ZERO
var _has_pos: bool = false

# Render layers (all billboard quads, render_priority ordered back-to-front)
var _bg_mi: MeshInstance3D
var _bg_mat: ShaderMaterial
var _icon_mi: MeshInstance3D
var _icon_mat: ShaderMaterial
var _sec_mi: MeshInstance3D
var _sec_mat: ShaderMaterial
var _has_bg: bool = false
var _has_icon: bool = false
var _has_sec: bool = false
var _dot_mis: Array[MeshInstance3D] = []
var _dot_mats: Array[ShaderMaterial] = []
var _dot_tex: ImageTexture


func _ready() -> void:
	_build_quads()


func _make_quad_layer(layer_name: String, priority: int) -> Array:
	var qm := QuadMesh.new()
	qm.size = Vector2(1.0, 1.0)
	var mi := MeshInstance3D.new()
	mi.name = layer_name
	mi.mesh = qm
	mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	mi.gi_mode = GeometryInstance3D.GI_MODE_DISABLED
	mi.visible = false
	var mat := ShaderMaterial.new()
	mat.shader = SHADER_BUBBLE
	mat.render_priority = priority
	mat.set_shader_parameter("opacity", 0.0)
	mi.material_override = mat
	add_child(mi)
	return [mi, mat]


func _build_quads() -> void:
	var bg_pair := _make_quad_layer("BubbleBg", 20)
	_bg_mi = bg_pair[0]
	_bg_mat = bg_pair[1]

	var ic_pair := _make_quad_layer("BubbleIcon", 21)
	_icon_mi = ic_pair[0]
	_icon_mat = ic_pair[1]

	var sc_pair := _make_quad_layer("BubbleAccent", 22)
	_sec_mi = sc_pair[0]
	_sec_mat = sc_pair[1]

	_dot_tex = _build_proc_circle(48, Color(1.0, 1.0, 1.0, 1.0))
	for di in range(3):
		var dp := _make_quad_layer("BubbleDot%d" % di, 23)
		var dmi := dp[0] as MeshInstance3D
		var dmat := dp[1] as ShaderMaterial
		dmat.set_shader_parameter("sprite_tex", _dot_tex)
		_dot_mis.append(dmi)
		_dot_mats.append(dmat)


func setup(camera: Camera3D, model_root: Node3D, skel: Skeleton3D, bounds: AABB, pack_dir: String, manifest: Dictionary) -> void:
	_camera = camera
	_model_root = model_root
	_skel = skel
	_model_bounds = bounds
	_pack_dir = pack_dir
	_head_bone_idx = -1
	_has_pos = false
	_bubble_defs.clear()
	_tex_cache.clear()

	if _skel != null:
		for pat in ["head", "neck"]:
			for bi in range(_skel.get_bone_count()):
				if _skel.get_bone_name(bi).to_lower() == pat:
					_head_bone_idx = bi
					break
			if _head_bone_idx >= 0:
				break
		if _head_bone_idx < 0:
			for bi in range(_skel.get_bone_count()):
				var low := _skel.get_bone_name(bi).to_lower()
				if low.contains("head") and not low.contains("cloth") and not low.contains("hair"):
					_head_bone_idx = bi
					break

	# Populate generic default bubble definitions (used for Sample Fox & any pet without custom bubbles)
	_bubble_defs = {
		"question": {"style": "badge", "proc_icon": "question", "anim": "bob", "scale": 1.0, "icon_scale": 0.62},
		"talking":  {"style": "badge", "proc_icon": "", "dots": true, "dot_color": [0.95, 0.44, 0.56, 1.0], "anim": "bob", "scale": 1.0, "icon_scale": 0.50},
		"working":  {"style": "badge", "proc_icon": "star", "anim": "spin_sparkle", "scale": 0.98, "icon_scale": 0.62},
		"alert":    {"style": "badge", "proc_icon": "exclamation", "anim": "pop_alert", "scale": 1.06, "icon_scale": 0.64},
		"done":     {"style": "badge", "proc_icon": "check", "anim": "pulse", "scale": 1.0, "icon_scale": 0.58},
		"error":    {"style": "badge", "proc_icon": "sweat", "anim": "shake", "scale": 1.0, "icon_scale": 0.62},
		"sleep":    {"style": "raw",   "proc_icon": "sleep", "anim": "sleep_drift", "scale": 0.90},
		"heart":    {"style": "raw",   "proc_icon": "heart", "anim": "pulse", "scale": 0.92},
		"sakura":   {"style": "raw",   "proc_icon": "heart", "anim": "bob", "scale": 0.86},
		"angry":    {"style": "raw",   "proc_icon": "angry", "anim": "shake", "scale": 0.90},
	}

	# Merge any pack-supplied custom bubble definitions from pet.json
	var custom_v: Variant = manifest.get("bubbles", {})
	if custom_v is Dictionary:
		for k in (custom_v as Dictionary).keys():
			var d_v: Variant = custom_v[k]
			if d_v is Dictionary:
				_bubble_defs[String(k).to_lower()] = (d_v as Dictionary).duplicate(true)

	_state_bubble_id = ""
	_transient_bubble_id = ""
	_transient_timer = 0.0
	_apply_active_bubble("")


func set_enabled(en: bool) -> void:
	_enabled = en
	if not _enabled:
		_hide_all()


func is_enabled() -> bool:
	return _enabled


func set_state_bubble(bubble_id: String) -> void:
	_state_bubble_id = bubble_id.to_lower()
	if _transient_timer <= 0.0:
		_apply_active_bubble(_state_bubble_id)


func show_transient_bubble(bubble_id: String, duration_sec: float = 2.0) -> void:
	var low := bubble_id.to_lower()
	if low == "" or not _bubble_defs.has(low):
		return
	_transient_bubble_id = low
	_transient_timer = maxf(duration_sec, 0.6)
	_apply_active_bubble(low, true)


func _apply_active_bubble(bubble_id: String, force_repop: bool = false) -> void:
	if bubble_id == _active_id and not force_repop:
		return
	_active_id = bubble_id
	_anim_t = 0.0
	if bubble_id == "" or not _bubble_defs.has(bubble_id):
		_cur_def = {}
		_has_bg = false
		_has_icon = false
		_has_sec = false
		return
	_cur_def = _bubble_defs[bubble_id] as Dictionary
	# Kick elastic pop-in spring!
	_pop_val = 0.15
	_pop_vel = 8.5

	var style: String = String(_cur_def.get("style", "badge")).to_lower()
	var bg_tex: Texture2D = null
	if style == "badge":
		var bg_rel: String = String(_cur_def.get("bg", ""))
		bg_tex = _load_pack_texture(bg_rel) if bg_rel != "" else _get_proc_icon("bubble_bg")
	_has_bg = (bg_tex != null)
	if _has_bg:
		_bg_mat.set_shader_parameter("sprite_tex", bg_tex)
		_bg_mat.set_shader_parameter("modulate_color", _parse_color(_cur_def.get("bg_tint", [1.0, 1.0, 1.0, 1.0])))
	else:
		_bg_mi.visible = false

	var icon_rel: String = String(_cur_def.get("icon", ""))
	var icon_tex: Texture2D = null
	if icon_rel != "":
		icon_tex = _load_pack_texture(icon_rel)
	if icon_tex == null:
		var proc_name: String = String(_cur_def.get("proc_icon", ""))
		if proc_name != "":
			icon_tex = _get_proc_icon(proc_name)
	_has_icon = (icon_tex != null)
	if _has_icon:
		_icon_mat.set_shader_parameter("sprite_tex", icon_tex)
		_icon_mat.set_shader_parameter("modulate_color", _parse_color(_cur_def.get("icon_tint", [1.0, 1.0, 1.0, 1.0])))
	else:
		_icon_mi.visible = false

	var sec_rel: String = String(_cur_def.get("secondary_icon", ""))
	var sec_tex: Texture2D = _load_pack_texture(sec_rel) if sec_rel != "" else null
	_has_sec = (sec_tex != null)
	if _has_sec:
		_sec_mat.set_shader_parameter("sprite_tex", sec_tex)
		_sec_mat.set_shader_parameter("modulate_color", _parse_color(_cur_def.get("secondary_tint", [1.0, 1.0, 1.0, 1.0])))
	else:
		_sec_mi.visible = false

	var dot_col: Color = _parse_color(_cur_def.get("dot_color", [0.95, 0.44, 0.56, 1.0]))
	for dm in _dot_mats:
		dm.set_shader_parameter("modulate_color", dot_col)


func _load_pack_texture(rel_path: String) -> Texture2D:
	var norm: String = rel_path.replace("\\", "/")
	if norm == "":
		return null
	if _tex_cache.has(norm):
		return _tex_cache[norm] as Texture2D
	var full_p: String = norm
	if not FileAccess.file_exists(full_p) and _pack_dir != "":
		full_p = _pack_dir.path_join(norm).simplify_path()
	if not FileAccess.file_exists(full_p):
		return null
	var img := Image.load_from_file(full_p)
	if img == null or img.is_empty():
		return null
	if not img.has_mipmaps():
		img.generate_mipmaps()
	var tex := ImageTexture.create_from_image(img)
	_tex_cache[norm] = tex
	return tex


func _hide_all() -> void:
	if _bg_mi != null:
		_bg_mi.visible = false
	if _icon_mi != null:
		_icon_mi.visible = false
	if _sec_mi != null:
		_sec_mi.visible = false
	for dmi in _dot_mis:
		dmi.visible = false


func _process(delta: float) -> void:
	var dt: float = clampf(delta, 0.001, 0.05)

	if _transient_timer > 0.0:
		_transient_timer -= dt
		if _transient_timer <= 0.0:
			_transient_timer = 0.0
			_transient_bubble_id = ""
			_apply_active_bubble(_state_bubble_id)

	var want_show: bool = _enabled and _active_id != "" and not _cur_def.is_empty() and _camera != null
	var target_pop: float = 1.0 if want_show else 0.0

	# Underdamped elastic spring for snappy anime bubble pop-in!
	var stiffness: float = 190.0 if want_show else 160.0
	var damping: float = 15.5 if want_show else 22.0
	var acc: float = (target_pop - _pop_val) * stiffness - _pop_vel * damping
	_pop_vel += acc * dt
	_pop_val = clampf(_pop_val + _pop_vel * dt, 0.0, 1.35)

	if _pop_val < 0.02 and not want_show:
		_pop_val = 0.0
		_pop_vel = 0.0
		_hide_all()
		return

	_anim_t += dt

	# Compute camera-safe world anchor near upper-right of the character's head
	var head_w: Vector3 = _get_head_world_pos()
	var cam_r: Vector3 = _camera.global_transform.basis.x
	var cam_u: Vector3 = _camera.global_transform.basis.y
	var cam_f: Vector3 = -_camera.global_transform.basis.z
	var cam_dist: float = maxf((head_w - _camera.global_position).dot(cam_f), 0.5)
	var vis_h: float = 2.0 * cam_dist * tan(deg_to_rad(_camera.fov * 0.5))
	var vp_sz: Vector2 = get_viewport().get_visible_rect().size
	var aspect: float = vp_sz.x / maxf(vp_sz.y, 1.0)
	var vis_w: float = vis_h * aspect

	# Scale bubble naturally with camera framing (looks balanced in both Full-Body & Portrait mode!)
	var base_size: float = clampf(vis_h * 0.145, 0.11, 0.24) * float(_cur_def.get("scale", 1.0))
	var desired_pos: Vector3 = head_w + cam_r * (base_size * 1.18) + cam_u * (base_size * 0.92) - cam_f * 0.06

	# Keep bubble cleanly inside the transparent window bounds so it is NEVER clipped!
	var cam_pos: Vector3 = _camera.global_position
	var rel: Vector3 = desired_pos - cam_pos
	var d_along: float = maxf(rel.dot(cam_f), 0.3)
	var px_r: float = rel.dot(cam_r)
	var px_u: float = rel.dot(cam_u)
	var half_w: float = (2.0 * d_along * tan(deg_to_rad(_camera.fov * 0.5)) * aspect) * 0.5
	var half_h: float = (2.0 * d_along * tan(deg_to_rad(_camera.fov * 0.5))) * 0.5
	var pad: float = base_size * 0.72
	px_r = clampf(px_r, -half_w + pad, half_w - pad)
	px_u = clampf(px_u, -half_h + pad, half_h - pad)
	desired_pos = cam_pos + cam_f * d_along + cam_r * px_r + cam_u * px_u

	if not _has_pos:
		_smooth_world_pos = desired_pos
		_has_pos = true
	else:
		_smooth_world_pos = _smooth_world_pos.lerp(desired_pos, clampf(dt * 14.0, 0.0, 1.0))

	# Per-animation expressive motion
	var anim_kind: String = String(_cur_def.get("anim", "bob")).to_lower()
	var off_x: float = 0.0
	var off_y: float = 0.0
	var rot_z: float = 0.0
	var sc_mul: float = 1.0
	var alpha_mul: float = 1.0

	match anim_kind:
		"pop_alert":
			var beat: float = absf(sin(_anim_t * 4.8))
			off_y = beat * base_size * 0.14
			rot_z = sin(_anim_t * 9.6) * 0.11
			sc_mul = 0.96 + 0.10 * beat
		"pulse":
			var p: float = 0.5 + 0.5 * sin(_anim_t * 4.4)
			off_y = sin(_anim_t * 2.2) * base_size * 0.08
			sc_mul = 0.94 + 0.12 * p
			rot_z = sin(_anim_t * 2.2) * 0.06
		"shake":
			off_x = sin(_anim_t * 22.0) * base_size * 0.032
			off_y = cos(_anim_t * 3.4) * base_size * 0.05
			rot_z = sin(_anim_t * 16.0) * 0.07
		"sweat_drip":
			var cyc: float = fmod(_anim_t * 0.65, 1.0)
			off_y = (0.20 - cyc * 0.45) * base_size
			alpha_mul = smoothstep(0.0, 0.15, cyc) * (1.0 - smoothstep(0.75, 1.0, cyc))
		"sleep_drift":
			var cyc2: float = fmod(_anim_t * 0.42, 1.0)
			off_x = sin(cyc2 * TAU) * base_size * 0.12
			off_y = (cyc2 - 0.35) * base_size * 0.48
			rot_z = 0.14 + sin(cyc2 * TAU) * 0.10
			sc_mul = 0.78 + 0.32 * cyc2
			alpha_mul = smoothstep(0.0, 0.20, cyc2) * (1.0 - smoothstep(0.78, 1.0, cyc2))
		"spin_sparkle":
			off_y = sin(_anim_t * 3.6) * base_size * 0.08
			rot_z = sin(_anim_t * 4.5) * 0.12
			sc_mul = 0.96 + 0.08 * sin(_anim_t * 7.2)
		_:
			off_y = sin(_anim_t * 3.1) * base_size * 0.08
			rot_z = sin(_anim_t * 1.9) * 0.05

	var eff_size: float = base_size * _pop_val * sc_mul
	var eff_alpha: float = clampf(_pop_val * 1.35, 0.0, 1.0) * alpha_mul
	var center: Vector3 = _smooth_world_pos + cam_r * off_x + cam_u * off_y

	var style: String = String(_cur_def.get("style", "badge")).to_lower()
	var show_bg: bool = (style == "badge") and _has_bg
	_bg_mi.visible = show_bg and eff_alpha > 0.02
	if _bg_mi.visible:
		_bg_mi.global_position = center
		_bg_mi.scale = Vector3.ONE * eff_size
		_bg_mat.set_shader_parameter("opacity", eff_alpha * 0.96)
		_bg_mat.set_shader_parameter("rot_rad", rot_z * 0.45)

	var use_dots: bool = bool(_cur_def.get("dots", false))
	_icon_mi.visible = _has_icon and eff_alpha > 0.02
	if _icon_mi.visible:
		var ic_sc: float = float(_cur_def.get("icon_scale", 0.65 if show_bg else 1.0))
		var ic_off_u: float = eff_size * (0.04 if show_bg else 0.0)
		if use_dots:
			# Place tiny cheerful accent (e.g. music notes) near upper-right edge while dots occupy bubble center
			_icon_mi.global_position = center + cam_r * (eff_size * 0.38) + cam_u * (eff_size * 0.38)
			_icon_mi.scale = Vector3.ONE * (eff_size * ic_sc)
			_icon_mat.set_shader_parameter("rot_rad", rot_z + sin(_anim_t * 5.0) * 0.14)
		else:
			_icon_mi.global_position = center + cam_u * ic_off_u
			_icon_mi.scale = Vector3.ONE * (eff_size * ic_sc)
			_icon_mat.set_shader_parameter("rot_rad", rot_z)
		_icon_mat.set_shader_parameter("opacity", eff_alpha)

	_sec_mi.visible = _has_sec and eff_alpha > 0.02
	if _sec_mi.visible:
		var sp_pulse: float = 0.78 + 0.30 * (0.5 + 0.5 * sin(_anim_t * 6.5))
		_sec_mi.global_position = center + cam_r * (eff_size * 0.44) + cam_u * (eff_size * 0.40)
		_sec_mi.scale = Vector3.ONE * (eff_size * 0.44 * sp_pulse)
		_sec_mat.set_shader_parameter("opacity", eff_alpha * 0.95)
		_sec_mat.set_shader_parameter("rot_rad", sin(_anim_t * 4.2) * 0.22)

	for di in range(_dot_mis.size()):
		var dmi := _dot_mis[di]
		dmi.visible = use_dots and eff_alpha > 0.02
		if dmi.visible:
			var wave: float = maxf(0.0, sin(_anim_t * 5.4 - float(di) * 0.95))
			var dx: float = (float(di) - 1.0) * eff_size * 0.19
			var dy: float = eff_size * (0.04 + wave * 0.085)
			dmi.global_position = center + cam_r * dx + cam_u * dy
			dmi.scale = Vector3.ONE * (eff_size * (0.115 + wave * 0.025))
			_dot_mats[di].set_shader_parameter("opacity", eff_alpha * (0.68 + 0.32 * wave))


func _get_head_world_pos() -> Vector3:
	if _skel != null and _head_bone_idx >= 0:
		return _skel.global_transform * (_skel.get_bone_global_pose(_head_bone_idx).origin + Vector3(0.0, 0.08, 0.0))
	if _model_root != null:
		var top_y: float = _model_bounds.position.y + _model_bounds.size.y * 0.88
		return _model_root.global_position + Vector3(0.0, top_y, 0.0)
	return Vector3(0.0, 1.35, 0.0)


static func _parse_color(v: Variant) -> Color:
	if v is Array and (v as Array).size() >= 3:
		var a: Array = v as Array
		return Color(float(a[0]), float(a[1]), float(a[2]), float(a[3]) if a.size() >= 4 else 1.0)
	return Color.WHITE


# ---------------------------------------------------------------------------
# Crisp procedural fallback icons (zero external binary assets required!)
# ---------------------------------------------------------------------------

func _get_proc_icon(kind: String) -> ImageTexture:
	if _proc_cache.has(kind):
		return _proc_cache[kind] as ImageTexture
	var tex: ImageTexture
	match kind:
		"bubble_bg":
			tex = _build_proc_speech_bubble(160)
		"question":
			tex = _build_proc_question(128)
		"exclamation":
			tex = _build_proc_exclamation(128)
		"check":
			tex = _build_proc_check(128)
		"star":
			tex = _build_proc_star(128)
		"heart":
			tex = _build_proc_heart(128)
		"sweat":
			tex = _build_proc_sweat(128)
		"sleep":
			tex = _build_proc_sleep_z(128)
		"angry":
			tex = _build_proc_angry(128)
		_:
			tex = _build_proc_star(128)
	_proc_cache[kind] = tex
	return tex


static func _build_proc_circle(sz: int, col: Color) -> ImageTexture:
	var img := Image.create(sz, sz, false, Image.FORMAT_RGBA8)
	var half: float = float(sz) * 0.5
	var r: float = half - 2.0
	for y in range(sz):
		for x in range(sz):
			var d: float = Vector2(float(x) + 0.5 - half, float(y) + 0.5 - half).length()
			var a: float = clampf(r - d + 1.0, 0.0, 1.0)
			if a > 0.01:
				img.set_pixel(x, y, Color(col.r, col.g, col.b, col.a * a))
	img.generate_mipmaps()
	return ImageTexture.create_from_image(img)


static func _build_proc_speech_bubble(sz: int) -> ImageTexture:
	var img := Image.create(sz, sz, false, Image.FORMAT_RGBA8)
	var s: float = float(sz)
	var fill_col := Color(1.0, 0.99, 0.96, 0.98)
	var rim_col := Color(0.28, 0.23, 0.30, 0.98)
	for y in range(sz):
		for x in range(sz):
			var p := Vector2((float(x) + 0.5) / s * 2.0 - 1.0, (float(y) + 0.5) / s * 2.0 - 1.0)
			# Main soft circle centered slightly up + small lower-left pointer tail
			var d_circ: float = (p - Vector2(0.04, -0.06)).length() - 0.74
			var t_a := Vector2(-0.42, 0.36)
			var t_b := Vector2(-0.74, 0.78)
			var t_c := Vector2(-0.08, 0.56)
			var d_tail: float = _sd_triangle(p, t_a, t_b, t_c)
			var d: float = minf(d_circ, d_tail)
			var aa: float = 2.6 / s
			var a: float = clampf(0.5 - d / aa, 0.0, 1.0)
			if a > 0.01:
				var rim_w: float = clampf(1.0 - (-d) / 0.075, 0.0, 1.0)
				var col: Color = fill_col.lerp(rim_col, smoothstep(0.25, 0.85, rim_w))
				img.set_pixel(x, y, Color(col.r, col.g, col.b, col.a * a))
	img.generate_mipmaps()
	return ImageTexture.create_from_image(img)


static func _build_proc_exclamation(sz: int) -> ImageTexture:
	var img := Image.create(sz, sz, false, Image.FORMAT_RGBA8)
	var s: float = float(sz)
	var top_col := Color(1.0, 0.64, 0.14, 1.0)
	var bot_col := Color(0.96, 0.34, 0.22, 1.0)
	for y in range(sz):
		for x in range(sz):
			var p := Vector2((float(x) + 0.5) / s * 2.0 - 1.0, (float(y) + 0.5) / s * 2.0 - 1.0)
			var d_bar: float = _sd_segment(p, Vector2(0.03, -0.64), Vector2(-0.02, 0.18)) - lerpf(0.18, 0.11, clampf((p.y + 0.64) / 0.82, 0.0, 1.0))
			var d_dot: float = (p - Vector2(-0.03, 0.58)).length() - 0.155
			var d: float = minf(d_bar, d_dot)
			var a: float = clampf(0.5 - d / (3.0 / s), 0.0, 1.0)
			if a > 0.01:
				var col: Color = top_col.lerp(bot_col, clampf((p.y + 0.7) / 1.4, 0.0, 1.0))
				img.set_pixel(x, y, Color(col.r, col.g, col.b, a))
	img.generate_mipmaps()
	return ImageTexture.create_from_image(img)


static func _build_proc_question(sz: int) -> ImageTexture:
	var img := Image.create(sz, sz, false, Image.FORMAT_RGBA8)
	var s: float = float(sz)
	var top_col := Color(1.0, 0.68, 0.18, 1.0)
	var bot_col := Color(0.94, 0.40, 0.20, 1.0)
	for y in range(sz):
		for x in range(sz):
			var p := Vector2((float(x) + 0.5) / s * 2.0 - 1.0, (float(y) + 0.5) / s * 2.0 - 1.0)
			var d: float = 1e6
			# Curved hook sampled via polyline segments
			var pts := [
				Vector2(-0.34, -0.34), Vector2(-0.24, -0.58), Vector2(0.04, -0.66),
				Vector2(0.32, -0.54), Vector2(0.38, -0.28), Vector2(0.20, -0.06),
				Vector2(0.0, 0.06), Vector2(-0.02, 0.24),
			]
			for i in range(pts.size() - 1):
				d = minf(d, _sd_segment(p, pts[i], pts[i + 1]) - 0.13)
			d = minf(d, (p - Vector2(-0.02, 0.60)).length() - 0.145)
			var a: float = clampf(0.5 - d / (3.0 / s), 0.0, 1.0)
			if a > 0.01:
				var col: Color = top_col.lerp(bot_col, clampf((p.y + 0.7) / 1.4, 0.0, 1.0))
				img.set_pixel(x, y, Color(col.r, col.g, col.b, a))
	img.generate_mipmaps()
	return ImageTexture.create_from_image(img)


static func _build_proc_check(sz: int) -> ImageTexture:
	var img := Image.create(sz, sz, false, Image.FORMAT_RGBA8)
	var s: float = float(sz)
	var col := Color(0.18, 0.78, 0.46, 1.0)
	for y in range(sz):
		for x in range(sz):
			var p := Vector2((float(x) + 0.5) / s * 2.0 - 1.0, (float(y) + 0.5) / s * 2.0 - 1.0)
			var d: float = minf(
				_sd_segment(p, Vector2(-0.52, 0.06), Vector2(-0.12, 0.46)),
				_sd_segment(p, Vector2(-0.12, 0.46), Vector2(0.56, -0.40))
			) - 0.15
			var a: float = clampf(0.5 - d / (3.0 / s), 0.0, 1.0)
			if a > 0.01:
				img.set_pixel(x, y, Color(col.r, col.g, col.b, a))
	img.generate_mipmaps()
	return ImageTexture.create_from_image(img)


static func _build_proc_star(sz: int) -> ImageTexture:
	var img := Image.create(sz, sz, false, Image.FORMAT_RGBA8)
	var s: float = float(sz)
	var c1 := Color(1.0, 0.86, 0.24, 1.0)
	var c2 := Color(1.0, 0.62, 0.16, 1.0)
	for y in range(sz):
		for x in range(sz):
			var p := Vector2((float(x) + 0.5) / s * 2.0 - 1.0, (float(y) + 0.5) / s * 2.0 - 1.0)
			var ap := Vector2(absf(p.x), absf(p.y))
			# Crisp 4-point anime sparkle star
			var d: float = (pow(ap.x, 0.62) + pow(ap.y, 0.62) - 0.80) * 0.72
			var a: float = clampf(0.5 - d / (3.2 / s), 0.0, 1.0)
			if a > 0.01:
				var col: Color = c1.lerp(c2, clampf(p.length(), 0.0, 1.0))
				img.set_pixel(x, y, Color(col.r, col.g, col.b, a))
	img.generate_mipmaps()
	return ImageTexture.create_from_image(img)


static func _build_proc_heart(sz: int) -> ImageTexture:
	var img := Image.create(sz, sz, false, Image.FORMAT_RGBA8)
	var s: float = float(sz)
	var c1 := Color(1.0, 0.46, 0.62, 1.0)
	var c2 := Color(0.96, 0.28, 0.46, 1.0)
	for y in range(sz):
		for x in range(sz):
			var p := Vector2((float(x) + 0.5) / s * 2.0 - 1.0, -((float(y) + 0.5) / s * 2.0 - 1.0))
			var hx: float = absf(p.x) * 1.15
			var hy: float = p.y * 1.15 + 0.12
			var q: float = hx * hx + pow(hy - sqrt(maxf(hx, 0.0)) * 0.68, 2.0) - 0.54
			var a: float = clampf(0.5 - q / (6.5 / s), 0.0, 1.0)
			if a > 0.01:
				var col: Color = c1.lerp(c2, clampf(0.5 - p.y * 0.6, 0.0, 1.0))
				img.set_pixel(x, y, Color(col.r, col.g, col.b, a))
	img.generate_mipmaps()
	return ImageTexture.create_from_image(img)


static func _build_proc_sweat(sz: int) -> ImageTexture:
	var img := Image.create(sz, sz, false, Image.FORMAT_RGBA8)
	var s: float = float(sz)
	var c1 := Color(0.56, 0.88, 1.0, 1.0)
	var c2 := Color(0.24, 0.60, 0.96, 1.0)
	for y in range(sz):
		for x in range(sz):
			var p := Vector2((float(x) + 0.5) / s * 2.0 - 1.0, (float(y) + 0.5) / s * 2.0 - 1.0)
			var t: float = clampf((p.y + 0.72) / 1.32, 0.0, 1.0)
			var r_at_y: float = sin(pow(t, 0.78) * PI) * 0.54
			var d: float = absf(p.x) - r_at_y
			if p.y < -0.72 or p.y > 0.62:
				d = 1.0
			var a: float = clampf(0.5 - d / (3.2 / s), 0.0, 1.0)
			if a > 0.01:
				var col: Color = c1.lerp(c2, t)
				img.set_pixel(x, y, Color(col.r, col.g, col.b, a))
	img.generate_mipmaps()
	return ImageTexture.create_from_image(img)


static func _build_proc_sleep_z(sz: int) -> ImageTexture:
	var img := Image.create(sz, sz, false, Image.FORMAT_RGBA8)
	var s: float = float(sz)
	var col := Color(0.46, 0.64, 0.98, 1.0)
	for y in range(sz):
		for x in range(sz):
			var p := Vector2((float(x) + 0.5) / s * 2.0 - 1.0, (float(y) + 0.5) / s * 2.0 - 1.0)
			var d: float = minf(
				_sd_segment(p, Vector2(-0.46, -0.48), Vector2(0.46, -0.48)),
				minf(
					_sd_segment(p, Vector2(0.46, -0.48), Vector2(-0.46, 0.48)),
					_sd_segment(p, Vector2(-0.46, 0.48), Vector2(0.46, 0.48))
				)
			) - 0.14
			var a: float = clampf(0.5 - d / (3.0 / s), 0.0, 1.0)
			if a > 0.01:
				img.set_pixel(x, y, Color(col.r, col.g, col.b, a))
	img.generate_mipmaps()
	return ImageTexture.create_from_image(img)


static func _build_proc_angry(sz: int) -> ImageTexture:
	var img := Image.create(sz, sz, false, Image.FORMAT_RGBA8)
	var s: float = float(sz)
	var col := Color(0.95, 0.24, 0.28, 1.0)
	for y in range(sz):
		for x in range(sz):
			var p := Vector2((float(x) + 0.5) / s * 2.0 - 1.0, (float(y) + 0.5) / s * 2.0 - 1.0)
			var ap := Vector2(absf(p.x), absf(p.y))
			var d: float = minf(
				_sd_segment(ap, Vector2(0.18, 0.62), Vector2(0.18, 0.18)),
				_sd_segment(ap, Vector2(0.18, 0.18), Vector2(0.62, 0.18))
			) - 0.11
			var a: float = clampf(0.5 - d / (3.0 / s), 0.0, 1.0)
			if a > 0.01:
				img.set_pixel(x, y, Color(col.r, col.g, col.b, a))
	img.generate_mipmaps()
	return ImageTexture.create_from_image(img)


static func _sd_segment(p: Vector2, a: Vector2, b: Vector2) -> float:
	var pa: Vector2 = p - a
	var ba: Vector2 = b - a
	var h: float = clampf(pa.dot(ba) / maxf(ba.dot(ba), 1e-6), 0.0, 1.0)
	return (pa - ba * h).length()


static func _sd_triangle(p: Vector2, a: Vector2, b: Vector2, c: Vector2) -> float:
	var e0: Vector2 = b - a; var e1: Vector2 = c - b; var e2: Vector2 = a - c
	var v0: Vector2 = p - a; var v1: Vector2 = p - b; var v2: Vector2 = p - c
	var pq0: Vector2 = v0 - e0 * clampf(v0.dot(e0) / maxf(e0.dot(e0), 1e-6), 0.0, 1.0)
	var pq1: Vector2 = v1 - e1 * clampf(v1.dot(e1) / maxf(e1.dot(e1), 1e-6), 0.0, 1.0)
	var pq2: Vector2 = v2 - e2 * clampf(v2.dot(e2) / maxf(e2.dot(e2), 1e-6), 0.0, 1.0)
	var sgn: float = signf(e0.x * e2.y - e0.y * e2.x)
	var d0 := Vector2(pq0.dot(pq0), sgn * (v0.x * e0.y - v0.y * e0.x))
	var d1 := Vector2(pq1.dot(pq1), sgn * (v1.x * e1.y - v1.y * e1.x))
	var d2 := Vector2(pq2.dot(pq2), sgn * (v2.x * e2.y - v2.y * e2.x))
	var d := Vector2(minf(d0.x, minf(d1.x, d2.x)), minf(d0.y, minf(d1.y, d2.y)))
	return -sqrt(d.x) * signf(d.y)
