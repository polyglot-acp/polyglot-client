extends RefCounted

## Generic, character-agnostic 3D pet loader for Polyglot Pet Runtime.
## Supports:
##   - Direct .glb / .gltf files on disk (--pet-model)
##   - Unpacked directory or .zip / .pet.zip bundles (--pet-pack) with optional pet.json & physics.json
##   - Optional extra animation .glb merging (--pet-anims)
## Enforces universal host-level performance budgets:
##   - Max texture resolution cap on load
##   - Multi-pass material chain cap (next_pass depth limiter)
##   - Wallpaper-proof stylized toon upgrade + resolution-scaled outlines

const SHADER_TOON := preload("res://shaders/pet_stylized_toon.gdshader")
const SHADER_TOON_ALPHA := preload("res://shaders/pet_stylized_toon_alpha.gdshader")
const SHADER_OUTLINE := preload("res://shaders/pet_stylized_outline.gdshader")
const SHADER_FUR_SHELL := preload("res://shaders/pet_fur_shell.gdshader")
const PetConfig = preload("res://scripts/pet_config.gd")
const PetPhysicsSolver = preload("res://scripts/pet_physics_solver.gd")
const PetSampleFox = preload("res://scripts/pet_sample_fox.gd")


class LoadedPet extends RefCounted:
	var root: Node3D = null
	var skeleton: Skeleton3D = null
	var anim_player: AnimationPlayer = null
	var physics_sim: PetPhysicsSolver = null
	var face_materials: Array[ShaderMaterial] = []
	var outline_materials: Array[ShaderMaterial] = []
	var manifest: Dictionary = {}
	var pack_dir: String = ""
	var expressions_path: String = ""
	var is_sample_fox: bool = false
	var is_vrm: bool = false
	var display_name: String = "Sample Fox"
	var bounds: AABB = AABB(Vector3(-0.35, 0.0, -0.35), Vector3(0.7, 1.0, 0.7))
	var anim_names: PackedStringArray = PackedStringArray()


var _tex_white: ImageTexture
var _tex_flat_normal: ImageTexture
var _tex_default_orm: ImageTexture
var _temp_extract_dir: String = ""


func _init() -> void:
	_tex_white = _make_solid_tex(Color(1.0, 1.0, 1.0, 1.0))
	_tex_flat_normal = _make_solid_tex(Color(0.5, 0.5, 1.0, 1.0))
	_tex_default_orm = _make_solid_tex(Color(1.0, 0.72, 0.0, 1.0))


static func _make_solid_tex(col: Color) -> ImageTexture:
	var img := Image.create(2, 2, false, Image.FORMAT_RGBA8)
	img.fill(col)
	return ImageTexture.create_from_image(img)


