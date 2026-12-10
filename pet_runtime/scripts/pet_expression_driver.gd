extends RefCounted

## Character-agnostic facial expression, 3D face-decal overlay, lip-cadence, and auto-blink driver.
## - Works out of the box with any glTF/VRM character via automatic morph-target classification
## - Optionally loads a pet pack's expressions.json (named presets, 30fps per-clip facial tracks,
##   and optional curved 3D face overlay mesh/textures like blush lines, sweat drops, or gloom lines)
## - Maintains persistent, unmistakable per-agent-state facial expressions while smoothly layering
##   transient touch reactions, conversational mouth cadence, and natural anime double-blinks.

const SHADER_FACE_OVERLAY := preload("res://shaders/pet_face_overlay.gdshader")

var _shape_map: Dictionary = {}    # lower_name -> Array[Dictionary{mi, idx}]
var _face_mats: Array[ShaderMaterial] = []
var _cur_weights: Dictionary = {}

# Auto-discovered canonical morph keys (generic fallback for any character without expressions.json)
var _blink_l_keys: Array[String] = []
var _blink_r_keys: Array[String] = []
var _happy_eye_keys: Array[String] = []
var _wide_eye_keys: Array[String] = []
var _squint_eye_keys: Array[String] = []
var _smile_mouth_keys: Array[String] = []
var _open_a_keys: Array[String] = []
var _open_o_keys: Array[String] = []
var _open_i_keys: Array[String] = []
var _sad_mouth_keys: Array[String] = []
var _happy_brow_keys: Array[String] = []
var _sad_brow_keys: Array[String] = []
var _anger_brow_keys: Array[String] = []

# Optional pack expression library (presets, 30fps per-clip tracks, 3D face overlay)
var _presets: Dictionary = {}      # lower_id -> Dictionary
var _clip_tracks: Dictionary = {}  # lower_clip_name -> Dictionary
var _pack_dir: String = ""

# Optional 3D curved face overlay (blush ///, sweat drops, gloom lines, etc.)
var _overlay_overlays: Dictionary = {} # int idx -> {tex_path, st: Vector4}
var _overlay_tex_cache: Dictionary = {}
var _overlay_attach: BoneAttachment3D = null
var _overlay_mi: MeshInstance3D = null
var _overlay_mat: ShaderMaterial = null
var _active_overlay_idx: int = -1
var _cur_overlay_alpha: float = 0.0

# Persistent agent-state expression
var _agent_state: String = "idle"
var _state_preset_id: String = ""
var _state_weight: float = 1.0
var _state_cheek_idx: int = -1
var _state_talk_mouth: bool = false
var _follow_clip_face: bool = false
var _clip_fallback_preset: String = ""
var _clip_fallback_cheek: int = -1

# Transient interactive reaction override
var _reaction_preset_id: String = ""
var _reaction_cheek_idx: int = -1
var _reaction_timer: float = 0.0
var _reaction_strength: float = 0.0

# Smooth shader blush & gloom outputs
var _blush_cur: float = 0.0
var _gloomy_cur: float = 0.0
var _talk_phase: float = 0.0

# Natural auto-blink state
var _rng := RandomNumberGenerator.new()
var _blink_min: float = 2.6
var _blink_max: float = 5.0
var _blink_close: float = 0.065
var _blink_hold: float = 0.040
var _blink_open: float = 0.115
var _double_blink_chance: float = 0.22
var _blink_cooldown: float = 2.4
var _blink_phase: float = -1.0
var _double_blink_pending: bool = false


