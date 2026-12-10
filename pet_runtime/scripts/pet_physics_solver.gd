extends SkeletonModifier3D

## High-performance typed BoneCloth / SpringBone XPBD solver for Polyglot Pet Runtime.
## Features statically typed structs, zero per-tick allocations, AABB & centerline-first
## collision culling, adaptive sub-iterations, universal quality_level (Off / Lite / Full),
## and live cursor brush + soft spring grab APIs for interactive cloth, hair, and tail touch.

const SUB_ITERATIONS_ACTIVE: int = 4
const SUB_ITERATIONS_IDLE: int = 2
const FIXED_DT: float = 1.0 / 60.0
const TELEPORT_DIST: float = 0.55
const TELEPORT_ANGLE_RAD: float = 1.65 # ~95 deg
const RAD_26: float = 0.4537856055
const RAD_34: float = 0.5934119457
const RAD_38: float = 0.6632251158
const RAD_64: float = 1.1170107213
const RAD_98: float = 1.7104226670
const RAD_108: float = 1.8849555922
const RAD_720: float = 12.5663706144

const GRP_CLOTH: int = 0
const GRP_SKIRT: int = 1
const GRP_HAIR: int = 2
const GRP_TAIL: int = 3
const GRP_EAR: int = 4
const GRP_TASSEL: int = 5
const GRP_RIBBON: int = 6

var simulation_enabled: bool = true
var quality_level: int = 2 # 0 = Off, 1 = Lite (30Hz / 2 iters), 2 = Full (60Hz / adaptive 2-4 iters)
var external_wind: Vector3 = Vector3.ZERO
var gravity_scale: float = 1.0
var inertia_scale: float = 1.0

# Interactive cursor grab state (soft spring tether enforced BEFORE colliders/length constraints)
var _grab_ci: int = -1
var _grab_k: int = -1
var _grab_target_sk: Vector3 = Vector3.ZERO
var _grab_strength: float = 0.42


class ClothCollider extends RefCounted:
	var id: String = ""
	var name: String = ""
	var bone_idx: int = -1
	var is_capsule: bool = true
	var is_leg: bool = false
	var is_torso: bool = false
	var p0_local: Vector3 = Vector3.ZERO
	var p1_local: Vector3 = Vector3.ZERO
	var sr: float = 0.06
	var er: float = 0.06
	var p0_sk: Vector3 = Vector3.ZERO
	var p1_sk: Vector3 = Vector3.ZERO
	var ab_sk: Vector3 = Vector3.ZERO
	var ab_len2: float = 0.0
	var inv_ab_len2: float = 0.0
	var ab_dir: Vector3 = Vector3.DOWN
	var mid_sk: Vector3 = Vector3.ZERO
	var bound_r: float = 0.06
	var dr: float = 0.0
	var max_r: float = 0.06
	var min_sk: Vector3 = Vector3.ZERO
	var max_sk: Vector3 = Vector3.ZERO


class AnchorBlendEntry extends RefCounted:
	var bone_idx: int = -1
	var w: float = 0.0
	var local_rest: Array[Transform3D] = []


class ClothChain extends RefCounted:
	var bone_indices: PackedInt32Array = PackedInt32Array()
	var root_name: String = ""
	var n_bones: int = 0
	var n_pts: int = 0
	var n_segs: int = 0
	var extend_end: bool = false
	var end_length: float = 0.06
	var end_local_dir: Vector3 = Vector3(1.0, 0.0, 0.0)
	var bone_lengths: PackedFloat32Array = PackedFloat32Array()
	var total_len: float = 0.0
	var rest_positions: Array[Vector3] = []
	var backstop_ref_bones: PackedInt32Array = PackedInt32Array()
	var backstop_local_norms: Array[Vector3] = []
	var collider_indices: PackedInt32Array = PackedInt32Array()
	var col_pen_biases: Array[PackedFloat32Array] = []
	var col_mid_biases: Array[PackedFloat32Array] = []
	var has_leg_col: bool = false
	var rib_ref_idx: int = -1
	var rib_lat_local: Vector3 = Vector3(1.0, 0.0, 0.0)
	var rib_fwd_local: Vector3 = Vector3(0.0, 0.0, 1.0)
	var rib_lat_sk: Vector3 = Vector3(1.0, 0.0, 0.0)
	var rib_fwd_sk: Vector3 = Vector3(0.0, 0.0, 1.0)
	var rib_bone_local_offsets: Array[Basis] = []
	var anchor_blend: Array[AnchorBlendEntry] = []
	var group: String = "cloth"
	var group_id: int = GRP_CLOTH
	var node_name: String = ""
	var is_cloak: bool = false
	var parent_bone_idx: int = -1
	var parent_is_cloak: bool = false
	var parent_origin_sk: Vector3 = Vector3.ZERO
	# Mutable per-frame working arrays (typed Array[Vector3] = pass-by-reference, zero COW copies!)
	var pos: Array[Vector3] = []
	var sim_pos: Array[Vector3] = []
	var prev_sim_pos: Array[Vector3] = []
	var vel: Array[Vector3] = []
	var anim_pos: Array[Vector3] = []
	var anim_dirs: Array[Vector3] = []
	var anim_poses: Array[Transform3D] = []
	var out_norm: Array[Vector3] = []
	var raw_out_norm: Array[Vector3] = []
	var prev_local: Array[Vector3] = []
	var cflags: PackedByteArray = PackedByteArray()
	var cpush: Array[Vector3] = []
	var prev_root: Vector3 = Vector3.ZERO
	var max_rel_c_rad: float = 0.9599311 # ~55 deg anti-kink safeguard
	# Tuned simulation parameters
	var raw_stiffness: float = 0.20
	var stiffness_tip_ratio: float = 0.30
	var min_restore: float = 0.012
	var vel_atten: float = 0.80
	var raw_damping: float = 0.06
	var damp_factor: float = 0.916
	var raw_gravity: float = 4.5
	var gravity_falloff: float = 0.85
	var radius: float = 0.020
	var is_front_hair: bool = false
	var is_long_hair: bool = false
	var hair_hangs_down: bool = false
	var is_lower_cloth: bool = false
	var do_mid_col: bool = false
	var wind: float = 0.25
	var wind_scale: float = 0.08
	var steady_drag: float = 0.28
	var use_backstop: bool = false
	var backstop_margin: float = 0.014
	var use_max_distance: bool = false
	var max_distance: float = 0.28
	var max_distance_sq: float = 0.0784
	var use_angle_limit: bool = false
	var limit_angle_rad: float = 0.8378
	var limit_angle_root_ratio: float = 0.28
	var world_inertia: float = 1.0
	var depth_inertia: float = 0.50
	var inertia_smoothing: float = 0.40
	var move_speed_limit: float = 5.0
	var rot_speed_limit_rad: float = 12.566
	var particle_speed_limit: float = 4.0
	var friction: float = 0.08


class SkirtLink extends RefCounted:
	var a: int = 0
	var b: int = 0
	var ka: int = 1
	var kb: int = 1
	var rest_dist: float = 0.10
	var leg_cols: PackedInt32Array = PackedInt32Array()
	var edge_pads: PackedFloat32Array = PackedFloat32Array()


class SelfColPair extends RefCounted:
	var a: int = 0
	var b: int = 0
	var min_r: float = 0.024
	var min_r2: float = 0.000576


class SoftBust extends RefCounted:
	var bone_idx: int = -1
	var parent_idx: int = -1
	var rest_local: Transform3D = Transform3D.IDENTITY
	var apex_in_parent: Vector3 = Vector3.ZERO
	var rest_grav_local: Vector3 = Vector3.DOWN
	var parent_gp: Transform3D = Transform3D.IDENTITY
	var apex_sk: Vector3 = Vector3.ZERO
	var b_world_basis: Basis = Basis.IDENTITY
	var prev_world: Vector3 = Vector3.ZERO
	var smooth_vel_w: Vector3 = Vector3.ZERO
	var smooth_acc_w: Vector3 = Vector3.ZERO
	var disp: Vector3 = Vector3.ZERO
	var prev_disp: Vector3 = Vector3.ZERO
	var vel: Vector3 = Vector3.ZERO


class WristRing extends RefCounted:
	var bone_idx: int = -1
	var parent_idx: int = -1
	var name: String = ""
	var rest_local: Transform3D = Transform3D.IDENTITY
	var ring_basis_loc: Basis = Basis.IDENTITY
	var ring_basis_loc_inv: Basis = Basis.IDENTITY
	var com_ring: Vector3 = Vector3.ZERO
	var slide_min: float = -0.011
	var slide_max: float = 0.0012
	var rx_max: float = 0.0010
	var ry_max: float = 0.0016
	var max_tilt_x: float = 0.1309
	var max_tilt_y: float = 0.1047
	var max_twist_z: float = 0.2443
	var off: Vector3 = Vector3.ZERO
	var prev_off: Vector3 = Vector3.ZERO
	var vel_off: Vector3 = Vector3.ZERO
	var rot: Vector3 = Vector3.ZERO
	var prev_rot: Vector3 = Vector3.ZERO
	var vel_rot: Vector3 = Vector3.ZERO
	var prev_wrist_w: Vector3 = Vector3.ZERO
	var smooth_vel_w: Vector3 = Vector3.ZERO
	var smooth_acc_w: Vector3 = Vector3.ZERO
	var anim_gp: Transform3D = Transform3D.IDENTITY
	var parent_gp: Transform3D = Transform3D.IDENTITY


var _colliders: Array[ClothCollider] = []
var _leg_collider_indices: PackedInt32Array = PackedInt32Array()
var _collider_id_to_idx: Dictionary = {}
var _chains: Array[ClothChain] = []
var _skirt_chain_indices: PackedInt32Array = PackedInt32Array()
var _skirt_links: Array[SkirtLink] = []
var _self_col_pairs: Array[SelfColPair] = []
var _wrist_rings: Array[WristRing] = []
var _soft_busts: Array[SoftBust] = []

# Pre-allocated zero-GC solver scratch buffers
var _active_col_slots: PackedInt32Array = PackedInt32Array()
var _act_cols: Array[ClothCollider] = []
var _act_pb: Array[PackedFloat32Array] = []
var _act_mb: Array[PackedFloat32Array] = []
var _dirty_marks: PackedInt32Array = PackedInt32Array()
var _dirty_list: PackedInt32Array = PackedInt32Array()
var _dirty_stamp: int = 0

var _spine1_bone_idx: int = -1
var _spine1_origin_sk: Vector3 = Vector3.ZERO
var _spine1_basis_sk: Basis = Basis.IDENTITY
var _prev_spine1_q_sk: Quaternion = Quaternion.IDENTITY
var _prev_spine1_origin_sk: Vector3 = Vector3.ZERO
var _spine1_omega_sk: Vector3 = Vector3.ZERO
var _spine1_vel_sk: Vector3 = Vector3.ZERO

var _initialized: bool = false
var _accum: float = 0.0
var _sim_elapsed_dt: float = 0.0
var _sim_time: float = 0.0
var _prev_skel_xform: Transform3D = Transform3D.IDENTITY
var _smooth_vel_w: Vector3 = Vector3.ZERO
var _smooth_acc_w: Vector3 = Vector3.ZERO
var _smooth_dq_sk: Quaternion = Quaternion.IDENTITY
var _centerline_bones: PackedInt32Array = PackedInt32Array()


static func _group_to_id(grp: String) -> int:
	match grp:
		"skirt":
			return GRP_SKIRT
		"hair":
			return GRP_HAIR
		"tail":
			return GRP_TAIL
		"ear":
			return GRP_EAR
		"tassel":
			return GRP_TASSEL
		"ribbon":
			return GRP_RIBBON
		_:
			return GRP_CLOTH