func load_pet(cfg: PetConfig) -> LoadedPet:
	var res := LoadedPet.new()
	var resolved_model: String = cfg.model_path
	var resolved_physics: String = cfg.physics_path
	var resolved_physics_key: String = cfg.physics_key
	var extra_anims: Array[String] = []
	for ea in cfg.extra_anim_paths:
		extra_anims.append(ea)

	# 1. Resolve optional --pet-pack (.zip / .pet.zip, unpacked folder, or standalone .glb/.gltf/.vrm)
	if cfg.pack_path != "":
		var norm_pack: String = cfg.pack_path.replace("\\", "/")
		var low_pack: String = norm_pack.to_lower()
		if FileAccess.file_exists(norm_pack) and (low_pack.ends_with(".glb") or low_pack.ends_with(".gltf") or low_pack.ends_with(".vrm")):
			if resolved_model == "":
				resolved_model = norm_pack
			res.pack_dir = norm_pack.get_base_dir()
			res.is_vrm = low_pack.ends_with(".vrm")
		else:
			var pack_dir: String = _resolve_pack_dir(cfg.pack_path)
			if pack_dir != "":
				res.pack_dir = pack_dir
				var man_path: String = pack_dir.path_join("pet.json")
				if FileAccess.file_exists(man_path):
					var parsed: Variant = JSON.parse_string(FileAccess.get_file_as_string(man_path))
					if parsed is Dictionary:
						res.manifest = parsed
						res.display_name = String(res.manifest.get("name", pack_dir.get_file()))
						var m_rel: String = String(res.manifest.get("model", "")).replace("\\", "/")
						if m_rel != "" and resolved_model == "":
							resolved_model = pack_dir.path_join(m_rel).simplify_path()
						var p_rel: String = String(res.manifest.get("physics", "")).replace("\\", "/")
						if p_rel != "" and resolved_physics == "":
							resolved_physics = pack_dir.path_join(p_rel).simplify_path()
						var pk_str: String = String(res.manifest.get("physics_key", ""))
						if pk_str != "" and resolved_physics_key == "":
							resolved_physics_key = pk_str
						var e_rel: String = String(res.manifest.get("expressions", "")).replace("\\", "/")
						if e_rel != "":
							res.expressions_path = pack_dir.path_join(e_rel).simplify_path()
						var a_list: Variant = res.manifest.get("extra_animations", [])
						if a_list is Array:
							for a_rel in (a_list as Array):
								extra_anims.append(pack_dir.path_join(String(a_rel).replace("\\", "/")).simplify_path())
				if resolved_model == "":
					for cand in ["model.glb", "pet.glb", "character.glb", "model.vrm", "character.vrm"]:
						if FileAccess.file_exists(pack_dir.path_join(cand)):
							resolved_model = pack_dir.path_join(cand)
							break
				if resolved_physics == "" and FileAccess.file_exists(pack_dir.path_join("physics.json")):
					resolved_physics = pack_dir.path_join("physics.json")
				if res.expressions_path == "" and FileAccess.file_exists(pack_dir.path_join("expressions.json")):
					res.expressions_path = pack_dir.path_join("expressions.json")

	# 2. Load external glTF/GLB/VRM model if supplied; otherwise instantiate built-in Sample Fox
	if resolved_model != "" and FileAccess.file_exists(resolved_model):
		if resolved_model.to_lower().ends_with(".vrm"):
			res.is_vrm = true
		var gltf_node: Node3D = _load_gltf_file(resolved_model)
		if gltf_node != null:
			# VRM 0.x models face -Z in glTF coordinates; rotate +180 deg around Y so they face the camera.
			if res.is_vrm and _is_vrm_0x_file(resolved_model):
				gltf_node.rotation.y += PI
			res.root = gltf_node
			if res.display_name == "Sample Fox":
				res.display_name = resolved_model.get_file().get_basename()
		else:
			push_warning("[PetLoader] Failed to parse glTF '%s'; falling back to Sample Fox." % resolved_model)

	if res.root == null:
		var fox: Node3D = PetSampleFox.new()
		res.root = fox
		res.is_sample_fox = true
		res.display_name = "Polyglot Fox"
		res.bounds = AABB(Vector3(-0.36, 0.0, -0.38), Vector3(0.72, 1.24, 0.78))
		return res

	# 3. Discover Skeleton3D & AnimationPlayer
	res.skeleton = _find_first_typed(res.root, "Skeleton3D") as Skeleton3D
	res.anim_player = _find_first_typed(res.root, "AnimationPlayer") as AnimationPlayer
	if res.anim_player == null:
		res.anim_player = AnimationPlayer.new()
		res.anim_player.name = "PetAnimationPlayer"
		res.root.add_child(res.anim_player)

	# 4. Merge any optional extra animation GLBs (emotes / shared rig clips)
	for anim_path in extra_anims:
		if FileAccess.file_exists(anim_path):
			_merge_extra_animations(res.anim_player, anim_path)

	# 4b. Sanitize degenerate bone scale/rotation keys and inject rest-pose fallback tracks
	#     for bones animated by any clip in the library so transitions smoothly blend
	#     corrective/adjust/secondary bones back to rest instead of leaving stale poses stuck.
	if res.skeleton != null and res.anim_player != null:
		_normalize_skeleton_animations(res.skeleton, res.anim_player)

	# Auto-discover stem if physics_key omitted
	if resolved_physics_key == "":
		resolved_physics_key = resolved_model.get_file().get_basename()

	# 5. Apply host-level texture cap, stylized wallpaper-proof materials & multi-pass cap
	_process_materials(res.root, cfg, res)

	# 6. Catalog animations and set safe default idle loop
	var names: Array[String] = []
	for lib_name in res.anim_player.get_animation_library_list():
		var lib: AnimationLibrary = res.anim_player.get_animation_library(lib_name)
		for aname in lib.get_animation_list():
			var full: String = String(aname) if String(lib_name) == "" else "%s/%s" % [String(lib_name), String(aname)]
			names.append(full)
	names.sort()
	res.anim_names = PackedStringArray(names)

	# 7. Attach high-performance secondary physics solver (from physics.json or auto-inferred fallback)
	if res.skeleton != null:
		var phys_dict: Dictionary = _load_physics_dict(resolved_physics, resolved_physics_key)
		if phys_dict.is_empty():
			phys_dict = _infer_generic_physics_dict(res.skeleton)
		if not phys_dict.is_empty():
			var sim: PetPhysicsSolver = PetPhysicsSolver.new()
			sim.name = "PetPhysicsSolver"
			sim.quality_level = cfg.physics_level
			sim.simulation_enabled = (cfg.physics_level != PetConfig.PhysicsLevel.OFF)
			res.skeleton.add_child(sim)
			sim.configure_from_physics_dict(res.skeleton, phys_dict)
			res.physics_sim = sim

	# 8. Compute tight character bounds for auto-framing
	res.bounds = _compute_model_aabb(res.root, res.skeleton)
	return res


