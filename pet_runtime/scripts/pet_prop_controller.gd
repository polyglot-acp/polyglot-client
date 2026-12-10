extends Node3D

## Character-agnostic prop / weapon attachment controller for Polyglot Pet Runtime.
## Configured declaratively via pet.json["weapon"] (or pet.json["prop"]):
##   - Loads an external .glb prop from the pet pack and attaches to a Skeleton3D bone or Node3D socket
##   - Hidden by default; automatically materializes with directional UV2 wipe + stardust particle
##     burst during configured clips / time windows, and dissolves cleanly afterward.

const SHADER_DISSOLVE := preload("res://shaders/pet_prop_dissolve.gdshader")
const SHADER_SPARKLE := preload("res://shaders/pet_prop_sparkle.gdshader")
const SHADER_SPIRIT_GLASS := preload("res://shaders/pet_prop_spirit_glass.gdshader")

enum PropState {
	HIDDEN,
	APPEARING,
	SHOWN,
	DISAPPEARING,
}

const MAX_SPRITES := 160

var _state: int = PropState.HIDDEN
var _state_time: float = 0.0
var _pack_dir: String = ""
var _mount_node: Node3D = null
var _bone_attach: BoneAttachment3D = null
var _prop_root: Node3D = null
var _prop_meshes: Array[MeshInstance3D] = []
var _prop_mats: Array[ShaderMaterial] = []

var _tri_v0: PackedVector3Array = PackedVector3Array()
var _tri_v1: PackedVector3Array = PackedVector3Array()
var _tri_v2: PackedVector3Array = PackedVector3Array()
var _tri_uv2y: PackedFloat32Array = PackedFloat32Array()
var _tri_cdf: PackedFloat32Array = PackedFloat32Array()
var _tri_total_area: float = 0.0
var _ref_mesh_node: MeshInstance3D = null

var _sprite_mmi: MultiMeshInstance3D = null
var _sprite_mm: MultiMesh = null
var _sprite_mat: ShaderMaterial = null
var _p_active: PackedByteArray = PackedByteArray()
var _p_pos: PackedVector3Array = PackedVector3Array()
var _p_vel: PackedVector3Array = PackedVector3Array()
var _p_age: PackedFloat32Array = PackedFloat32Array()
var _p_life: PackedFloat32Array = PackedFloat32Array()
var _p_size: PackedFloat32Array = PackedFloat32Array()
var _p_phase: PackedFloat32Array = PackedFloat32Array()
var _p_star: PackedFloat32Array = PackedFloat32Array()
var _p_seed: PackedVector3Array = PackedVector3Array()
var _burst_emitted: int = 0
var _rng := RandomNumberGenerator.new()

var _appear_dur: float = 0.62
var _appear_wipe_dur: float = 0.34
var _disappear_dur: float = 0.42
var _burst_appear: int = 56
var _burst_disappear: int = 80
var _size_min: float = 0.016
var _size_max: float = 0.040
var _life_min: float = 0.60
var _life_max: float = 1.25

var _active_clips: Dictionary = {}     # lower_clip -> true
var _clip_show_times: Dictionary = {}  # lower_clip -> Vector2(start_s, end_s)
var _clip_hide_times: Dictionary = {}  # lower_clip -> float hide_s
var _unarmed_clips: Dictionary = {}    # lower_clip -> true
var manual_override: int = 0           # 0 = Auto, 1 = Force Shown, -1 = Force Hidden

# Root-synced animated scene companion props (declared via pet.json["scene_props"])
const SCENE_PROP_MAX_SPRITES := 72
var _scene_props: Array[Dictionary] = []


func setup(model_root: Node3D, skel: Skeleton3D, pack_dir: String, manifest: Dictionary) -> bool:
	cleanup()
	_rng.randomize()
	_pack_dir = pack_dir

	var any_loaded: bool = _setup_attached_prop(model_root, skel, manifest)
	if _setup_scene_props(model_root, manifest):
		any_loaded = true
	return any_loaded