func configure_from_physics_dict(skel: Skeleton3D, phys_entry: Dictionary) -> Dictionary:
	_colliders.clear()
	_leg_collider_indices = PackedInt32Array()
	_collider_id_to_idx.clear()
	_chains.clear()
	_skirt_chain_indices = PackedInt32Array()
	_skirt_links.clear()
	_self_col_pairs.clear()
	_wrist_rings.clear()
	_soft_busts.clear()
	_centerline_bones = PackedInt32Array()
	_spine1_bone_idx = -1
	_initialized = false

	if skel == null:
		return {"chains": 0, "colliders": 0}

	for cname in ["Hips", "LowerBack", "Spine", "Spine1", "Spine2", "Neck", "Head"]:
		var bi: int = skel.find_bone(cname)
		if bi >= 0:
			_centerline_bones.append(bi)

	_spine1_bone_idx = skel.find_bone("Spine1")
	if _spine1_bone_idx < 0:
		_spine1_bone_idx = skel.find_bone("Spine")
	if _spine1_bone_idx < 0:
		_spine1_bone_idx = skel.find_bone("Hips")

	# 1. Register exact tapered capsules & spheres
	var cols_raw: Array = phys_entry.get("colliders", [])
	for cd_v in cols_raw:
		if not (cd_v is Dictionary):
			continue
		var cd: Dictionary = cd_v
		var bname: String = String(cd.get("bone", ""))
		var bidx: int = skel.find_bone(bname)
		if bidx == -1:
			continue
		var cid: String = String(cd.get("id", ""))
		var ctype: String = String(cd.get("type", "capsule"))
		var p0_a: Array = cd.get("p0", cd.get("pos", [0.0, 0.0, 0.0]))
		var p1_a: Array = cd.get("p1", cd.get("pos", [0.0, 0.0, 0.0]))
		var sr: float = float(cd.get("start_radius", cd.get("radius", 0.06)))
		var er: float = float(cd.get("end_radius", cd.get("radius", 0.06)))

		var idx: int = _colliders.size()
		var bname_low: String = bname.to_lower()
		var is_leg: bool = bname_low.contains("upleg") or bname_low.contains("thigh") or bname_low.contains("leg")
		var is_torso: bool = bname_low.contains("spine") or bname_low.contains("lowerback") or bname_low.contains("chest") or bname_low == "hips"
		var col := ClothCollider.new()
		col.id = cid
		col.name = String(cd.get("name", ctype))
		col.bone_idx = bidx
		col.is_capsule = (ctype == "capsule")
		col.is_leg = is_leg
		col.is_torso = is_torso
		col.p0_local = Vector3(float(p0_a[0]), float(p0_a[1]), float(p0_a[2]))
		col.p1_local = Vector3(float(p1_a[0]), float(p1_a[1]), float(p1_a[2]))
		col.sr = sr
		col.er = er
		_colliders.append(col)
		if is_leg:
			_leg_collider_indices.append(idx)
		if cid != "":
			_collider_id_to_idx[cid] = idx

	# Synthesize fallback thigh capsules if a hero has no leg colliders registered in JSON
	if _leg_collider_indices.is_empty():
		for side_pair in [["LeftUpLegAdjust", "LeftUpLeg", "LeftLeg"], ["RightUpLegAdjust", "RightUpLeg", "RightLeg"]]:
			var up_i: int = skel.find_bone(String(side_pair[0]))
			if up_i == -1:
				up_i = skel.find_bone(String(side_pair[1]))
			var knee_i: int = skel.find_bone(String(side_pair[2]))
			if up_i >= 0 and knee_i >= 0:
				var up_r: Transform3D = skel.get_bone_global_rest(up_i)
				var kn_r: Transform3D = skel.get_bone_global_rest(knee_i)
				var p1_loc: Vector3 = up_r.affine_inverse() * kn_r.origin
				var fidx: int = _colliders.size()
				var fcol := ClothCollider.new()
				fcol.id = "fallback_%s" % String(side_pair[1])
				fcol.name = "FallbackThigh_%s" % String(side_pair[1])
				fcol.bone_idx = up_i
				fcol.is_capsule = true
				fcol.is_leg = true
				fcol.p0_local = Vector3.ZERO
				fcol.p1_local = p1_loc * 0.92
				fcol.sr = 0.074
				fcol.er = 0.064
				_colliders.append(fcol)
				_leg_collider_indices.append(fidx)

	# 2. Register all BoneCloth & non-breast BoneSpring chains
	var chains_raw: Array = phys_entry.get("chains", [])
	for ch_v in chains_raw:
		if not (ch_v is Dictionary):
			continue
		var ch_d: Dictionary = ch_v
		var grp: String = String(ch_d.get("group", "cloth"))
		var grp_id: int = _group_to_id(grp)
		var rb_name: String = String(ch_d.get("root", ch_d.get("root_bone", "")))
		var eb_name: String = String(ch_d.get("end", ch_d.get("end_bone", "")))
		var ext_end: bool = bool(ch_d.get("extend_end", false))

		var low_rb_chk: String = rb_name.to_lower()
		if grp == "chest" or low_rb_chk.contains("breast") or eb_name.to_lower().contains("breast") or low_rb_chk.contains("forearm") or low_rb_chk == "lefthand" or low_rb_chk == "righthand":
			continue

		var rb_idx: int = skel.find_bone(rb_name)
		var eb_idx: int = skel.find_bone(eb_name)
		if rb_idx == -1 or eb_idx == -1:
			continue

		# Build ordered bone index chain directly from preset root -> end (never override authored rootBones!)
		var rev_chain: Array[int] = []
		var cur: int = eb_idx
		var guard: int = 0
		var valid_path: bool = false
		while cur >= 0 and guard < 48:
			rev_chain.append(cur)
			if cur == rb_idx:
				valid_path = true
				break
			cur = skel.get_bone_parent(cur)
			guard += 1
		if not valid_path:
			continue
		rev_chain.reverse()
		var n_bones: int = rev_chain.size()
		if n_bones < 2 and not ext_end:
			continue
		var bone_indices := PackedInt32Array()
		bone_indices.resize(n_bones)
		for bi_k in range(n_bones):
			bone_indices[bi_k] = rev_chain[bi_k]

		var rest_positions: Array[Vector3] = []
		var rest_bases: Array[Basis] = []
		for bi_k in range(n_bones):
			var gr: Transform3D = skel.get_bone_global_rest(bone_indices[bi_k])
			rest_positions.append(gr.origin)
			rest_bases.append(gr.basis)

		var ch := ClothChain.new()
		ch.bone_indices = bone_indices
		ch.root_name = rb_name
		ch.n_bones = n_bones
		ch.group = grp
		ch.group_id = grp_id
		ch.node_name = String(ch_d.get("node_name", ""))
		ch.end_length = float(ch_d.get("end_length", 0.06))

		if grp_id == GRP_RIBBON:
			var r_par: int = skel.get_bone_parent(bone_indices[0])
			if r_par >= 0:
				ch.rib_ref_idx = r_par
				var rr_b_inv: Basis = skel.get_bone_global_rest(r_par).basis.inverse()
				ch.rib_lat_local = (rr_b_inv * Vector3(1.0, 0.0, 0.0)).normalized()
				ch.rib_fwd_local = (rr_b_inv * Vector3(0.0, 0.0, 1.0)).normalized()

		var raw_ab: Variant = ch_d.get("anchor_blend", [])
		if raw_ab is Array and not (raw_ab as Array).is_empty():
			var w_sum: float = 0.0
			for abe_v in (raw_ab as Array):
				if not (abe_v is Dictionary):
					continue
				var abe: Dictionary = abe_v
				var abi: int = skel.find_bone(String(abe.get("bone", "")))
				var abw: float = float(abe.get("w", 0.0))
				if abi >= 0 and abw > 0.0001:
					var ab_rest_inv: Transform3D = skel.get_bone_global_rest(abi).affine_inverse()
					var ent := AnchorBlendEntry.new()
					ent.bone_idx = abi
					ent.w = abw
					for bi_k in range(n_bones):
						ent.local_rest.append(ab_rest_inv * skel.get_bone_global_rest(bone_indices[bi_k]))
					ch.anchor_blend.append(ent)
					w_sum += abw
			if w_sum > 1e-5:
				for ent in ch.anchor_blend:
					ent.w /= w_sum
			else:
				ch.anchor_blend.clear()

		ch.extend_end = ext_end
		if ext_end:
			var tip_dir_sk: Vector3
			if n_bones >= 2:
				tip_dir_sk = rest_positions[n_bones - 1] - rest_positions[n_bones - 2]
			else:
				var p_idx: int = skel.get_bone_parent(bone_indices[0])
				tip_dir_sk = (rest_positions[0] - skel.get_bone_global_rest(p_idx).origin) if p_idx >= 0 else Vector3.DOWN
			if tip_dir_sk.length_squared() < 1e-6:
				tip_dir_sk = Vector3.DOWN
			tip_dir_sk = tip_dir_sk.normalized()
			ch.end_local_dir = (rest_bases[n_bones - 1].inverse() * tip_dir_sk).normalized()
			rest_positions.append(rest_positions[n_bones - 1] + tip_dir_sk * ch.end_length)

		var n_pts: int = rest_positions.size()
		var n_segs: int = n_pts - 1
		ch.n_pts = n_pts
		ch.n_segs = n_segs
		ch.rest_positions = rest_positions
		ch.bone_lengths.resize(n_segs)
		var tot_l: float = 0.0
		for k in range(n_segs):
			var bl: float = maxf(rest_positions[k + 1].distance_to(rest_positions[k]), 0.008)
			ch.bone_lengths[k] = bl
			tot_l += bl
		ch.total_len = tot_l

		if grp_id == GRP_RIBBON:
			for k in range(n_bones):
				var rd_r: Vector3 = (rest_positions[mini(k + 1, n_pts - 1)] - rest_positions[mini(k, n_pts - 2)]).normalized()
				var yr_r: Vector3 = -rd_r
				var xr_r: Vector3 = (Vector3(1.0, 0.0, 0.0) - yr_r * yr_r.x).normalized()
				var zr_r: Vector3 = xr_r.cross(yr_r).normalized()
				ch.rib_bone_local_offsets.append(Basis(xr_r, yr_r, zr_r).inverse() * rest_bases[k])

		# Outward body-away Backstop normals bound to closest centerline bone
		ch.backstop_ref_bones.resize(n_pts)
		ch.backstop_local_norms.resize(n_pts)
		for k in range(n_pts):
			var rp: Vector3 = rest_positions[k]
			var best_ref: int = -1
			var best_dy: float = 1e9
			var best_origin: Vector3 = Vector3(0.0, rp.y, 0.0)
			for cbi in _centerline_bones:
				var co: Vector3 = skel.get_bone_global_rest(cbi).origin
				var dy: float = absf(co.y - rp.y)
				if dy < best_dy:
					best_dy = dy
					best_ref = cbi
					best_origin = co
			var out_v: Vector3 = Vector3(rp.x - best_origin.x, 0.0, rp.z - best_origin.z)
			if out_v.length_squared() < 1e-5:
				out_v = Vector3(0.0, 0.0, 1.0)
			else:
				out_v = out_v.normalized()
			if best_ref >= 0:
				var ref_basis_inv: Basis = skel.get_bone_global_rest(best_ref).basis.inverse()
				ch.backstop_ref_bones[k] = best_ref
				ch.backstop_local_norms[k] = (ref_basis_inv * out_v).normalized()
			else:
				ch.backstop_ref_bones[k] = -1
				ch.backstop_local_norms[k] = out_v

		var col_list: Array[int] = []
		var cid_list: Array = ch_d.get("collider_ids", [])
		for cid_v in cid_list:
			var cid_s: String = String(cid_v)
			if _collider_id_to_idx.has(cid_s):
				var ci: int = int(_collider_id_to_idx[cid_s])
				if not col_list.has(ci):
					col_list.append(ci)

		var is_cloak: bool = (grp_id == GRP_CLOTH) and (low_rb_chk.contains("cloak") or low_rb_chk.contains("cape"))
		ch.is_cloak = is_cloak

		var par_root_bi: int = skel.get_bone_parent(bone_indices[0])
		var par_root_low: String = skel.get_bone_name(par_root_bi).to_lower() if par_root_bi >= 0 else ""
		ch.parent_bone_idx = par_root_bi
		ch.parent_is_cloak = par_root_low.contains("cloak") or par_root_low.contains("cape")
		ch.parent_origin_sk = skel.get_bone_global_rest(par_root_bi).origin if par_root_bi >= 0 else rest_positions[0]

		var has_leg_col: bool = false
		for ci_chk in col_list:
			if _colliders[ci_chk].is_leg:
				has_leg_col = true
				break
		if grp_id == GRP_SKIRT and not has_leg_col and not _leg_collider_indices.is_empty():
			for lci in _leg_collider_indices:
				if not col_list.has(lci):
					col_list.append(lci)
			has_leg_col = true
		ch.has_leg_col = has_leg_col
		ch.collider_indices.resize(col_list.size())
		for cj_i in range(col_list.size()):
			ch.collider_indices[cj_i] = col_list[cj_i]

		# Pre-allocate all mutable particle buffers ONCE (zero per-frame heap allocations!)
		ch.pos.resize(n_pts)
		ch.sim_pos.resize(n_pts)
		ch.prev_sim_pos.resize(n_pts)
		ch.vel.resize(n_pts)
		ch.anim_pos.resize(n_pts)
		ch.anim_dirs.resize(n_pts)
		ch.out_norm.resize(n_pts)
		ch.raw_out_norm.resize(n_pts)
		ch.prev_local.resize(n_pts)
		ch.cflags.resize(n_pts)
		ch.cpush.resize(n_pts)
		ch.anim_poses.resize(n_bones)
		for k in range(n_pts):
			ch.pos[k] = rest_positions[k]
			ch.sim_pos[k] = rest_positions[k]
			ch.prev_sim_pos[k] = rest_positions[k]
			ch.vel[k] = Vector3.ZERO
			ch.anim_pos[k] = rest_positions[k]
			ch.anim_dirs[k] = Vector3.DOWN
			ch.out_norm[k] = Vector3.FORWARD
			ch.raw_out_norm[k] = Vector3.FORWARD
			ch.prev_local[k] = rest_positions[k]
			ch.cflags[k] = 0
			ch.cpush[k] = Vector3.ZERO
		ch.prev_root = rest_positions[0]
		ch.max_rel_c_rad = deg_to_rad(55.0)

		var raw_stiff: float = clampf(float(ch_d.get("raw_stiffness", 0.20)), 0.06, 0.85)
		var stiff_tip: float = clampf(float(ch_d.get("stiffness_tip_ratio", 0.30)), 0.12, 1.0)
		var raw_damp: float = clampf(float(ch_d.get("raw_damping", 0.06)), 0.03, 0.45)
		var raw_grav: float = clampf(float(ch_d.get("raw_gravity", 4.5)), 0.0, 12.0)
		var grav_falloff: float = clampf(float(ch_d.get("gravity_falloff", 0.85 if (grp_id == GRP_HAIR or grp_id == GRP_CLOTH) else 0.40)), 0.0, 1.0)
		var use_ang_lim: bool = bool(ch_d.get("use_angle_limit", grp_id == GRP_HAIR or grp_id == GRP_EAR))
		var lim_deg: float = float(ch_d.get("limit_angle", 48.0))
		if lim_deg <= 1.0:
			lim_deg = 48.0
		var lim_root_ratio: float = clampf(float(ch_d.get("limit_angle_root_ratio", 0.28)), 0.15, 1.0)
		var max_dist_v: float = clampf(float(ch_d.get("max_distance", 0.28)), 0.12, 0.48)
		var is_front_hair: bool = false
		var is_long_hair: bool = false
		var hair_hangs_down: bool = false
		var steady_drag: float = 0.28
		var eff_radius: float = clampf(float(ch_d.get("radius", 0.020)), 0.012, 0.050)

		if grp_id == GRP_SKIRT:
			steady_drag = 0.24
			if n_segs <= 1:
				use_ang_lim = true
				lim_deg = clampf(minf(lim_deg, 42.0), 28.0, 42.0)
				lim_root_ratio = clampf(lim_root_ratio, 0.45, 0.65)
			else:
				lim_deg = clampf(maxf(lim_deg, 68.0), 55.0, 80.0)
				lim_root_ratio = maxf(lim_root_ratio, 0.72)
			max_dist_v = maxf(max_dist_v, 0.44)
		elif grp_id == GRP_HAIR:
			use_ang_lim = true
			var low_nn: String = ch.node_name.to_lower()
			is_front_hair = low_rb_chk.contains("front") or low_rb_chk.contains("bang") or low_nn.contains("_lh") or low_nn.contains("_bj")
			hair_hangs_down = (rest_positions[n_pts - 1].y - rest_positions[0].y) < -0.02
			is_long_hair = (not is_front_hair) and (n_segs >= 3 or ch.total_len >= 0.22)
			if is_front_hair:
				steady_drag = 0.16
				lim_deg = clampf(lim_deg, 16.0, 26.0)
				lim_root_ratio = maxf(lim_root_ratio, 0.45)
				eff_radius = clampf(eff_radius * 0.45, 0.006, 0.012)
			elif is_long_hair:
				steady_drag = 0.44
				lim_deg = clampf(lim_deg, 45.0, 68.0)
				lim_root_ratio = maxf(lim_root_ratio, 0.52)
				raw_damp = clampf(raw_damp, 0.04, 0.12)
			else:
				# Short non-front locks, hanging hair-clip tassels, and upward ahoge tufts
				steady_drag = 0.34
				lim_deg = clampf(lim_deg, 28.0, 52.0)
				lim_root_ratio = maxf(lim_root_ratio, 0.50)
				if hair_hangs_down and raw_grav < 1.5:
					raw_grav = 3.2
					grav_falloff = 0.15
		elif grp_id == GRP_CLOTH:
			steady_drag = 0.34
			if has_leg_col:
				lim_deg = clampf(maxf(lim_deg, 68.0), 45.0, 76.0)
				lim_root_ratio = maxf(lim_root_ratio, 0.70)
				max_dist_v = maxf(max_dist_v, 0.40)
			else:
				lim_deg = clampf(lim_deg, 36.0, 68.0)
				lim_root_ratio = maxf(lim_root_ratio, 0.45)
		elif grp_id == GRP_TAIL:
			steady_drag = 0.28
			lim_deg = clampf(lim_deg, 35.0, 65.0)
			lim_root_ratio = maxf(lim_root_ratio, 0.45)
		elif grp_id == GRP_EAR:
			use_ang_lim = true
			steady_drag = 0.10
			lim_deg = minf(lim_deg, 25.0)
			grav_falloff = 1.0
		elif grp_id == GRP_TASSEL:
			raw_stiff = 0.018
			stiff_tip = 0.25
			raw_damp = 0.042
			raw_grav = 14.0
			grav_falloff = 0.10
			steady_drag = 0.58
			eff_radius = clampf(float(ch_d.get("radius", 0.0065)), 0.005, 0.014)
			use_ang_lim = true
			lim_deg = clampf(lim_deg, 45.0, 62.0)
			lim_root_ratio = maxf(lim_root_ratio, 0.78)
			max_dist_v = 0.08
		elif grp_id == GRP_RIBBON:
			raw_stiff = 0.010
			stiff_tip = 0.16
			raw_damp = 0.056
			raw_grav = 24.0
			grav_falloff = 0.0
			steady_drag = 0.34
			eff_radius = clampf(float(ch_d.get("radius", 0.0045)), 0.003, 0.012)
			use_ang_lim = true
			lim_deg = clampf(lim_deg, 48.0, 58.0)
			lim_root_ratio = maxf(lim_root_ratio, 0.78)
			max_dist_v = 0.18

		# Precompute per-particle rest-pose collider clearance bias
		for ci_j in ch.collider_indices:
			var col_r: ClothCollider = _colliders[ci_j]
			var is_leg_col: bool = col_r.is_leg
			var bt_r: Transform3D = skel.get_bone_global_rest(col_r.bone_idx)
			var cp0_r: Vector3 = bt_r * col_r.p0_local
			var cp1_r: Vector3 = bt_r * col_r.p1_local
			var ab_r: Vector3 = cp1_r - cp0_r
			var ab2_r: float = ab_r.length_squared()
			var csr_r: float = col_r.sr
			var cer_r: float = col_r.er
			var pb := PackedFloat32Array()
			var mb := PackedFloat32Array()
			pb.resize(n_pts)
			mb.resize(n_pts)
			pb[0] = 0.0
			mb[0] = 0.0
			var leg_protect: bool = is_leg_col and (grp_id == GRP_SKIRT or grp_id == GRP_CLOTH or grp_id == GRP_TASSEL)
			var leg_min_pad: float = 0.006 if grp_id == GRP_TASSEL else 0.004
			var max_pb_leg: float = maxf(0.0, eff_radius - leg_min_pad)
			var max_mb_leg: float = maxf(0.0, eff_radius * 0.70 - (0.004 if grp_id == GRP_TASSEL else 0.003))
			for k in range(1, n_pts):
				var rp_k: Vector3 = rest_positions[k]
				var t_r: float = clampf((rp_k - cp0_r).dot(ab_r) / ab2_r, 0.0, 1.0) if ab2_r > 1e-8 else 0.0
				var r_nom: float = lerpf(csr_r, cer_r, t_r) + eff_radius
				var d_rest: float = rp_k.distance_to(cp0_r + ab_r * t_r)
				var pb_raw: float = maxf(0.0, r_nom - d_rest + 0.002)
				pb[k] = minf(pb_raw, max_pb_leg) if leg_protect else pb_raw
				var mid_r: Vector3 = (rest_positions[k - 1] + rp_k) * 0.5
				var tm_r: float = clampf((mid_r - cp0_r).dot(ab_r) / ab2_r, 0.0, 1.0) if ab2_r > 1e-8 else 0.0
				var rm_nom: float = lerpf(csr_r, cer_r, tm_r) + eff_radius * 0.70
				var dm_rest: float = mid_r.distance_to(cp0_r + ab_r * tm_r)
				var mb_raw: float = maxf(0.0, rm_nom - dm_rest + 0.002)
				mb[k] = minf(mb_raw, max_mb_leg) if leg_protect else mb_raw
			ch.col_pen_biases.append(pb)
			ch.col_mid_biases.append(mb)

		ch.raw_stiffness = raw_stiff
		ch.stiffness_tip_ratio = stiff_tip
		ch.min_restore = 0.0020 if grp_id == GRP_RIBBON else (0.004 if (grp_id == GRP_TASSEL or is_long_hair) else (0.012 if (grp_id == GRP_CLOTH or grp_id == GRP_TAIL or grp_id == GRP_SKIRT) else 0.020))
		ch.vel_atten = 0.88 if is_long_hair else (0.85 if grp_id == GRP_RIBBON else (0.91 if grp_id == GRP_TASSEL else clampf(float(ch_d.get("vel_atten", 0.80)), 0.45, 0.94)))
		ch.raw_damping = raw_damp
		ch.damp_factor = clampf(1.0 - raw_damp * 1.10, 0.78, 0.965) if (grp_id == GRP_HAIR or grp_id == GRP_CLOTH or grp_id == GRP_TAIL or grp_id == GRP_SKIRT) else clampf(1.0 - raw_damp * 1.4, 0.55, 0.97)
		ch.raw_gravity = raw_grav
		ch.gravity_falloff = grav_falloff
		ch.radius = eff_radius
		ch.is_front_hair = is_front_hair
		ch.is_long_hair = is_long_hair
		ch.hair_hangs_down = hair_hangs_down
		ch.is_lower_cloth = (grp_id == GRP_SKIRT or grp_id == GRP_CLOTH or grp_id == GRP_TASSEL)
		ch.do_mid_col = (grp_id == GRP_SKIRT or grp_id == GRP_CLOTH or grp_id == GRP_TASSEL or grp_id == GRP_RIBBON or (grp_id == GRP_HAIR and not is_front_hair))
		ch.wind = 0.95 if grp_id == GRP_RIBBON else clampf(float(ch_d.get("wind", 0.25)), 0.0, 1.2)
		ch.wind_scale = ch.wind * (0.60 if grp_id == GRP_RIBBON else (0.52 if grp_id == GRP_TASSEL else 0.34))
		ch.steady_drag = steady_drag
		ch.use_backstop = bool(ch_d.get("use_backstop", false)) and (grp_id == GRP_SKIRT or grp_id == GRP_RIBBON)
		ch.backstop_margin = float(ch_d.get("backstop_margin", 0.002)) if grp_id == GRP_RIBBON else clampf(float(ch_d.get("backstop_margin", 0.004)), 0.002, 0.008)
		ch.use_max_distance = bool(ch_d.get("use_max_distance", false))
		ch.max_distance = max_dist_v
		ch.max_distance_sq = max_dist_v * max_dist_v
		ch.use_angle_limit = use_ang_lim
		ch.limit_angle_rad = deg_to_rad(clampf(lim_deg, 12.0, 80.0))
		ch.limit_angle_root_ratio = lim_root_ratio
		ch.world_inertia = 0.72 if grp_id == GRP_RIBBON else clampf(float(ch_d.get("world_inertia", 1.0)), 0.0, 1.1)
		ch.depth_inertia = clampf(float(ch_d.get("depth_inertia", 0.50)), 0.0, 1.0)
		ch.inertia_smoothing = clampf(float(ch_d.get("inertia_smoothing", 0.40)), 0.0, 0.85)
		ch.move_speed_limit = clampf(float(ch_d.get("speed_limit", 5.0)), 1.0, 10.0)
		ch.rot_speed_limit_rad = deg_to_rad(clampf(float(ch_d.get("rot_speed_limit", 720.0)), 90.0, 1440.0))
		ch.particle_speed_limit = 2.6 if grp_id == GRP_RIBBON else clampf(float(ch_d.get("particle_speed_limit", 4.0)), 1.0, 8.0)
		ch.friction = 0.22 if grp_id == GRP_RIBBON else clampf(float(ch_d.get("friction", 0.08)), 0.0, 0.50)

		var new_ci: int = _chains.size()
		_chains.append(ch)
		if grp_id == GRP_SKIRT:
			_skirt_chain_indices.append(new_ci)

	# Pre-allocate zero-GC scratch arrays sized to collider & chain counts
	var n_col_cap: int = maxi(_colliders.size(), 16)
	_active_col_slots.resize(n_col_cap)
	_act_cols.resize(n_col_cap)
	_act_pb.resize(n_col_cap)
	_act_mb.resize(n_col_cap)
	_dirty_marks.resize(maxi(_chains.size(), 1))
	_dirty_marks.fill(0)
	_dirty_list.resize(maxi(_chains.size(), 1))
	_dirty_stamp = 0

	# 3. Build Lateral Ring Coupling & Self-Collision Pairs
	_build_skirt_lateral_links(skel)
	_build_self_collision_pairs()

	# 4. Auto-detect rigid wrist bangles & soft secondary springs
	_register_wrist_rings(skel)
	_register_soft_busts(skel)

	return {"chains": _chains.size() + _wrist_rings.size() + _soft_busts.size(), "colliders": _colliders.size()}


