extends Node3D

## Built-in procedural stylized Fox mascot (zero external binary assets).
## Serves as the default fallback pet when Polyglot Pet Runtime launches without an external pack,
## and reacts cleanly to all Polyglot AgentActivityState transitions & cursor interactions.

const SHADER_TOON := preload("res://shaders/pet_stylized_toon.gdshader")
const SHADER_OUTLINE := preload("res://shaders/pet_stylized_outline.gdshader")

var _body_pivot: Node3D
var _head_pivot: Node3D
var _ear_l: Node3D
var _ear_r: Node3D
var _eye_l: MeshInstance3D
var _eye_r: MeshInstance3D
var _tail_pivots: Array[Node3D] = []
var _thought_orb: MeshInstance3D
var _alert_halo: MeshInstance3D
var _cheek_l_mat: ShaderMaterial
var _cheek_r_mat: ShaderMaterial

var _time: float = 0.0
var _agent_state: String = "idle"
var _look_target: Vector2 = Vector2.ZERO
var _head_rot_cur: Vector2 = Vector2.ZERO
var _blush: float = 0.0
var _blush_target: float = 0.0
var _happy_timer: float = 0.0
var _tail_impulse: float = 0.0
var _ear_impulse: float = 0.0
var _blink_timer: float = 2.4
var _blink_phase: float = -1.0
var _drag_vel: Vector3 = Vector3.ZERO
var _rng := RandomNumberGenerator.new()


func _ready() -> void:
	_rng.randomize()
	_build_fox()


func set_agent_state(state_name: String) -> void:
	_agent_state = state_name
	if state_name == "done":
		_happy_timer = 2.4
		_tail_impulse = 1.6


func set_look_target(norm_xy: Vector2) -> void:
	_look_target = Vector2(clampf(norm_xy.x, -1.0, 1.0), clampf(norm_xy.y, -1.0, 1.0))


func set_drag_velocity(vel_world: Vector3) -> void:
	_drag_vel = vel_world


func trigger_reaction(zone_id: String, intensity: float = 1.0) -> void:
	match zone_id:
		"head", "ears":
			_blush_target = 1.0
			_happy_timer = maxf(_happy_timer, 1.4)
			_ear_impulse = clampf(_ear_impulse + 0.9 * intensity, -2.0, 2.0)
		"tail":
			_tail_impulse = clampf(_tail_impulse + 2.2 * intensity, -4.0, 4.0)
			_blush_target = maxf(_blush_target, 0.7)
		"cheek":
			_blush_target = 1.0
			_ear_impulse = -0.8 * intensity
		_:
			_tail_impulse = clampf(_tail_impulse + 1.0 * intensity, -3.0, 3.0)


func get_hit_zones() -> Array[Dictionary]:
	var zones: Array[Dictionary] = []
	if _head_pivot != null:
		zones.append({"id": "head", "pos": _head_pivot.global_position + Vector3(0.0, 0.14, 0.0), "radius": 0.24})
		zones.append({"id": "cheek", "pos": _head_pivot.global_position + Vector3(0.0, -0.02, 0.16), "radius": 0.16})
	if _ear_l != null:
		zones.append({"id": "ears", "pos": _ear_l.global_position + Vector3(0.0, 0.10, 0.0), "radius": 0.14})
	if _ear_r != null:
		zones.append({"id": "ears", "pos": _ear_r.global_position + Vector3(0.0, 0.10, 0.0), "radius": 0.14})
	if _tail_pivots.size() >= 2:
		zones.append({"id": "tail", "pos": _tail_pivots[1].global_position, "radius": 0.24})
	if _body_pivot != null:
		zones.append({"id": "body", "pos": _body_pivot.global_position, "radius": 0.28})
	return zones