func _resolve_pack_dir(pack_path: String) -> String:
	var norm_path: String = pack_path.replace("\\", "/")
	if DirAccess.dir_exists_absolute(norm_path):
		return _unwrap_single_pack_subdir(norm_path)
	if FileAccess.file_exists(norm_path) and norm_path.to_lower().ends_with(".zip"):
		var f_chk := FileAccess.open(norm_path, FileAccess.READ)
		var zip_len: int = f_chk.get_length() if f_chk != null else 0
		if f_chk != null:
			f_chk.close()
		var zip_mtime: int = FileAccess.get_modified_time(norm_path)
		var stamp_str: String = "%d:%d" % [zip_len, zip_mtime]

		var extract_dir: String = OS.get_user_data_dir().path_join("pet_pack_cache").path_join(str(norm_path.hash()))
		var stamp_path: String = extract_dir.path_join(".pack_stamp")
		if FileAccess.file_exists(stamp_path) and FileAccess.get_file_as_string(stamp_path).strip_edges() == stamp_str:
			_temp_extract_dir = extract_dir
			return _unwrap_single_pack_subdir(extract_dir)

		var zr := ZIPReader.new()
		if zr.open(norm_path) != OK:
			push_warning("[PetLoader] Could not open zip pack: %s" % norm_path)
			return ""
		if DirAccess.dir_exists_absolute(extract_dir):
			_clear_dir_recursive(extract_dir)
		DirAccess.make_dir_recursive_absolute(extract_dir)
		for fpath in zr.get_files():
			var rel: String = fpath.replace("\\", "/")
			if rel.ends_with("/") or rel.contains("..") or rel.begins_with("__MACOSX/") or rel.get_file() == ".DS_Store":
				continue
			var out_path: String = extract_dir.path_join(rel)
			DirAccess.make_dir_recursive_absolute(out_path.get_base_dir())
			var f := FileAccess.open(out_path, FileAccess.WRITE)
			if f != null:
				f.store_buffer(zr.read_file(fpath))
				f.close()
		zr.close()
		var sf := FileAccess.open(stamp_path, FileAccess.WRITE)
		if sf != null:
			sf.store_string(stamp_str)
			sf.close()
		_temp_extract_dir = extract_dir
		return _unwrap_single_pack_subdir(extract_dir)
	return ""


static func _unwrap_single_pack_subdir(dir_path: String) -> String:
	if FileAccess.file_exists(dir_path.path_join("pet.json")) or FileAccess.file_exists(dir_path.path_join("model.glb")):
		return dir_path
	var da := DirAccess.open(dir_path)
	if da == null:
		return dir_path
	var subdirs: Array[String] = []
	da.list_dir_begin()
	var nm: String = da.get_next()
	while nm != "":
		if nm != "." and nm != ".." and not nm.begins_with(".") and nm != "__MACOSX":
			if da.current_is_dir():
				subdirs.append(nm)
		nm = da.get_next()
	da.list_dir_end()
	if subdirs.size() == 1:
		var cand: String = dir_path.path_join(subdirs[0])
		if FileAccess.file_exists(cand.path_join("pet.json")) or FileAccess.file_exists(cand.path_join("model.glb")):
			return cand
	return dir_path