func _register_soft_busts(skel: Skeleton3D) -> void:
	for bname in ["LeftBreast03", "RightBreast03"]:
		var bi_b: int = skel.find_bone(bname)
		if bi_b < 0:
			continue
		var p_b: int = skel.get_bone_parent(bi_b)
		if p_b < 0:
			continue
		var rest_loc: Transform3D = skel.get_bone_rest(bi_b)
		var g_rest: Transform3D = skel.get_bone_global_rest(bi_b)
		var sb := SoftBust.new()
		sb.bone_idx = bi_b
		sb.parent_idx = p_b
		sb.rest_local = rest_loc
		sb.apex_in_parent = rest_loc.origin + rest_loc.basis * Vector3(0.0, -0.004, 0.034)
		sb.rest_grav_local = (g_rest.basis.inverse() * Vector3.DOWN).normalized()
		_soft_busts.append(sb)


func _register_wrist_rings(skel: Skeleton3D) -> void:
	var n_bones: int = skel.get_bone_count()
	for bi in range(n_bones):
		var bname: String = skel.get_bone_name(bi)
		var blow: String = bname.to_lower()
		if not (blow.contains("bracelet") or blow.contains("bangle")):
			continue
		var has_child: bool = false
		for ci in range(n_bones):
			if skel.get_bone_parent(ci) == bi:
				has_child = true
				break
		if has_child:
			continue
		var par_i: int = skel.get_bone_parent(bi)
		if par_i < 0:
			continue
		var plow: String = skel.get_bone_name(par_i).to_lower()
		if not (plow.contains("forearm") or plow.contains("wrist") or plow.contains("arm")):
			continue
		var br_rest: Transform3D = skel.get_bone_global_rest(bi)
		var par_rest: Transform3D = skel.get_bone_global_rest(par_i)
		var is_left: bool = blow.begins_with("left") or plow.begins_with("left")
		var hand_i: int = skel.find_bone("LeftHand" if is_left else "RightHand")
		var fa_i: int = skel.find_bone("LeftForeArmAdjust" if is_left else "RightForeArmAdjust")
		if fa_i < 0:
			fa_i = skel.find_bone("LeftForeArm" if is_left else "RightForeArm")
		var axis_loc: Vector3 = Vector3(0.0, 0.0, 1.0)
		if hand_i >= 0 and fa_i >= 0:
			var fa_dir_sk: Vector3 = (skel.get_bone_global_rest(hand_i).origin - skel.get_bone_global_rest(fa_i).origin).normalized()
			var cand: Vector3 = (br_rest.basis.inverse() * fa_dir_sk).normalized()
			if cand.length_squared() > 0.5:
				axis_loc = cand
		var ref_up: Vector3 = Vector3(0.0, 1.0, 0.0) if absf(axis_loc.y) < 0.85 else Vector3(1.0, 0.0, 0.0)
		var ax_x: Vector3 = ref_up.cross(axis_loc).normalized()
		var ax_y: Vector3 = axis_loc.cross(ax_x).normalized()
		var ring_basis_loc: Basis = Basis(ax_x, ax_y, axis_loc)
		var wr := WristRing.new()
		wr.bone_idx = bi
		wr.parent_idx = par_i
		wr.name = bname
		wr.rest_local = par_rest.affine_inverse() * br_rest
		wr.ring_basis_loc = ring_basis_loc
		wr.ring_basis_loc_inv = ring_basis_loc.inverse()
		wr.com_ring = Vector3(-0.0064 if is_left else 0.0064, 0.0073, 0.0047)
		wr.anim_gp = br_rest
		wr.parent_gp = par_rest
		_wrist_rings.append(wr)


func _build_self_collision_pairs() -> void:
	var eligible: Array[int] = []
	for ci in range(_chains.size()):
		var ch: ClothChain = _chains[ci]
		if (ch.group_id == GRP_HAIR and not ch.is_front_hair) or ch.group_id == GRP_CLOTH or ch.group_id == GRP_TAIL:
			eligible.append(ci)
	var n: int = eligible.size()
	for i in range(n):
		var ca: int = eligible[i]
		var ch_a: ClothChain = _chains[ca]
		var ra: Array[Vector3] = ch_a.rest_positions
		var mid_a: Vector3 = ra[ra.size() / 2]
		for j in range(i + 1, n):
			var cb: int = eligible[j]
			var ch_b: ClothChain = _chains[cb]
			var rb: Array[Vector3] = ch_b.rest_positions
			var mid_b: Vector3 = rb[rb.size() / 2]
			if ch_a.is_cloak and ch_b.is_cloak:
				continue
			if ch_a.group_id == GRP_CLOTH and ch_b.group_id == GRP_CLOTH and ch_a.node_name == ch_b.node_name:
				continue
			var root_d: float = ra[0].distance_to(rb[0])
			var mid_d: float = mid_a.distance_to(mid_b)
			if root_d > 0.03 and mid_d < 0.55:
				var nom_r: float = clampf((ch_a.radius + ch_b.radius) * 0.90, 0.020, 0.055)
				var rest_min_d: float = 999.0
				for ka in range(1, ra.size()):
					for kb in range(1, rb.size()):
						rest_min_d = minf(rest_min_d, ra[ka].distance_to(rb[kb]))
				var eff_r: float = minf(nom_r, maxf(0.0, rest_min_d - 0.004))
				if eff_r >= 0.012:
					var sp := SelfColPair.new()
					sp.a = ca
					sp.b = cb
					sp.min_r = eff_r
					sp.min_r2 = eff_r * eff_r
					_self_col_pairs.append(sp)


