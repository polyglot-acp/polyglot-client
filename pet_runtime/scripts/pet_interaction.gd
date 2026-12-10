extends Node

const PetConfig = preload("res://scripts/pet_config.gd")
const PetLoader = preload("res://scripts/pet_loader.gd")
const PetPhysicsSolver = preload("res://scripts/pet_physics_solver.gd")
const PetExpressionDriver = preload("res://scripts/pet_expression_driver.gd")
const PetSampleFox = preload("res://scripts/pet_sample_fox.gd")

## Character-agnostic body-part & cloth interaction controller for Polyglot Pet Runtime.
## Features:
##   - Rig-agnostic skeleton-space Spine1 + Neck + Head + Eye cursor look-at
##     (works identically regardless of bone-local roll/axis conventions: Unity/Maya/Blender/VRM!)
##   - Critically-damped spring smoothing, natural anatomical angle clamps, and idle gaze relax
##   - Hover brush impulse on cloth, cloak, hair, ribbons, and fluffy tails
##   - Click-and-drag soft spring grab & release on cloth/tail/hair
##   - Anatomical hit-zone reactions: headpat rub, tail fluff/touch, cheek poke, gentle torso/bust tap

signal zone_reacted(zone_id: String, reaction_name: String, bubble_id: String, duration_sec: float)
signal drag_window_requested
signal drag_window_ended
signal open_chat_requested


class LookAtModifier extends SkeletonModifier3D:
	var spine_idx: int = -1
	var neck_idx: int = -1
	var head_idx: int = -1
	var eye_l_idx: int = -1
	var eye_r_idx: int = -1
	var head_yaw: float = 0.0
	var head_pitch: float = 0.0
	var eye_yaw: float = 0.0
	var eye_pitch: float = 0.0
	var head_nod: float = 0.0
	var head_recoil_yaw: float = 0.0
	var head_tilt_roll: float = 0.0
	var enabled_look: bool = true

	func _apply_world_delta(skel: Skeleton3D, bi: int, yaw: float, pitch: float, roll: float) -> void:
		if bi < 0:
			return
		if absf(yaw) < 1e-4 and absf(pitch) < 1e-4 and absf(roll) < 1e-4:
			return
		# Compose rotation strictly in SKELETON space (+Y = Up, +X = Screen Right, +Z = Facing Camera)
		# so bone-local axis conventions (e.g. X-along-bone Maya/Unity rigs) NEVER cause inverted twist!
		var dq_sk: Quaternion = (
			Quaternion(Vector3.UP, yaw)
			* Quaternion(Vector3.RIGHT, pitch)
			* Quaternion(Vector3.BACK, roll)
		).normalized()
		var cur_gp: Transform3D = skel.get_bone_global_pose(bi)
		var new_gp_b: Basis = (Basis(dq_sk) * cur_gp.basis).orthonormalized()
		var par_i: int = skel.get_bone_parent(bi)
		var par_b_inv: Basis = skel.get_bone_global_pose(par_i).basis.inverse() if par_i >= 0 else Basis.IDENTITY
		var new_loc_q: Quaternion = (par_b_inv * new_gp_b).get_rotation_quaternion().normalized()
		skel.set_bone_pose_rotation(bi, new_loc_q)

	func _process_modification_with_delta(_delta: float) -> void:
		var skel: Skeleton3D = get_skeleton()
		if skel == null:
			return
		var tot_yaw: float = (head_yaw if enabled_look else 0.0) + head_recoil_yaw
		var tot_pitch: float = (head_pitch if enabled_look else 0.0) + head_nod
		var tot_roll: float = head_tilt_roll

		# Apply strictly parent -> child so Godot updates each child's global pose cleanly
		_apply_world_delta(skel, spine_idx, tot_yaw * 0.14, tot_pitch * 0.10, tot_roll * 0.12)
		_apply_world_delta(skel, neck_idx, tot_yaw * 0.32, tot_pitch * 0.30, tot_roll * 0.28)
		_apply_world_delta(skel, head_idx, tot_yaw * 0.54, tot_pitch * 0.60, tot_roll * 0.60)
		if enabled_look:
			var ey: float = clampf((eye_yaw - head_yaw) * 0.55 + eye_yaw * 0.15, -0.22, 0.22)
			var ep: float = clampf((eye_pitch - head_pitch) * 0.50 + eye_pitch * 0.12, -0.14, 0.14)
			_apply_world_delta(skel, eye_l_idx, ey, ep, 0.0)
			_apply_world_delta(skel, eye_r_idx, ey, ep, 0.0)


