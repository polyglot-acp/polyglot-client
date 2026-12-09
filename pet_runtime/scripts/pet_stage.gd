extends Node3D

const PetConfig = preload("res://scripts/pet_config.gd")
const PetLoader = preload("res://scripts/pet_loader.gd")
const PetWindowController = preload("res://scripts/pet_window_controller.gd")
const PetInteractionController = preload("res://scripts/pet_interaction.gd")
const PetExpressionDriver = preload("res://scripts/pet_expression_driver.gd")
const PetBubbleOverlay = preload("res://scripts/pet_bubble_overlay.gd")
const PetIpcBridge = preload("res://scripts/pet_ipc_bridge.gd")
const PetSampleFox = preload("res://scripts/pet_sample_fox.gd")

## Main orchestrator for the Polyglot 3D Desktop Pet Runtime.
## Combines:
##   - Wallpaper-proof portrait studio rig (zero GI/OmniLight bloat)
##   - Portrait 30 deg camera framing (Full-Body <-> Upper-Body toggle + gentle wheel zoom)
##   - Generic .glb / .zip pet pack loader + built-in Sample Fox fallback
##   - Daily state machine (enter -> loop daily poses, persistent facial expressions + 3D decals,
##     and floating animated emoji/status bubbles)
##   - Live body/cloth interaction controller + window controller + localhost IPC bridge

const AGENT_STATES: PackedStringArray = [
	"idle", "thinking", "talking", "working", "needs_permission", "done", "error", "sleep"
]

var _cfg: PetConfig
var _pet: PetLoader.LoadedPet
var _loader: PetLoader
var _win_ctrl: PetWindowController
var _interact: PetInteractionController
var _expr: PetExpressionDriver
var _bubbles: PetBubbleOverlay
var _ipc: PetIpcBridge

var _camera: Camera3D
var _world_env: WorldEnvironment
var _env: Environment
var _key_light: DirectionalLight3D
var _rim_light: DirectionalLight3D
var _pet_anchor: Node3D
var _context_menu: PopupMenu
var _daily_submenu: PopupMenu
var _anim_submenu: PopupMenu
var _state_submenu: PopupMenu
var _daily_emote_ids: Array[String] = []

var _cam_dist: float = 2.6
var _cam_target_y: float = 0.78
var _cam_yaw: float = 0.0
var _zoom_mul: float = 1.0
var _breeze_t: float = 0.0
var _drag_vel_world: Vector3 = Vector3.ZERO
var _agent_state: String = "idle"
var _idle_anim: String = ""

# Daily state animation sequencer (enter -> loop, plus gentle ambient idle variety)
var _pending_loop_anim: String = ""
var _ambient_timer: float = 18.0
var _playing_ambient: bool = false
var _rng := RandomNumberGenerator.new()


func _ready() -> void:
	_rng.randomize()
	_cfg = PetConfig.from_cmdline()
	_build_stage()
	_setup_subsystems()
	_load_configured_pet()
	_build_context_menu()


func _build_stage() -> void:
	# Wallpaper-proof transparent environment (zero SDFGI / SSIL / SSAO / VolFog overhead!)
	_env = Environment.new()
	_env.background_mode = Environment.BG_COLOR
	_env.background_color = Color(0.0, 0.0, 0.0, 0.0)
	_env.ambient_light_source = Environment.AMBIENT_SOURCE_COLOR
	_env.ambient_light_color = Color(0.84, 0.87, 0.96)
	_env.ambient_light_energy = 0.72
	_env.tonemap_mode = Environment.TONE_MAPPER_LINEAR
	_env.glow_enabled = _cfg.glow_enabled
	_env.glow_intensity = 0.35
	_env.glow_bloom = 0.12

	_world_env = WorldEnvironment.new()
	_world_env.name = "PetEnvironment"
	_world_env.environment = _env
	add_child(_world_env)

	# Single calibrated portrait key light (paired with ambient_light_disabled + shader Fresnel rim):
	# prevents double-exposed pale skin while keeping silhouettes crisp on dark & white wallpapers.
	_key_light = DirectionalLight3D.new()
	_key_light.name = "PortraitKeyLight"
	_key_light.light_color = Color(1.0, 0.98, 0.96)
	_key_light.light_energy = 1.0
	_key_light.rotation_degrees = Vector3(-26.0, 22.0, 0.0)
	_key_light.shadow_enabled = _cfg.shadows_enabled
	add_child(_key_light)

	_rim_light = DirectionalLight3D.new()
	_rim_light.name = "PortraitRimLight"
	_rim_light.light_color = Color(0.82, 0.90, 1.0)
	_rim_light.light_energy = 0.0
	_rim_light.visible = false
	add_child(_rim_light)

	_pet_anchor = Node3D.new()
	_pet_anchor.name = "PetAnchor"
	add_child(_pet_anchor)

	_camera = Camera3D.new()
	_camera.name = "PetCamera"
	_camera.fov = _cfg.fov_deg
	_camera.near = 0.05
	_camera.far = 30.0
	_camera.current = true
	add_child(_camera)