func _build_skirt_lateral_links(skel: Skeleton3D) -> void:
	var skirt_idxs: Array[int] = []
	for ci in _skirt_chain_indices:
		var rlow: String = _chains[ci].root_name.to_lower()
		if rlow.contains("sleeve") or rlow.contains("ribbon") or rlow.contains("bell") or rlow.contains("bow") or rlow.contains("tassel") or rlow.contains("collar") or rlow.contains("strap"):
			continue
		skirt_idxs.append(ci)
	if skirt_idxs.size() < 3:
		return

	var by_comp: Dictionary = {}
	for ci in skirt_idxs:
		var key: String = _chains[ci].node_name
		if key == "":
			key = "skirt_default"
		if not by_comp.has(key):
			by_comp[key] = []
		(by_comp[key] as Array).append(ci)

	var primary_key: String = ""
	var primary_cnt: int = 0
	for k_v in by_comp.keys():
		var cnt: int = (by_comp[k_v] as Array).size()
		if cnt > primary_cnt:
			primary_cnt = cnt
			primary_key = String(k_v)

	if primary_key != "":
		var merged_keys: Array[String] = []
		for k_v in by_comp.keys():
			var ks: String = String(k_v)
			if ks != primary_key and (by_comp[ks] as Array).size() < 4:
				for ci_m in by_comp[ks]:
					(by_comp[primary_key] as Array).append(ci_m)
				merged_keys.append(ks)
		for mk in merged_keys:
			by_comp.erase(mk)

	for key in by_comp.keys():
		var idxs: Array = by_comp[key]
		if idxs.size() < 3:
			continue
		var center: Vector3 = Vector3.ZERO
		for ci_v in idxs:
			center += _chains[int(ci_v)].rest_positions[0]
		center /= float(idxs.size())

		var ring: Array[Vector2] = []
		for ci_v in idxs:
			var ci: int = int(ci_v)
			var d: Vector3 = _chains[ci].rest_positions[0] - center
			ring.append(Vector2(atan2(d.x, d.z), float(ci)))
		ring.sort_custom(func(a: Vector2, b: Vector2) -> bool: return a.x < b.x)

		var n_ring: int = ring.size()
		for i in range(n_ring):
			var next_i: int = (i + 1) % n_ring
			var c_a: int = int(ring[i].y)
			var c_b: int = int(ring[next_i].y)
			var ch_a: ClothChain = _chains[c_a]
			var ch_b: ClothChain = _chains[c_b]
			# Preserve open side slits between front/back tabards, while allowing front-panel
			# left<->right and back-panel left<->right pairs on the same Z hemisphere to couple smoothly.
			var dz_a: float = ch_a.rest_positions[0].z - center.z
			var dz_b: float = ch_b.rest_positions[0].z - center.z
			var same_front_or_back: bool = (dz_a * dz_b > 0.0) and absf(dz_a) > 0.02 and absf(dz_b) > 0.02
			var max_gap: float = 1.85 if same_front_or_back else 1.40 # ~106 deg same panel vs ~80 deg across side slit
			var ang_gap: float = absf(wrapf(ring[next_i].x - ring[i].x, -PI, PI))
			if ang_gap > max_gap:
				continue
			var rps_a: Array[Vector3] = ch_a.rest_positions
			var rps_b: Array[Vector3] = ch_b.rest_positions
			var leg_list: Array[int] = []
			for lci in ch_a.collider_indices:
				if _colliders[lci].is_leg and not leg_list.has(lci):
					leg_list.append(lci)
			for lci in ch_b.collider_indices:
				if _colliders[lci].is_leg and not leg_list.has(lci):
					leg_list.append(lci)
			for lci in _leg_collider_indices:
				if not leg_list.has(lci):
					leg_list.append(lci)
			var leg_cols := PackedInt32Array()
			leg_cols.resize(leg_list.size())
			for li in range(leg_list.size()):
				leg_cols[li] = leg_list[li]

			for ka in range(1, rps_a.size()):
				var best_kb: int = -1
				var best_dy: float = 0.14
				if rps_a.size() == rps_b.size() and absf(rps_a[ka].y - rps_b[ka].y) < 0.10:
					best_kb = ka
				else:
					for kb in range(1, rps_b.size()):
						var dy: float = absf(rps_a[ka].y - rps_b[kb].y)
						if dy < best_dy:
							best_dy = dy
							best_kb = kb
				if best_kb < 1:
					continue
				var rd: float = rps_a[ka].distance_to(rps_b[best_kb])
				if rd > 0.015 and rd < 0.42:
					var edge_pads := PackedFloat32Array()
					edge_pads.resize(leg_cols.size())
					for lji in range(leg_cols.size()):
						var lcol: ClothCollider = _colliders[leg_cols[lji]]
						var lbt: Transform3D = skel.get_bone_global_rest(lcol.bone_idx)
						var lcp0: Vector3 = lbt * lcol.p0_local
						var lcp1: Vector3 = lbt * lcol.p1_local
						var st_r: Vector2 = _closest_seg_seg_params(rps_a[ka], rps_b[best_kb], lcp0, lcp1)
						var pe_r: Vector3 = rps_a[ka].lerp(rps_b[best_kb], st_r.x)
						var pc_r: Vector3 = lcp0.lerp(lcp1, st_r.y)
						var col_r_rest: float = lerpf(lcol.sr, lcol.er, st_r.y)
						var rest_gap: float = pe_r.distance_to(pc_r) - col_r_rest
						edge_pads[lji] = clampf(rest_gap - 0.001, 0.003, 0.014)
					var slk := SkirtLink.new()
					slk.a = c_a
					slk.b = c_b
					slk.ka = ka
					slk.kb = best_kb
					slk.rest_dist = rd
					slk.leg_cols = leg_cols
					slk.edge_pads = edge_pads
					_skirt_links.append(slk)


func reset_simulation() -> void:
	_initialized = false
	_accum = 0.0
	_sim_elapsed_dt = 0.0
	_smooth_vel_w = Vector3.ZERO
	_smooth_acc_w = Vector3.ZERO
	_smooth_dq_sk = Quaternion.IDENTITY
	_spine1_omega_sk = Vector3.ZERO
	_spine1_vel_sk = Vector3.ZERO
	for sb in _soft_busts:
		sb.disp = Vector3.ZERO
		sb.prev_disp = Vector3.ZERO
		sb.vel = Vector3.ZERO
		sb.smooth_vel_w = Vector3.ZERO
		sb.smooth_acc_w = Vector3.ZERO


func _eval_anchor_blend_poses(ch: ClothChain, skel: Skeleton3D, out_poses: Array[Transform3D], out_pts: Array[Vector3]) -> void:
	var ab_list: Array[AnchorBlendEntry] = ch.anchor_blend
	var n_bones: int = ch.n_bones
	var n_ab: int = ab_list.size()
	for k in range(n_bones):
		var pos_sum: Vector3 = Vector3.ZERO
		var qx: float = 0.0
		var qy: float = 0.0
		var qz: float = 0.0
		var qw: float = 0.0
		var q_ref: Quaternion = Quaternion.IDENTITY
		for ai in range(n_ab):
			var abe: AnchorBlendEntry = ab_list[ai]
			var w: float = abe.w
			var gp_i: Transform3D = skel.get_bone_global_pose(abe.bone_idx) * abe.local_rest[k]
			pos_sum += gp_i.origin * w
			var qi: Quaternion = gp_i.basis.get_rotation_quaternion().normalized()
			if ai == 0:
				q_ref = qi
			elif q_ref.dot(qi) < 0.0:
				qi = -qi
			qx += qi.x * w
			qy += qi.y * w
			qz += qi.z * w
			qw += qi.w * w
		var q_len: float = sqrt(qx * qx + qy * qy + qz * qz + qw * qw)
		var q_fin: Quaternion = Quaternion(qx / q_len, qy / q_len, qz / q_len, qw / q_len) if q_len > 1e-6 else q_ref
		var gp_f: Transform3D = Transform3D(Basis(q_fin).orthonormalized(), pos_sum)
		out_poses[k] = gp_f
		out_pts[k] = pos_sum