static func _clear_dir_recursive(dir_path: String) -> void:
	var da := DirAccess.open(dir_path)
	if da == null:
		return
	da.list_dir_begin()
	var nm: String = da.get_next()
	while nm != "":
		if nm != "." and nm != "..":
			var full: String = dir_path.path_join(nm)
			if da.current_is_dir():
				_clear_dir_recursive(full)
				da.remove(nm)
			else:
				da.remove(nm)
		nm = da.get_next()
	da.list_dir_end()


static func _is_vrm_0x_file(path: String) -> bool:
	var f := FileAccess.open(path, FileAccess.READ)
	if f == null or f.get_length() < 28:
		return false
	var magic: int = f.get_32()
	if magic != 0x46546C67: # "glTF"
		f.close()
		return false
	f.get_32() # version
	f.get_32() # total length
	var chunk_len: int = f.get_32()
	var chunk_type: int = f.get_32()
	if chunk_type != 0x4E4F534A or chunk_len <= 0 or chunk_len > 16 * 1024 * 1024: # "JSON"
		f.close()
		return false
	var json_str: String = f.get_buffer(chunk_len).get_string_from_utf8()
	f.close()
	var parsed: Variant = JSON.parse_string(json_str)
	if not (parsed is Dictionary):
		return false
	var ext_v: Variant = (parsed as Dictionary).get("extensions", null)
	if ext_v is Dictionary:
		var ext: Dictionary = ext_v as Dictionary
		return ext.has("VRM") and not ext.has("VRMC_vrm")
	return false


static func _load_gltf_file(path: String) -> Node3D:
	var doc := GLTFDocument.new()
	var state := GLTFState.new()
	var err: int = doc.append_from_file(path, state)
	if err != OK:
		push_warning("[PetLoader] GLTFDocument.append_from_file failed (%d): %s" % [err, path])
		return null
	var scene: Node = doc.generate_scene(state)
	if scene is Node3D:
		return scene as Node3D
	if scene != null:
		scene.free()
	return null


static func _merge_extra_animations(target_ap: AnimationPlayer, glb_path: String) -> void:
	var extra_root: Node3D = _load_gltf_file(glb_path)
	if extra_root == null:
		return
	var src_ap: AnimationPlayer = _find_first_typed(extra_root, "AnimationPlayer") as AnimationPlayer
	if src_ap != null:
		var dst_lib: AnimationLibrary
		if target_ap.has_animation_library(""):
			dst_lib = target_ap.get_animation_library("")
		else:
			dst_lib = AnimationLibrary.new()
			target_ap.add_animation_library("", dst_lib)
		for lib_name in src_ap.get_animation_library_list():
			var lib: AnimationLibrary = src_ap.get_animation_library(lib_name)
			for aname in lib.get_animation_list():
				if not dst_lib.has_animation(aname):
					dst_lib.add_animation(aname, lib.get_animation(aname).duplicate(true))
	extra_root.free()