func setup(model_root: Node3D, face_mats: Array[ShaderMaterial], skel: Skeleton3D = null, expr_json_path: String = "", pack_dir: String = "") -> void:
	_rng.randomize()
	_clear_overlay()
	_shape_map.clear()
	_cur_weights.clear()
	_presets.clear()
	_clip_tracks.clear()
	_overlay_overlays.clear()
	_overlay_tex_cache.clear()
	_face_mats = face_mats
	_pack_dir = pack_dir

	_blink_l_keys.clear()
	_blink_r_keys.clear()
	_happy_eye_keys.clear()
	_wide_eye_keys.clear()
	_squint_eye_keys.clear()
	_smile_mouth_keys.clear()
	_open_a_keys.clear()
	_open_o_keys.clear()
	_open_i_keys.clear()
	_sad_mouth_keys.clear()
	_happy_brow_keys.clear()
	_sad_brow_keys.clear()
	_anger_brow_keys.clear()

	_agent_state = "idle"
	_state_preset_id = ""
	_state_weight = 1.0
	_state_cheek_idx = -1
	_state_talk_mouth = false
	_follow_clip_face = false
	_clip_fallback_preset = ""
	_clip_fallback_cheek = -1
	_reaction_preset_id = ""
	_reaction_cheek_idx = -1
	_reaction_timer = 0.0
	_reaction_strength = 0.0
	_blush_cur = 0.0
	_gloomy_cur = 0.0

	if model_root == null:
		return
	var q: Array[Node] = [model_root]
	while not q.is_empty():
		var nd: Node = q.pop_front()
		if nd is MeshInstance3D:
			var mi := nd as MeshInstance3D
			if mi.mesh is ArrayMesh:
				var am := mi.mesh as ArrayMesh
				var bc: int = am.get_blend_shape_count()
				for bi in range(bc):
					var raw: String = am.get_blend_shape_name(bi)
					var low: String = raw.to_lower()
					if not _shape_map.has(low):
						_shape_map[low] = []
						_cur_weights[low] = 0.0
					(_shape_map[low] as Array).append({"mi": mi, "idx": bi})
		for ch in nd.get_children():
			q.append(ch)

	# Auto-classify common anime / VRM / glTF morph target naming conventions
	for k_v in _shape_map.keys():
		var k: String = String(k_v)
		if k.contains("_none"):
			continue
		if (k.contains("blink") or ((k.contains("eye") or k.contains("eyelash")) and k.contains("close"))) and not k.contains("half") and not k.contains("smile"):
			if k.ends_with("_r") or k.contains("right"):
				_blink_r_keys.append(k)
			elif k.ends_with("_l") or k.contains("left"):
				_blink_l_keys.append(k)
			else:
				_blink_l_keys.append(k)
				_blink_r_keys.append(k)
		if ((k.contains("eye") or k.contains("eyelash")) and (k.contains("smile") or k.contains("happy") or k.contains("joy") or k.contains("laugh") or k.contains("wink"))) or k == "joy" or k == "fun" or k == "happy" or k == "relaxed":
			_happy_eye_keys.append(k)
		if ((k.contains("eye") or k.contains("eyelash")) and (k.contains("_up") or k.contains("wide") or k.contains("surprise"))) or k == "surprised":
			_wide_eye_keys.append(k)
		if (k.contains("eye") or k.contains("eyelash")) and (k.contains("squint") or k.contains("down")):
			_squint_eye_keys.append(k)
		if (k.contains("mouth") and (k.contains("smile") or k.contains("happy") or k.contains("grin"))) or k == "smile" or k == "happy":
			_smile_mouth_keys.append(k)
		if k == "mouth_a" or k == "aa" or k == "a" or (k.contains("mouth") and k.contains("open")):
			_open_a_keys.append(k)
		if k == "mouth_o" or k == "oh" or k == "ou" or k == "o" or k.contains("surprise") or k.contains("amaze"):
			_open_o_keys.append(k)
		if k == "mouth_i" or k == "ih" or k == "ee":
			_open_i_keys.append(k)
		if k == "mouth_sad" or k == "sad" or k == "sorrow" or k.contains("frown") or k.contains("pout") or k == "mouth_anger":
			_sad_mouth_keys.append(k)
		if (k.contains("brow") and (k.contains("happy") or k.contains("up") or k.contains("fun"))) or k == "fun":
			_happy_brow_keys.append(k)
		if (k.contains("brow") and (k.contains("sad") or k.contains("shy") or k.contains("worry") or k.contains("sorrow"))) or k == "sorrow" or k == "sad":
			_sad_brow_keys.append(k)
		if (k.contains("brow") and (k.contains("anger") or k.contains("angry") or k.contains("frown"))) or k == "angry":
			_anger_brow_keys.append(k)

	if _blink_l_keys.is_empty() and _blink_r_keys.is_empty():
		for k_v in _shape_map.keys():
			var k: String = String(k_v)
			if k.contains("eye_bi") or k.contains("eyelid") or k == "close":
				_blink_l_keys.append(k)
				_blink_r_keys.append(k)

	# Load optional pack expression definitions (presets, 30fps clip tracks, 3D face overlays)
	if expr_json_path != "" and FileAccess.file_exists(expr_json_path):
		_load_expression_json(expr_json_path, skel)