func _setup_attached_prop(model_root: Node3D, skel: Skeleton3D, manifest: Dictionary) -> bool:
	var cfg_v: Variant = manifest.get("weapon", manifest.get("prop", null))
	if not (cfg_v is Dictionary):
		return false
	var cfg: Dictionary = cfg_v as Dictionary
	var glb_abs: String = _resolve_path(String(cfg.get("glb", "")))
	if glb_abs == "":
		return false

	var doc := GLTFDocument.new()
	var gstate := GLTFState.new()
	if doc.append_from_file(glb_abs, gstate) != OK:
		push_warning("[PetPropController] Failed to parse prop glTF: %s" % glb_abs)
		return false
	var inst: Node = doc.generate_scene(gstate)
	if not (inst is Node3D):
		if inst != null:
			inst.queue_free()
		return false

	_appear_dur = float(cfg.get("appear_duration", 0.62))
	_appear_wipe_dur = float(cfg.get("appear_wipe_duration", 0.34))
	_disappear_dur = float(cfg.get("disappear_duration", 0.42))
	_burst_appear = int(cfg.get("sprite_burst_appear", 56))
	_burst_disappear = int(cfg.get("sprite_burst_disappear", 80))
	_size_min = float(cfg.get("sprite_size_min", 0.016))
	_size_max = float(cfg.get("sprite_size_max", 0.040))
	_life_min = float(cfg.get("sprite_life_min", 0.60))
	_life_max = float(cfg.get("sprite_life_max", 1.25))

	var ac_v: Variant = cfg.get("active_clips", [])
	if ac_v is Array:
		for c_name in (ac_v as Array):
			_active_clips[String(c_name).to_lower()] = true

	var st_v: Variant = cfg.get("clip_show_times", {})
	if st_v is Dictionary:
		for k in (st_v as Dictionary).keys():
			var pair_v: Variant = st_v[k]
			if pair_v is Array and (pair_v as Array).size() >= 2:
				var pa: Array = pair_v as Array
				_clip_show_times[String(k).to_lower()] = Vector2(float(pa[0]), float(pa[1]))
				_active_clips[String(k).to_lower()] = true

	var ht_v: Variant = cfg.get("clip_hide_times", {})
	if ht_v is Dictionary:
		for k in (ht_v as Dictionary).keys():
			_clip_hide_times[String(k).to_lower()] = float(ht_v[k])

	var ua_v: Variant = cfg.get("unarmed_clips", [])
	if ua_v is Array:
		for u_name in (ua_v as Array):
			_unarmed_clips[String(u_name).to_lower()] = true

	# Mount to Skeleton3D bone or child Node3D socket
	var socket_name: String = String(cfg.get("socket_bone", "RightHandWeapon"))
	var found_bone: int = skel.find_bone(socket_name) if skel != null else -1
	if found_bone >= 0:
		_bone_attach = BoneAttachment3D.new()
		_bone_attach.name = "PetPropBoneAttachment"
		_bone_attach.bone_name = socket_name
		skel.add_child(_bone_attach)
		_mount_node = _bone_attach
	else:
		var found_node := _find_node_by_name(model_root, socket_name)
		if found_node != null:
			_mount_node = found_node
		elif skel != null and skel.find_bone("RightHand") >= 0:
			_bone_attach = BoneAttachment3D.new()
			_bone_attach.name = "PetPropBoneAttachmentFallback"
			_bone_attach.bone_name = "RightHand"
			skel.add_child(_bone_attach)
			_mount_node = _bone_attach
		else:
			inst.queue_free()
			return false

	_prop_root = inst as Node3D
	_prop_root.name = "PetAttachedProp"
	_prop_root.transform = Transform3D.IDENTITY
	_mount_node.add_child(_prop_root)

	var dis_noise: Texture2D = _load_tex_or_fallback(String(cfg.get("dissolve_noise", "")), true)
	var em_noise: Texture2D = _load_tex_or_fallback(String(cfg.get("emission_noise", "")), true)
	var glow_sprite: Texture2D = _load_tex_or_fallback(String(cfg.get("glow_sprite", "")), false)
	var white_tex: ImageTexture = _make_solid_tex(Color.WHITE)
	var orm_tex_def: ImageTexture = _make_solid_tex(Color(1.0, 0.65, 0.15, 1.0))

	var dis_col_arr: Array = cfg.get("dissolve_color", [1.0, 0.623, 0.25, 4.0])
	var em_col_arr: Array = cfg.get("emission_color", [1.0, 0.519, 0.125, 3.0])
	var spr_col_arr: Array = cfg.get("sprite_color", [1.0, 0.72, 0.26, 1.0])
	var dis_rgb := Color(float(dis_col_arr[0]), float(dis_col_arr[1]), float(dis_col_arr[2]))
	var dis_hdr: float = float(dis_col_arr[3]) if dis_col_arr.size() >= 4 else 4.0
	var em_rgb := Color(float(em_col_arr[0]), float(em_col_arr[1]), float(em_col_arr[2]))
	var spr_rgb := Color(float(spr_col_arr[0]), float(spr_col_arr[1]), float(spr_col_arr[2]))
	var spr_hdr: float = float(cfg.get("sprite_hdr", 2.6))

	_collect_meshes(_prop_root)
	for mi in _prop_meshes:
		mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		if _ref_mesh_node == null and mi.mesh != null:
			_ref_mesh_node = mi
			_build_surface_sampler(mi.mesh)
		if mi.mesh != null:
			for si in range(mi.mesh.get_surface_count()):
				var src_mat: Material = mi.get_active_material(si)
				var smat := ShaderMaterial.new()
				smat.shader = SHADER_DISSOLVE
				if src_mat is StandardMaterial3D:
					var std := src_mat as StandardMaterial3D
					smat.set_shader_parameter("albedo_tex", std.albedo_texture if std.albedo_texture != null else white_tex)
					if std.normal_texture != null:
						smat.set_shader_parameter("normal_tex", std.normal_texture)
						smat.set_shader_parameter("use_normal_tex", true)
					var orm_t: Texture2D = std.metallic_texture if std.metallic_texture != null else std.roughness_texture
					smat.set_shader_parameter("orm_tex", orm_t if orm_t != null else orm_tex_def)
					smat.set_shader_parameter("albedo_color", std.albedo_color)
				else:
					smat.set_shader_parameter("albedo_tex", white_tex)
					smat.set_shader_parameter("orm_tex", orm_tex_def)
				smat.set_shader_parameter("dissolve_noise_tex", dis_noise)
				smat.set_shader_parameter("emission_noise_tex", em_noise)
				smat.set_shader_parameter("dissolve_color", dis_rgb)
				smat.set_shader_parameter("dissolve_hdr", dis_hdr)
				smat.set_shader_parameter("emission_color", em_rgb)
				smat.set_shader_parameter("uv_dissolve", 0.0)
				smat.set_shader_parameter("tex_dissolve", 0.0)
				smat.set_shader_parameter("emission_intensity", 0.0)
				mi.set_surface_override_material(si, smat)
				_prop_mats.append(smat)

	_init_sprite_pool(glow_sprite, spr_rgb, spr_hdr)
	_set_hidden_immediate()
	return true


func has_prop() -> bool:
	return (_prop_root != null and is_instance_valid(_prop_root)) or not _scene_props.is_empty()


func is_visible_or_animating() -> bool:
	if _state != PropState.HIDDEN:
		return true
	for sp in _scene_props:
		if bool(sp.get("active", false)):
			return true
	return false