func _setup_subsystems() -> void:
	_loader = PetLoader.new()
	_expr = PetExpressionDriver.new()

	_bubbles = PetBubbleOverlay.new()
	_bubbles.name = "PetBubbleOverlay"
	add_child(_bubbles)

	_win_ctrl = PetWindowController.new()
	_win_ctrl.name = "PetWindowController"
	add_child(_win_ctrl)
	_win_ctrl.setup(_cfg, get_window(), _camera)
	_win_ctrl.drag_velocity_changed.connect(_on_drag_velocity_changed)
	_win_ctrl.idle_state_changed.connect(_on_idle_state_changed)

	_interact = PetInteractionController.new()
	_interact.name = "PetInteractionController"
	add_child(_interact)
	_interact.drag_window_requested.connect(_win_ctrl.begin_drag)
	_interact.drag_window_ended.connect(_win_ctrl.end_drag)
	_interact.zone_reacted.connect(_on_zone_reacted)

	_ipc = PetIpcBridge.new()
	_ipc.name = "PetIpcBridge"
	add_child(_ipc)
	_ipc.agent_state_received.connect(_on_agent_state)
	_ipc.config_patch_received.connect(_on_config_patch)
	if _cfg.ipc_port > 0:
		_ipc.start_listening(_cfg.ipc_port)


func _load_configured_pet() -> void:
	if _pet != null and _pet.root != null and is_instance_valid(_pet.root):
		_pet.root.queue_free()
	_pet = _loader.load_pet(_cfg)
	_pet_anchor.add_child(_pet.root)

	if _pet.anim_player != null:
		if not _pet.anim_player.animation_finished.is_connected(_on_animation_finished):
			_pet.anim_player.animation_finished.connect(_on_animation_finished)

	_win_ctrl.set_target(_pet.root, _pet.skeleton)
	_expr.setup(_pet.root, _pet.face_materials, _pet.skeleton, _pet.expressions_path, _pet.pack_dir)
	_interact.setup(_cfg, _camera, _pet, _expr)
	_bubbles.setup(_camera, _pet.root, _pet.skeleton, _pet.bounds, _pet.pack_dir, _pet.manifest)

	_idle_anim = _pick_default_idle(_pet.anim_names, _pet.manifest)
	_update_camera_framing(true)

	if _cfg.initial_anim != "" and _pet.anim_player != null and _pet.anim_player.has_animation(_cfg.initial_anim):
		_play_animation(_cfg.initial_anim, true)
		_expr.set_follow_clip_face(true)
	else:
		_on_agent_state("idle", "startup")

	print("[PolyglotPet] Loaded '%s' | preset=%s | anims=%d | shapes=%d | presets=%d | physics=%s" % [
		_pet.display_name, _cfg.preset_name(), _pet.anim_names.size(),
		_expr.get_shape_count(), _expr.get_preset_count(),
		"enabled" if _pet.physics_sim != null else "none"
	])


func _pick_default_idle(names: PackedStringArray, manifest: Dictionary) -> String:
	if names.is_empty():
		return ""
	var man_idle: String = String(manifest.get("default_idle", ""))
	if man_idle != "" and _pet.anim_player != null and _pet.anim_player.has_animation(man_idle):
		return man_idle
	# Prefer relaxed daily / story standing idles over combat stances!
	for pref in ["story_idle", "story_stand01_loop", "Idle_AcrylicStand01", "Daily_Idle", "Base_Idle", "Idle", "idle", "Stand", "stand", "Wait", "Breath"]:
		for n in names:
			if n == pref:
				return n
	for pref in ["story_idle", "daily", "idle", "stand", "wait", "breath"]:
		for n in names:
			if n.to_lower().contains(pref):
				return n
	return names[0]