func _clear_overlay() -> void:
	if is_instance_valid(_overlay_attach):
		_overlay_attach.queue_free()
	_overlay_attach = null
	_overlay_mi = null
	_overlay_mat = null
	_active_overlay_idx = -1
	_cur_overlay_alpha = 0.0


func _resolve_pack_path(rel_path: String) -> String:
	var norm: String = rel_path.replace("\\", "/")
	if norm == "":
		return ""
	if FileAccess.file_exists(norm):
		return norm
	if _pack_dir != "":
		var cand: String = _pack_dir.path_join(norm).simplify_path()
		if FileAccess.file_exists(cand):
			return cand
	return ""


func _load_expression_json(json_path: String, skel: Skeleton3D) -> void:
	var parsed: Variant = JSON.parse_string(FileAccess.get_file_as_string(json_path))
	if not (parsed is Dictionary):
		return
	var cfg: Dictionary = parsed as Dictionary
	# Unwrap keyed container if needed (e.g. {"stem": {"presets": ...}})
	if not cfg.has("presets") and not cfg.has("clips") and cfg.size() > 0:
		var first_v: Variant = cfg.values()[0]
		if first_v is Dictionary:
			cfg = first_v as Dictionary

	var ab_v: Variant = cfg.get("auto_blink", {})
	if ab_v is Dictionary:
		var ab: Dictionary = ab_v as Dictionary
		_blink_min = float(ab.get("interval_min", 2.6))
		_blink_max = float(ab.get("interval_max", 5.0))
		_blink_close = float(ab.get("close_dur", 0.065))
		_blink_hold = float(ab.get("hold_dur", 0.040))
		_blink_open = float(ab.get("open_dur", 0.115))
		_double_blink_chance = float(ab.get("double_blink_chance", 0.22))

	var pr_v: Variant = cfg.get("presets", [])
	if pr_v is Array:
		for item in (pr_v as Array):
			if not (item is Dictionary):
				continue
			var d: Dictionary = item as Dictionary
			var pid: String = String(d.get("id", "")).to_lower()
			if pid == "":
				continue
			var w_clean: Dictionary = {}
			var w_raw: Variant = d.get("weights", {})
			if w_raw is Dictionary:
				for k in (w_raw as Dictionary).keys():
					w_clean[String(k).to_lower()] = clampf(float(w_raw[k]), 0.0, 1.0)
			_presets[pid] = {
				"id": String(d.get("id", "")),
				"blush": float(d.get("blush", 0.0)),
				"gloomy": float(d.get("gloomy", 0.0)),
				"cheek_index": int(d.get("cheek_index", -1)),
				"blink_mode": String(d.get("blink_mode", "both")),
				"weights": w_clean,
			}

	var cl_v: Variant = cfg.get("clips", {})
	if cl_v is Dictionary:
		for ckey in (cl_v as Dictionary).keys():
			var cd_v: Variant = cl_v[ckey]
			if not (cd_v is Dictionary):
				continue
			var cd: Dictionary = cd_v as Dictionary
			var tr_raw: Variant = cd.get("tracks", {})
			if not (tr_raw is Dictionary):
				continue
			var parsed_tracks: Dictionary = {}
			for skey in (tr_raw as Dictionary).keys():
				var arr_v: Variant = tr_raw[skey]
				if arr_v is Array and not (arr_v as Array).is_empty():
					var arr: Array = arr_v as Array
					var pfa := PackedFloat32Array()
					pfa.resize(arr.size())
					for i in range(arr.size()):
						pfa[i] = clampf(float(arr[i]), 0.0, 1.0)
					parsed_tracks[String(skey).to_lower()] = pfa
			if not parsed_tracks.is_empty():
				_clip_tracks[String(ckey).to_lower()] = {
					"fps": float(cd.get("fps", 30.0)),
					"frames": int(cd.get("frames", 2)),
					"cheek_index": int(cd.get("cheek_index", -1)),
					"cheek_blush": bool(cd.get("cheek_blush", false)),
					"tracks": parsed_tracks,
				}

	var co_v: Variant = cfg.get("cheek_overlay", {})
	if co_v is Dictionary and skel != null:
		_setup_face_overlay(co_v as Dictionary, skel)