static func _normalize_skeleton_animations(skel: Skeleton3D, ap: AnimationPlayer) -> void:
	var all_anims: Array[Animation] = []
	for lib_name in ap.get_animation_library_list():
		var lib: AnimationLibrary = ap.get_animation_library(lib_name)
		if lib == null:
			continue
		for aname in lib.get_animation_list():
			var anim: Animation = lib.get_animation(aname)
			if anim != null:
				all_anims.append(anim)
	if all_anims.is_empty():
		return

	var ap_root: Node = ap.get_node_or_null(ap.root_node)
	var skel_path_str: String = String(ap_root.get_path_to(skel)) if ap_root != null else ""
	var motion_scale: float = maxf(skel.motion_scale, 1e-5)
	var touched: Dictionary = {} # "bone_idx|type" -> { "path": NodePath, "type": int, "bone_idx": int }

	# Pass 1: sanitize degenerate zero-scale / invalid-quaternion keys & collect union of animated bone tracks.
	for anim in all_anims:
		var tc: int = anim.get_track_count()
		for ti in range(tc):
			var tt: int = anim.track_get_type(ti)
			if tt != Animation.TYPE_POSITION_3D and tt != Animation.TYPE_ROTATION_3D and tt != Animation.TYPE_SCALE_3D:
				continue
			var tp: NodePath = anim.track_get_path(ti)
			if tp.get_subname_count() != 1:
				continue
			if ap_root != null:
				var target_node: Node = ap_root.get_node_or_null(NodePath(tp.get_concatenated_names()))
				if target_node != null and target_node != skel:
					continue
			var bname: String = String(tp.get_subname(0))
			var bi: int = skel.find_bone(bname)
			if bi < 0:
				continue

			var rest_xf: Transform3D = skel.get_bone_rest(bi)
			if tt == Animation.TYPE_SCALE_3D:
				var rest_sc: Vector3 = rest_xf.basis.get_scale()
				if absf(rest_sc.x) < 0.01 or absf(rest_sc.y) < 0.01 or absf(rest_sc.z) < 0.01:
					rest_sc = Vector3.ONE
				var kc: int = anim.track_get_key_count(ti)
				for ki in range(kc):
					var kv: Variant = anim.track_get_key_value(ti, ki)
					if kv is Vector3:
						var sc: Vector3 = kv as Vector3
						if absf(sc.x) < 0.01 or absf(sc.y) < 0.01 or absf(sc.z) < 0.01:
							anim.track_set_key_value(ti, ki, rest_sc)
			elif tt == Animation.TYPE_ROTATION_3D:
				var rest_q: Quaternion = rest_xf.basis.get_rotation_quaternion().normalized()
				var kc_r: int = anim.track_get_key_count(ti)
				for ki in range(kc_r):
					var qv: Variant = anim.track_get_key_value(ti, ki)
					if qv is Quaternion:
						var q: Quaternion = qv as Quaternion
						var l2: float = q.length_squared()
						if l2 < 0.25:
							anim.track_set_key_value(ti, ki, rest_q)
						elif absf(l2 - 1.0) > 1e-3:
							anim.track_set_key_value(ti, ki, q.normalized())

			var key: String = "%d|%d" % [bi, tt]
			if not touched.has(key):
				var canon_path: NodePath = NodePath("%s:%s" % [skel_path_str, bname]) if skel_path_str != "" else tp
				touched[key] = {
					"path": canon_path,
					"type": tt,
					"bone_idx": bi,
				}

	if all_anims.size() < 2 or touched.is_empty():
		return

	# Precompute rest pose values once per touched track
	var touched_entries: Array[Dictionary] = []
	for key in touched.keys():
		var ent: Dictionary = touched[key] as Dictionary
		var bi: int = int(ent["bone_idx"])
		var tt: int = int(ent["type"])
		var rest_xf: Transform3D = skel.get_bone_rest(bi)
		var val: Variant
		if tt == Animation.TYPE_POSITION_3D:
			val = rest_xf.origin / motion_scale
		elif tt == Animation.TYPE_ROTATION_3D:
			val = rest_xf.basis.get_rotation_quaternion().normalized()
		else:
			var sc_r: Vector3 = rest_xf.basis.get_scale()
			val = Vector3.ONE if (absf(sc_r.x) < 0.01 or absf(sc_r.y) < 0.01 or absf(sc_r.z) < 0.01) else sc_r
		touched_entries.append({
			"key": String(key),
			"path": ent["path"],
			"type": tt,
			"val": val,
		})

	# Pass 2: inject 1-key rest tracks for any bone track omitted by a clip so AnimationPlayer
	# smoothly cross-fades every bone back to rest on clip changes without snapping or leaking.
	for anim in all_anims:
		var present: Dictionary = {}
		var tc: int = anim.get_track_count()
		for ti in range(tc):
			var tt: int = anim.track_get_type(ti)
			if tt != Animation.TYPE_POSITION_3D and tt != Animation.TYPE_ROTATION_3D and tt != Animation.TYPE_SCALE_3D:
				continue
			var tp: NodePath = anim.track_get_path(ti)
			if tp.get_subname_count() != 1:
				continue
			var bi_p: int = skel.find_bone(String(tp.get_subname(0)))
			if bi_p >= 0:
				present["%d|%d" % [bi_p, tt]] = true
		for te in touched_entries:
			if present.has(String(te["key"])):
				continue
			var tt: int = int(te["type"])
			var new_ti: int = anim.add_track(tt)
			anim.track_set_path(new_ti, te["path"] as NodePath)
			anim.track_set_interpolation_type(new_ti, Animation.INTERPOLATION_LINEAR)
			if tt == Animation.TYPE_POSITION_3D:
				anim.position_track_insert_key(new_ti, 0.0, te["val"] as Vector3)
			elif tt == Animation.TYPE_ROTATION_3D:
				anim.rotation_track_insert_key(new_ti, 0.0, te["val"] as Quaternion)
			else:
				anim.scale_track_insert_key(new_ti, 0.0, te["val"] as Vector3)