func cleanup() -> void:
	for sp in _scene_props:
		var sr: Variant = sp.get("root", null)
		if sr is Node and is_instance_valid(sr):
			(sr as Node).queue_free()
		var smmi: Variant = sp.get("mmi", null)
		if smmi is Node and is_instance_valid(smmi):
			(smmi as Node).queue_free()
	_scene_props.clear()

	if _prop_root != null and is_instance_valid(_prop_root):
		_prop_root.queue_free()
	_prop_root = null
	if _bone_attach != null and is_instance_valid(_bone_attach):
		_bone_attach.queue_free()
	_bone_attach = null
	if _sprite_mmi != null and is_instance_valid(_sprite_mmi):
		_sprite_mmi.queue_free()
	_sprite_mmi = null
	_mount_node = null
	_ref_mesh_node = null
	_prop_meshes.clear()
	_prop_mats.clear()
	_tri_v0.clear()
	_tri_v1.clear()
	_tri_v2.clear()
	_tri_uv2y.clear()
	_tri_cdf.clear()
	_tri_total_area = 0.0
	_state = PropState.HIDDEN
	_active_clips.clear()
	_clip_show_times.clear()
	_clip_hide_times.clear()
	_unarmed_clips.clear()


func summon() -> void:
	if not has_prop():
		return
	if _state == PropState.SHOWN or _state == PropState.APPEARING:
		return
	_state = PropState.APPEARING
	_state_time = 0.0
	_burst_emitted = 0
	_prop_root.visible = true
	_apply_dissolve_params(1.0, 0.0, 3.0)
	_spawn_sprites(14, 0.72, 1.0, false)


func dismiss() -> void:
	if not has_prop():
		return
	if _state == PropState.HIDDEN or _state == PropState.DISAPPEARING:
		return
	_state = PropState.DISAPPEARING
	_state_time = 0.0
	_burst_emitted = 0
	_prop_root.visible = true
	_apply_dissolve_params(0.0, 0.0, 3.0)
	_spawn_sprites(28, 0.0, 1.0, true)


func notify_animation(cur_anim: String, anim_pos: float) -> void:
	var low: String = _strip_anim_key(cur_anim)
	_update_scene_props_for_anim(low, anim_pos)

	if _prop_root == null or not is_instance_valid(_prop_root):
		return
	if manual_override == 1:
		summon()
		return
	elif manual_override == -1:
		dismiss()
		return

	if low == "" or _unarmed_clips.has(low):
		dismiss()
		return

	var want_show: bool = false
	if _clip_show_times.has(low):
		var win_v: Vector2 = _clip_show_times[low] as Vector2
		want_show = (anim_pos >= win_v.x and anim_pos <= win_v.y)
	elif _active_clips.has(low) or low.begins_with("skill") or low.contains("attack") or low.contains("slash") or low.contains("strike") or low.contains("block"):
		want_show = true
		if _clip_hide_times.has(low) and anim_pos >= float(_clip_hide_times[low]):
			want_show = false

	if want_show:
		summon()
	else:
		dismiss()


func _process(delta: float) -> void:
	var dt: float = clampf(delta, 0.0005, 0.05)
	_update_dissolve_state(dt)
	_update_sprites(dt)
	_update_scene_prop_sprites(dt)


func _update_dissolve_state(dt: float) -> void:
	if _prop_root == null or not is_instance_valid(_prop_root):
		return
	match _state:
		PropState.APPEARING:
			_state_time += dt
			var u_wipe: float = clampf(_state_time / maxf(_appear_wipe_dur, 0.05), 0.0, 1.0)
			var uv_d: float = pow(maxf(1.0 - u_wipe, 0.0), 1.45)
			var u_em: float = clampf(_state_time / maxf(_appear_dur, 0.05), 0.0, 1.0)
			var em_i: float = 3.0 * pow(maxf(1.0 - u_em, 0.0), 1.35)
			_apply_dissolve_params(uv_d, 0.0, em_i)

			if u_wipe < 1.0 and _burst_emitted < _burst_appear:
				var want: int = int(round(u_wipe * float(_burst_appear)))
				var to_emit: int = clampi(want - _burst_emitted, 0, _burst_appear - _burst_emitted)
				if to_emit > 0:
					_spawn_sprites(to_emit, clampf(uv_d - 0.14, 0.0, 1.0), clampf(uv_d + 0.18, 0.0, 1.0), false)
					_burst_emitted += to_emit

			if _state_time >= _appear_dur:
				_state = PropState.SHOWN
				_apply_dissolve_params(0.0, 0.0, 0.0)

		PropState.DISAPPEARING:
			_state_time += dt
			var u_dis: float = clampf(_state_time / maxf(_disappear_dur, 0.05), 0.0, 1.0)
			var tex_d: float = smoothstep(0.0, 1.0, u_dis)
			var em_i: float = 3.2 * (1.0 - 0.25 * u_dis)
			_apply_dissolve_params(0.0, tex_d, em_i)

			var emit_u: float = clampf(u_dis / 0.62, 0.0, 1.0)
			if _burst_emitted < _burst_disappear:
				var want_d: int = int(round(emit_u * float(_burst_disappear)))
				var to_emit_d: int = clampi(want_d - _burst_emitted, 0, _burst_disappear - _burst_emitted)
				if to_emit_d > 0:
					_spawn_sprites(to_emit_d, 0.0, 1.0, true)
					_burst_emitted += to_emit_d

			if _state_time >= _disappear_dur:
				_set_hidden_immediate()


func _set_hidden_immediate() -> void:
	_state = PropState.HIDDEN
	_state_time = 0.0
	if _prop_root != null and is_instance_valid(_prop_root):
		_prop_root.visible = false
	_apply_dissolve_params(0.0, 1.0, 0.0)