class HitZone extends RefCounted:
	var id: String = ""
	var bone_idx: int = -1
	var local_offset: Vector3 = Vector3.ZERO
	var radius: float = 0.14
	var reaction: String = "happy"


var _cfg: PetConfig
var _camera: Camera3D
var _skel: Skeleton3D
var _physics: PetPhysicsSolver
var _expr: PetExpressionDriver
var _fox: PetSampleFox
var _look_mod: LookAtModifier

var _zones: Array[HitZone] = []
var _reaction_manifest: Dictionary = {}

# Active interaction state
var _left_down: bool = false
var _press_pos_vp: Vector2 = Vector2.ZERO
var _press_time_msec: int = 0
var _active_mode: String = "" # "grab_cloth" | "headpat" | "drag_window" | "pending_click"
var _grab_depth: float = 2.0
var _headpat_accum: float = 0.0
var _tail_cooldown: float = 0.0

# Critically-damped spring look-at state (eyes lead head naturally; relaxes gently when cursor is idle)
var _eye_look: Vector2 = Vector2.ZERO
var _eye_vel: Vector2 = Vector2.ZERO
var _head_look: Vector2 = Vector2.ZERO
var _head_vel: Vector2 = Vector2.ZERO
var _last_cursor_scr: Vector2i = Vector2i.ZERO
var _cursor_still_sec: float = 0.0
var _debug_look_override_active: bool = false
var _debug_look_target: Vector2 = Vector2.ZERO

# Spring-damped reaction motion (headpat nod, cheek recoil, thinking tilt)
var _nod_val: float = 0.0
var _nod_vel: float = 0.0
var _recoil_val: float = 0.0
var _recoil_vel: float = 0.0
var _tilt_target: float = 0.0
var _tilt_cur: float = 0.0
var _look_weight_target: float = 1.0
var _look_weight_cur: float = 1.0


func setup(cfg: PetConfig, camera: Camera3D, pet: PetLoader.LoadedPet, expr: PetExpressionDriver) -> void:
	_cfg = cfg
	_camera = camera
	_skel = pet.skeleton
	_physics = pet.physics_sim
	_expr = expr
	_fox = pet.root as PetSampleFox if pet.is_sample_fox else null
	_zones.clear()
	_reaction_manifest = {}
	var rm_v: Variant = pet.manifest.get("reactions", {})
	if rm_v is Dictionary:
		_reaction_manifest = (rm_v as Dictionary).duplicate(true)
	_last_cursor_scr = DisplayServer.mouse_get_position()

	if _look_mod != null and is_instance_valid(_look_mod):
		_look_mod.queue_free()
		_look_mod = null

	if _skel != null:
		_look_mod = LookAtModifier.new()
		_look_mod.name = "PetLookAtModifier"
		_look_mod.spine_idx = _find_bone_matching(_skel, ["spine2", "upperchest", "spine1", "chest"])
		_look_mod.neck_idx = _find_bone_matching(_skel, ["neck"])
		_look_mod.head_idx = _find_bone_matching(_skel, ["head"])
		_look_mod.eye_l_idx = _find_bone_matching(_skel, ["lefteye", "eye_l", "l_eye", "eye.l"])
		_look_mod.eye_r_idx = _find_bone_matching(_skel, ["righteye", "eye_r", "r_eye", "eye.r"])
		_skel.add_child(_look_mod)
		# Place BEFORE PetPhysicsSolver so hair/ears/braids naturally react to head turns!
		_skel.move_child(_look_mod, 0)
		_build_hit_zones(_skel, pet.manifest)