func _make_mat(col: Color, with_outline: bool = true, is_eye_m: bool = false) -> ShaderMaterial:
	var sm := ShaderMaterial.new()
	sm.shader = SHADER_TOON
	sm.set_shader_parameter("albedo_color", col)
	sm.set_shader_parameter("is_eye", is_eye_m)
	sm.set_shader_parameter("shadow_tint", Color(0.82, 0.70, 0.78))
	sm.set_shader_parameter("exposure_gain", 0.56)
	sm.set_shader_parameter("rim_strength", 0.30 if not is_eye_m else 0.08)
	sm.set_shader_parameter("metal_spec_strength", 0.0)
	if with_outline:
		var om := ShaderMaterial.new()
		om.shader = SHADER_OUTLINE
		om.set_shader_parameter("pigment_tint", 0.0)
		om.set_shader_parameter("outline_color", Color(0.24, 0.14, 0.16, 1.0))
		om.set_shader_parameter("outline_width_mm", 2.0)
		sm.next_pass = om
	return sm


func _add_part(parent: Node3D, mesh: Mesh, mat: Material, pos: Vector3, rot_deg: Vector3 = Vector3.ZERO, scl: Vector3 = Vector3.ONE) -> MeshInstance3D:
	var mi := MeshInstance3D.new()
	mi.mesh = mesh
	mi.material_override = mat
	mi.position = pos
	mi.rotation_degrees = rot_deg
	mi.scale = scl
	parent.add_child(mi)
	return mi