func _apply_dissolve_params(uv_d: float, tex_d: float, em_i: float) -> void:
	for smat in _prop_mats:
		if smat != null:
			smat.set_shader_parameter("uv_dissolve", uv_d)
			smat.set_shader_parameter("tex_dissolve", tex_d)
			smat.set_shader_parameter("emission_intensity", em_i)


func _init_sprite_pool(glow_sprite: Texture2D, spr_rgb: Color, spr_hdr: float) -> void:
	_sprite_mmi = MultiMeshInstance3D.new()
	_sprite_mmi.name = "PetPropDissolveSprites"
	_sprite_mmi.top_level = true
	_sprite_mmi.physics_interpolation_mode = Node.PHYSICS_INTERPOLATION_MODE_OFF
	_sprite_mmi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	_sprite_mmi.extra_cull_margin = 4.0

	var quad := QuadMesh.new()
	quad.size = Vector2(1.0, 1.0)

	_sprite_mm = MultiMesh.new()
	_sprite_mm.transform_format = MultiMesh.TRANSFORM_3D
	_sprite_mm.use_colors = true
	_sprite_mm.use_custom_data = true
	_sprite_mm.mesh = quad
	_sprite_mm.instance_count = MAX_SPRITES
	_sprite_mm.visible_instance_count = 0
	RenderingServer.multimesh_set_physics_interpolated(_sprite_mm.get_rid(), false)
	_sprite_mmi.multimesh = _sprite_mm

	_sprite_mat = ShaderMaterial.new()
	_sprite_mat.shader = SHADER_SPARKLE
	_sprite_mat.set_shader_parameter("sprite_tex", glow_sprite)
	_sprite_mat.set_shader_parameter("sprite_color", spr_rgb)
	_sprite_mat.set_shader_parameter("hdr_intensity", spr_hdr)
	_sprite_mmi.material_override = _sprite_mat
	add_child(_sprite_mmi)

	_p_active.resize(MAX_SPRITES)
	_p_pos.resize(MAX_SPRITES)
	_p_vel.resize(MAX_SPRITES)
	_p_age.resize(MAX_SPRITES)
	_p_life.resize(MAX_SPRITES)
	_p_size.resize(MAX_SPRITES)
	_p_phase.resize(MAX_SPRITES)
	_p_star.resize(MAX_SPRITES)
	_p_seed.resize(MAX_SPRITES)
	for i in range(MAX_SPRITES):
		_p_active[i] = 0


func _spawn_sprites(count: int, uv2y_min: float, uv2y_max: float, is_disappear: bool) -> void:
	if _ref_mesh_node == null or not is_instance_valid(_ref_mesh_node) or _tri_cdf.is_empty():
		return
	var mesh_xf: Transform3D = _ref_mesh_node.global_transform
	var mesh_b: Basis = mesh_xf.basis.orthonormalized()
	var spawned: int = 0
	for slot in range(MAX_SPRITES):
		if spawned >= count:
			break
		if _p_active[slot] != 0:
			continue
		var local_p: Vector3 = _sample_surface_point(uv2y_min, uv2y_max)
		var world_p: Vector3 = mesh_xf * local_p
		var radial_loc := Vector3(local_p.x, local_p.y, 0.0)
		var radial_w: Vector3 = (mesh_b * radial_loc.normalized()) if radial_loc.length_squared() > 1e-5 else Vector3(_rng.randf_range(-1.0, 1.0), 0.2, _rng.randf_range(-1.0, 1.0)).normalized()

		_p_active[slot] = 1
		_p_pos[slot] = world_p + radial_w * _rng.randf_range(0.002, 0.022)
		if is_disappear:
			_p_vel[slot] = radial_w * _rng.randf_range(0.08, 0.28) + Vector3(0.0, _rng.randf_range(0.14, 0.38), 0.0)
			_p_life[slot] = _rng.randf_range(_life_min, _life_max)
			_p_size[slot] = _rng.randf_range(_size_min * 1.1, _size_max * 1.3)
		else:
			_p_vel[slot] = radial_w * _rng.randf_range(0.06, 0.22) + Vector3(0.0, _rng.randf_range(0.10, 0.26), 0.0)
			_p_life[slot] = _rng.randf_range(_life_min * 0.65, _life_max * 0.72)
			_p_size[slot] = _rng.randf_range(_size_min, _size_max * 1.1)
		_p_age[slot] = 0.0
		_p_phase[slot] = _rng.randf_range(0.0, TAU)
		_p_star[slot] = 1.0 if _rng.randf() < 0.38 else 0.0
		_p_seed[slot] = Vector3(_rng.randf_range(0.0, 20.0), _rng.randf_range(0.0, 20.0), _rng.randf_range(0.0, 20.0))
		spawned += 1


func _update_sprites(dt: float) -> void:
	if _sprite_mm == null:
		return
	var vis_idx: int = 0
	var t_now: float = float(Time.get_ticks_msec()) * 0.001
	for i in range(MAX_SPRITES):
		if _p_active[i] == 0:
			continue
		var age: float = _p_age[i] + dt
		var life: float = _p_life[i]
		if age >= life:
			_p_active[i] = 0
			continue
		_p_age[i] = age
		var u: float = age / maxf(life, 0.05)

		var sd: Vector3 = _p_seed[i]
		var turb := Vector3(
			sin(t_now * 2.6 + sd.x + _p_pos[i].y * 3.8),
			cos(t_now * 2.1 + sd.y + _p_pos[i].x * 3.2) * 0.45 + 0.35,
			cos(t_now * 2.4 + sd.z + _p_pos[i].y * 3.5)
		) * 0.36
		var v: Vector3 = _p_vel[i] * exp(-dt * 1.8) + turb * dt
		_p_vel[i] = v
		var p: Vector3 = _p_pos[i] + v * dt
		_p_pos[i] = p

		var sz: float = _p_size[i] * lerpf(1.0, 0.16, pow(maxf(u, 0.0), 0.85))
		var xf := Transform3D(Basis.IDENTITY.scaled(Vector3(sz, sz, sz)), p)
		_sprite_mm.set_instance_transform(vis_idx, xf)
		_sprite_mm.set_instance_color(vis_idx, Color(1.0, 1.0, 1.0, 1.0))
		_sprite_mm.set_instance_custom_data(vis_idx, Color(u, _p_phase[i], _p_star[i], 0.0))
		vis_idx += 1

	_sprite_mm.visible_instance_count = vis_idx