func set_agent_state(state_name: String, state_cfg: Dictionary = {}) -> void:
	if state_cfg.has("head_tilt"):
		_tilt_target = float(state_cfg["head_tilt"])
	else:
		match state_name:
			"thinking": _tilt_target = 0.12
			"error":    _tilt_target = -0.10
			"sleep":    _tilt_target = 0.14
			"done":     _tilt_target = 0.0; _nod_vel += 1.5
			_:          _tilt_target = 0.0

	if state_cfg.has("look_weight"):
		_look_weight_target = clampf(float(state_cfg["look_weight"]), 0.0, 1.0)
	else:
		match state_name:
			"sleep":    _look_weight_target = 0.0
			"thinking": _look_weight_target = 0.50
			"working":  _look_weight_target = 0.60
			_:          _look_weight_target = 1.0


func set_debug_look_override(enabled: bool, norm_xy: Vector2 = Vector2.ZERO) -> void:
	_debug_look_override_active = enabled
	_debug_look_target = Vector2(clampf(norm_xy.x, -1.0, 1.0), clampf(norm_xy.y, -1.0, 1.0))


func _build_hit_zones(skel: Skeleton3D, manifest: Dictionary) -> void:
	var custom_zones: Variant = manifest.get("zones", [])
	if custom_zones is Array and not (custom_zones as Array).is_empty():
		for zd_v in (custom_zones as Array):
			if not (zd_v is Dictionary):
				continue
			var zd: Dictionary = zd_v
			var bi: int = skel.find_bone(String(zd.get("bone", "")))
			if bi >= 0:
				var hz := HitZone.new()
				hz.id = String(zd.get("id", "body"))
				hz.bone_idx = bi
				var off_v: Variant = zd.get("offset", [0.0, 0.0, 0.0])
				if off_v is Array and (off_v as Array).size() == 3:
					hz.local_offset = Vector3(float(off_v[0]), float(off_v[1]), float(off_v[2]))
				hz.radius = float(zd.get("radius", 0.14))
				hz.reaction = String(zd.get("reaction", "happy"))
				_zones.append(hz)
		if not _zones.is_empty():
			return

	# Auto-discover standard anatomical zones using skeleton-space offsets (rig-axis agnostic!)
	var head_b: int = _find_bone_matching(skel, ["head"])
	if head_b >= 0:
		var z_top := HitZone.new()
		z_top.id = "head"; z_top.bone_idx = head_b; z_top.local_offset = Vector3(0.0, 0.12, 0.0); z_top.radius = 0.14; z_top.reaction = "happy"
		_zones.append(z_top)
		var z_chk := HitZone.new()
		z_chk.id = "cheek"; z_chk.bone_idx = head_b; z_chk.local_offset = Vector3(0.0, 0.02, 0.08); z_chk.radius = 0.10; z_chk.reaction = "shy"
		_zones.append(z_chk)

	var chest_b: int = _find_bone_matching(skel, ["spine2", "upperchest", "spine1", "chest"])
	if chest_b >= 0:
		var z_ch := HitZone.new()
		z_ch.id = "chest"; z_ch.bone_idx = chest_b; z_ch.local_offset = Vector3(0.0, 0.05, 0.08); z_ch.radius = 0.13; z_ch.reaction = "shy"
		_zones.append(z_ch)

	var hips_b: int = _find_bone_matching(skel, ["hips", "pelvis", "spine"])
	if hips_b >= 0:
		var z_bd := HitZone.new()
		z_bd.id = "body"; z_bd.bone_idx = hips_b; z_bd.local_offset = Vector3(0.0, 0.08, 0.0); z_bd.radius = 0.18; z_bd.reaction = "happy"
		_zones.append(z_bd)

	var n_bones: int = skel.get_bone_count()
	for bi in range(n_bones):
		var blow: String = skel.get_bone_name(bi).to_lower()
		if (blow.contains("tail") or blow.contains("weiba")) and not blow.contains("cloth") and (blow.ends_with("02") or blow.ends_with("04") or blow.ends_with("05")):
			var z_t := HitZone.new()
			z_t.id = "tail"; z_t.bone_idx = bi; z_t.radius = 0.16; z_t.reaction = "surprised"
			_zones.append(z_t)


static func _find_bone_matching(skel: Skeleton3D, patterns: Array[String]) -> int:
	var n: int = skel.get_bone_count()
	for pat in patterns:
		for bi in range(n):
			if skel.get_bone_name(bi).to_lower() == pat:
				return bi
	for pat in patterns:
		for bi in range(n):
			var low: String = skel.get_bone_name(bi).to_lower()
			if low.contains(pat) and not low.contains("cloth") and not low.contains("hair"):
				return bi
	return -1