func _process_modification_with_delta(delta: float) -> void:
	if _chains.is_empty() and _wrist_rings.is_empty() and _soft_busts.is_empty():
		return
	var skel: Skeleton3D = get_skeleton()
	if skel == null:
		return
	if not simulation_enabled:
		for ch in _chains:
			if not ch.anchor_blend.is_empty():
				_eval_anchor_blend_poses(ch, skel, ch.anim_poses, ch.anim_pos)
				for k in range(ch.n_bones):
					skel.set_bone_global_pose(ch.bone_indices[k], ch.anim_poses[k])
		for wr in _wrist_rings:
			skel.set_bone_global_pose(wr.bone_idx, skel.get_bone_global_pose(wr.parent_idx) * wr.rest_local)
		for sb in _soft_busts:
			skel.set_bone_global_pose(sb.bone_idx, skel.get_bone_global_pose(sb.parent_idx) * sb.rest_local)
			sb.disp = Vector3.ZERO
			sb.prev_disp = Vector3.ZERO
			sb.vel = Vector3.ZERO
		return

	var frame_dt: float = clampf(delta, 0.0005, 0.05)
	var cur_xform: Transform3D = skel.get_global_transform_interpolated()
	var cur_basis_inv: Basis = cur_xform.basis.inverse()

	# 1. Sample live Spine1 torso frame for motion energy & inertia
	if _spine1_bone_idx >= 0:
		var s1_live: Transform3D = skel.get_bone_global_pose(_spine1_bone_idx)
		_spine1_origin_sk = s1_live.origin
		_spine1_basis_sk = s1_live.basis

	# Update live collider geometry & precompute segment/AABB/reciprocal fields ONCE per frame
	for col in _colliders:
		var bt: Transform3D = skel.get_bone_global_pose(col.bone_idx)
		var p0: Vector3 = bt * col.p0_local
		var p1: Vector3 = bt * col.p1_local
		col.p0_sk = p0
		col.p1_sk = p1
		var ab: Vector3 = p1 - p0
		var ab2: float = ab.length_squared()
		col.ab_sk = ab
		col.ab_len2 = ab2
		var mr_c: float = maxf(col.sr, col.er)
		col.dr = col.er - col.sr
		col.max_r = mr_c
		if ab2 > 1e-8:
			var ab_len: float = sqrt(ab2)
			col.inv_ab_len2 = 1.0 / ab2
			col.ab_dir = ab / ab_len
			col.bound_r = ab_len * 0.5 + mr_c
		else:
			col.inv_ab_len2 = 0.0
			col.ab_dir = Vector3.DOWN
			col.bound_r = mr_c
		col.mid_sk = (p0 + p1) * 0.5
		col.min_sk = Vector3(minf(p0.x, p1.x) - mr_c, minf(p0.y, p1.y) - mr_c, minf(p0.z, p1.z) - mr_c)
		col.max_sk = Vector3(maxf(p0.x, p1.x) + mr_c, maxf(p0.y, p1.y) + mr_c, maxf(p0.z, p1.z) + mr_c)

	for ch in _chains:
		if ch.parent_bone_idx >= 0:
			ch.parent_origin_sk = skel.get_bone_global_pose(ch.parent_bone_idx).origin
		var n_bones: int = ch.n_bones
		var n_pts: int = ch.n_pts
		var anim_pts: Array[Vector3] = ch.anim_pos
		var anim_poses: Array[Transform3D] = ch.anim_poses
		var out_norms: Array[Vector3] = ch.out_norm
		var raw_out_norms: Array[Vector3] = ch.raw_out_norm

		if not ch.anchor_blend.is_empty():
			_eval_anchor_blend_poses(ch, skel, anim_poses, anim_pts)
		else:
			for k in range(n_bones):
				var gp: Transform3D = skel.get_bone_global_pose(ch.bone_indices[k])
				anim_poses[k] = gp
				anim_pts[k] = gp.origin

		if ch.rib_ref_idx >= 0:
			var r_gp: Transform3D = skel.get_bone_global_pose(ch.rib_ref_idx)
			ch.rib_lat_sk = (r_gp.basis * ch.rib_lat_local).normalized()
			ch.rib_fwd_sk = (r_gp.basis * ch.rib_fwd_local).normalized()
		if ch.extend_end:
			var last_gp: Transform3D = anim_poses[n_bones - 1]
			anim_pts[n_pts - 1] = last_gp.origin + (last_gp.basis * ch.end_local_dir).normalized() * ch.end_length

		var last_rbi: int = -2
		var last_rb_basis: Basis = Basis.IDENTITY
		for k in range(n_pts):
			var rbi: int = ch.backstop_ref_bones[k]
			if rbi >= 0:
				if rbi != last_rbi:
					last_rbi = rbi
					last_rb_basis = skel.get_bone_global_pose(rbi).basis
				var raw_on: Vector3 = last_rb_basis * ch.backstop_local_norms[k]
				raw_out_norms[k] = raw_on
				out_norms[k] = raw_on
			else:
				var ln: Vector3 = ch.backstop_local_norms[k]
				raw_out_norms[k] = ln
				out_norms[k] = ln

	for wr in _wrist_rings:
		var pgp_w: Transform3D = skel.get_bone_global_pose(wr.parent_idx)
		wr.parent_gp = pgp_w
		wr.anim_gp = pgp_w * wr.rest_local

	for sb in _soft_busts:
		var pgp_s: Transform3D = skel.get_bone_global_pose(sb.parent_idx)
		sb.parent_gp = pgp_s
		sb.apex_sk = pgp_s * sb.apex_in_parent
		sb.b_world_basis = (cur_xform.basis * pgp_s.basis * sb.rest_local.basis).orthonormalized()

	# 2. Check initialization or world teleport
	var teleported: bool = not _initialized
	if _initialized:
		var raw_dp_chk: Vector3 = cur_xform.origin - _prev_skel_xform.origin
		var cur_q_chk: Quaternion = cur_xform.basis.get_rotation_quaternion().normalized()
		var prev_q_chk: Quaternion = _prev_skel_xform.basis.get_rotation_quaternion().normalized()
		var rel_q_chk: Quaternion = (prev_q_chk.inverse() * cur_q_chk).normalized()
		if rel_q_chk.w < 0.0:
			rel_q_chk = -rel_q_chk
		if raw_dp_chk.length() > TELEPORT_DIST or rel_q_chk.get_angle() > TELEPORT_ANGLE_RAD:
			teleported = true

	if teleported:
		_accum = 0.0
		_sim_elapsed_dt = 0.0
		_smooth_vel_w = Vector3.ZERO
		_smooth_acc_w = Vector3.ZERO
		_smooth_dq_sk = Quaternion.IDENTITY
		_prev_skel_xform = cur_xform
		_prev_spine1_q_sk = _spine1_basis_sk.get_rotation_quaternion().normalized()
		_prev_spine1_origin_sk = _spine1_origin_sk
		_spine1_omega_sk = Vector3.ZERO
		_spine1_vel_sk = Vector3.ZERO
		for ch in _chains:
			var pts: Array[Vector3] = ch.pos
			var s_pts: Array[Vector3] = ch.sim_pos
			var ps_pts: Array[Vector3] = ch.prev_sim_pos
			var vels: Array[Vector3] = ch.vel
			var anim_pts: Array[Vector3] = ch.anim_pos
			ch.prev_root = anim_pts[0]
			for k in range(ch.n_pts):
				pts[k] = anim_pts[k]
				s_pts[k] = pts[k]
				ps_pts[k] = pts[k]
				vels[k] = Vector3.ZERO
		for _t_iter in range(SUB_ITERATIONS_ACTIVE):
			for ch in _chains:
				_project_chain_colliders(ch, false)
			_project_skirt_edges_vs_legs(false)
		for ch in _chains:
			for k in range(ch.n_pts):
				ch.sim_pos[k] = ch.pos[k]
				ch.prev_sim_pos[k] = ch.pos[k]
			_apply_chain_to_skeleton(ch, skel)
		for wr in _wrist_rings:
			wr.prev_wrist_w = cur_xform * wr.anim_gp.origin
			wr.smooth_vel_w = Vector3.ZERO
			wr.smooth_acc_w = Vector3.ZERO
			wr.off = Vector3.ZERO
			wr.prev_off = Vector3.ZERO
			wr.vel_off = Vector3.ZERO
			wr.rot = Vector3.ZERO
			wr.prev_rot = Vector3.ZERO
			wr.vel_rot = Vector3.ZERO
		for sb in _soft_busts:
			sb.prev_world = cur_xform * sb.apex_sk
			sb.smooth_vel_w = Vector3.ZERO
			sb.smooth_acc_w = Vector3.ZERO
			sb.disp = Vector3.ZERO
			sb.prev_disp = Vector3.ZERO
			sb.vel = Vector3.ZERO
			_apply_soft_bust_to_skeleton(sb, skel, 1.0)
		_initialized = true
		return

	# 3. Fixed-step XPBD Accumulator (60Hz in Full, 30Hz in Lite)
	var step_dt: float = FIXED_DT * 2.0 if quality_level <= 1 else FIXED_DT
	_accum += frame_dt
	_sim_elapsed_dt += frame_dt
	var steps_to_run: int = mini(int(_accum / step_dt), 2)
	if steps_to_run > 0:
		_accum = fmod(_accum, step_dt)
		var eff_elapsed: float = maxf(_sim_elapsed_dt, step_dt)
		var raw_dp_w: Vector3 = cur_xform.origin - _prev_skel_xform.origin
		var cur_q: Quaternion = cur_xform.basis.get_rotation_quaternion().normalized()
		var prev_q: Quaternion = _prev_skel_xform.basis.get_rotation_quaternion().normalized()
		var rel_q: Quaternion = (prev_q.inverse() * cur_q).normalized()
		if rel_q.w < 0.0:
			rel_q = -rel_q
		var raw_ang: float = rel_q.get_angle()

		var inst_vel_w: Vector3 = (raw_dp_w / eff_elapsed).limit_length(5.5)
		var prev_vel_w: Vector3 = _smooth_vel_w
		_smooth_vel_w = _smooth_vel_w.lerp(inst_vel_w, 0.55)
		var raw_acc_w: Vector3 = ((_smooth_vel_w - prev_vel_w) / eff_elapsed).limit_length(14.0)
		_smooth_acc_w = _smooth_acc_w.lerp(raw_acc_w, 0.55)
		var root_vel_sk: Vector3 = cur_basis_inv * _smooth_vel_w
		var root_acc_sk: Vector3 = cur_basis_inv * _smooth_acc_w

		var step_ang: float = raw_ang / float(steps_to_run)
		var max_ang: float = deg_to_rad(720.0) * FIXED_DT
		var dq_sk: Quaternion = Quaternion.IDENTITY
		if raw_ang > 1e-5:
			dq_sk = Quaternion.IDENTITY.slerp(rel_q, minf(step_ang, max_ang) / raw_ang).normalized()
		_smooth_dq_sk = _smooth_dq_sk.slerp(dq_sk, 0.55).normalized()

		_prev_skel_xform = cur_xform
		_sim_elapsed_dt = 0.0

		var cur_s1_q: Quaternion = _spine1_basis_sk.get_rotation_quaternion().normalized()
		var dq_s1_sk: Quaternion = (cur_s1_q * _prev_spine1_q_sk.inverse()).normalized()
		if dq_s1_sk.w < 0.0:
			dq_s1_sk = -dq_s1_sk
		var ang_s1: float = dq_s1_sk.get_angle()
		var dp_s1: Vector3 = _spine1_origin_sk - _prev_spine1_origin_sk
		if ang_s1 > 1.25 or dp_s1.length() > 0.28:
			_spine1_omega_sk = Vector3.ZERO
			_spine1_vel_sk = Vector3.ZERO
		else:
			var inst_omega_s1: Vector3 = (dq_s1_sk.get_axis() * (ang_s1 / eff_elapsed)).limit_length(12.0) if ang_s1 > 1e-4 else Vector3.ZERO
			_spine1_omega_sk = _spine1_omega_sk.lerp(inst_omega_s1, 0.52)
			var inst_vel_s1: Vector3 = (dp_s1 / eff_elapsed).limit_length(4.5)
			_spine1_vel_sk = _spine1_vel_sk.lerp(inst_vel_s1, 0.52)
		_prev_spine1_q_sk = cur_s1_q
		_prev_spine1_origin_sk = _spine1_origin_sk

		var inv_dq_sk: Quaternion = _smooth_dq_sk.inverse()
		var down_sk: Vector3 = (cur_basis_inv * Vector3.DOWN).normalized()
		var wind_sk_base: Vector3 = cur_basis_inv * external_wind

		for wr in _wrist_rings:
			var cur_w: Vector3 = cur_xform * wr.anim_gp.origin
			var raw_v: Vector3 = ((cur_w - wr.prev_wrist_w) / eff_elapsed).limit_length(7.0)
			var pv: Vector3 = wr.smooth_vel_w
			var nv: Vector3 = pv.lerp(raw_v, 0.58)
			var raw_a: Vector3 = ((nv - pv) / eff_elapsed).limit_length(18.0)
			wr.prev_wrist_w = cur_w
			wr.smooth_vel_w = nv
			wr.smooth_acc_w = wr.smooth_acc_w.lerp(raw_a, 0.58)

		for sb in _soft_busts:
			var cur_bw: Vector3 = cur_xform * sb.apex_sk
			var dp_bw: Vector3 = cur_bw - sb.prev_world
			if dp_bw.length() > 0.18:
				sb.prev_world = cur_bw
				sb.smooth_vel_w = Vector3.ZERO
				sb.smooth_acc_w = Vector3.ZERO
				continue
			var raw_bv: Vector3 = (dp_bw / eff_elapsed).limit_length(7.0)
			var pbv: Vector3 = sb.smooth_vel_w
			var nbv: Vector3 = pbv.lerp(raw_bv, 0.56)
			var raw_ba: Vector3 = ((nbv - pbv) / eff_elapsed).limit_length(22.0)
			sb.prev_world = cur_bw
			sb.smooth_vel_w = nbv
			sb.smooth_acc_w = sb.smooth_acc_w.lerp(raw_ba, 0.56)

		for _st in range(steps_to_run):
			for ch in _chains:
				var s_pts: Array[Vector3] = ch.sim_pos
				var ps_pts: Array[Vector3] = ch.prev_sim_pos
				var pts: Array[Vector3] = ch.pos
				for k in range(ch.n_pts):
					var sp: Vector3 = s_pts[k]
					ps_pts[k] = sp
					pts[k] = sp
			_step_fixed_xpbd(step_dt, root_vel_sk, root_acc_sk, inv_dq_sk, down_sk, wind_sk_base)
			for ch in _chains:
				var s_pts: Array[Vector3] = ch.sim_pos
				var pts: Array[Vector3] = ch.pos
				for k in range(ch.n_pts):
					s_pts[k] = pts[k]
			_step_wrist_rings_fixed(step_dt, cur_basis_inv)
			_step_soft_busts_fixed(step_dt)

	# 4. Smooth Render-Frame Interpolation (strictly continuous at all FPS: 30/60/120/240+ Hz)
	var alpha: float = clampf(_accum / step_dt, 0.0, 1.0)
	for ch in _chains:
		var n_pts: int = ch.n_pts
		var pts: Array[Vector3] = ch.pos
		var s_pts: Array[Vector3] = ch.sim_pos
		var ps_pts: Array[Vector3] = ch.prev_sim_pos
		var anim_pts: Array[Vector3] = ch.anim_pos
		var interp_root: Vector3 = ps_pts[0].lerp(s_pts[0], alpha)
		var root_corr: Vector3 = anim_pts[0] - interp_root
		pts[0] = anim_pts[0]
		for k in range(1, n_pts):
			pts[k] = ps_pts[k].lerp(s_pts[k], alpha) + root_corr
		_reclamp_chain_lengths(ch)

	# Fast AABB-culled collider guard ONLY for chains that can clip moving limbs between 60Hz ticks
	for ch in _chains:
		if ch.is_lower_cloth or ch.is_cloak or ch.group_id == GRP_RIBBON:
			_project_chain_colliders(ch, false)
	if not _skirt_links.is_empty():
		_project_skirt_edges_vs_legs(false)
		for sci in _skirt_chain_indices:
			_project_chain_colliders(_chains[sci], false)

	for ch in _chains:
		_apply_chain_to_skeleton(ch, skel)
	for wr in _wrist_rings:
		_apply_wrist_ring_to_skeleton(wr, skel, alpha)
	for sb in _soft_busts:
		_apply_soft_bust_to_skeleton(sb, skel, alpha)


func _step_soft_busts_fixed(dt: float) -> void:
	for sb in _soft_busts:
		var disp: Vector3 = sb.disp
		var vel: Vector3 = sb.vel
		sb.prev_disp = disp
		var b_inv: Basis = sb.b_world_basis.inverse()
		var acc_loc: Vector3 = b_inv * (-sb.smooth_acc_w)
		var grav_loc: Vector3 = (b_inv * Vector3.DOWN).normalized()
		var grav_delta: Vector3 = (grav_loc - sb.rest_grav_local) * 0.55
		var force_in := Vector3(
			(acc_loc.x + grav_delta.x) * 0.14,
			(acc_loc.y + grav_delta.y) * 0.20,
			(acc_loc.z + grav_delta.z) * 0.12
		)
		var sub_dt: float = dt * 0.5
		for _sub in range(2):
			var ax: float = force_in.x - 420.25 * disp.x - 9.43 * vel.x
			var ay: float = force_in.y - 529.00 * disp.y - 9.20 * vel.y
			var az: float = force_in.z - 600.25 * disp.z - 12.25 * vel.z
			vel += Vector3(ax, ay, az) * sub_dt
			disp += vel * sub_dt
			disp.x = clampf(disp.x, -0.0055, 0.0055)
			disp.y = clampf(disp.y, -0.0075, 0.0068)
			disp.z = clampf(disp.z, -0.0030, 0.0052)
		sb.disp = disp
		sb.vel = vel


func _apply_soft_bust_to_skeleton(sb: SoftBust, skel: Skeleton3D, alpha: float) -> void:
	var rl: Transform3D = sb.rest_local
	var d_raw: Vector3 = sb.prev_disp.lerp(sb.disp, alpha)
	var sy: float = 0.0046 if d_raw.y >= 0.0 else 0.0052
	var sz: float = 0.0034 if d_raw.z >= 0.0 else 0.0020
	var d_eff := Vector3(
		tanh(d_raw.x / 0.0036) * 0.0036,
		tanh(d_raw.y / sy) * sy,
		tanh(d_raw.z / sz) * sz
	)
	var pitch_rad: float = clampf(-d_eff.y * 16.5, -0.10, 0.11)
	var yaw_rad: float = clampf(d_eff.x * 12.5, -0.06, 0.06)
	var out_disp := Vector3(d_eff.x, d_eff.y, d_eff.z + absf(d_eff.y) * 0.12)
	var loc_xf := Transform3D(
		(rl.basis * Basis.from_euler(Vector3(pitch_rad, yaw_rad, 0.0))).orthonormalized(),
		rl.origin + rl.basis * out_disp
	)
	skel.set_bone_global_pose(sb.bone_idx, sb.parent_gp * loc_xf)


func _step_wrist_rings_fixed(dt: float, cur_basis_inv: Basis) -> void:
	for wr in _wrist_rings:
		var off: Vector3 = wr.off
		var vel_off: Vector3 = wr.vel_off
		var rot: Vector3 = wr.rot
		var vel_rot: Vector3 = wr.vel_rot
		wr.prev_off = off
		wr.prev_rot = rot

		var f_eff_w: Vector3 = Vector3(0.0, -9.81 * gravity_scale, 0.0) - wr.smooth_acc_w * (0.95 * inertia_scale)
		var f_ring: Vector3 = wr.ring_basis_loc_inv * (wr.anim_gp.basis.inverse() * (cur_basis_inv * f_eff_w))

		var f_z: float = f_ring.z
		if absf(f_z) > 1.25:
			f_z -= signf(f_z) * 1.25
		else:
			f_z = 0.0
		vel_off.z = (vel_off.z + f_z * 0.85 * dt) * 0.88
		off.z += vel_off.z * dt
		if off.z < wr.slide_min:
			off.z = wr.slide_min
			if vel_off.z < 0.0:
				vel_off.z *= -0.18
		elif off.z > wr.slide_max:
			off.z = wr.slide_max
			if vel_off.z > 0.0:
				vel_off.z *= -0.18

		var taper: float = clampf(1.0 + off.z / 0.055, 0.56, 1.04)
		var rx_m: float = wr.rx_max * taper
		var ry_m: float = wr.ry_max * taper

		vel_off.x = (vel_off.x + f_ring.x * 0.14 * dt) * 0.80
		vel_off.y = (vel_off.y + f_ring.y * 0.14 * dt) * 0.80
		off.x += vel_off.x * dt
		off.y += vel_off.y * dt
		var ex: float = off.x / maxf(rx_m, 1e-5)
		var ey: float = off.y / maxf(ry_m, 1e-5)
		var e_len: float = sqrt(ex * ex + ey * ey)
		if e_len > 1.0:
			off.x /= e_len
			off.y /= e_len
			var nx: float = ex / e_len
			var ny: float = ey / e_len
			var v_out: float = vel_off.x * nx + vel_off.y * ny
			if v_out > 0.0:
				vel_off.x -= nx * v_out * 1.15
				vel_off.y -= ny * v_out * 1.15

		var tau: Vector3 = wr.com_ring.cross(f_ring) * 38.0
		tau.x += f_ring.z * 0.35
		tau.y -= f_ring.x * 0.22
		vel_rot = (vel_rot + (tau - rot * 24.0) * dt) * 0.84
		rot += vel_rot * dt

		var mtx: float = wr.max_tilt_x * taper
		var mty: float = wr.max_tilt_y * taper
		var mtz: float = wr.max_twist_z
		if rot.x < -mtx or rot.x > mtx:
			rot.x = clampf(rot.x, -mtx, mtx)
			vel_rot.x *= -0.15
		if rot.y < -mty or rot.y > mty:
			rot.y = clampf(rot.y, -mty, mty)
			vel_rot.y *= -0.15
		if rot.z < -mtz or rot.z > mtz:
			rot.z = clampf(rot.z, -mtz, mtz)
			vel_rot.z *= -0.15

		wr.off = off
		wr.vel_off = vel_off
		wr.rot = rot
		wr.vel_rot = vel_rot