static func _load_physics_dict(physics_path: String, key: String) -> Dictionary:
	if physics_path == "" or not FileAccess.file_exists(physics_path):
		return {}
	var parsed: Variant = JSON.parse_string(FileAccess.get_file_as_string(physics_path))
	if not (parsed is Dictionary):
		return {}
	var d: Dictionary = parsed
	if d.has("chains") or d.has("colliders"):
		return d
	if key != "" and d.has(key) and d[key] is Dictionary:
		return d[key] as Dictionary
	return {}


static func _infer_generic_physics_dict(skel: Skeleton3D) -> Dictionary:
	# Generic fallback for arbitrary glTF/VRM models without an explicit physics.json:
	# detects common secondary-motion root bones (hair, tail, skirt, cloak, ribbon, ear).
	var n_bones: int = skel.get_bone_count()
	var chains: Array = []
	var used: Dictionary = {}
	var keywords := [
		{"kw": "hair", "grp": "hair"},
		{"kw": "tail", "grp": "tail"},
		{"kw": "cloak", "grp": "cloth"},
		{"kw": "cape", "grp": "cloth"},
		{"kw": "skirt", "grp": "skirt"},
		{"kw": "ribbon", "grp": "ribbon"},
		{"kw": "ear", "grp": "ear"},
	]
	for bi in range(n_bones):
		if used.has(bi):
			continue
		var bn: String = skel.get_bone_name(bi)
		var low: String = bn.to_lower()
		var matched_grp: String = ""
		for item in keywords:
			if low.contains(String(item["kw"])):
				matched_grp = String(item["grp"])
				break
		if matched_grp == "":
			continue
		# Only start at root of secondary subtree (parent does not match same keyword)
		var par: int = skel.get_bone_parent(bi)
		if par >= 0:
			var plow: String = skel.get_bone_name(par).to_lower()
			var par_same: bool = false
			for item in keywords:
				if plow.contains(String(item["kw"])):
					par_same = true
					break
			if par_same:
				continue
		# Walk leaf chain
		var cur: int = bi
		var chain_bones: Array[int] = [cur]
		for _step in range(16):
			var next_b: int = -1
			for cj in range(n_bones):
				if skel.get_bone_parent(cj) == cur:
					next_b = cj
					break
			if next_b < 0:
				break
			chain_bones.append(next_b)
			cur = next_b
		if chain_bones.size() >= 2:
			for cb in chain_bones:
				used[cb] = true
			chains.append({
				"root": skel.get_bone_name(chain_bones[0]),
				"end": skel.get_bone_name(chain_bones[chain_bones.size() - 1]),
				"group": matched_grp,
				"extend_end": true,
			})
	if chains.is_empty():
		return {}
	return {"chains": chains, "colliders": []}


func _process_materials(root_node: Node3D, cfg: PetConfig, out_pet: LoadedPet) -> void:
	var tex_cache: Dictionary = {} # RID id -> Texture2D (resized or original)
	var q: Array[Node] = [root_node]
	while not q.is_empty():
		var nd: Node = q.pop_front()
		if nd is MeshInstance3D:
			var mi := nd as MeshInstance3D
			if mi.mesh != null:
				_enhance_mesh(mi, cfg, out_pet, tex_cache)
		for ch in nd.get_children():
			q.append(ch)


func _cap_texture(tex: Texture2D, max_dim: int, cache: Dictionary) -> Texture2D:
	if tex == null or max_dim <= 0:
		return tex
	var rid_id: int = tex.get_rid().get_id()
	if cache.has(rid_id):
		return cache[rid_id] as Texture2D
	var w: int = tex.get_width()
	var h: int = tex.get_height()
	if w <= max_dim and h <= max_dim:
		cache[rid_id] = tex
		return tex
	var img: Image = tex.get_image()
	if img == null:
		cache[rid_id] = tex
		return tex
	var scale: float = float(max_dim) / float(maxi(w, h))
	var nw: int = maxi(4, int(round(float(w) * scale)))
	var nh: int = maxi(4, int(round(float(h) * scale)))
	if img.is_compressed():
		img.decompress()
	img.resize(nw, nh, Image.INTERPOLATE_LANCZOS)
	img.generate_mipmaps()
	var resized := ImageTexture.create_from_image(img)
	cache[rid_id] = resized
	return resized