func _setup_face_overlay(cod: Dictionary, skel: Skeleton3D) -> void:
	var mesh_rel: String = String(cod.get("mesh_glb", ""))
	var mesh_abs: String = _resolve_pack_path(mesh_rel)
	var bone_name: String = String(cod.get("bone_name", "Head"))
	var depth_bias: float = float(cod.get("depth_bias", 0.0065))

	var ov_raw: Variant = cod.get("overlays", {})
	if ov_raw is Dictionary:
		for ok in (ov_raw as Dictionary).keys():
			var od_v: Variant = ov_raw[ok]
			if not (od_v is Dictionary):
				continue
			var od: Dictionary = od_v as Dictionary
			var idx_i: int = int(od.get("index", int(ok)))
			var st_v := Vector4(1.0, 1.0, 0.0, 0.0)
			var st_arr: Variant = od.get("st", [])
			if st_arr is Array and (st_arr as Array).size() >= 4:
				var sa: Array = st_arr as Array
				st_v = Vector4(float(sa[0]), float(sa[1]), float(sa[2]), float(sa[3]))
			_overlay_overlays[idx_i] = {
				"tex_path": String(od.get("tex", "")),
				"st": st_v,
			}

	if mesh_abs == "" or _overlay_overlays.is_empty():
		return
	var bone_idx: int = skel.find_bone(bone_name)
	if bone_idx < 0:
		return

	var doc := GLTFDocument.new()
	var state := GLTFState.new()
	if doc.append_from_file(mesh_abs, state) != OK:
		return
	var inst: Node = doc.generate_scene(state)
	if inst == null:
		return
	var found_mesh: Mesh = null
	var st: Array[Node] = [inst]
	while not st.is_empty():
		var cur: Node = st.pop_back()
		if cur is MeshInstance3D and (cur as MeshInstance3D).mesh != null:
			found_mesh = (cur as MeshInstance3D).mesh
			break
		for c in cur.get_children():
			st.append(c)
	inst.free()
	if found_mesh == null:
		return

	var attach := BoneAttachment3D.new()
	attach.name = "PetFaceOverlayAttachment"
	attach.bone_name = bone_name
	skel.add_child(attach)

	var mi := MeshInstance3D.new()
	mi.name = "PetFaceOverlayMesh"
	mi.mesh = found_mesh
	mi.transform = skel.get_bone_global_rest(bone_idx).affine_inverse()
	mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	mi.gi_mode = GeometryInstance3D.GI_MODE_DISABLED
	mi.visible = false

	var mat := ShaderMaterial.new()
	mat.shader = SHADER_FACE_OVERLAY
	mat.render_priority = 2
	mat.set_shader_parameter("depth_bias", depth_bias)
	mat.set_shader_parameter("overlay_alpha", 0.0)
	mi.material_override = mat
	attach.add_child(mi)

	_overlay_attach = attach
	_overlay_mi = mi
	_overlay_mat = mat


func _get_overlay_tex(idx: int) -> Texture2D:
	if _overlay_tex_cache.has(idx):
		return _overlay_tex_cache[idx] as Texture2D
	if not _overlay_overlays.has(idx):
		return null
	var entry: Dictionary = _overlay_overlays[idx] as Dictionary
	var abs_p: String = _resolve_pack_path(String(entry.get("tex_path", "")))
	if abs_p == "":
		return null
	var img := Image.load_from_file(abs_p)
	if img == null or img.is_empty():
		return null
	if not img.has_mipmaps():
		img.generate_mipmaps()
	var tex := ImageTexture.create_from_image(img)
	_overlay_tex_cache[idx] = tex
	return tex