func _build_surface_sampler(mesh: Mesh) -> void:
	if not (mesh is ArrayMesh) or mesh.get_surface_count() == 0:
		return
	var arrs: Array = (mesh as ArrayMesh).surface_get_arrays(0)
	if arrs.size() <= Mesh.ARRAY_INDEX:
		return
	var verts: PackedVector3Array = arrs[Mesh.ARRAY_VERTEX]
	var idxs: PackedInt32Array = arrs[Mesh.ARRAY_INDEX]
	var uv2s: Variant = arrs[Mesh.ARRAY_TEX_UV2]
	var has_uv2: bool = (uv2s is PackedVector2Array) and (uv2s as PackedVector2Array).size() == verts.size()
	var uv2_arr: PackedVector2Array = uv2s if has_uv2 else PackedVector2Array()

	var n_tris: int = idxs.size() / 3
	if n_tris <= 0:
		return
	var accum: float = 0.0
	for ti in range(n_tris):
		var i0: int = idxs[ti * 3]
		var i1: int = idxs[ti * 3 + 1]
		var i2: int = idxs[ti * 3 + 2]
		var v0: Vector3 = verts[i0]
		var v1: Vector3 = verts[i1]
		var v2: Vector3 = verts[i2]
		var area: float = (v1 - v0).cross(v2 - v0).length() * 0.5
		if area <= 1e-8:
			continue
		accum += area
		_tri_v0.append(v0)
		_tri_v1.append(v1)
		_tri_v2.append(v2)
		var u_mid: float = (uv2_arr[i0].y + uv2_arr[i1].y + uv2_arr[i2].y) / 3.0 if has_uv2 else 0.5
		_tri_uv2y.append(u_mid)
		_tri_cdf.append(accum)
	_tri_total_area = accum


func _sample_surface_point(uv2y_min: float, uv2y_max: float) -> Vector3:
	var n: int = _tri_cdf.size()
	if n == 0:
		return Vector3.ZERO
	var picked: int = 0
	var restrict: bool = (uv2y_min > 0.01 or uv2y_max < 0.99)
	for _try in range(10 if restrict else 1):
		var r: float = _rng.randf() * _tri_total_area
		var lo: int = 0
		var hi: int = n - 1
		while lo < hi:
			var mid: int = (lo + hi) >> 1
			if _tri_cdf[mid] < r:
				lo = mid + 1
			else:
				hi = mid
		picked = lo
		if not restrict:
			break
		var uy: float = _tri_uv2y[picked]
		if uy >= uv2y_min and uy <= uv2y_max:
			break
	var r1: float = sqrt(_rng.randf())
	var r2: float = _rng.randf()
	return _tri_v0[picked] * (1.0 - r1) + _tri_v1[picked] * (r1 * (1.0 - r2)) + _tri_v2[picked] * (r1 * r2)


func _resolve_path(rel_path: String) -> String:
	var norm: String = rel_path.strip_edges().replace("\\", "/")
	if norm == "":
		return ""
	if FileAccess.file_exists(norm):
		return norm
	if _pack_dir != "":
		var cand: String = _pack_dir.path_join(norm).simplify_path()
		if FileAccess.file_exists(cand):
			return cand
	return ""


func _load_tex_or_fallback(rel_path: String, is_noise: bool) -> ImageTexture:
	var abs_p: String = _resolve_path(rel_path)
	if abs_p != "":
		var img := Image.load_from_file(abs_p)
		if img != null and not img.is_empty():
			if not img.has_mipmaps():
				img.generate_mipmaps()
			return ImageTexture.create_from_image(img)
	if is_noise:
		return _make_proc_noise_tex(32)
	return _make_solid_tex(Color.WHITE)


static func _make_solid_tex(col: Color) -> ImageTexture:
	var img := Image.create(2, 2, false, Image.FORMAT_RGBA8)
	img.fill(col)
	return ImageTexture.create_from_image(img)


static func _make_proc_noise_tex(sz: int) -> ImageTexture:
	var img := Image.create(sz, sz, false, Image.FORMAT_RGBA8)
	for y in range(sz):
		for x in range(sz):
			var v: float = fmod(sin(float(x) * 12.9898 + float(y) * 78.233) * 43758.5453, 1.0)
			v = absf(v)
			img.set_pixel(x, y, Color(v, v, v, 1.0))
	img.generate_mipmaps()
	return ImageTexture.create_from_image(img)


static func _strip_anim_key(aname: String) -> String:
	var low: String = aname.to_lower()
	var slash: int = low.rfind("/")
	if slash >= 0:
		low = low.substr(slash + 1)
	return low


func _collect_meshes(node: Node) -> void:
	if node is MeshInstance3D:
		_prop_meshes.append(node as MeshInstance3D)
	for c in node.get_children():
		_collect_meshes(c)


static func _find_node_by_name(root_n: Node, target_name: String) -> Node3D:
	if root_n == null:
		return null
	var stack: Array[Node] = [root_n]
	while not stack.is_empty():
		var cur: Node = stack.pop_back()
		if cur is Node3D and cur.name == target_name:
			return cur as Node3D
		for c in cur.get_children():
			stack.append(c)
	return null


# ==============================================================================
# Root-synced animated scene companion props (pet.json["scene_props"])
# ==============================================================================