func _enhance_mesh(mi: MeshInstance3D, cfg: PetConfig, out_pet: LoadedPet, tex_cache: Dictionary) -> void:
	var mlow: String = mi.name.to_lower()
	var surf_cnt: int = mi.mesh.get_surface_count()
	for si in range(surf_cnt):
		var orig_mat: Material = mi.get_active_material(si)
		if orig_mat == null:
			continue

		if not cfg.stylize_materials:
			if orig_mat is StandardMaterial3D:
				var stm := orig_mat.duplicate() as StandardMaterial3D
				stm.albedo_texture = _cap_texture(stm.albedo_texture, cfg.max_texture_size, tex_cache)
				stm.normal_texture = _cap_texture(stm.normal_texture, cfg.max_texture_size, tex_cache)
				_cap_next_pass_chain(stm, cfg.max_extra_material_passes)
				_assign_surface_material(mi, si, stm)
			continue

		if not (orig_mat is StandardMaterial3D):
			_cap_next_pass_chain(orig_mat, cfg.max_extra_material_passes)
			continue

		var std := orig_mat as StandardMaterial3D
		var mat_low: String = std.resource_name.to_lower()
		var tag: String = mlow + " " + mat_low

		var is_eye: bool = tag.contains("eye") and not tag.contains("eyebrow") and not tag.contains("eyelash")
		var is_brow: bool = tag.contains("eyebrow") or tag.contains("brow")
		var is_face: bool = (tag.contains("head") or tag.contains("face")) and not is_eye and not is_brow
		var is_hair: bool = tag.contains("hair")
		var is_fur: bool = tag.contains("tail") or tag.contains("fur")
		# Respect the source glTF alphaMode faithfully (never turn OPAQUE cloth into ghost alpha!)
		var is_alpha_blend: bool = (std.transparency == BaseMaterial3D.TRANSPARENCY_ALPHA or std.transparency == BaseMaterial3D.TRANSPARENCY_ALPHA_DEPTH_PRE_PASS) and not is_face and not is_eye
		var is_alpha_cut: bool = (std.transparency == BaseMaterial3D.TRANSPARENCY_ALPHA_SCISSOR)

		var alb_tex: Texture2D = _cap_texture(std.albedo_texture, cfg.max_texture_size, tex_cache)
		var nrm_tex: Texture2D = _cap_texture(std.normal_texture, cfg.max_texture_size, tex_cache)
		var orm_tex: Texture2D = _cap_texture(std.roughness_texture, cfg.max_texture_size, tex_cache)
		if orm_tex == null:
			orm_tex = _cap_texture(std.ao_texture, cfg.max_texture_size, tex_cache)

		var sm := ShaderMaterial.new()
		sm.shader = SHADER_TOON_ALPHA if is_alpha_blend else SHADER_TOON
		sm.set_shader_parameter("albedo_tex", alb_tex if alb_tex != null else _tex_white)
		sm.set_shader_parameter("normal_tex", nrm_tex if nrm_tex != null else _tex_flat_normal)
		sm.set_shader_parameter("orm_tex", orm_tex if orm_tex != null else _tex_default_orm)
		sm.set_shader_parameter("use_orm_tex", orm_tex != null)
		sm.set_shader_parameter("albedo_color", std.albedo_color)
		sm.set_shader_parameter("normal_scale", 0.48 if (nrm_tex != null and not is_face and not is_eye) else 0.0)
		sm.set_shader_parameter("rim_strength", 0.12 if is_face else (0.06 if is_eye else (0.26 if is_hair else 0.20)))
		sm.set_shader_parameter("metal_spec_strength", 0.0 if (is_face or is_eye) else 0.65)
		sm.set_shader_parameter("exposure_gain", 0.52 if is_face else (0.58 if is_eye else 0.56))

		if not is_alpha_blend:
			sm.set_shader_parameter("is_face", is_face)
			sm.set_shader_parameter("is_eye", is_eye)
			sm.set_shader_parameter("is_hair", is_hair)
			sm.set_shader_parameter("hair_spec_strength", 0.24 if is_hair else 0.0)
			sm.set_shader_parameter("alpha_scissor", std.alpha_scissor_threshold if is_alpha_cut else 0.0)
			if is_face:
				sm.set_shader_parameter("face_center_local", mi.mesh.get_aabb().get_center())
				sm.set_shader_parameter("shadow_tint", Color(0.92, 0.84, 0.85))
				out_pet.face_materials.append(sm)

		# Build clean next_pass chain bounded strictly by cfg.max_extra_material_passes
		var tail_pass: Material = sm
		var passes_added: int = 0

		# Optional lightweight fur shells on fluffy fur/tail meshes (capped cleanly by host preset!)
		if is_fur and cfg.max_extra_material_passes >= 2:
			var n_shells: int = mini(cfg.max_extra_material_passes - 1, 6)
			for sh_i in range(1, n_shells + 1):
				var fm := ShaderMaterial.new()
				fm.shader = SHADER_FUR_SHELL
				fm.set_shader_parameter("albedo_tex", alb_tex if alb_tex != null else _tex_white)
				fm.set_shader_parameter("albedo_color", std.albedo_color)
				fm.set_shader_parameter("shell_t", float(sh_i) / float(n_shells))
				fm.set_shader_parameter("fur_length_m", 0.015)
				tail_pass.next_pass = fm
				tail_pass = fm
				passes_added += 1

		# Resolution-aware, pigment-tinted crisp anime outline (skipped on eyes, brows, and translucent lace)
		if cfg.outline_enabled and not is_eye and not is_brow and not is_alpha_blend and passes_added < cfg.max_extra_material_passes:
			var om := ShaderMaterial.new()
			om.shader = SHADER_OUTLINE
			om.set_shader_parameter("albedo_tex", alb_tex if alb_tex != null else _tex_white)
			om.set_shader_parameter("pigment_tint", 0.82 if (is_face or is_hair) else 0.72)
			var base_w: float = 0.80 if is_face else (1.10 if is_hair else 1.30)
			om.set_shader_parameter("outline_width_mm", base_w * cfg.outline_scale)
			om.set_shader_parameter("outline_color", Color(0.28, 0.18, 0.22, 1.0) if is_face else Color(0.15, 0.12, 0.20, 1.0))
			tail_pass.next_pass = om
			out_pet.outline_materials.append(om)

		_assign_surface_material(mi, si, sm)