func handle_input(event: InputEvent) -> bool:
	if _cfg == null or _camera == null:
		return false

	if event is InputEventMouseButton:
		var mb := event as InputEventMouseButton
		if mb.button_index == MOUSE_BUTTON_MIDDLE:
			if mb.pressed:
				_active_mode = "drag_window"
				drag_window_requested.emit()
			else:
				if _active_mode == "drag_window":
					_active_mode = ""
					drag_window_ended.emit()
			return true

		if mb.button_index == MOUSE_BUTTON_LEFT:
			if mb.pressed:
				if mb.double_click and not mb.alt_pressed and not mb.shift_pressed:
					_left_down = false
					_active_mode = ""
					open_chat_requested.emit()
					return true
				_left_down = true
				_press_pos_vp = mb.position
				_press_time_msec = Time.get_ticks_msec()
				_headpat_accum = 0.0

				if mb.alt_pressed or _cfg.interaction_level != PetConfig.InteractionLevel.FULL:
					_active_mode = "drag_window"
					drag_window_requested.emit()
					return true

				var ray_o: Vector3 = _camera.project_ray_origin(mb.position)
				var ray_d: Vector3 = _camera.project_ray_normal(mb.position)
				var zone_id: String = _raycast_zone(ray_o, ray_d)

				if zone_id == "head" or zone_id == "ears":
					_active_mode = "headpat"
					return true

				if _physics != null and (mb.shift_pressed or zone_id == "" or zone_id == "tail"):
					var gres: Dictionary = _physics.begin_grab(ray_o, ray_d, 0.16)
					if bool(gres.get("hit", false)):
						_active_mode = "grab_cloth"
						var wp: Vector3 = gres["world_pos"]
						_grab_depth = maxf(0.4, (wp - ray_o).dot(ray_d))
						if String(gres.get("group", "")) == "tail":
							_trigger_zone_reaction("tail", 0.7)
						return true

				_active_mode = "pending_click"
				return true
			else:
				var was_mode: String = _active_mode
				_left_down = false
				_active_mode = ""
				if was_mode == "grab_cloth" and _physics != null:
					_physics.end_grab()
				elif was_mode == "drag_window":
					drag_window_ended.emit()
				elif was_mode == "pending_click" or (was_mode == "headpat" and _headpat_accum < 28.0):
					var elapsed_ms: int = Time.get_ticks_msec() - _press_time_msec
					if elapsed_ms < 320 and mb.position.distance_to(_press_pos_vp) < 14.0:
						var ro: Vector3 = _camera.project_ray_origin(mb.position)
						var rd: Vector3 = _camera.project_ray_normal(mb.position)
						var zid: String = _raycast_zone(ro, rd)
						if zid != "":
							_trigger_zone_reaction(zid, 1.0)
				return true

	elif event is InputEventMouseMotion:
		var mm := event as InputEventMouseMotion
		if _active_mode == "pending_click" and _left_down:
			if mm.position.distance_to(_press_pos_vp) >= 8.0:
				_active_mode = "drag_window"
				drag_window_requested.emit()
				return true
		elif _active_mode == "grab_cloth" and _physics != null and _physics.is_grabbing():
			var ro_g: Vector3 = _camera.project_ray_origin(mm.position)
			var rd_g: Vector3 = _camera.project_ray_normal(mm.position)
			_physics.update_grab(ro_g + rd_g * _grab_depth)
			return true
		elif _active_mode == "headpat" and _left_down:
			_headpat_accum += mm.relative.length()
			if _headpat_accum >= 24.0:
				_headpat_accum = 0.0
				_trigger_zone_reaction("head", 0.85)
			return true
		elif not _left_down and _cfg.interaction_level == PetConfig.InteractionLevel.FULL:
			_handle_hover_brush(mm.position, mm.relative)

	return false