func _setup_scene_props(model_root: Node3D, manifest: Dictionary) -> bool:
	if model_root == null:
		return false
	var list_v: Variant = manifest.get("scene_props", [])
	if not (list_v is Array):
		return false
	var loaded_any: bool = false
	for item_v in (list_v as Array):
		if not (item_v is Dictionary):
			continue
		var cfg: Dictionary = item_v as Dictionary
		var glb_abs: String = _resolve_path(String(cfg.get("glb", "")))
		if glb_abs == "":
			continue
		var doc := GLTFDocument.new()
		var gstate := GLTFState.new()
		if doc.append_from_file(glb_abs, gstate) != OK:
			push_warning("[PetPropController] Failed to parse scene_prop glTF: %s" % glb_abs)
			continue
		var inst: Node = doc.generate_scene(gstate)
		if not (inst is Node3D):
			if inst != null:
				inst.queue_free()
			continue

		var sp_root := inst as Node3D
		sp_root.name = "SceneProp_" + String(cfg.get("id", str(_scene_props.size())))
		var off_arr: Variant = cfg.get("offset", [0.0, 0.0, 0.0])
		var pos_off := Vector3.ZERO
		if off_arr is Array and (off_arr as Array).size() >= 3:
			pos_off = Vector3(float(off_arr[0]), float(off_arr[1]), float(off_arr[2]))
		var scl_f: float = float(cfg.get("scale", 1.0))
		sp_root.position = pos_off
		sp_root.scale = Vector3.ONE * scl_f
		sp_root.visible = false
		model_root.add_child(sp_root)

		var ap: AnimationPlayer = _find_first_anim_player(sp_root)
		var sk: Skeleton3D = _find_first_skeleton(sp_root)
		var anim_name: String = String(cfg.get("anim_name", ""))
		var anim_len: float = 1.0
		if ap != null:
			var alist: PackedStringArray = ap.get_animation_list()
			if anim_name == "" or not ap.has_animation(anim_name):
				for cand in alist:
					if cand != "RESET":
						anim_name = String(cand)
						break
			if anim_name != "" and ap.has_animation(anim_name):
				var anim_res: Animation = ap.get_animation(anim_name)
				if anim_res != null:
					anim_res.loop_mode = Animation.LOOP_NONE
					anim_len = maxf(anim_res.length, 0.05)
				ap.play(anim_name)
				ap.pause()

		var style: String = String(cfg.get("material_style", "spirit_glass")).to_lower()
		var mats: Array[ShaderMaterial] = []
		var meshes: Array[MeshInstance3D] = []
		_collect_meshes_into(sp_root, meshes)
		var noise_tex: Texture2D = _load_tex_or_fallback(String(cfg.get("noise_tex", "")), true)
		var core_c := _arr_to_color(cfg.get("core_color", [0.08, 0.34, 0.88, 0.46]), Color(0.08, 0.34, 0.88, 0.46))
		var rim_c := _arr_to_color(cfg.get("rim_color", [0.46, 0.90, 1.0, 0.95]), Color(0.46, 0.90, 1.0, 0.95))
		var edge_c := _arr_to_color(cfg.get("edge_color", [0.84, 0.97, 1.0, 1.0]), Color(0.84, 0.97, 1.0, 1.0))
		var rim_pow: float = float(cfg.get("rim_power", 1.65))
		var rim_str: float = float(cfg.get("rim_strength", 1.45))
		var shim_spd: float = float(cfg.get("shimmer_speed", 0.42))
		var shim_str: float = float(cfg.get("shimmer_strength", 0.24))

		for mi in meshes:
			mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
			mi.gi_mode = GeometryInstance3D.GI_MODE_DISABLED
			if style == "spirit_glass" and mi.mesh != null:
				for si in range(mi.mesh.get_surface_count()):
					var smat := ShaderMaterial.new()
					smat.shader = SHADER_SPIRIT_GLASS
					smat.render_priority = 1
					smat.set_shader_parameter("noise_tex", noise_tex)
					smat.set_shader_parameter("core_color", core_c)
					smat.set_shader_parameter("rim_color", rim_c)
					smat.set_shader_parameter("edge_color", edge_c)
					smat.set_shader_parameter("rim_power", rim_pow)
					smat.set_shader_parameter("rim_strength", rim_str)
					smat.set_shader_parameter("shimmer_speed", shim_spd)
					smat.set_shader_parameter("shimmer_strength", shim_str)
					smat.set_shader_parameter("appear_alpha", 0.0)
					mi.set_surface_override_material(si, smat)
					mats.append(smat)

		var ac_dict: Dictionary = {}
		var ac_v: Variant = cfg.get("active_clips", [])
		if ac_v is Array:
			for cname in (ac_v as Array):
				ac_dict[String(cname).to_lower()] = true

		# Dedicated lightweight aqua/custom sparkle pool per scene prop
		var spr_tex: Texture2D = _load_tex_or_fallback(String(cfg.get("sparkle_sprite", "")), false)
		var spr_col := _arr_to_color(cfg.get("sparkle_color", [0.46, 0.90, 1.0, 1.0]), Color(0.46, 0.90, 1.0, 1.0))
		var spr_hdr: float = float(cfg.get("sparkle_hdr", 2.1))
		var mmi := MultiMeshInstance3D.new()
		mmi.name = sp_root.name + "_Sparkles"
		mmi.top_level = true
		mmi.physics_interpolation_mode = Node.PHYSICS_INTERPOLATION_MODE_OFF
		mmi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		mmi.extra_cull_margin = 4.0
		var quad := QuadMesh.new()
		quad.size = Vector2(1.0, 1.0)
		var mm := MultiMesh.new()
		mm.transform_format = MultiMesh.TRANSFORM_3D
		mm.use_colors = true
		mm.use_custom_data = true
		mm.mesh = quad
		mm.instance_count = SCENE_PROP_MAX_SPRITES
		mm.visible_instance_count = 0
		RenderingServer.multimesh_set_physics_interpolated(mm.get_rid(), false)
		mmi.multimesh = mm
		var smat_sp := ShaderMaterial.new()
		smat_sp.shader = SHADER_SPARKLE
		smat_sp.set_shader_parameter("sprite_tex", spr_tex)
		smat_sp.set_shader_parameter("sprite_color", Color(spr_col.r, spr_col.g, spr_col.b, 1.0))
		smat_sp.set_shader_parameter("hdr_intensity", spr_hdr)
		mmi.material_override = smat_sp
		add_child(mmi)

		var p_act := PackedByteArray(); p_act.resize(SCENE_PROP_MAX_SPRITES)
		var p_pos := PackedVector3Array(); p_pos.resize(SCENE_PROP_MAX_SPRITES)
		var p_vel := PackedVector3Array(); p_vel.resize(SCENE_PROP_MAX_SPRITES)
		var p_age := PackedFloat32Array(); p_age.resize(SCENE_PROP_MAX_SPRITES)
		var p_life := PackedFloat32Array(); p_life.resize(SCENE_PROP_MAX_SPRITES)
		var p_sz := PackedFloat32Array(); p_sz.resize(SCENE_PROP_MAX_SPRITES)
		var p_ph := PackedFloat32Array(); p_ph.resize(SCENE_PROP_MAX_SPRITES)
		var p_st := PackedFloat32Array(); p_st.resize(SCENE_PROP_MAX_SPRITES)
		var p_sd := PackedVector3Array(); p_sd.resize(SCENE_PROP_MAX_SPRITES)
		for i in range(SCENE_PROP_MAX_SPRITES):
			p_act[i] = 0

		_scene_props.append({
			"id": String(cfg.get("id", "")),
			"root": sp_root,
			"ap": ap,
			"skel": sk,
			"meshes": meshes,
			"mats": mats,
			"anim_name": anim_name,
			"anim_len": anim_len,
			"active_clips": ac_dict,
			"start_time": float(cfg.get("start_time", 0.0)),
			"end_time": float(cfg.get("end_time", anim_len)),
			"fade_in": maxf(float(cfg.get("fade_in", 0.35)), 0.02),
			"fade_out": maxf(float(cfg.get("fade_out", 0.45)), 0.02),
			"active": false,
			"alpha": 0.0,
			"mmi": mmi,
			"mm": mm,
			"sparkle_rate": float(cfg.get("sparkle_rate", 14.0)),
			"sparkle_burst": int(cfg.get("sparkle_burst", 28)),
			"sparkle_accum": 0.0,
			"p_active": p_act,
			"p_pos": p_pos,
			"p_vel": p_vel,
			"p_age": p_age,
			"p_life": p_life,
			"p_size": p_sz,
			"p_phase": p_ph,
			"p_star": p_st,
			"p_seed": p_sd,
		})
		loaded_any = true
	return loaded_any