func _resolve_state_config(state_name: String) -> Dictionary:
	var low := state_name.to_lower()
	if _pet != null and _pet.manifest.has("states"):
		var st_map: Variant = _pet.manifest["states"]
		if st_map is Dictionary and (st_map as Dictionary).has(low):
			var d_v: Variant = (st_map as Dictionary)[low]
			if d_v is Dictionary:
				return (d_v as Dictionary).duplicate(true)

	# Generic auto-matching fallback for any glTF/VRM model without a pet.json state map
	var default_bubble := ""
	var clip_hints: Array[String] = []
	match low:
		"idle":
			default_bubble = ""
			clip_hints = [_idle_anim, "story_idle", "idle"]
		"thinking":
			default_bubble = "question"
			clip_hints = ["story_think_02_loop", "story_think_01_loop", "think", "scratchhead"]
		"talking":
			default_bubble = "talking"
			clip_hints = ["story_palmsout_loop", "story_talk_stand_3", "talk", "palmsout"]
		"working":
			default_bubble = "working"
			clip_hints = ["story_clasphands_loop", "story_expect_01_loop", "work", "craft", "spell"]
		"needs_permission":
			default_bubble = "alert"
			clip_hints = ["story_notice_01_loop", "story_wave_loop", "wave01", "notice", "surprised"]
		"done":
			default_bubble = "done"
			clip_hints = ["story_handclap_01_loop", "story_cheer_01_loop", "story_happy_01_loop", "cheer", "clap", "happy", "laugh"]
		"error":
			default_bubble = "error"
			clip_hints = ["story_awkward_01_loop", "story_flusterd_loop", "story_sad_loop", "awkward", "sad", "weep"]
		"sleep":
			default_bubble = "sleep"
			clip_hints = ["story_sleep_loop", "sleep", "rest"]

	var chosen_clip := _idle_anim
	if _pet != null:
		for h in clip_hints:
			if h == "":
				continue
			if _pet.anim_player != null and _pet.anim_player.has_animation(h):
				chosen_clip = h
				break
			var matched := _find_anim_containing(h)
			if matched != "":
				chosen_clip = matched
				break

	return {
		"loop": chosen_clip,
		"bubble": default_bubble,
		"talk_mouth": (low == "talking"),
	}


func _find_anim_containing(substr: String) -> String:
	if _pet == null:
		return ""
	var low := substr.to_lower()
	for n in _pet.anim_names:
		if n.to_lower().contains(low):
			return n
	return ""


func _play_animation(anim_name: String, loop_mode: bool = true, blend_sec: float = 0.24) -> bool:
	if _pet == null or _pet.anim_player == null or anim_name == "" or not _pet.anim_player.has_animation(anim_name):
		return false
	var anim: Animation = _pet.anim_player.get_animation(anim_name)
	if anim != null:
		anim.loop_mode = Animation.LOOP_LINEAR if loop_mode else Animation.LOOP_NONE
	_pet.anim_player.play(anim_name, blend_sec)
	_win_ctrl.notify_activity()
	return true


func _on_animation_finished(_anim_name: StringName) -> void:
	if _pending_loop_anim != "":
		var nxt := _pending_loop_anim
		_pending_loop_anim = ""
		_play_animation(nxt, true, 0.18)
	elif _playing_ambient:
		_playing_ambient = false
		_expr.set_follow_clip_face(false)
		if _agent_state == "idle":
			_play_animation(_idle_anim, true, 0.30)