func _apply_wrist_ring_to_skeleton(wr: WristRing, skel: Skeleton3D, alpha: float) -> void:
	var ioff: Vector3 = wr.prev_off.lerp(wr.off, alpha)
	var irot: Vector3 = wr.prev_rot.lerp(wr.rot, alpha)
	var delta_basis_loc: Basis = wr.ring_basis_loc * Basis(Quaternion.from_euler(irot)) * wr.ring_basis_loc_inv
	var final_gp: Transform3D = wr.anim_gp * Transform3D(delta_basis_loc.orthonormalized(), wr.ring_basis_loc * ioff)
	var final_loc: Transform3D = wr.parent_gp.affine_inverse() * final_gp
	skel.set_bone_pose_position(wr.bone_idx, final_loc.origin)
	skel.set_bone_pose_rotation(wr.bone_idx, final_loc.basis.get_rotation_quaternion().normalized())
	skel.set_bone_global_pose(wr.bone_idx, final_gp)


func _step_fixed_xpbd(dt: float, root_vel_sk: Vector3, root_acc_sk: Vector3, inv_dq_sk: Quaternion, down_sk: Vector3, wind_sk_base: Vector3) -> void:
	_sim_time += dt
	var n_chains: int = _chains.size()
	var wind_base_len: float = wind_sk_base.length()
	var root_vel_clamped: Vector3 = root_vel_sk.limit_length(5.5)
	var omega_mag: float = _spine1_omega_sk.length()
	var max_root_step_sq: float = 0.0

	# PHASE 2 (PREDICT): Zero-allocation 60Hz Skeleton-local XPBD integration
	for ci in range(n_chains):
		var ch: ClothChain = _chains[ci]
		var n_pts: int = ch.n_pts
		var n_segs: int = ch.n_segs
		var pts: Array[Vector3] = ch.pos
		var vels: Array[Vector3] = ch.vel
		var anim_pts: Array[Vector3] = ch.anim_pos
		var prev_p: Array[Vector3] = ch.prev_local
		var cpush: Array[Vector3] = ch.cpush

		var root_step: Vector3 = anim_pts[0] - ch.prev_root
		ch.prev_root = anim_pts[0]
		var rs_sq: float = root_step.length_squared()
		if rs_sq > max_root_step_sq:
			max_root_step_sq = rs_sq
		if rs_sq > 0.0196: # 0.14^2
			var rs_85: Vector3 = root_step * 0.85
			for k_j in range(1, n_pts):
				pts[k_j] += rs_85
				vels[k_j] *= 0.25

		pts[0] = anim_pts[0]
		vels[0] = Vector3.ZERO
		prev_p[0] = pts[0]
		ch.cflags.fill(0)
		cpush[0] = Vector3.ZERO

		var w_inert: float = ch.world_inertia * inertia_scale
		var step_inv_dq: Quaternion = Quaternion.IDENTITY.slerp(inv_dq_sk, clampf(0.55 * w_inert, 0.0, 0.75)).normalized()
		var damp: float = ch.damp_factor
		var base_grav: float = ch.raw_gravity * gravity_scale * 0.42
		var grav_fo: float = ch.gravity_falloff
		var grp_id: int = ch.group_id

		var wind_accel: Vector3 = wind_sk_base * ch.wind_scale
		if grp_id == GRP_RIBBON:
			var out0_r: Vector3 = ch.rib_fwd_sk
			var lat_r_w: Vector3 = ch.rib_lat_sk
			var w_mag_r: float = maxf(wind_base_len, 0.24)
			var ph_r: float = _sim_time * 3.6
			wind_accel -= lat_r_w * (wind_accel.dot(lat_r_w) * 0.55)
			wind_accel += (lat_r_w * (sin(ph_r * 0.85) * 0.14) + out0_r * ((0.24 + 0.24 * cos(ph_r * 1.25)) * 0.52)) * w_mag_r
		elif grp_id == GRP_TASSEL:
			var r0_t: Vector3 = ch.rest_positions[0]
			var w_mag_t: float = maxf(wind_base_len, 0.22)
			var ph_t: float = _sim_time * 4.2 + r0_t.x * 26.0
			wind_accel += Vector3(sin(ph_t * 0.8) * 0.16, 0.0, cos(ph_t) * 0.34) * w_mag_t

		var w_clamp: float = clampf(w_inert, 0.0, 1.15)
		var aero_accel: Vector3 = -root_vel_clamped * (ch.steady_drag * w_clamp)
		var inert_accel: Vector3 = -root_acc_sk * (0.42 * w_clamp)
		if grp_id == GRP_RIBBON:
			var rfwd: Vector3 = ch.rib_fwd_sk
			var rlat: Vector3 = ch.rib_lat_sk
			aero_accel -= rlat * (aero_accel.dot(rlat) * 0.48)
			inert_accel -= rlat * (inert_accel.dot(rlat) * 0.48)
			var in_aero_r: float = aero_accel.dot(-rfwd)
			if in_aero_r > 0.0:
				aero_accel += rfwd * (in_aero_r * 0.76)
			var in_inert_r: float = inert_accel.dot(-rfwd)
			if in_inert_r > 0.0:
				inert_accel += rfwd * (in_inert_r * 0.48)
			var out_inert_r: float = inert_accel.dot(rfwd)
			if out_inert_r > 0.0:
				inert_accel -= rfwd * (out_inert_r * 0.86)
			var fall_spd: float = clampf(-root_vel_sk.y, 0.0, 6.0)
			if fall_spd > 0.2:
				aero_accel += (Vector3.UP * 1.15 + rfwd * 0.65) * (fall_spd * 0.62)

		var env_accel: Vector3 = wind_accel + aero_accel + inert_accel
		var inv_n_segs: float = 1.0 / float(n_segs)
		var anim_dirs: Array[Vector3] = ch.anim_dirs

		for k in range(1, n_pts):
			cpush[k] = Vector3.ZERO
			var depth_t: float = float(k) * inv_n_segs
			var old_p: Vector3 = pts[0] + step_inv_dq * (pts[k] - pts[0])
			var old_v: Vector3 = step_inv_dq * vels[k]
			prev_p[k] = old_p

			var cur_seg_v: Vector3 = old_p - pts[k - 1]
			var anim_seg_v: Vector3 = anim_pts[k] - anim_pts[k - 1]
			var anim_seg_l2: float = anim_seg_v.length_squared()
			var anim_dir_k: Vector3 = (anim_seg_v / sqrt(anim_seg_l2)) if anim_seg_l2 > 1e-8 else Vector3.DOWN
			anim_dirs[k] = anim_dir_k
			var cur_seg_l2: float = cur_seg_v.length_squared()

			# MagicaCloth2 gravityFalloff attenuates gravity when the animated/rest segment
			# already aligns with world down (so resting garments don't double-sag, while lifted
			# sleeves/cloaks/hair drape smoothly under gravity).
			var anim_down_dot: float = clampf(anim_dir_k.dot(down_sk), 0.0, 1.0)
			var grav_accel: Vector3
			if grp_id == GRP_HAIR and ch.is_long_hair and ch.hair_hangs_down:
				var g_long: float = maxf(ch.raw_gravity, 4.8) * gravity_scale * 0.92
				var seg_g_w: float = 0.48 if k == 1 else 1.0
				grav_accel = down_sk * (g_long * seg_g_w)
			elif grp_id == GRP_HAIR and not ch.hair_hangs_down:
				# Upward ahoge / crests stay buoyant unless tilted away from their rest direction
				var rest_dot: float = clampf((cur_seg_v / sqrt(cur_seg_l2)).dot(anim_dir_k), 0.0, 1.0) if (cur_seg_l2 > 1e-8 and anim_seg_l2 > 1e-8) else 1.0
				grav_accel = down_sk * (base_grav * (1.0 - grav_fo * rest_dot))
			else:
				grav_accel = down_sk * (base_grav * (1.0 - grav_fo * anim_down_dot))
			if grp_id == GRP_RIBBON and cur_seg_l2 > 1e-8:
				var up_tilt_r: float = maxf(0.0, (cur_seg_v.y / sqrt(cur_seg_l2)) + 0.89)
				if up_tilt_r > 0.0:
					grav_accel += down_sk * (up_tilt_r * 34.0)

			var depth_w: float = 0.45 + 0.55 * depth_t
			var total_accel: Vector3 = grav_accel + env_accel * depth_w
			var pred_v: Vector3 = old_v * damp + total_accel * dt
			pts[k] = old_p + pred_v * dt

	# Adaptive sub-iterations: 2 during calm Idle (or Lite mode), full 4 during active motion/grab!
	var motion_energy: float = root_vel_sk.length() + omega_mag + _spine1_vel_sk.length() * 2.0
	var active_iters: int
	if quality_level <= 1:
		active_iters = SUB_ITERATIONS_IDLE
	elif _grab_ci >= 0:
		active_iters = SUB_ITERATIONS_ACTIVE
	else:
		active_iters = SUB_ITERATIONS_IDLE if (motion_energy < 0.35 and max_root_step_sq < 0.000064) else SUB_ITERATIONS_ACTIVE
	var has_skirts: bool = not _skirt_links.is_empty()
	var has_self_col: bool = not _self_col_pairs.is_empty()
	var inv_iters: float = 1.0 / float(maxi(active_iters, 1))

	# PHASE 3 (SOLVE): Exact 60Hz XPBD Constraint Order
	for _iter in range(active_iters):
		# Interactive soft spring grab tether (applied BEFORE constraints & colliders so it never stretches or clips!)
		if _grab_ci >= 0 and _grab_ci < n_chains:
			var gch: ClothChain = _chains[_grab_ci]
			if _grab_k >= 1 and _grab_k < gch.n_pts:
				var gpts: Array[Vector3] = gch.pos
				var pull: Vector3 = (_grab_target_sk - gpts[_grab_k]).limit_length(0.08) * _grab_strength
				gpts[_grab_k] += pull
				if _grab_k - 1 >= 1:
					gpts[_grab_k - 1] += pull * 0.42
				if _grab_k + 1 < gch.n_pts:
					gpts[_grab_k + 1] += pull * 0.52
		# (A) AngleRestoration, optional AngleLimit, Distance, MotionConstraint
		for ci in range(n_chains):
			var ch: ClothChain = _chains[ci]
			var n_pts: int = ch.n_pts
			var n_segs: int = ch.n_segs
			var bone_lengths: PackedFloat32Array = ch.bone_lengths
			var pts: Array[Vector3] = ch.pos
			var anim_pts: Array[Vector3] = ch.anim_pos
			var out_norms: Array[Vector3] = ch.out_norm

			var use_bs: bool = ch.use_backstop
			var bs_margin: float = ch.backstop_margin
			var use_md: bool = ch.use_max_distance
			var max_d: float = ch.max_distance
			var max_d2: float = ch.max_distance_sq
			var use_ang_lim: bool = ch.use_angle_limit
			var lim_ang_max: float = ch.limit_angle_rad
			var lim_root_r: float = ch.limit_angle_root_ratio
			var raw_stiff: float = ch.raw_stiffness
			var stiff_tip_r: float = ch.stiffness_tip_ratio
			var min_restore: float = ch.min_restore
			var grp_id: int = ch.group_id
			var is_cloak_ch: bool = ch.is_cloak
			var max_rel_c: float = ch.max_rel_c_rad
			var inv_n_segs_s: float = 1.0 / float(maxi(n_segs, 1))
			var anim_dirs: Array[Vector3] = ch.anim_dirs
			var is_hair_ch: bool = (grp_id == GRP_HAIR)
			var is_long_hair_ch: bool = ch.is_long_hair
			var is_front_hair_ch: bool = ch.is_front_hair
			var grav_fo_s: float = ch.gravity_falloff

			var parent_dq: Quaternion = Quaternion.IDENTITY
			for k in range(1, n_pts):
				var p_prev: Vector3 = pts[k - 1]
				var seg_len: float = bone_lengths[k - 1]
				# True MagicaCloth2 normalized depth k / n_segs across all chain groups
				var depth_t: float = float(k) * inv_n_segs_s
				var anim_dir: Vector3 = anim_dirs[k]
				var target_dir: Vector3
				if k == 1:
					target_dir = anim_dir
				else:
					# Matches MagicaCloth2 rotationalInterpolation = 0.50 (0.38 on long braids)
					var prop_w: float = 0.38 if is_long_hair_ch else 0.50
					var partial_dq: Quaternion = Quaternion.IDENTITY.slerp(parent_dq, prop_w).normalized()
					target_dir = (partial_dq * anim_dir).normalized()

				var cur_vec: Vector3 = pts[k] - p_prev
				var cur_dir: Vector3 = cur_vec.normalized() if cur_vec.length_squared() > 1e-8 else target_dir

				var stiff_curve: float = lerpf(1.0, stiff_tip_r, depth_t)
				# Sub-iteration-invariant MagicaCloth2 AngleRestoration across all groups
				var step_restore: float
				if is_hair_ch:
					if is_long_hair_ch:
						var s_k_h: float = raw_stiff * stiff_curve
						var tilt_relax: float = 1.0 - 0.38 * grav_fo_s * (1.0 - clampf(anim_dir.dot(down_sk), 0.0, 1.0))
						step_restore = clampf(s_k_h * s_k_h * 2.0 * tilt_relax, min_restore, 0.12)
					elif is_front_hair_ch:
						step_restore = clampf(raw_stiff * stiff_curve * 0.48, 0.032, 0.12)
					else:
						step_restore = clampf(raw_stiff * stiff_curve * 0.36, 0.024, 0.12)
				elif grp_id == GRP_EAR:
					step_restore = clampf(raw_stiff * 0.65, 0.14, 0.45)
				elif grp_id == GRP_RIBBON or grp_id == GRP_TASSEL:
					step_restore = clampf(raw_stiff * stiff_curve * 0.60, min_restore, 0.18)
				else:
					# Cloth / Cloak / Tail / Skirt: fluid, preset-faithful restoration
					var s_k: float = raw_stiff * stiff_curve
					step_restore = clampf(s_k * 0.48, min_restore, 0.28)
				var restore_a: float = 1.0 - pow(1.0 - step_restore, inv_iters)
				cur_dir = cur_dir.lerp(target_dir, restore_a).normalized()

				if use_ang_lim:
					var lim_k: float = lerpf(lim_root_r, 1.0, depth_t) * lim_ang_max
					var ang_anim: float = target_dir.angle_to(cur_dir)
					if ang_anim > lim_k and ang_anim > 1e-5:
						var axis: Vector3 = target_dir.cross(cur_dir)
						if axis.length_squared() > 1e-8:
							cur_dir = target_dir.rotated(axis.normalized(), lim_k).normalized()

				if grp_id == GRP_RIBBON and k >= 2:
					var prev_seg_v: Vector3 = pts[k - 1] - pts[k - 2]
					if prev_seg_v.length_squared() > 1e-8:
						var prev_seg_dir: Vector3 = prev_seg_v.normalized()
						var lat_rb: Vector3 = ch.rib_lat_sk
						var prev_lat_d: float = prev_seg_dir.dot(lat_rb)
						var cur_lat_d: float = cur_dir.dot(lat_rb)
						var tgt_lat_d: float = lerpf(cur_lat_d, prev_lat_d, 0.76)
						var cur_sag: Vector3 = cur_dir - lat_rb * cur_lat_d
						if cur_sag.length_squared() > 1e-6:
							var sag_scale: float = sqrt(maxf(0.05, 1.0 - clampf(tgt_lat_d * tgt_lat_d, 0.0, 0.45)))
							cur_dir = (cur_sag.normalized() * sag_scale + lat_rb * tgt_lat_d).normalized()
						var rel_ang: float = prev_seg_dir.angle_to(cur_dir)
						if rel_ang > RAD_26 and rel_ang > 1e-5:
							var r_ax: Vector3 = prev_seg_dir.cross(cur_dir)
							if r_ax.length_squared() > 1e-8:
								cur_dir = prev_seg_dir.rotated(r_ax.normalized(), RAD_26).normalized()

				if grp_id == GRP_RIBBON:
					var w_ang: float = down_sk.angle_to(cur_dir)
					var w_max: float = RAD_34 if k == 1 else RAD_38
					if w_ang > w_max and w_ang > 1e-5:
						var w_ax: Vector3 = down_sk.cross(cur_dir)
						if w_ax.length_squared() > 1e-8:
							cur_dir = down_sk.rotated(w_ax.normalized(), lerpf(w_ang, w_max, 0.48)).normalized()

				if is_cloak_ch and (k >= 2 or ch.parent_is_cloak):
					var prev_seg_c: Vector3 = (pts[0] - ch.parent_origin_sk) if k == 1 else (pts[k - 1] - pts[k - 2])
					if prev_seg_c.length_squared() > 1e-6:
						var prev_c_dir: Vector3 = prev_seg_c.normalized()
						var rel_ang_c: float = prev_c_dir.angle_to(cur_dir)
						if rel_ang_c > max_rel_c and rel_ang_c > 1e-5:
							var r_ax_c: Vector3 = prev_c_dir.cross(cur_dir)
							if r_ax_c.length_squared() > 1e-8:
								cur_dir = prev_c_dir.rotated(r_ax_c.normalized(), max_rel_c).normalized()

				var p_cur: Vector3 = p_prev + cur_dir * seg_len

				if use_bs:
					var onrm: Vector3 = out_norms[k]
					var pen: float = (anim_pts[k] - p_cur).dot(onrm) - bs_margin
					if pen > 0.0:
						p_cur += onrm * pen
				if use_md:
					var moff: Vector3 = p_cur - anim_pts[k]
					if moff.length_squared() > max_d2:
						p_cur = anim_pts[k] + moff.normalized() * max_d
				if grp_id == GRP_RIBBON:
					var lat_ra: Vector3 = ch.rib_lat_sk
					var lat_er: float = (p_cur - anim_pts[k]).dot(lat_ra)
					if k == 1:
						var soft_b: float = clampf(lat_er * 0.72, -0.0038, 0.0038)
						p_cur += lat_ra * (soft_b - lat_er)
					else:
						var max_lr: float = 0.0040 + 0.0130 * float(k - 1)
						var soft_lr: float = clampf(lat_er * 0.96, -max_lr, max_lr)
						p_cur += lat_ra * (soft_lr - lat_er)

				var final_vec: Vector3 = p_cur - p_prev
				var final_dir: Vector3 = final_vec.normalized() if final_vec.length_squared() > 1e-8 else target_dir
				pts[k] = p_prev + final_dir * seg_len
				parent_dq = Quaternion(anim_dir, final_dir)

		# (B) BoneCloth Lateral Ring Coupling between adjacent skirt chains
		if has_skirts:
			for lk in _skirt_links:
				var ch_a: ClothChain = _chains[lk.a]
				var ch_b: ClothChain = _chains[lk.b]
				var pts_a: Array[Vector3] = ch_a.pos
				var pts_b: Array[Vector3] = ch_b.pos
				var ka: int = lk.ka
				var kb: int = lk.kb
				var rd: float = lk.rest_dist
				var delta_v: Vector3 = pts_b[kb] - pts_a[ka]
				var dist: float = delta_v.length()
				if dist > 1e-5:
					var target_d: float = clampf(dist, rd * 0.90, rd * 1.18)
					var corr: Vector3 = delta_v * (((target_d - dist) / dist) * 0.36)
					pts_a[ka] -= corr
					pts_b[kb] += corr
			for sci in _skirt_chain_indices:
				_reclamp_chain_lengths(_chains[sci])

		# (C) Bounding-sphere-culled Chain-to-Chain Self-Collision Repulsion
		if has_self_col:
			_dirty_stamp += 1
			var stamp_s: int = _dirty_stamp
			var n_dirty_s: int = 0
			for pair in _self_col_pairs:
				var ch_a: ClothChain = _chains[pair.a]
				var ch_b: ClothChain = _chains[pair.b]
				var pts_a: Array[Vector3] = ch_a.pos
				var pts_b: Array[Vector3] = ch_b.pos
				var r_cull_s: float = ch_a.total_len + ch_b.total_len + pair.min_r
				if pts_a[0].distance_squared_to(pts_b[0]) > r_cull_s * r_cull_s:
					continue
				var min_r: float = pair.min_r
				var min_r2: float = pair.min_r2
				var na: int = ch_a.n_pts
				var nb: int = ch_b.n_pts
				var hit: bool = false
				for ka in range(1, na):
					var pa_k: Vector3 = pts_a[ka]
					for kb in range(1, nb):
						var diff_s: Vector3 = pts_b[kb] - pa_k
						var d2: float = diff_s.length_squared()
						if d2 < min_r2 and d2 > 1e-8:
							var d: float = sqrt(d2)
							var push: Vector3 = (diff_s / d) * ((min_r - d) * 0.38)
							pa_k -= push
							pts_a[ka] = pa_k
							pts_b[kb] += push
							hit = true
				if hit:
					if _dirty_marks[pair.a] != stamp_s:
						_dirty_marks[pair.a] = stamp_s
						_dirty_list[n_dirty_s] = pair.a
						n_dirty_s += 1
					if _dirty_marks[pair.b] != stamp_s:
						_dirty_marks[pair.b] = stamp_s
						_dirty_list[n_dirty_s] = pair.b
						n_dirty_s += 1
			for di in range(n_dirty_s):
				_reclamp_chain_lengths(_chains[_dirty_list[di]])

		# (D) FINAL COLLIDER PROJECTION
		for ci in range(n_chains):
			_project_chain_colliders(_chains[ci], true)
		if has_skirts:
			_project_skirt_edges_vs_legs(true)
			for sci in _skirt_chain_indices:
				_project_chain_colliders(_chains[sci], true)

	# PHASE 4 (UPDATE 60Hz VELOCITIES with Contact-Projection Velocity Damping)
	var inv_dt: float = 1.0 / dt
	for ci in range(n_chains):
		var ch: ClothChain = _chains[ci]
		var pts: Array[Vector3] = ch.pos
		var vels: Array[Vector3] = ch.vel
		var prev_p: Array[Vector3] = ch.prev_local
		var cpush: Array[Vector3] = ch.cpush
		var v_atten: float = ch.vel_atten
		var fric_mul: float = 1.0 - ch.friction
		var p_slim: float = ch.particle_speed_limit
		for k in range(1, ch.n_pts):
			var new_v: Vector3 = ((pts[k] - prev_p[k]) - cpush[k] * 0.85) * (inv_dt * v_atten)
			if ch.cflags[k] != 0:
				new_v *= fric_mul
			vels[k] = new_v.limit_length(p_slim)