static func _assign_surface_material(mi: MeshInstance3D, surface_idx: int, mat: Material) -> void:
	# Replace the mesh's own surface material directly and clear any override so
	# original StandardMaterial3D + un-capped full-resolution Texture2D resources
	# drop to refcount 0 and are freed immediately (preventing double residency in Eco).
	mi.set_surface_override_material(surface_idx, null)
	if mi.mesh != null:
		mi.mesh.surface_set_material(surface_idx, mat)
		if mi.mesh.surface_get_material(surface_idx) == mat:
			return
	mi.set_surface_override_material(surface_idx, mat)


static func _cap_next_pass_chain(mat: Material, max_extra: int) -> void:
	if mat == null:
		return
	var cur: Material = mat
	var depth: int = 0
	while cur.next_pass != null:
		if depth >= max_extra:
			cur.next_pass = null
			break
		cur = cur.next_pass
		depth += 1


static func _find_first_typed(root_node: Node, type_name: String) -> Node:
	var q: Array[Node] = [root_node]
	while not q.is_empty():
		var nd: Node = q.pop_front()
		if nd.is_class(type_name):
			return nd
		for ch in nd.get_children():
			q.append(ch)
	return null


static func _compute_model_aabb(root_node: Node3D, skel: Skeleton3D) -> AABB:
	var has_any: bool = false
	var acc := AABB()
	if skel != null and skel.get_bone_count() > 0:
		for bi in range(skel.get_bone_count()):
			var p: Vector3 = skel.get_bone_global_rest(bi).origin
			if not has_any:
				acc = AABB(p, Vector3.ZERO)
				has_any = true
			else:
				acc = acc.expand(p)
		if has_any:
			acc.position.y = maxf(acc.position.y - 0.03, 0.0)
			acc.size.y += 0.14 # crown / ear-tip headroom without over-inflating standing height
			return acc
	var q: Array[Node] = [root_node]
	while not q.is_empty():
		var nd: Node = q.pop_front()
		if nd is MeshInstance3D and (nd as MeshInstance3D).mesh != null:
			var a: AABB = (nd as MeshInstance3D).mesh.get_aabb()
			if not has_any:
				acc = a; has_any = true
			else:
				acc = acc.merge(a)
		for ch in nd.get_children():
			q.append(ch)
	return acc if has_any else AABB(Vector3(-0.35, 0.0, -0.35), Vector3(0.7, 1.5, 0.7))