func _update_camera_framing(snap: bool = false) -> void:
	if _pet == null or _camera == null:
		return
	var h: float = maxf(_pet.bounds.size.y, 0.6)
	var min_y: float = _pet.bounds.position.y
	var fov_rad: float = deg_to_rad(_cfg.fov_deg)
	var tan_half: float = tan(fov_rad * 0.5)

	var tgt_y: float
	var dist: float
	if _cfg.upper_body_mode:
		tgt_y = min_y + h * 0.78
		dist = (h * 0.30) / maxf(tan_half, 0.1)
	else:
		tgt_y = min_y + h * 0.51
		dist = (h * 0.56) / maxf(tan_half, 0.1)
	dist *= _zoom_mul

	if snap:
		_cam_target_y = tgt_y
		_cam_dist = dist
	else:
		_cam_target_y = lerpf(_cam_target_y, tgt_y, 0.18)
		_cam_dist = lerpf(_cam_dist, dist, 0.18)

	var cam_pos := Vector3(sin(_cam_yaw) * _cam_dist, _cam_target_y + 0.04, cos(_cam_yaw) * _cam_dist)
	_camera.global_position = cam_pos
	_camera.look_at(Vector3(0.0, _cam_target_y, 0.0), Vector3.UP)


func _build_context_menu() -> void:
	_context_menu = PopupMenu.new()
	_context_menu.name = "PetContextMenu"
	add_child(_context_menu)
	_context_menu.id_pressed.connect(_on_menu_id)
	_context_menu.popup_hide.connect(func() -> void: _win_ctrl.set_menu_open(false))

	_daily_submenu = PopupMenu.new()
	_daily_submenu.name = "DailyEmoteSubmenu"
	_daily_submenu.id_pressed.connect(_on_daily_menu_id)
	_context_menu.add_child(_daily_submenu)

	_anim_submenu = PopupMenu.new()
	_anim_submenu.name = "AnimSubmenu"
	_anim_submenu.id_pressed.connect(_on_anim_menu_id)
	_context_menu.add_child(_anim_submenu)

	_state_submenu = PopupMenu.new()
	_state_submenu.name = "StateSubmenu"
	_state_submenu.id_pressed.connect(_on_state_menu_id)
	_context_menu.add_child(_state_submenu)

	_rebuild_menu_items()


func _rebuild_menu_items() -> void:
	if _context_menu == null:
		return
	_context_menu.clear()
	_context_menu.add_item("Framing: %s  [F]" % ("Upper Body" if _cfg.upper_body_mode else "Full Body"), 10)
	_context_menu.add_separator()

	# Agent States submenu (with radio checkmark on current state!)
	_state_submenu.clear()
	for si in range(AGENT_STATES.size()):
		var st_name: String = AGENT_STATES[si]
		_state_submenu.add_radio_check_item(st_name, si)
		_state_submenu.set_item_checked(si, _agent_state == st_name)
	_context_menu.add_submenu_node_item("Agent State: %s  [Tab]" % _agent_state, _state_submenu)

	# Curated non-combat Daily Emotes submenu
	_daily_emote_ids.clear()
	_daily_submenu.clear()
	if _pet != null:
		var man_emotes: Variant = _pet.manifest.get("daily_emotes", [])
		if man_emotes is Array and not (man_emotes as Array).is_empty():
			for item in (man_emotes as Array):
				if item is Dictionary:
					var eid := String((item as Dictionary).get("id", ""))
					var lbl := String((item as Dictionary).get("label", eid))
					if eid != "" and _pet.anim_player != null and _pet.anim_player.has_animation(eid):
						var idx := _daily_emote_ids.size()
						_daily_emote_ids.append(eid)
						_daily_submenu.add_item(lbl, idx)
		else:
			for n in _pet.anim_names:
				var low := n.to_lower()
				if low.begins_with("story_") or low.contains("wave") or low.contains("laugh") or low.contains("love") or low.contains("praise") or low.contains("bow") or low.contains("idle"):
					if not low.ends_with("_start") and not low.ends_with("_end"):
						var idx := _daily_emote_ids.size()
						_daily_emote_ids.append(n)
						_daily_submenu.add_item(n, idx)
						if _daily_emote_ids.size() >= 24:
							break
	if not _daily_emote_ids.is_empty():
		_context_menu.add_submenu_node_item("Daily Emotes", _daily_submenu)

	if _pet != null and not _pet.anim_names.is_empty():
		_anim_submenu.clear()
		var lim: int = mini(_pet.anim_names.size(), 32)
		for i in range(lim):
			_anim_submenu.add_item(_pet.anim_names[i], i)
		_context_menu.add_submenu_node_item("All Animations", _anim_submenu)

	_context_menu.add_separator()
	_context_menu.add_radio_check_item("Preset: Eco (30 FPS)", 20)
	_context_menu.add_radio_check_item("Preset: Balanced (60 FPS)", 21)
	_context_menu.add_radio_check_item("Preset: High (1.25x Scale)", 22)
	_context_menu.set_item_checked(_context_menu.get_item_index(20), _cfg.preset == PetConfig.Preset.ECO)
	_context_menu.set_item_checked(_context_menu.get_item_index(21), _cfg.preset == PetConfig.Preset.BALANCED)
	_context_menu.set_item_checked(_context_menu.get_item_index(22), _cfg.preset == PetConfig.Preset.HIGH)
	_context_menu.add_separator()
	_context_menu.add_check_item("Always on Top", 30)
	_context_menu.set_item_checked(_context_menu.get_item_index(30), _cfg.always_on_top)
	_context_menu.add_check_item("Interactive Touch & Cloth", 31)
	_context_menu.set_item_checked(_context_menu.get_item_index(31), _cfg.interaction_level == PetConfig.InteractionLevel.FULL)
	_context_menu.add_check_item("Secondary Physics", 32)
	_context_menu.set_item_checked(_context_menu.get_item_index(32), _cfg.physics_level != PetConfig.PhysicsLevel.OFF)
	_context_menu.add_check_item("Status Emoji Bubbles", 33)
	_context_menu.set_item_checked(_context_menu.get_item_index(33), _bubbles != null and _bubbles.is_enabled())
	_context_menu.add_separator()
	_context_menu.add_item("Reset Position & Zoom  [R]", 40)
	_context_menu.add_item("Quit Pet Runtime  [Esc]", 99)