func _update_scene_props_for_anim(low_clip: String, anim_pos: float) -> void:
	for sp in _scene_props:
		var sp_root: Node3D = sp["root"] as Node3D
		if not is_instance_valid(sp_root):
			continue
		var ac: Dictionary = sp["active_clips"] as Dictionary
		var start_t: float = float(sp["start_time"])
		var end_t: float = float(sp["end_time"])
		var fade_in: float = float(sp["fade_in"])
		var fade_out: float = float(sp["fade_out"])
		var was_active: bool = bool(sp["active"])

		var in_clip: bool = (low_clip != "" and ac.has(low_clip))
		var want_vis: bool = in_clip and anim_pos >= start_t and (end_t <= 0.0 or anim_pos <= end_t)
		if want_vis:
			var rel_t: float = clampf(anim_pos - start_t, 0.0, float(sp["anim_len"]))
			var a_in: float = clampf((anim_pos - start_t) / fade_in, 0.0, 1.0)
			var a_out: float = clampf((end_t - anim_pos) / fade_out, 0.0, 1.0) if end_t > start_t else 1.0
			var alpha: float = smoothstep(0.0, 1.0, minf(a_in, a_out))
			sp_root.visible = (alpha > 0.01)
			sp["active"] = true
			sp["alpha"] = alpha
			var ap: AnimationPlayer = sp["ap"] as AnimationPlayer
			var aname: String = String(sp["anim_name"])
			if ap != null and aname != "" and ap.has_animation(aname):
				if ap.current_animation != aname:
					ap.play(aname)
					ap.pause()
				ap.seek(rel_t, true)
			for smat in (sp["mats"] as Array):
				if smat is ShaderMaterial:
					(smat as ShaderMaterial).set_shader_parameter("appear_alpha", alpha)
			if not was_active:
				_spawn_scene_prop_sparkles(sp, int(sp["sparkle_burst"]), false)
		else:
			if was_active:
				_spawn_scene_prop_sparkles(sp, int(sp["sparkle_burst"]), true)
				sp["active"] = false
				sp["alpha"] = 0.0
				sp_root.visible = false
				for smat in (sp["mats"] as Array):
					if smat is ShaderMaterial:
						(smat as ShaderMaterial).set_shader_parameter("appear_alpha", 0.0)


func _sample_scene_prop_world_point(sp: Dictionary) -> Vector3:
	var sk: Skeleton3D = sp.get("skel", null) as Skeleton3D
	if sk != null and is_instance_valid(sk) and sk.get_bone_count() > 0:
		var bi: int = _rng.randi_range(0, sk.get_bone_count() - 1)
		var wp: Vector3 = sk.global_transform * sk.get_bone_global_pose(bi).origin
		return wp + Vector3(_rng.randf_range(-0.08, 0.08), _rng.randf_range(-0.06, 0.08), _rng.randf_range(-0.08, 0.08))
	var sr: Node3D = sp["root"] as Node3D
	var base_p: Vector3 = sr.global_position if is_instance_valid(sr) else Vector3.ZERO
	return base_p + Vector3(_rng.randf_range(-0.28, 0.28), _rng.randf_range(0.05, 0.55), _rng.randf_range(-0.28, 0.28))