func _handle_hover_brush(vp_pos: Vector2, rel_px: Vector2) -> void:
	var spd_px: float = rel_px.length()
	if spd_px < 1.8:
		return
	var ro: Vector3 = _camera.project_ray_origin(vp_pos)
	var rd: Vector3 = _camera.project_ray_normal(vp_pos)

	if _physics != null:
		var right_w: Vector3 = _camera.global_transform.basis.x
		var up_w: Vector3 = _camera.global_transform.basis.y
		var vel_w: Vector3 = (right_w * rel_px.x - up_w * rel_px.y) * 0.12
		var bres: Dictionary = _physics.apply_cursor_brush(ro, rd, vel_w, 0.14)
		if bool(bres.get("hit", false)) and String(bres.get("group", "")) == "tail" and _tail_cooldown <= 0.0 and spd_px > 9.0:
			_tail_cooldown = 1.4
			_trigger_zone_reaction("tail", 0.65)
	elif _fox != null and spd_px > 10.0 and _tail_cooldown <= 0.0:
		var zid: String = _raycast_zone(ro, rd)
		if zid == "tail" or zid == "head":
			_tail_cooldown = 0.9
			_trigger_zone_reaction(zid, 0.6)


func _raycast_zone(ray_o: Vector3, ray_d: Vector3) -> String:
	var best_t: float = 1e9
	var best_id: String = ""
	if _fox != null:
		for zd in _fox.get_hit_zones():
			var p: Vector3 = zd["pos"]
			var r: float = float(zd["radius"])
			var to_p: Vector3 = p - ray_o
			var t: float = maxf(to_p.dot(ray_d), 0.0)
			var d: float = (to_p - ray_d * t).length()
			if d <= r and t < best_t:
				best_t = t
				best_id = String(zd["id"])
		return best_id

	if _skel == null:
		return ""
	var sk_xf: Transform3D = _skel.global_transform
	for hz in _zones:
		# Offset in skeleton space (rig-axis agnostic!)
		var wp: Vector3 = sk_xf * (_skel.get_bone_global_pose(hz.bone_idx).origin + hz.local_offset)
		var to_p: Vector3 = wp - ray_o
		var t: float = maxf(to_p.dot(ray_d), 0.0)
		var d: float = (to_p - ray_d * t).length()
		if d <= hz.radius and t < best_t:
			best_t = t
			best_id = hz.id
	return best_id


func _trigger_zone_reaction(zone_id: String, intensity: float) -> void:
	var react_name: String = "happy"
	var bubble_id: String = "heart"
	var cheek_idx: int = -1
	var dur_sec: float = 2.0
	match zone_id:
		"head", "ears":
			react_name = "happy"
			bubble_id = "heart"
			_nod_vel += 2.2 * intensity
			if _physics != null:
				_physics.apply_group_impulse("ear", Vector3(0.0, -0.75 * intensity, 0.0))
				_physics.apply_group_impulse("hair", Vector3(0.0, -0.28 * intensity, 0.12 * intensity))
		"tail":
			react_name = "surprised"
			bubble_id = "alert"
			_recoil_vel += 1.6 * intensity
			if _physics != null:
				var dir_x: float = 1.4 if (Time.get_ticks_msec() % 2 == 0) else -1.4
				_physics.apply_group_impulse("tail", Vector3(dir_x * intensity, 0.55 * intensity, -0.45 * intensity))
		"cheek":
			react_name = "shy"
			bubble_id = "sakura"
			_recoil_vel -= 1.8 * intensity
		"chest":
			react_name = "shy"
			bubble_id = "angry"
			_nod_vel += 0.9 * intensity
			if _physics != null:
				_physics.apply_soft_bust_impulse(Vector3(0.0, 0.12 * intensity, -0.09 * intensity))
		_:
			react_name = "happy"
			bubble_id = "heart"
			_nod_vel += 1.0 * intensity

	# Apply any custom pack reaction mapping from pet.json ("reactions")
	var custom_v: Variant = _reaction_manifest.get(zone_id, null)
	if custom_v == null and zone_id == "ears":
		custom_v = _reaction_manifest.get("head", null)
	if custom_v is Dictionary:
		var cd: Dictionary = custom_v as Dictionary
		if cd.has("expression"):
			react_name = String(cd["expression"])
		if cd.has("cheek_overlay"):
			cheek_idx = int(cd["cheek_overlay"])
		if cd.has("bubble"):
			bubble_id = String(cd["bubble"])
		if cd.has("duration"):
			dur_sec = float(cd["duration"])

	if _expr != null:
		_expr.trigger_reaction(react_name, dur_sec, cheek_idx)
	if _fox != null:
		_fox.trigger_reaction(zone_id, intensity)
	zone_reacted.emit(zone_id, react_name, bubble_id, dur_sec)