func _on_menu_id(id: int) -> void:
	match id:
		10:
			_cfg.upper_body_mode = not _cfg.upper_body_mode
		20:
			_apply_runtime_preset(PetConfig.Preset.ECO)
		21:
			_apply_runtime_preset(PetConfig.Preset.BALANCED)
		22:
			_apply_runtime_preset(PetConfig.Preset.HIGH)
		30:
			_cfg.always_on_top = not _cfg.always_on_top
			get_window().always_on_top = _cfg.always_on_top
		31:
			_cfg.interaction_level = PetConfig.InteractionLevel.LOOK_AT_ONLY if _cfg.interaction_level == PetConfig.InteractionLevel.FULL else PetConfig.InteractionLevel.FULL
		32:
			_cfg.physics_level = PetConfig.PhysicsLevel.OFF if _cfg.physics_level != PetConfig.PhysicsLevel.OFF else PetConfig.PhysicsLevel.FULL
			_sync_physics_settings()
		33:
			if _bubbles != null:
				_bubbles.set_enabled(not _bubbles.is_enabled())
		40:
			_zoom_mul = 1.0
			_cam_yaw = 0.0
			_win_ctrl.apply_window_settings()
		99:
			get_tree().quit()
	_rebuild_menu_items()
	_win_ctrl.notify_activity()


func _on_daily_menu_id(idx: int) -> void:
	if idx >= 0 and idx < _daily_emote_ids.size():
		var clip := _daily_emote_ids[idx]
		_pending_loop_anim = ""
		_playing_ambient = false
		_play_animation(clip, true, 0.22)
		_expr.set_follow_clip_face(true)


func _on_anim_menu_id(idx: int) -> void:
	if _pet != null and idx >= 0 and idx < _pet.anim_names.size():
		_pending_loop_anim = ""
		_playing_ambient = false
		_play_animation(_pet.anim_names[idx], true, 0.22)
		_expr.set_follow_clip_face(true)


func _on_state_menu_id(idx: int) -> void:
	if idx >= 0 and idx < AGENT_STATES.size():
		_on_agent_state(AGENT_STATES[idx], "manual_preview")


func _apply_runtime_preset(p: int) -> void:
	_cfg.apply_preset(p)
	_key_light.shadow_enabled = _cfg.shadows_enabled
	_env.glow_enabled = _cfg.glow_enabled
	_win_ctrl.notify_activity()
	_win_ctrl.apply_performance_settings()
	_sync_physics_settings()