func set_agent_state(state_name: String, state_cfg: Dictionary = {}, preserve_clip_face: bool = false) -> void:
	_agent_state = state_name.to_lower()
	if not preserve_clip_face:
		_follow_clip_face = false
		_clip_fallback_preset = ""
		_clip_fallback_cheek = -1
	_state_preset_id = String(state_cfg.get("expression", "")).to_lower()
	_state_weight = clampf(float(state_cfg.get("expression_weight", 1.0)), 0.0, 1.0)
	_state_cheek_idx = int(state_cfg.get("cheek_overlay", -1))
	_state_talk_mouth = bool(state_cfg.get("talk_mouth", _agent_state == "talking"))
	if _state_preset_id == "":
		match _agent_state:
			"idle":             _state_preset_id = "smile"; _state_weight = 0.50
			"thinking":         _state_preset_id = "think"
			"talking":          _state_preset_id = "smile"
			"working":          _state_preset_id = "focused"
			"needs_permission": _state_preset_id = "alert"
			"done":             _state_preset_id = "happy"
			"error":            _state_preset_id = "flustered"
			"sleep":            _state_preset_id = "sleepy"
			_:                  _state_preset_id = "smile"; _state_weight = 0.45


func set_follow_clip_face(enable: bool, fallback_preset: String = "", fallback_cheek: int = -1) -> void:
	_follow_clip_face = enable
	if enable:
		_clip_fallback_preset = fallback_preset.to_lower()
		_clip_fallback_cheek = fallback_cheek
	else:
		_clip_fallback_preset = ""
		_clip_fallback_cheek = -1


func trigger_reaction(name: String, duration_sec: float = 1.8, cheek_idx: int = -1) -> void:
	_reaction_preset_id = name.to_lower()
	_reaction_cheek_idx = cheek_idx
	_reaction_timer = maxf(_reaction_timer, duration_sec)


func get_shape_count() -> int:
	return _shape_map.size()


func get_preset_count() -> int:
	return _presets.size()


func _resolve_preset_recipe(preset_id: String, weight: float = 1.0) -> Dictionary:
	# Returns {weights: Dictionary, blush: float, gloomy: float, cheek: int, blink_mode: String}
	var low := preset_id.to_lower()
	if _presets.has(low):
		var p: Dictionary = _presets[low] as Dictionary
		var w_out: Dictionary = {}
		var pw: Dictionary = p["weights"] as Dictionary
		for k in pw.keys():
			w_out[k] = float(pw[k]) * weight
		return {
			"weights": w_out,
			"blush": float(p["blush"]) * weight,
			"gloomy": float(p["gloomy"]) * weight,
			"cheek": int(p.get("cheek_index", -1)),
			"blink_mode": String(p.get("blink_mode", "both")),
		}

	# Generic procedural fallback recipe for ANY rigged character without expressions.json
	var w: Dictionary = {}
	var blush: float = 0.0
	var gloomy: float = 0.0
	var blink_mode: String = "both"
	match low:
		"happy", "laugh":
			for k in _happy_eye_keys: w[k] = 0.92 * weight
			for k in _smile_mouth_keys: w[k] = 0.85 * weight
			for k in _happy_brow_keys: w[k] = 0.65 * weight
			blush = 0.50 * weight
			if not _happy_eye_keys.is_empty(): blink_mode = "none"
		"smile":
			for k in _smile_mouth_keys: w[k] = 0.72 * weight
			for k in _happy_brow_keys: w[k] = 0.30 * weight
			blush = 0.16 * weight
		"shy":
			for k in _squint_eye_keys: w[k] = 0.55 * weight
			for k in _smile_mouth_keys: w[k] = 0.55 * weight
			for k in _sad_brow_keys: w[k] = 0.35 * weight
			blush = 0.78 * weight
		"think":
			for k in _sad_brow_keys: w[k] = 0.36 * weight
			for k in _sad_mouth_keys: w[k] = 0.32 * weight
			for k in _open_o_keys: w[k] = 0.14 * weight
			gloomy = 0.08 * weight
		"focused":
			for k in _anger_brow_keys: w[k] = 0.28 * weight
			for k in _smile_mouth_keys: w[k] = 0.32 * weight
			blush = 0.08 * weight
		"alert", "surprised", "amazed":
			for k in _wide_eye_keys: w[k] = 0.60 * weight
			for k in _happy_brow_keys: w[k] = 0.48 * weight
			for k in _open_o_keys: w[k] = 0.58 * weight
			blush = 0.12 * weight
		"flustered", "pout", "sad", "error":
			for k in _sad_brow_keys: w[k] = 0.88 * weight
			for k in _squint_eye_keys: w[k] = 0.55 * weight
			for k in _sad_mouth_keys: w[k] = 0.65 * weight
			for k in _open_o_keys: w[k] = 0.24 * weight
			blush = 0.38 * weight
			gloomy = 0.35 * weight
		"angry":
			for k in _anger_brow_keys: w[k] = 0.90 * weight
			for k in _sad_mouth_keys: w[k] = 0.45 * weight
			gloomy = 0.20 * weight
		"sleepy", "sleep":
			for k in _blink_l_keys: w[k] = 1.0 * weight
			for k in _blink_r_keys: w[k] = 1.0 * weight
			blush = 0.12 * weight
			blink_mode = "none"
	return {"weights": w, "blush": blush, "gloomy": gloomy, "cheek": -1, "blink_mode": blink_mode}