func _build_fox() -> void:
	var fur_orange := _make_mat(Color(0.95, 0.48, 0.24))
	var fur_cream := _make_mat(Color(0.99, 0.94, 0.87))
	var ear_dark := _make_mat(Color(0.25, 0.18, 0.22))
	var ear_pink := _make_mat(Color(0.98, 0.68, 0.72), false)
	var eye_dark := _make_mat(Color(0.12, 0.10, 0.16), false, true)
	var eye_hi := _make_mat(Color(1.0, 1.0, 1.0), false, true)
	var scarf_blue := _make_mat(Color(0.26, 0.44, 0.86))

	_body_pivot = Node3D.new()
	_body_pivot.position = Vector3(0.0, 0.34, 0.0)
	add_child(_body_pivot)

	# Plump seated torso + cream belly + cobalt scarf
	var torso_m := SphereMesh.new()
	torso_m.radius = 0.22; torso_m.height = 0.48
	_add_part(_body_pivot, torso_m, fur_orange, Vector3.ZERO, Vector3.ZERO, Vector3(0.95, 1.08, 0.92))

	var belly_m := SphereMesh.new()
	belly_m.radius = 0.16; belly_m.height = 0.34
	_add_part(_body_pivot, belly_m, fur_cream, Vector3(0.0, -0.02, 0.11), Vector3.ZERO, Vector3(0.92, 1.0, 0.70))

	var scarf_m := TorusMesh.new()
	scarf_m.inner_radius = 0.11; scarf_m.outer_radius = 0.175
	_add_part(_body_pivot, scarf_m, scarf_blue, Vector3(0.0, 0.19, 0.01), Vector3(8.0, 0.0, 0.0))

	# Cute front paws & seated hind paws
	var paw_m := CapsuleMesh.new()
	paw_m.radius = 0.055; paw_m.height = 0.22
	_add_part(_body_pivot, paw_m, ear_dark, Vector3(-0.095, -0.22, 0.12), Vector3(14.0, 0.0, 4.0))
	_add_part(_body_pivot, paw_m, ear_dark, Vector3(0.095, -0.22, 0.12), Vector3(14.0, 0.0, -4.0))
	var foot_m := SphereMesh.new()
	foot_m.radius = 0.085; foot_m.height = 0.12
	_add_part(_body_pivot, foot_m, ear_dark, Vector3(-0.17, -0.26, 0.04), Vector3(0.0, 22.0, 0.0), Vector3(0.85, 0.75, 1.25))
	_add_part(_body_pivot, foot_m, ear_dark, Vector3(0.17, -0.26, 0.04), Vector3(0.0, -22.0, 0.0), Vector3(0.85, 0.75, 1.25))

	# Head pivot
	_head_pivot = Node3D.new()
	_head_pivot.position = Vector3(0.0, 0.36, 0.02)
	_body_pivot.add_child(_head_pivot)

	var head_m := SphereMesh.new()
	head_m.radius = 0.24; head_m.height = 0.44
	_add_part(_head_pivot, head_m, fur_orange, Vector3.ZERO, Vector3.ZERO, Vector3(1.06, 0.96, 1.0))

	# Fluffy cream cheek tufts + snout + tiny nose
	var tuft_m := SphereMesh.new()
	tuft_m.radius = 0.13; tuft_m.height = 0.20
	_add_part(_head_pivot, tuft_m, fur_cream, Vector3(-0.14, -0.055, 0.10), Vector3(0.0, 0.0, -18.0), Vector3(1.15, 0.78, 0.85))
	_add_part(_head_pivot, tuft_m, fur_cream, Vector3(0.14, -0.055, 0.10), Vector3(0.0, 0.0, 18.0), Vector3(1.15, 0.78, 0.85))

	var snout_m := SphereMesh.new()
	snout_m.radius = 0.095; snout_m.height = 0.14
	_add_part(_head_pivot, snout_m, fur_cream, Vector3(0.0, -0.055, 0.21), Vector3.ZERO, Vector3(1.0, 0.78, 1.15))

	var nose_m := SphereMesh.new()
	nose_m.radius = 0.028; nose_m.height = 0.042
	_add_part(_head_pivot, nose_m, ear_dark, Vector3(0.0, -0.032, 0.295))

	# Soft blush patches
	_cheek_l_mat = _make_mat(Color(1.0, 0.52, 0.62, 0.0), false, true)
	_cheek_r_mat = _make_mat(Color(1.0, 0.52, 0.62, 0.0), false, true)
	var blush_m := SphereMesh.new()
	blush_m.radius = 0.036; blush_m.height = 0.040
	var bl_l := _add_part(_head_pivot, blush_m, _cheek_l_mat, Vector3(-0.125, -0.035, 0.205), Vector3.ZERO, Vector3(1.2, 0.65, 0.35))
	var bl_r := _add_part(_head_pivot, blush_m, _cheek_r_mat, Vector3(0.125, -0.035, 0.205), Vector3.ZERO, Vector3(1.2, 0.65, 0.35))
	bl_l.visible = false
	bl_r.visible = false
	bl_l.set_meta("blush_patch", true)
	bl_r.set_meta("blush_patch", true)

	# Expressive eyes + specular catchlights
	var eye_m := SphereMesh.new()
	eye_m.radius = 0.042; eye_m.height = 0.095
	_eye_l = _add_part(_head_pivot, eye_m, eye_dark, Vector3(-0.092, 0.025, 0.205), Vector3(0.0, -14.0, 0.0), Vector3(0.86, 1.08, 0.52))
	_eye_r = _add_part(_head_pivot, eye_m, eye_dark, Vector3(0.092, 0.025, 0.205), Vector3(0.0, 14.0, 0.0), Vector3(0.86, 1.08, 0.52))
	var hi_m := SphereMesh.new()
	hi_m.radius = 0.015; hi_m.height = 0.030
	_add_part(_eye_l, hi_m, eye_hi, Vector3(0.014, 0.018, 0.036))
	_add_part(_eye_r, hi_m, eye_hi, Vector3(0.014, 0.018, 0.036))

	# Big articulated fox ears
	var ear_m := CylinderMesh.new()
	ear_m.top_radius = 0.008; ear_m.bottom_radius = 0.095; ear_m.height = 0.28
	var ear_in_m := CylinderMesh.new()
	ear_in_m.top_radius = 0.004; ear_in_m.bottom_radius = 0.056; ear_in_m.height = 0.20

	_ear_l = Node3D.new()
	_ear_l.position = Vector3(-0.145, 0.165, -0.01)
	_ear_l.rotation_degrees = Vector3(-6.0, 8.0, 22.0)
	_head_pivot.add_child(_ear_l)
	_add_part(_ear_l, ear_m, fur_orange, Vector3(0.0, 0.12, 0.0), Vector3.ZERO, Vector3(1.0, 1.0, 0.58))
	_add_part(_ear_l, ear_in_m, ear_pink, Vector3(0.0, 0.10, 0.028), Vector3.ZERO, Vector3(1.0, 1.0, 0.45))

	_ear_r = Node3D.new()
	_ear_r.position = Vector3(0.145, 0.165, -0.01)
	_ear_r.rotation_degrees = Vector3(-6.0, -8.0, -22.0)
	_head_pivot.add_child(_ear_r)
	_add_part(_ear_r, ear_m, fur_orange, Vector3(0.0, 0.12, 0.0), Vector3.ZERO, Vector3(1.0, 1.0, 0.58))
	_add_part(_ear_r, ear_in_m, ear_pink, Vector3(0.0, 0.10, 0.028), Vector3.ZERO, Vector3(1.0, 1.0, 0.45))

	# Articulated 3-segment fluffy tail
	var tail_parent: Node3D = _body_pivot
	var seg_specs := [
		{"pos": Vector3(0.0, -0.14, -0.16), "rad": 0.10, "len": 0.24, "mat": fur_orange},
		{"pos": Vector3(0.0, 0.06, -0.18), "rad": 0.135, "len": 0.28, "mat": fur_orange},
		{"pos": Vector3(0.0, 0.10, -0.18), "rad": 0.115, "len": 0.24, "mat": fur_cream},
	]
	for spec in seg_specs:
		var piv := Node3D.new()
		piv.position = spec["pos"]
		tail_parent.add_child(piv)
		var sm := SphereMesh.new()
		sm.radius = float(spec["rad"]); sm.height = float(spec["len"])
		_add_part(piv, sm, spec["mat"], Vector3(0.0, 0.04, -0.09), Vector3(62.0, 0.0, 0.0))
		_tail_pivots.append(piv)
		tail_parent = piv

	# Subtle AgentState garnish: thinking orb & needs_permission halo (hidden at idle)
	var orb_m := SphereMesh.new()
	orb_m.radius = 0.055; orb_m.height = 0.11
	_thought_orb = _add_part(_head_pivot, orb_m, _make_mat(Color(0.55, 0.78, 1.0), false, true), Vector3(0.28, 0.30, 0.06))
	_thought_orb.visible = false

	var halo_m := TorusMesh.new()
	halo_m.inner_radius = 0.14; halo_m.outer_radius = 0.17
	_alert_halo = _add_part(_head_pivot, halo_m, _make_mat(Color(1.0, 0.78, 0.32), false, true), Vector3(0.0, 0.38, 0.0))
	_alert_halo.visible = false