func _on_idle_state_changed(_is_idle: bool) -> void:
	_sync_physics_settings()


func _sync_physics_settings() -> void:
	if _pet != null and _pet.physics_sim != null:
		var eff_level: int = _cfg.physics_level
		if eff_level == PetConfig.PhysicsLevel.FULL and _win_ctrl != null and _win_ctrl.is_idle_throttled():
			eff_level = PetConfig.PhysicsLevel.LITE
		_pet.physics_sim.quality_level = eff_level
		_pet.physics_sim.simulation_enabled = (_cfg.physics_level != PetConfig.PhysicsLevel.OFF)


func _on_drag_velocity_changed(vel_world: Vector3) -> void:
	_drag_vel_world = vel_world
	if _pet != null and _pet.is_sample_fox and _pet.root is PetSampleFox:
		(_pet.root as PetSampleFox).set_drag_velocity(vel_world)


func _on_zone_reacted(_zone_id: String, _reaction_name: String, bubble_id: String, duration_sec: float) -> void:
	_win_ctrl.notify_activity()
	if _bubbles != null and bubble_id != "":
		_bubbles.show_transient_bubble(bubble_id, duration_sec)


func _on_agent_state(state_name: String, _detail: String) -> void:
	var low := state_name.to_lower()
	_agent_state = low
	_playing_ambient = false
	_pending_loop_anim = ""
	_ambient_timer = _rng.randf_range(16.0, 26.0)
	_win_ctrl.notify_activity()

	var st_cfg: Dictionary = _resolve_state_config(low)
	var enter_clip: String = String(st_cfg.get("enter", ""))
	var loop_clip: String = String(st_cfg.get("loop", ""))
	var bubble_id: String = String(st_cfg.get("bubble", ""))

	# Sequence enter (once) -> loop (seamless loop) for natural daily body motion!
	if enter_clip != "" and _pet != null and _pet.anim_player != null and _pet.anim_player.has_animation(enter_clip):
		_pending_loop_anim = loop_clip if loop_clip != "" else _idle_anim
		_play_animation(enter_clip, false, 0.22)
	elif loop_clip != "" and _pet != null and _pet.anim_player != null and _pet.anim_player.has_animation(loop_clip):
		_play_animation(loop_clip, true, 0.24)
	elif _idle_anim != "":
		_play_animation(_idle_anim, true, 0.24)

	_expr.set_agent_state(low, st_cfg)
	_interact.set_agent_state(low, st_cfg)
	if _bubbles != null:
		_bubbles.set_state_bubble(bubble_id)
	if _pet != null and _pet.is_sample_fox and _pet.root is PetSampleFox:
		(_pet.root as PetSampleFox).set_agent_state(low)
	_rebuild_menu_items()


func _on_config_patch(patch: Dictionary) -> void:
	if patch.has("preset"):
		match String(patch["preset"]).to_lower():
			"eco": _apply_runtime_preset(PetConfig.Preset.ECO)
			"high": _apply_runtime_preset(PetConfig.Preset.HIGH)
			_: _apply_runtime_preset(PetConfig.Preset.BALANCED)
	if patch.has("physics"):
		match String(patch["physics"]).to_lower():
			"off": _cfg.physics_level = PetConfig.PhysicsLevel.OFF
			"lite": _cfg.physics_level = PetConfig.PhysicsLevel.LITE
			_: _cfg.physics_level = PetConfig.PhysicsLevel.FULL
		_sync_physics_settings()
	if patch.has("interaction"):
		match String(patch["interaction"]).to_lower():
			"off": _cfg.interaction_level = PetConfig.InteractionLevel.OFF
			"look", "look_at": _cfg.interaction_level = PetConfig.InteractionLevel.LOOK_AT_ONLY
			_: _cfg.interaction_level = PetConfig.InteractionLevel.FULL
	if patch.has("upper_body"):
		_cfg.upper_body_mode = bool(patch["upper_body"])
	if patch.has("bubbles") and _bubbles != null:
		_bubbles.set_enabled(bool(patch["bubbles"]))
	_rebuild_menu_items()