func _sample_clip_face(clip_name: String, anim_pos: float) -> Dictionary:
	if clip_name == "" or _clip_tracks.is_empty():
		return {}
	var low := clip_name.to_lower()
	var slash := low.rfind("/")
	if slash >= 0:
		low = low.substr(slash + 1)
	if not _clip_tracks.has(low):
		if low.begins_with("base_") and _clip_tracks.has(low.substr(5)):
			low = low.substr(5)
		else:
			return {}
	var clip: Dictionary = _clip_tracks[low] as Dictionary
	var fps: float = float(clip["fps"])
	var fpos: float = anim_pos * fps
	var tracks: Dictionary = clip["tracks"] as Dictionary
	var w_out: Dictionary = {}
	for skey in tracks.keys():
		var arr: PackedFloat32Array = tracks[skey] as PackedFloat32Array
		var n: int = arr.size()
		if n == 1:
			w_out[skey] = arr[0]
		elif n > 1:
			var cl: float = clampf(fpos, 0.0, float(n - 1))
			var i0: int = mini(int(floor(cl)), n - 1)
			var i1: int = mini(i0 + 1, n - 1)
			w_out[skey] = lerpf(arr[i0], arr[i1], cl - float(i0))
	var w_smile: float = maxf(float(w_out.get("mouth_smile", 0.0)), float(w_out.get("mouth_happy", 0.0)))
	var w_wink: float = maxf(float(w_out.get("eyelash_wink_l", 0.0)), float(w_out.get("eyelash_wink_r", 0.0)))
	var w_sad: float = float(w_out.get("eyebrow_sad", 0.0)) * float(w_out.get("mouth_sad", 0.0))
	var eye_l: float = maxf(float(w_out.get("eyelash_close_l", 0.0)), float(w_out.get("eyelash_wink_l", 0.0)))
	var eye_r: float = maxf(float(w_out.get("eyelash_close_r", 0.0)), float(w_out.get("eyelash_wink_r", 0.0)))
	var bmode := "both"
	if eye_l > 0.12 and eye_r > 0.12: bmode = "none"
	elif eye_l > 0.12: bmode = "right_only"
	elif eye_r > 0.12: bmode = "left_only"
	var cidx: int = int(clip.get("cheek_index", -1))
	return {
		"weights": w_out,
		"blush": 0.58 if (cidx >= 0 or bool(clip.get("cheek_blush", false))) else clampf(w_smile * 0.26 + w_wink * 0.18, 0.0, 0.46),
		"gloomy": clampf(w_sad * 0.42, 0.0, 0.45) if w_sad > 0.25 else 0.0,
		"cheek": cidx,
		"blink_mode": bmode,
	}