static func _closest_seg_seg_params(p1: Vector3, q1: Vector3, p2: Vector3, q2: Vector3) -> Vector2:
	var d2: Vector3 = q2 - p2
	return _closest_seg_seg_precomp(p1, q1, p2, d2, d2.dot(d2))


static func _closest_seg_seg_precomp(p1: Vector3, q1: Vector3, p2: Vector3, d2: Vector3, e: float) -> Vector2:
	var d1: Vector3 = q1 - p1
	var r: Vector3 = p1 - p2
	var a: float = d1.dot(d1)
	var f: float = d2.dot(r)
	var s: float = 0.0
	var t: float = 0.0
	if a <= 1e-8 and e <= 1e-8:
		return Vector2.ZERO
	if a <= 1e-8:
		t = clampf(f / e, 0.0, 1.0)
	else:
		var c: float = d1.dot(r)
		if e <= 1e-8:
			s = clampf(-c / a, 0.0, 1.0)
		else:
			var b: float = d1.dot(d2)
			var denom: float = a * e - b * b
			s = clampf((b * f - c * e) / denom, 0.0, 1.0) if denom > 1e-8 else 0.0
			t = (b * s + f) / e
			if t < 0.0:
				t = 0.0
				s = clampf(-c / a, 0.0, 1.0)
			elif t > 1.0:
				t = 1.0
				s = clampf((b - c) / a, 0.0, 1.0)
	return Vector2(s, t)


func _reclamp_chain_lengths(ch: ClothChain) -> void:
	var pts: Array[Vector3] = ch.pos
	var blens: PackedFloat32Array = ch.bone_lengths
	for k in range(1, ch.n_pts):
		var prev: Vector3 = pts[k - 1]
		var dv: Vector3 = pts[k] - prev
		var l2: float = dv.length_squared()
		if l2 > 1e-8:
			pts[k] = prev + dv * (blens[k - 1] / sqrt(l2))


static func _outward_push_capsule(diff: Vector3, ab_dir: Vector3, r_target: float, out_hint: Vector3, bias_thresh: float) -> Vector3:
	var d: float = diff.length()
	var pen: float = maxf(0.0, r_target - d)
	if pen <= 1e-6:
		return Vector3.ZERO
	var u_out: Vector3 = out_hint - ab_dir * out_hint.dot(ab_dir)
	if u_out.length_squared() > 1e-4:
		u_out = u_out.normalized()
		var diff_perp: Vector3 = diff - ab_dir * diff.dot(ab_dir)
		var signed_out: float = diff_perp.dot(u_out)
		if signed_out < r_target * bias_thresh:
			var lat_v: Vector3 = diff_perp - u_out * signed_out
			var surf_out: float = sqrt(maxf(0.0, r_target * r_target - lat_v.length_squared()))
			var raw_push: float = maxf(0.0, surf_out - signed_out)
			return u_out * minf(raw_push, pen * 2.6)
	var nrm: Vector3 = (diff / d) if d > 1e-6 else out_hint
	return nrm * pen