func _unhandled_input(event: InputEvent) -> void:
	if event is InputEventMouseButton:
		var mb := event as InputEventMouseButton
		var is_ctx_click: bool = mb.button_index == MOUSE_BUTTON_RIGHT or (
			OS.get_name() == "macOS" and mb.button_index == MOUSE_BUTTON_LEFT and mb.ctrl_pressed
		)
		if is_ctx_click and mb.pressed:
			_rebuild_menu_items()
			_win_ctrl.set_menu_open(true)
			var scr_p: Vector2i = DisplayServer.mouse_get_position()
			_context_menu.position = scr_p
			_context_menu.popup()
			return
		elif mb.button_index == MOUSE_BUTTON_WHEEL_UP and mb.pressed:
			_zoom_mul = clampf(_zoom_mul * 0.92, 0.55, 1.75)
			_win_ctrl.notify_activity()
			return
		elif mb.button_index == MOUSE_BUTTON_WHEEL_DOWN and mb.pressed:
			_zoom_mul = clampf(_zoom_mul * 1.08, 0.55, 1.75)
			_win_ctrl.notify_activity()
			return

	if event is InputEventMagnifyGesture:
		var mg := event as InputEventMagnifyGesture
		if mg.factor > 0.05:
			_zoom_mul = clampf(_zoom_mul / mg.factor, 0.55, 1.75)
			_win_ctrl.notify_activity()
			return

	if event is InputEventKey and (event as InputEventKey).pressed and not (event as InputEventKey).echo:
		var kc: int = (event as InputEventKey).keycode
		match kc:
			KEY_TAB:
				var cur_i: int = AGENT_STATES.find(_agent_state)
				var nxt_i: int = (cur_i + 1) % AGENT_STATES.size()
				_on_agent_state(AGENT_STATES[nxt_i], "keyboard_cycle")
				return
			KEY_F:
				_cfg.upper_body_mode = not _cfg.upper_body_mode
				_rebuild_menu_items()
				return
			KEY_R:
				_zoom_mul = 1.0
				_cam_yaw = 0.0
				_win_ctrl.apply_window_settings()
				return
			KEY_1:
				_apply_runtime_preset(PetConfig.Preset.ECO); _rebuild_menu_items(); return
			KEY_2:
				_apply_runtime_preset(PetConfig.Preset.BALANCED); _rebuild_menu_items(); return
			KEY_3:
				_apply_runtime_preset(PetConfig.Preset.HIGH); _rebuild_menu_items(); return
			KEY_ESCAPE:
				get_tree().quit()
				return

	if _interact != null and _interact.handle_input(event):
		_win_ctrl.notify_activity()


func _process(delta: float) -> void:
	_breeze_t += delta
	_update_camera_framing(false)

	var cur_anim_name := ""
	var cur_anim_pos := 0.0
	if _pet != null and _pet.anim_player != null:
		cur_anim_name = String(_pet.anim_player.current_animation)
		if cur_anim_name != "":
			cur_anim_pos = _pet.anim_player.current_animation_position
	_expr.update(delta, cur_anim_name, cur_anim_pos)

	# Gentle ambient daily idle motion (e.g. occasional stretch when resting in idle)
	if not _cfg.capture_mode and _agent_state == "idle" and not _playing_ambient and _pet != null and _pet.anim_player != null:
		var amb_list: Variant = _pet.manifest.get("ambient_idles", [])
		if amb_list is Array and not (amb_list as Array).is_empty():
			_ambient_timer -= delta
			if _ambient_timer <= 0.0:
				_ambient_timer = _rng.randf_range(20.0, 34.0)
				var pick: String = String((amb_list as Array)[_rng.randi() % (amb_list as Array).size()])
				if _pet.anim_player.has_animation(pick):
					_playing_ambient = true
					_play_animation(pick, false, 0.30)
					_expr.set_follow_clip_face(true)

	# Feed subtle ambient breeze + window drag inertia into cloth/hair/tail physics
	if _pet != null and _pet.physics_sim != null:
		var gentle_breeze := Vector3(
			sin(_breeze_t * 1.3) * 0.22,
			0.04 * cos(_breeze_t * 2.1),
			-0.18 + cos(_breeze_t * 0.9) * 0.14
		)
		_pet.physics_sim.external_wind = gentle_breeze - _drag_vel_world * 1.65