func _process(delta: float) -> void:
	_time += delta
	var dt: float = clampf(delta, 0.001, 0.05)

	# Smooth blush & impulses decay
	_happy_timer = maxf(0.0, _happy_timer - dt)
	if _happy_timer <= 0.0:
		_blush_target = 0.0
	_blush = lerpf(_blush, _blush_target, clampf(dt * 6.0, 0.0, 1.0))
	_tail_impulse = lerpf(_tail_impulse, 0.0, clampf(dt * 4.5, 0.0, 1.0))
	_ear_impulse = lerpf(_ear_impulse, 0.0, clampf(dt * 5.5, 0.0, 1.0))

	for ch in _head_pivot.get_children():
		if ch is MeshInstance3D and ch.has_meta("blush_patch"):
			ch.visible = _blush > 0.06
			ch.scale = Vector3(1.2, 0.65, 0.35) * lerpf(0.7, 1.15, _blush)

	# Breathing & AgentState posture
	var breath: float = sin(_time * 2.2) * 0.012
	var hop: float = 0.0
	var wag_speed: float = 2.4
	var wag_amp: float = 0.18
	var head_tilt_z: float = 0.0

	match _agent_state:
		"thinking":
			head_tilt_z = 0.18
			wag_speed = 1.4; wag_amp = 0.10
		"talking", "working":
			wag_speed = 5.4; wag_amp = 0.34
			hop = absf(sin(_time * 5.2)) * 0.025
		"needs_permission":
			wag_speed = 4.2; wag_amp = 0.24
			hop = absf(sin(_time * 3.8)) * 0.035
		"done":
			wag_speed = 6.5; wag_amp = 0.42
			hop = absf(sin(_time * 7.2)) * 0.065
		"error":
			head_tilt_z = -0.14
			wag_speed = 0.9; wag_amp = 0.05

	if _happy_timer > 0.0:
		wag_speed = maxf(wag_speed, 5.8)
		wag_amp = maxf(wag_amp, 0.34)
		hop = maxf(hop, absf(sin(_time * 6.8)) * 0.035)

	_body_pivot.position.y = 0.34 + breath + hop
	_body_pivot.rotation.z = clampf(-_drag_vel.x * 0.08, -0.35, 0.35)

	# Cursor look-at
	var tgt_yaw: float = _look_target.x * 0.42
	var tgt_pitch: float = -_look_target.y * 0.24
	_head_rot_cur = _head_rot_cur.lerp(Vector2(tgt_yaw, tgt_pitch), clampf(dt * 8.0, 0.0, 1.0))
	_head_pivot.rotation = Vector3(_head_rot_cur.y + sin(_time * 1.7) * 0.03, _head_rot_cur.x, head_tilt_z)

	# Ears
	var ear_droop: float = -0.32 if _agent_state == "error" else (0.14 if _agent_state == "needs_permission" else 0.0)
	var ear_wig: float = sin(_time * 9.0) * _ear_impulse * 0.22
	_ear_l.rotation = Vector3(-0.10, 0.14, 0.38 - ear_droop + ear_wig)
	_ear_r.rotation = Vector3(-0.10, -0.14, -0.38 + ear_droop - ear_wig)

	# Articulated tail wag + drag lag
	for i in range(_tail_pivots.size()):
		var ph: float = _time * wag_speed - float(i) * 0.65
		var amp: float = (wag_amp + absf(_tail_impulse) * 0.18) * (1.0 + float(i) * 0.35)
		var drag_yaw: float = clampf(-_drag_vel.x * 0.12, -0.45, 0.45)
		_tail_pivots[i].rotation = Vector3(0.08 * sin(ph * 0.5), sin(ph) * amp + drag_yaw, 0.0)

	# Blink + happy squint
	_blink_timer -= dt
	if _blink_timer <= 0.0 and _blink_phase < 0.0:
		_blink_phase = 0.0
		_blink_timer = _rng.randf_range(2.4, 5.2)
	var eye_open: float = 1.0
	if _blink_phase >= 0.0:
		_blink_phase += dt
		if _blink_phase < 0.07:
			eye_open = lerpf(1.0, 0.12, _blink_phase / 0.07)
		elif _blink_phase < 0.12:
			eye_open = 0.12
		elif _blink_phase < 0.22:
			eye_open = lerpf(0.12, 1.0, (_blink_phase - 0.12) / 0.10)
		else:
			_blink_phase = -1.0
	if _agent_state == "sleep":
		eye_open = 0.14
	elif _happy_timer > 0.0 or _agent_state == "done":
		eye_open = minf(eye_open, 0.42)
	_eye_l.scale = Vector3(0.86, 1.08 * eye_open, 0.52)
	_eye_r.scale = Vector3(0.86, 1.08 * eye_open, 0.52)

	# Unified floating status bubbles are now rendered by PetBubbleOverlay (keep legacy meshes hidden)
	_thought_orb.visible = false
	_alert_halo.visible = false