func _spawn_scene_prop_sparkles(sp: Dictionary, count: int, is_vanish: bool) -> void:
	var p_act: PackedByteArray = sp["p_active"]
	var p_pos: PackedVector3Array = sp["p_pos"]
	var p_vel: PackedVector3Array = sp["p_vel"]
	var p_age: PackedFloat32Array = sp["p_age"]
	var p_life: PackedFloat32Array = sp["p_life"]
	var p_sz: PackedFloat32Array = sp["p_size"]
	var p_ph: PackedFloat32Array = sp["p_phase"]
	var p_st: PackedFloat32Array = sp["p_star"]
	var p_sd: PackedVector3Array = sp["p_seed"]
	var spawned: int = 0
	for slot in range(SCENE_PROP_MAX_SPRITES):
		if spawned >= count:
			break
		if p_act[slot] != 0:
			continue
		p_act[slot] = 1
		p_pos[slot] = _sample_scene_prop_world_point(sp)
		var out_v := Vector3(_rng.randf_range(-0.18, 0.18), _rng.randf_range(0.12, 0.34), _rng.randf_range(-0.18, 0.18))
		p_vel[slot] = out_v * (1.35 if is_vanish else 0.85)
		p_age[slot] = 0.0
		p_life[slot] = _rng.randf_range(0.55, 1.15)
		p_sz[slot] = _rng.randf_range(0.016, 0.042)
		p_ph[slot] = _rng.randf_range(0.0, TAU)
		p_st[slot] = 1.0 if _rng.randf() < 0.45 else 0.0
		p_sd[slot] = Vector3(_rng.randf_range(0.0, 20.0), _rng.randf_range(0.0, 20.0), _rng.randf_range(0.0, 20.0))
		spawned += 1


func _update_scene_prop_sprites(dt: float) -> void:
	var t_now: float = float(Time.get_ticks_msec()) * 0.001
	for sp in _scene_props:
		var mm: MultiMesh = sp["mm"] as MultiMesh
		if mm == null:
			continue
		if bool(sp["active"]) and float(sp["alpha"]) > 0.15:
			var acc: float = float(sp["sparkle_accum"]) + float(sp["sparkle_rate"]) * dt
			var emit_n: int = int(floor(acc))
			sp["sparkle_accum"] = acc - float(emit_n)
			if emit_n > 0:
				_spawn_scene_prop_sparkles(sp, mini(emit_n, 4), false)

		var p_act: PackedByteArray = sp["p_active"]
		var p_pos: PackedVector3Array = sp["p_pos"]
		var p_vel: PackedVector3Array = sp["p_vel"]
		var p_age: PackedFloat32Array = sp["p_age"]
		var p_life: PackedFloat32Array = sp["p_life"]
		var p_sz: PackedFloat32Array = sp["p_size"]
		var p_ph: PackedFloat32Array = sp["p_phase"]
		var p_st: PackedFloat32Array = sp["p_star"]
		var p_sd: PackedVector3Array = sp["p_seed"]
		var vis_idx: int = 0
		for i in range(SCENE_PROP_MAX_SPRITES):
			if p_act[i] == 0:
				continue
			var age: float = p_age[i] + dt
			var life: float = p_life[i]
			if age >= life:
				p_act[i] = 0
				continue
			p_age[i] = age
			var u: float = age / maxf(life, 0.05)
			var sd: Vector3 = p_sd[i]
			var turb := Vector3(
				sin(t_now * 2.4 + sd.x),
				cos(t_now * 2.0 + sd.y) * 0.4 + 0.3,
				cos(t_now * 2.2 + sd.z)
			) * 0.25
			var v: Vector3 = p_vel[i] * exp(-dt * 1.6) + turb * dt
			p_vel[i] = v
			var p: Vector3 = p_pos[i] + v * dt
			p_pos[i] = p
			var sz: float = p_sz[i] * lerpf(1.0, 0.18, pow(maxf(u, 0.0), 0.85))
			mm.set_instance_transform(vis_idx, Transform3D(Basis.IDENTITY.scaled(Vector3(sz, sz, sz)), p))
			mm.set_instance_color(vis_idx, Color(1.0, 1.0, 1.0, 1.0))
			mm.set_instance_custom_data(vis_idx, Color(u, p_ph[i], p_st[i], 0.0))
			vis_idx += 1
		mm.visible_instance_count = vis_idx


static func _arr_to_color(v: Variant, fallback: Color) -> Color:
	if v is Array:
		var a: Array = v as Array
		if a.size() >= 4:
			return Color(float(a[0]), float(a[1]), float(a[2]), float(a[3]))
		elif a.size() >= 3:
			return Color(float(a[0]), float(a[1]), float(a[2]), 1.0)
	return fallback


static func _collect_meshes_into(node: Node, out: Array[MeshInstance3D]) -> void:
	if node is MeshInstance3D:
		out.append(node as MeshInstance3D)
	for c in node.get_children():
		_collect_meshes_into(c, out)


static func _find_first_anim_player(node: Node) -> AnimationPlayer:
	if node is AnimationPlayer:
		return node as AnimationPlayer
	for c in node.get_children():
		var f := _find_first_anim_player(c)
		if f != null:
			return f
	return null


static func _find_first_skeleton(node: Node) -> Skeleton3D:
	if node is Skeleton3D:
		return node as Skeleton3D
	for c in node.get_children():
		var f := _find_first_skeleton(c)
		if f != null:
			return f
	return null