func _process(delta: float) -> void:
	var dt: float = clampf(delta, 0.001, 0.05)
	_tail_cooldown = maxf(0.0, _tail_cooldown - dt)

	# Critically-damped harmonic springs for headpat nod & cheek-poke recoil
	var nod_acc: float = -42.0 * _nod_val - 11.5 * _nod_vel
	_nod_vel += nod_acc * dt
	_nod_val = clampf(_nod_val + _nod_vel * dt, -0.18, 0.22)

	var rec_acc: float = -36.0 * _recoil_val - 10.5 * _recoil_vel
	_recoil_vel += rec_acc * dt
	_recoil_val = clampf(_recoil_val + _recoil_vel * dt, -0.24, 0.24)

	_tilt_cur = lerpf(_tilt_cur, _tilt_target, clampf(dt * 5.0, 0.0, 1.0))
	_look_weight_cur = lerpf(_look_weight_cur, _look_weight_target, clampf(dt * 5.0, 0.0, 1.0))

	# Natural human cursor look-at with soft saturation, eye-leads-head spring, and idle relax
	var want_look: bool = (_cfg != null and _cfg.interaction_level != PetConfig.InteractionLevel.OFF)
	var tgt_eye := Vector2.ZERO
	var tgt_head := Vector2.ZERO

	if _debug_look_override_active:
		tgt_eye = _debug_look_target
		tgt_head = _debug_look_target
	elif want_look:
		var m_scr_i: Vector2i = DisplayServer.mouse_get_position()
		if m_scr_i != _last_cursor_scr:
			_last_cursor_scr = m_scr_i
			_cursor_still_sec = 0.0
		else:
			_cursor_still_sec += dt

		# Gently relax gaze back toward viewer after 4.5s of untouched cursor
		if _cursor_still_sec < 4.5:
			var w_pos: Vector2 = Vector2(DisplayServer.window_get_position())
			var w_sz: Vector2 = Vector2(DisplayServer.window_get_size())
			var head_scr: Vector2 = w_pos + Vector2(w_sz.x * 0.5, w_sz.y * 0.24)
			var norm_span: float = maxf(w_sz.y * 1.15, 360.0)
			var raw: Vector2 = (Vector2(m_scr_i) - head_scr) / norm_span
			var r_len: float = raw.length()
			if r_len < 4.5:
				# Smooth soft-saturation curve (zero hard snap at screen edges!)
				var soft_mag: float = r_len / (1.0 + r_len * 0.72)
				var dir: Vector2 = (raw / r_len) if r_len > 1e-4 else Vector2.ZERO
				tgt_eye = dir * clampf(soft_mag, 0.0, 1.0)
				# Subtle deadzone for head so tiny mouse nudges move eyes without twitching the neck
				var head_mag: float = maxf(0.0, soft_mag - 0.07) / 0.93
				tgt_head = dir * clampf(head_mag, 0.0, 1.0)

	# Eyes track briskly (omega=12); head follows smoothly & organically (omega=5.8)
	var eye_acc: Vector2 = (tgt_eye - _eye_look) * 144.0 - _eye_vel * 24.0
	_eye_vel += eye_acc * dt
	_eye_look += _eye_vel * dt

	var head_acc: Vector2 = (tgt_head - _head_look) * 33.6 - _head_vel * 11.6
	_head_vel += head_acc * dt
	_head_look += _head_vel * dt

	if _fox != null:
		_fox.set_look_target(_head_look)

	if _look_mod != null:
		_look_mod.enabled_look = want_look and _look_weight_cur > 0.02
		# Natural human comfort range scaled softly by active daily pose weight
		_look_mod.head_yaw = _head_look.x * 0.42 * _look_weight_cur
		_look_mod.head_pitch = _head_look.y * 0.24 * _look_weight_cur
		_look_mod.eye_yaw = _eye_look.x * 0.45 * _look_weight_cur
		_look_mod.eye_pitch = _eye_look.y * 0.26 * _look_weight_cur
		_look_mod.head_nod = _nod_val
		_look_mod.head_recoil_yaw = _recoil_val
		_look_mod.head_tilt_roll = _tilt_cur