func _project_chain_colliders(ch: ClothChain, write_flags: bool) -> void:
	var col_idxs: PackedInt32Array = ch.collider_indices
	var n_cols: int = col_idxs.size()
	if n_cols == 0:
		return
	var pts: Array[Vector3] = ch.pos
	var n_pts: int = ch.n_pts
	var part_rad: float = ch.radius

	# Tight chain AABB expanded by part_rad + 0.04m push safety margin (culls ~75-85% of colliders in 6 compares!)
	var p0_v: Vector3 = pts[0]
	var cmin_x: float = p0_v.x
	var cmin_y: float = p0_v.y
	var cmin_z: float = p0_v.z
	var cmax_x: float = p0_v.x
	var cmax_y: float = p0_v.y
	var cmax_z: float = p0_v.z
	for k_b in range(1, n_pts):
		var pk_b: Vector3 = pts[k_b]
		if pk_b.x < cmin_x: cmin_x = pk_b.x
		elif pk_b.x > cmax_x: cmax_x = pk_b.x
		if pk_b.y < cmin_y: cmin_y = pk_b.y
		elif pk_b.y > cmax_y: cmax_y = pk_b.y
		if pk_b.z < cmin_z: cmin_z = pk_b.z
		elif pk_b.z > cmax_z: cmax_z = pk_b.z
	var aabb_pad: float = part_rad + 0.04
	cmin_x -= aabb_pad; cmin_y -= aabb_pad; cmin_z -= aabb_pad
	cmax_x += aabb_pad; cmax_y += aabb_pad; cmax_z += aabb_pad

	var col_pen_biases: Array[PackedFloat32Array] = ch.col_pen_biases
	var col_mid_biases: Array[PackedFloat32Array] = ch.col_mid_biases
	var n_act: int = 0
	for cj in range(n_cols):
		var col_c: ClothCollider = _colliders[col_idxs[cj]]
		var mn: Vector3 = col_c.min_sk
		var mx: Vector3 = col_c.max_sk
		if cmax_y >= mn.y and cmin_y <= mx.y and cmax_x >= mn.x and cmin_x <= mx.x and cmax_z >= mn.z and cmin_z <= mx.z:
			_act_cols[n_act] = col_c
			_act_pb[n_act] = col_pen_biases[cj]
			_act_mb[n_act] = col_mid_biases[cj]
			n_act += 1
	if n_act == 0:
		return

	var bone_lengths: PackedFloat32Array = ch.bone_lengths
	var anim_pts: Array[Vector3] = ch.anim_pos
	var out_norms: Array[Vector3] = ch.out_norm
	var is_lower_cloth: bool = ch.is_lower_cloth
	var is_long_hair_c: bool = ch.is_long_hair
	var do_mid_col: bool = ch.do_mid_col
	var part_rad_m: float = part_rad * 0.70

	for k in range(1, n_pts):
		var p_prev: Vector3 = pts[k - 1]
		var seg_len: float = bone_lengths[k - 1]
		var p_cur: Vector3 = pts[k]
		var out_k: Vector3 = out_norms[k]
		var hit_k: bool = false

		for ai in range(n_act):
			var col: ClothCollider = _act_cols[ai]
			var mn: Vector3 = col.min_sk
			var mx: Vector3 = col.max_sk

			if p_cur.y + part_rad >= mn.y and p_cur.y - part_rad <= mx.y and p_cur.x + part_rad >= mn.x and p_cur.x - part_rad <= mx.x and p_cur.z + part_rad >= mn.z and p_cur.z - part_rad <= mx.z:
				var cp0: Vector3 = col.p0_sk
				var ab: Vector3 = col.ab_sk
				var inv_ab2: float = col.inv_ab_len2
				var t: float = clampf((p_cur - cp0).dot(ab) * inv_ab2, 0.0, 1.0) if inv_ab2 > 0.0 else 0.0
				var closest: Vector3 = cp0 + ab * t
				var r_sum: float = maxf(0.0, col.sr + col.dr * t + part_rad - _act_pb[ai][k])
				var diff: Vector3 = p_cur - closest
				var d2: float = diff.length_squared()
				if r_sum > 1e-4 and d2 < r_sum * r_sum:
					if col.is_leg and is_lower_cloth:
						p_cur += _outward_push_capsule(diff, col.ab_dir, r_sum, out_k, 0.25)
					elif is_long_hair_c and col.is_torso:
						# Keep front-draping braids on the chest front and back ponytails on the back
						p_cur += _outward_push_capsule(diff, col.ab_dir, r_sum, out_k, 0.14)
					else:
						var d: float = sqrt(d2)
						var nrm: Vector3 = (diff / d) if d > 1e-6 else out_k
						p_cur = closest + nrm * r_sum
					hit_k = true

			if do_mid_col:
				var mid_p: Vector3 = (p_prev + p_cur) * 0.5
				if mid_p.y + part_rad_m >= mn.y and mid_p.y - part_rad_m <= mx.y and mid_p.x + part_rad_m >= mn.x and mid_p.x - part_rad_m <= mx.x and mid_p.z + part_rad_m >= mn.z and mid_p.z - part_rad_m <= mx.z:
					var cp0_m: Vector3 = col.p0_sk
					var ab_m: Vector3 = col.ab_sk
					var inv_ab2_m: float = col.inv_ab_len2
					var tm: float = clampf((mid_p - cp0_m).dot(ab_m) * inv_ab2_m, 0.0, 1.0) if inv_ab2_m > 0.0 else 0.0
					var closest_m: Vector3 = cp0_m + ab_m * tm
					var r_sum_m: float = maxf(0.0, col.sr + col.dr * tm + part_rad_m - _act_mb[ai][k])
					var diff_m: Vector3 = mid_p - closest_m
					var dm2: float = diff_m.length_squared()
					if r_sum_m > 1e-4 and dm2 < r_sum_m * r_sum_m:
						if col.is_leg and is_lower_cloth:
							p_cur += _outward_push_capsule(diff_m, col.ab_dir, r_sum_m, out_k, 0.25) * 1.10
						elif is_long_hair_c and col.is_torso:
							var hair_mid_w: float = 0.55 if k == 1 else 0.78
							p_cur += _outward_push_capsule(diff_m, col.ab_dir, r_sum_m, out_k, 0.14) * hair_mid_w
						else:
							var dm: float = sqrt(dm2)
							var nrm_m: Vector3 = (diff_m / dm) if dm > 1e-6 else out_k
							var mid_w: float = 0.50 if (is_long_hair_c and k == 1) else 0.85
							p_cur += nrm_m * ((r_sum_m - dm) * mid_w)
						hit_k = true

		if hit_k:
			if write_flags:
				ch.cflags[k] = 1
			var fv: Vector3 = p_cur - p_prev
			var fl2: float = fv.length_squared()
			if fl2 > 1e-8:
				pts[k] = p_prev + fv * (seg_len / sqrt(fl2))
			else:
				pts[k] = p_prev + (anim_pts[k] - anim_pts[k - 1]).normalized() * seg_len
		elif k > 1:
			# Previous particle may have shifted; re-enforce exact segment length cheaply
			var fv2: Vector3 = p_cur - p_prev
			var fl2_b: float = fv2.length_squared()
			if fl2_b > 1e-8 and absf(fl2_b - seg_len * seg_len) > 1e-6:
				pts[k] = p_prev + fv2 * (seg_len / sqrt(fl2_b))


func _project_skirt_edges_vs_legs(write_flags: bool) -> void:
	if _skirt_links.is_empty():
		return
	_dirty_stamp += 1
	var stamp: int = _dirty_stamp
	var n_dirty: int = 0

	for lk in _skirt_links:
		var ch_a: ClothChain = _chains[lk.a]
		var ch_b: ClothChain = _chains[lk.b]
		var pts_a: Array[Vector3] = ch_a.pos
		var pts_b: Array[Vector3] = ch_b.pos
		var ka: int = lk.ka
		var kb: int = lk.kb
		var out_e: Vector3 = ch_a.out_norm[ka] + ch_b.out_norm[kb]
		out_e = out_e.normalized() if out_e.length_squared() > 1e-6 else ch_a.out_norm[ka]
		var leg_cols: PackedInt32Array = lk.leg_cols
		var edge_pads: PackedFloat32Array = lk.edge_pads

		for lji in range(leg_cols.size()):
			var col: ClothCollider = _colliders[leg_cols[lji]]
			var pa: Vector3 = pts_a[ka]
			var pb: Vector3 = pts_b[kb]
			var st: Vector2 = _closest_seg_seg_precomp(pa, pb, col.p0_sk, col.ab_sk, col.ab_len2)
			var s: float = st.x
			var t: float = st.y
			var pe: Vector3 = pa.lerp(pb, s)
			var pc: Vector3 = col.p0_sk + col.ab_sk * t
			var r_edge: float = lerpf(col.sr, col.er, t) + edge_pads[lji]
			var diff: Vector3 = pe - pc
			if diff.length_squared() < r_edge * r_edge:
				var push_v: Vector3 = _outward_push_capsule(diff, col.ab_dir, r_edge, out_e, 0.45)
				var wa: float = 1.0 - s
				var wb: float = s
				var inv_den: float = 1.0 / maxf(wa * wa + wb * wb, 0.5)
				pts_a[ka] = pa + push_v * (wa * inv_den)
				pts_b[kb] = pb + push_v * (wb * inv_den)
				if _dirty_marks[lk.a] != stamp:
					_dirty_marks[lk.a] = stamp
					_dirty_list[n_dirty] = lk.a
					n_dirty += 1
				if _dirty_marks[lk.b] != stamp:
					_dirty_marks[lk.b] = stamp
					_dirty_list[n_dirty] = lk.b
					n_dirty += 1
				if write_flags:
					ch_a.cflags[ka] = 1
					ch_b.cflags[kb] = 1

	for di in range(n_dirty):
		_reclamp_chain_lengths(_chains[_dirty_list[di]])


func _apply_chain_to_skeleton(ch: ClothChain, skel: Skeleton3D) -> void:
	var bone_indices: PackedInt32Array = ch.bone_indices
	var n_bones: int = ch.n_bones
	var n_segs: int = ch.n_segs
	var pts: Array[Vector3] = ch.pos
	var anim_pts: Array[Vector3] = ch.anim_pos
	var anim_poses: Array[Transform3D] = ch.anim_poses
	var is_rib_chain: bool = ch.group_id == GRP_RIBBON

	var accum_rot: Quaternion = Quaternion.IDENTITY
	for k in range(n_bones):
		var b_idx: int = bone_indices[k]
		var new_basis: Basis
		if is_rib_chain and k < ch.rib_bone_local_offsets.size():
			var seg_i: int = mini(k, n_segs - 1)
			var yr_live: Vector3 = -(pts[seg_i + 1] - pts[seg_i]).normalized()
			var xr_live: Vector3 = ch.rib_lat_sk - yr_live * ch.rib_lat_sk.dot(yr_live)
			xr_live = xr_live.normalized() if xr_live.length_squared() > 1e-6 else Vector3(1.0, 0.0, 0.0)
			new_basis = (Basis(xr_live, yr_live, xr_live.cross(yr_live).normalized()) * ch.rib_bone_local_offsets[k]).orthonormalized()
		else:
			if k < n_segs:
				var base_dir: Vector3 = (anim_pts[k + 1] - anim_pts[k]).normalized()
				var cur_dir: Vector3 = (accum_rot * base_dir).normalized()
				var solved_dir: Vector3 = (pts[k + 1] - pts[k]).normalized()
				if cur_dir.length_squared() > 1e-6 and solved_dir.length_squared() > 1e-6:
					accum_rot = (Quaternion(cur_dir, solved_dir) * accum_rot).normalized()
			var base_b: Basis = anim_poses[k].basis
			if absf(base_b.determinant()) < 1e-6:
				base_b = skel.get_bone_global_rest(b_idx).basis
			new_basis = Basis(accum_rot) * base_b
		skel.set_bone_global_pose(b_idx, Transform3D(new_basis.orthonormalized(), pts[k]))


# ==============================================================================
# INTERACTIVE DESKTOP PET PHYSICS MANIPULATION API (Brush, Grab, Group Impulse)
# ==============================================================================

func apply_cursor_brush(ray_orig_w: Vector3, ray_dir_w: Vector3, cursor_vel_w: Vector3, radius_m: float = 0.14) -> Dictionary:
	var skel: Skeleton3D = get_skeleton()
	if skel == null or _chains.is_empty() or not simulation_enabled:
		return {"hit": false}
	var inv_xf: Transform3D = skel.global_transform.affine_inverse()
	var r_orig: Vector3 = inv_xf * ray_orig_w
	var r_dir: Vector3 = (inv_xf.basis * ray_dir_w).normalized()
	var vel_sk: Vector3 = (inv_xf.basis * cursor_vel_w).limit_length(5.5)
	if vel_sk.length_squared() < 0.0025:
		return {"hit": false}

	var best_d: float = radius_m
	var best_ci: int = -1
	var best_k: int = -1
	var best_grp: String = ""
	var best_wp: Vector3 = Vector3.ZERO
	var r2: float = radius_m * radius_m
	var hit_any: bool = false

	for ci in range(_chains.size()):
		var ch: ClothChain = _chains[ci]
		var pts: Array[Vector3] = ch.pos
		var vels: Array[Vector3] = ch.vel
		for k in range(1, ch.n_pts):
			var p: Vector3 = pts[k]
			var to_p: Vector3 = p - r_orig
			var proj: float = maxf(to_p.dot(r_dir), 0.0)
			var perp: Vector3 = to_p - r_dir * proj
			var d2: float = perp.length_squared()
			if d2 < r2:
				var d: float = sqrt(d2)
				var falloff: float = 1.0 - (d / radius_m)
				falloff = falloff * falloff
				var gain: float = 0.65 if ch.group_id == GRP_TAIL else (0.55 if ch.is_cloak else 0.45)
				vels[k] = (vels[k] + vel_sk * (falloff * gain)).limit_length(ch.particle_speed_limit)
				hit_any = true
				if d < best_d:
					best_d = d
					best_ci = ci
					best_k = k
					best_grp = ch.group
					best_wp = skel.global_transform * p

	if not hit_any:
		return {"hit": false}
	return {"hit": true, "group": best_grp, "chain_idx": best_ci, "particle_k": best_k, "world_pos": best_wp}


func begin_grab(ray_orig_w: Vector3, ray_dir_w: Vector3, max_dist_m: float = 0.14) -> Dictionary:
	var skel: Skeleton3D = get_skeleton()
	if skel == null or _chains.is_empty() or not simulation_enabled:
		return {"hit": false}
	var inv_xf: Transform3D = skel.global_transform.affine_inverse()
	var r_orig: Vector3 = inv_xf * ray_orig_w
	var r_dir: Vector3 = (inv_xf.basis * ray_dir_w).normalized()

	var best_score: float = max_dist_m
	var best_ci: int = -1
	var best_k: int = -1
	var best_grp: String = ""
	var best_p_sk: Vector3 = Vector3.ZERO

	for ci in range(_chains.size()):
		var ch: ClothChain = _chains[ci]
		# Prioritize grabbable appendages & free cloth/tail/hair/ribbons (skip tiny ears on click-grab)
		if ch.group_id == GRP_EAR:
			continue
		var pts: Array[Vector3] = ch.pos
		for k in range(1, ch.n_pts):
			var p: Vector3 = pts[k]
			var to_p: Vector3 = p - r_orig
			var proj: float = maxf(to_p.dot(r_dir), 0.0)
			var d: float = (to_p - r_dir * proj).length()
			# Slight preference for outer/lower cloth/tail tips over interior roots
			var score: float = d * (0.85 if (ch.is_cloak or ch.group_id == GRP_TAIL or ch.group_id == GRP_RIBBON) else 1.0)
			if score < best_score:
				best_score = score
				best_ci = ci
				best_k = k
				best_grp = ch.group
				best_p_sk = p

	if best_ci < 0:
		return {"hit": false}
	_grab_ci = best_ci
	_grab_k = best_k
	_grab_target_sk = best_p_sk
	var wp: Vector3 = skel.global_transform * best_p_sk
	return {"hit": true, "group": best_grp, "chain_idx": best_ci, "particle_k": best_k, "world_pos": wp}


func update_grab(target_world_pos: Vector3) -> void:
	if _grab_ci < 0:
		return
	var skel: Skeleton3D = get_skeleton()
	if skel == null:
		return
	_grab_target_sk = skel.global_transform.affine_inverse() * target_world_pos


func end_grab() -> void:
	_grab_ci = -1
	_grab_k = -1


func is_grabbing() -> bool:
	return _grab_ci >= 0


func apply_group_impulse(group_name: String, impulse_sk: Vector3) -> void:
	var gid: int = _group_to_id(group_name)
	for ch in _chains:
		if ch.group_id == gid:
			var vels: Array[Vector3] = ch.vel
			var inv_n: float = 1.0 / float(maxi(ch.n_segs, 1))
			for k in range(1, ch.n_pts):
				var w: float = float(k) * inv_n
				vels[k] = (vels[k] + impulse_sk * w).limit_length(ch.particle_speed_limit)


func apply_soft_bust_impulse(impulse_local: Vector3) -> void:
	for sb in _soft_busts:
		sb.vel = (sb.vel + impulse_local).limit_length(0.45)