func update(delta: float, cur_anim: String = "", anim_pos: float = 0.0) -> void:
	var dt: float = clampf(delta, 0.001, 0.05)

	if _reaction_timer > 0.0:
		_reaction_timer = maxf(0.0, _reaction_timer - dt)
		_reaction_strength = lerpf(_reaction_strength, 1.0, clampf(dt * 12.0, 0.0, 1.0))
	else:
		_reaction_strength = lerpf(_reaction_strength, 0.0, clampf(dt * 6.0, 0.0, 1.0))
		if _reaction_strength < 0.01:
			_reaction_preset_id = ""
			_reaction_cheek_idx = -1

	# 1. Base expression: either synced 30fps clip facial animation (when previewing a daily emote)
	#    or persistent agent-state expression preset (blended nicely with any active clip track!)
	var base_recipe: Dictionary
	if _follow_clip_face:
		var clip_r := _sample_clip_face(cur_anim, anim_pos)
		if not clip_r.is_empty():
			base_recipe = clip_r
		elif _clip_fallback_preset != "":
			base_recipe = _resolve_preset_recipe(_clip_fallback_preset, 0.92)
			if _clip_fallback_cheek >= 0:
				base_recipe["cheek"] = _clip_fallback_cheek
		else:
			base_recipe = _resolve_preset_recipe("smile", 0.42)
	else:
		base_recipe = _resolve_preset_recipe(_state_preset_id, _state_weight)
		if _state_cheek_idx >= 0:
			base_recipe["cheek"] = _state_cheek_idx

	var targets: Dictionary = (base_recipe["weights"] as Dictionary).duplicate()
	var blush_tgt: float = float(base_recipe["blush"])
	var gloomy_tgt: float = float(base_recipe["gloomy"])
	var cheek_tgt: int = int(base_recipe["cheek"])
	var blink_mode: String = String(base_recipe["blink_mode"])

	# 2. Conversational mouth cadence during "talking" state
	if _state_talk_mouth and not _follow_clip_face and _reaction_strength < 0.4:
		_talk_phase += dt
		var syl: float = maxf(0.0, sin(_talk_phase * 11.5) * 0.65 + sin(_talk_phase * 17.3 + 0.8) * 0.35)
		var env: float = 0.45 + 0.55 * (0.5 + 0.5 * sin(_talk_phase * 2.6))
		var open_v: float = clampf(syl * env * 0.58, 0.0, 0.62)
		var o_v: float = clampf(maxf(0.0, cos(_talk_phase * 7.4)) * env * 0.28, 0.0, 0.30)
		for k in _open_a_keys:
			targets[k] = maxf(float(targets.get(k, 0.0)), open_v)
		for k in _open_o_keys:
			targets[k] = maxf(float(targets.get(k, 0.0)), o_v)
		for k in _open_i_keys:
			targets[k] = maxf(float(targets.get(k, 0.0)), (1.0 - open_v) * 0.14 * env)

	# 3. Blend transient touch reaction cleanly on top of persistent state face
	if _reaction_strength > 0.01 and _reaction_preset_id != "":
		var r_rec := _resolve_preset_recipe(_reaction_preset_id, 1.0)
		var rw: Dictionary = r_rec["weights"] as Dictionary
		var s: float = _reaction_strength
		for k in _cur_weights.keys():
			var bv: float = float(targets.get(k, 0.0))
			var rv: float = float(rw.get(k, 0.0))
			targets[k] = lerpf(bv, rv, s)
		blush_tgt = lerpf(blush_tgt, maxf(float(r_rec["blush"]), 0.62 if _reaction_preset_id == "happy" or _reaction_preset_id == "shy" else 0.35), s)
		gloomy_tgt = lerpf(gloomy_tgt, float(r_rec["gloomy"]), s)
		var r_cheek: int = _reaction_cheek_idx if _reaction_cheek_idx >= 0 else int(r_rec["cheek"])
		if s > 0.35 and r_cheek >= 0:
			cheek_tgt = r_cheek
		if s > 0.45:
			blink_mode = String(r_rec["blink_mode"])

	# 4. Update face shader blush & gloomy tint smoothly
	var s_alpha: float = 1.0 - exp(-dt * 9.0)
	_blush_cur = lerpf(_blush_cur, blush_tgt, s_alpha)
	_gloomy_cur = lerpf(_gloomy_cur, gloomy_tgt, s_alpha)
	for fm in _face_mats:
		if fm != null:
			fm.set_shader_parameter("blush_strength", _blush_cur)
			fm.set_shader_parameter("gloomy_strength", _gloomy_cur)

	# 5. Update optional 3D curved face overlay mesh (/// blush, sweat drops, gloom lines)
	_update_face_overlay(dt, cheek_tgt)

	if _shape_map.is_empty():
		return

	# 6. Natural procedural eye-blinking layered cleanly on open eyes
	var blink_v: float = _step_blink(dt, blink_mode != "none")
	if blink_v > 0.001:
		if blink_mode == "both" or blink_mode == "left_only":
			for k in _blink_l_keys:
				targets[k] = maxf(float(targets.get(k, 0.0)), blink_v)
		if blink_mode == "both" or blink_mode == "right_only":
			for k in _blink_r_keys:
				targets[k] = maxf(float(targets.get(k, 0.0)), blink_v)

	# 7. Smoothly push weights to all bound MeshInstance3D nodes
	var blend_r: float = 1.0 - exp(-dt * 15.0)
	for k_v in _cur_weights.keys():
		var k: String = String(k_v)
		var tgt: float = float(targets.get(k, 0.0))
		var cur: float = lerpf(float(_cur_weights[k]), tgt, blend_r)
		if cur < 0.001 and tgt == 0.0:
			cur = 0.0
		if absf(cur - float(_cur_weights[k])) > 0.0004 or absf(cur - tgt) > 0.0004:
			_cur_weights[k] = cur
			var bindings: Array = _shape_map[k]
			for b in bindings:
				var mi: MeshInstance3D = b["mi"]
				if is_instance_valid(mi):
					mi.set_blend_shape_value(int(b["idx"]), cur)


func _step_blink(dt: float, allow_blink: bool) -> float:
	if not allow_blink:
		_blink_phase = -1.0
		_double_blink_pending = false
		return 0.0
	var total: float = _blink_close + _blink_hold + _blink_open
	if _blink_phase >= 0.0:
		_blink_phase += dt
		if _blink_phase >= total:
			_blink_phase = -1.0
			if _double_blink_pending:
				_double_blink_pending = false
				_blink_cooldown = 0.14
			else:
				_blink_cooldown = _rng.randf_range(_blink_min, _blink_max)
			return 0.0
		if _blink_phase < _blink_close:
			var u: float = _blink_phase / maxf(_blink_close, 0.01)
			return u * u
		elif _blink_phase < _blink_close + _blink_hold:
			return 1.0
		else:
			var u: float = (_blink_phase - _blink_close - _blink_hold) / maxf(_blink_open, 0.01)
			return 1.0 - (1.0 - pow(1.0 - clampf(u, 0.0, 1.0), 2.0))
	else:
		_blink_cooldown -= dt
		if _blink_cooldown <= 0.0:
			_blink_phase = 0.0
			_double_blink_pending = (_rng.randf() < _double_blink_chance)
		return 0.0


func _update_face_overlay(dt: float, desired_idx: int) -> void:
	if _overlay_mi == null or not is_instance_valid(_overlay_mi) or _overlay_mat == null:
		return
	var target_alpha: float = 0.0
	if desired_idx >= 0 and _overlay_overlays.has(desired_idx):
		target_alpha = 1.0
		if desired_idx != _active_overlay_idx:
			var tex := _get_overlay_tex(desired_idx)
			if tex != null:
				var ov: Dictionary = _overlay_overlays[desired_idx] as Dictionary
				_overlay_mat.set_shader_parameter("overlay_tex", tex)
				_overlay_mat.set_shader_parameter("uv_st", ov["st"] as Vector4)
				_active_overlay_idx = desired_idx
			else:
				target_alpha = 0.0

	var c_a: float = 1.0 - exp(-dt * 12.0)
	_cur_overlay_alpha = lerpf(_cur_overlay_alpha, target_alpha, c_a)
	if _cur_overlay_alpha <= 0.01 and target_alpha <= 0.0:
		_cur_overlay_alpha = 0.0
		_overlay_mi.visible = false
		_overlay_mat.set_shader_parameter("overlay_alpha", 0.0)
	else:
		_overlay_mi.visible = true
		_overlay_mat.set_shader_parameter("overlay_alpha", clampf(_cur_overlay_alpha, 0.0, 1.0))
