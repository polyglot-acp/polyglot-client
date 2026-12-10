extends Node

const PetConfig = preload("res://scripts/pet_config.gd")

## Manages the floating desktop pet window:
## - HiDPI-aware borderless, always-on-top, per-pixel transparent placement
## - ZERO-CROP, ZERO-FLICKER click-through via dynamic WINDOW_FLAG_MOUSE_PASSTHROUGH
##   (never calls Win32 SetWindowRgn, so moving cloak/hair/tail edges are NEVER sliced off
##   and dragging never flashes black!)
## - Smooth window drag-to-carry with damped world-space inertia velocity
## - Adaptive idle FPS throttling & minimized sleep

signal activity_detected
signal idle_state_changed(is_idle: bool)
signal drag_velocity_changed(vel_world: Vector3)
signal window_moved(logical_rect: Array)
signal passthrough_changed(enabled: bool)
signal window_style_applied

var _cfg: PetConfig
var _window: Window
var _camera: Camera3D
var _target_root: Node3D
var _target_skel: Skeleton3D

var _dpi_scale: float = 1.0
var _dragging: bool = false
var _drag_offset: Vector2i = Vector2i.ZERO
var _drag_start_pos: Vector2i = Vector2i.ZERO
var _prev_win_pos: Vector2i = Vector2i.ZERO
var _smooth_drag_vel: Vector3 = Vector3.ZERO

var _last_activity_msec: int = 0
var _is_idle_throttled: bool = false
var _menu_open: bool = false
var _passthrough_active: bool = false
var _hover_grace_sec: float = 0.0
var _last_cursor_screen: Vector2i = Vector2i.ZERO
var _extra_hit_rect_provider: Callable = Callable()


func setup(cfg: PetConfig, window: Window, camera: Camera3D) -> void:
	_cfg = cfg
	_window = window
	_camera = camera
	_last_activity_msec = Time.get_ticks_msec()
	_last_cursor_screen = DisplayServer.mouse_get_position()
	apply_window_settings()


func set_target(model_root: Node3D, skel: Skeleton3D) -> void:
	_target_root = model_root
	_target_skel = skel


func set_extra_hit_rect_provider(provider: Callable) -> void:
	_extra_hit_rect_provider = provider


func get_logical_window_rect() -> Array:
	var pos: Vector2i = DisplayServer.window_get_position()
	var sz: Vector2i = DisplayServer.window_get_size()
	var inv: float = (1.0 / maxf(_dpi_scale, 1.0)) if OS.get_name() == "macOS" else 1.0
	return [
		int(round(float(pos.x) * inv)),
		int(round(float(pos.y) * inv)),
		int(round(float(sz.x) * inv)),
		int(round(float(sz.y) * inv)),
	]


func set_menu_open(open: bool) -> void:
	_menu_open = open
	if open:
		_set_passthrough(false)


func get_dpi_scale() -> float:
	return _dpi_scale


func is_idle_throttled() -> bool:
	return _is_idle_throttled


func is_passthrough_active() -> bool:
	return _passthrough_active


func reset_position_to_default() -> void:
	if _cfg != null:
		_cfg.has_initial_pos = false
	apply_window_settings(true)


func apply_window_settings(reset_to_default: bool = false) -> void:
	if _window == null or _cfg == null:
		return
	var screen_idx: int = DisplayServer.window_get_current_screen()
	if OS.get_name() == "macOS":
		# On macOS, DisplayServer window_set_size / mouse_get_position / screen_get_usable_rect
		# operate in screen_get_max_scale() backing pixels (2.0 on Retina). Using dpi / 96.0
		# oversizes 254-PPI MacBook Pro displays by ~25%.
		_dpi_scale = clampf(DisplayServer.screen_get_max_scale(), 1.0, 3.0)
	else:
		var dpi: int = DisplayServer.screen_get_dpi(screen_idx)
		var os_scale: float = DisplayServer.screen_get_scale(screen_idx)
		_dpi_scale = clampf(maxf(os_scale, float(dpi) / 96.0), 1.0, 2.5) if dpi > 0 else maxf(os_scale, 1.0)

	# Set borderless BEFORE enabling per-pixel transparency so macOS DisplayServer clears
	# NSWindow shadow & background color cleanly during set_window_per_pixel_transparency_enabled.
	_window.borderless = _cfg.frameless
	_window.transparent_bg = true
	_window.transparent = true
	DisplayServer.window_set_flag(DisplayServer.WINDOW_FLAG_TRANSPARENT, true)
	_window.always_on_top = _cfg.always_on_top
	_apply_aa_and_filtering()

	# Clear any stale Win32 SetWindowRgn region once; we strictly use WINDOW_FLAG_MOUSE_PASSTHROUGH
	DisplayServer.window_set_mouse_passthrough(PackedVector2Array())

	if not _cfg.capture_mode:
		# Render at native HiDPI physical pixel size scaled cleanly by user scale_factor
		var phys_size: Vector2i = _compute_physical_size()
		DisplayServer.window_set_size(phys_size)
		var pos: Vector2i
		if not reset_to_default and _cfg.has_initial_pos:
			var pos_scale: float = _dpi_scale if OS.get_name() == "macOS" else 1.0
			var desired := Vector2i(
				int(round(float(_cfg.initial_pos.x) * pos_scale)),
				int(round(float(_cfg.initial_pos.y) * pos_scale))
			)
			pos = _clamp_position_to_screens(desired, phys_size, screen_idx)
		else:
			var usable: Rect2i = DisplayServer.screen_get_usable_rect(screen_idx)
			var margin_x: int = int(round(4.0 * _dpi_scale))
			var margin_y: int = 0
			pos = Vector2i(
				maxi(usable.position.x, usable.position.x + usable.size.x - phys_size.x - margin_x),
				maxi(usable.position.y, usable.position.y + usable.size.y - phys_size.y - margin_y)
			)
		DisplayServer.window_set_position(pos)
		_prev_win_pos = pos
	else:
		_prev_win_pos = DisplayServer.window_get_position()

	Engine.max_fps = _cfg.active_fps
	var was_idle: bool = _is_idle_throttled
	_is_idle_throttled = false
	if was_idle:
		idle_state_changed.emit(false)
	_set_passthrough(false)
	window_style_applied.emit()


func _compute_physical_size() -> Vector2i:
	var scale_mul: float = clampf(_cfg.scale_factor, 0.10, 5.00) if _cfg != null else 1.0
	var base_sz: Vector2i = _cfg.window_size if _cfg != null else Vector2i(560, 580)
	return Vector2i(
		clampi(int(round(float(base_sz.x) * scale_mul * _dpi_scale)), 64, 8192),
		clampi(int(round(float(base_sz.y) * scale_mul * _dpi_scale)), 64, 8192)
	)


func apply_scale_and_topmost() -> void:
	if _window == null or _cfg == null:
		return
	_window.always_on_top = _cfg.always_on_top
	if _cfg.capture_mode:
		return
	var cur_pos: Vector2i = DisplayServer.window_get_position()
	var cur_sz: Vector2i = DisplayServer.window_get_size()
	var next_sz: Vector2i = _compute_physical_size()
	if next_sz != cur_sz:
		# Keep the character's feet (bottom-center) anchored cleanly while resizing
		var anchor_x: int = cur_pos.x + cur_sz.x / 2
		var anchor_bottom: int = cur_pos.y + cur_sz.y
		var desired := Vector2i(anchor_x - next_sz.x / 2, anchor_bottom - next_sz.y)
		var screen_idx: int = DisplayServer.window_get_current_screen()
		var clamped: Vector2i = _clamp_position_to_screens(desired, next_sz, screen_idx)
		DisplayServer.window_set_size(next_sz)
		DisplayServer.window_set_position(clamped)
		_prev_win_pos = clamped
	window_style_applied.emit()


func _clamp_position_to_screens(desired: Vector2i, phys_size: Vector2i, fallback_screen: int) -> Vector2i:
	var screen_count: int = maxi(DisplayServer.get_screen_count(), 1)
	var center := Vector2(desired) + Vector2(phys_size) * 0.5
	var best_usable: Rect2i = DisplayServer.screen_get_usable_rect(clampi(fallback_screen, 0, screen_count - 1))
	var best_dist2: float = INF
	for si in range(screen_count):
		var u: Rect2i = DisplayServer.screen_get_usable_rect(si)
		if u.size.x <= 0 or u.size.y <= 0:
			continue
		if u.has_point(Vector2i(int(round(center.x)), int(round(center.y)))):
			best_usable = u
			break
		var cx := clampf(center.x, float(u.position.x), float(u.position.x + u.size.x))
		var cy := clampf(center.y, float(u.position.y), float(u.position.y + u.size.y))
		var d2: float = center.distance_squared_to(Vector2(cx, cy))
		if d2 < best_dist2:
			best_dist2 = d2
			best_usable = u
	var max_x: int = maxi(best_usable.position.x, best_usable.position.x + best_usable.size.x - phys_size.x)
	var max_y: int = maxi(best_usable.position.y, best_usable.position.y + best_usable.size.y - phys_size.y)
	return Vector2i(
		clampi(desired.x, best_usable.position.x, max_x),
		clampi(desired.y, best_usable.position.y, max_y)
	)


func apply_performance_settings() -> void:
	if _window == null or _cfg == null:
		return
	_apply_aa_and_filtering()
	Engine.max_fps = _cfg.idle_fps if _is_idle_throttled else _cfg.active_fps


func _apply_aa_and_filtering() -> void:
	_window.msaa_3d = _cfg.msaa_3d
	# Keep screen-space FXAA disabled on transparent windows: FXAA blurs RGB into A=0
	# background pixels without updating alpha, creating additive fringes under D3D12
	# DirectComposition premultiplied alpha. Native HiDPI + MSAA 4x resolves RGB+A cleanly.
	if RenderingServer.get_current_rendering_method() != "gl_compatibility":
		_window.screen_space_aa = Viewport.SCREEN_SPACE_AA_DISABLED
	_window.scaling_3d_scale = _cfg.render_scale
	# Slight negative mipmap bias keeps fine cloth embroidery, hair strands & eyes razor-sharp
	_window.texture_mipmap_bias = -0.45 if _cfg.preset != PetConfig.Preset.ECO else -0.20


func notify_activity() -> void:
	_last_activity_msec = Time.get_ticks_msec()
	if _is_idle_throttled:
		_is_idle_throttled = false
		if _cfg != null:
			Engine.max_fps = _cfg.active_fps
		idle_state_changed.emit(false)
	activity_detected.emit()


func begin_drag() -> void:
	if _cfg != null and _cfg.capture_mode:
		return
	_dragging = true
	var mouse_scr: Vector2i = DisplayServer.mouse_get_position()
	var win_pos: Vector2i = DisplayServer.window_get_position()
	_drag_offset = mouse_scr - win_pos
	_drag_start_pos = win_pos
	_prev_win_pos = win_pos
	_set_passthrough(false)
	notify_activity()


func end_drag() -> void:
	if not _dragging:
		return
	_dragging = false
	_hover_grace_sec = 0.25
	var end_pos: Vector2i = DisplayServer.window_get_position()
	if (end_pos - _drag_start_pos).length_squared() >= 4:
		if _cfg != null:
			var rect := get_logical_window_rect()
			_cfg.has_initial_pos = true
			_cfg.initial_pos = Vector2i(int(rect[0]), int(rect[1]))
		window_moved.emit(get_logical_window_rect())


func is_dragging() -> bool:
	return _dragging


func _set_passthrough(enable: bool) -> void:
	if _passthrough_active == enable:
		return
	_passthrough_active = enable
	DisplayServer.window_set_flag(DisplayServer.WINDOW_FLAG_MOUSE_PASSTHROUGH, enable)
	passthrough_changed.emit(enable)


func _process(delta: float) -> void:
	if _cfg == null or _window == null:
		return

	# 1. Minimized sleep -> ~0% CPU & GPU
	var mode: int = DisplayServer.window_get_mode()
	if mode == DisplayServer.WINDOW_MODE_MINIMIZED:
		if not _is_idle_throttled:
			_is_idle_throttled = true
			idle_state_changed.emit(true)
		if Engine.max_fps != 4:
			Engine.max_fps = 4
		return

	var cur_mouse_scr: Vector2i = DisplayServer.mouse_get_position()
	var win_pos: Vector2i = DisplayServer.window_get_position()
	var win_sz: Vector2i = DisplayServer.window_get_size()
	var win_rect := Rect2i(win_pos, win_sz)
	var inside_win: bool = win_rect.has_point(cur_mouse_scr)

	if cur_mouse_scr != _last_cursor_screen:
		_last_cursor_screen = cur_mouse_scr
		if inside_win:
			notify_activity()

	# 2. Smooth drag-to-carry window (zero SetWindowRgn thrash -> zero flicker!)
	if _dragging:
		var target_pos: Vector2i = cur_mouse_scr - _drag_offset
		if target_pos != _prev_win_pos:
			var dpx: Vector2i = target_pos - _prev_win_pos
			DisplayServer.window_set_position(target_pos)
			_prev_win_pos = target_pos
			var safe_dt: float = maxf(delta, 0.008)
			var scale_inv: float = 0.0032 / maxf(_dpi_scale, 1.0)
			var inst_vel := Vector3(
				clampf(float(dpx.x) / safe_dt * scale_inv, -4.5, 4.5),
				clampf(-float(dpx.y) / safe_dt * scale_inv, -4.5, 4.5),
				0.0
			)
			_smooth_drag_vel = _smooth_drag_vel.lerp(inst_vel, clampf(delta * 10.0, 0.0, 1.0))
			drag_velocity_changed.emit(_smooth_drag_vel)
		else:
			_smooth_drag_vel = _smooth_drag_vel.lerp(Vector3.ZERO, clampf(delta * 10.0, 0.0, 1.0))
			drag_velocity_changed.emit(_smooth_drag_vel)
	elif _smooth_drag_vel.length_squared() > 1e-4:
		_smooth_drag_vel = _smooth_drag_vel.lerp(Vector3.ZERO, clampf(delta * 9.0, 0.0, 1.0))
		if _smooth_drag_vel.length_squared() <= 1e-4:
			_smooth_drag_vel = Vector3.ZERO
		drag_velocity_changed.emit(_smooth_drag_vel)

	# 3. Idle FPS throttle (smoothly drop 60 -> 30/20 FPS when untouched)
	if not _cfg.capture_mode and _cfg.idle_fps < _cfg.active_fps:
		var idle_sec: float = float(Time.get_ticks_msec() - _last_activity_msec) * 0.001
		if not _is_idle_throttled and idle_sec >= _cfg.idle_after_sec:
			_is_idle_throttled = true
			Engine.max_fps = _cfg.idle_fps
			idle_state_changed.emit(true)
		elif not _is_idle_throttled and Engine.max_fps != _cfg.active_fps:
			Engine.max_fps = _cfg.active_fps

	# 4. Zero-crop dynamic input click-through (toggles WS_EX_TRANSPARENT without clipping rendering!)
	if _cfg.click_through_empty and not _cfg.capture_mode:
		if _dragging or _menu_open:
			_set_passthrough(false)
			_hover_grace_sec = 0.25
		elif inside_win and _is_cursor_over_character(Vector2(cur_mouse_scr - win_pos), win_sz):
			_set_passthrough(false)
			_hover_grace_sec = 0.16
		else:
			if _hover_grace_sec > 0.0:
				_hover_grace_sec -= delta
			else:
				_set_passthrough(true)


func _is_cursor_over_character(local_px: Vector2, win_sz: Vector2i) -> bool:
	if _camera == null or _target_root == null:
		return false
	var vp_sz: Vector2 = _window.get_visible_rect().size
	var vp_px := Vector2(
		local_px.x * (vp_sz.x / float(maxi(win_sz.x, 1))),
		local_px.y * (vp_sz.y / float(maxi(win_sz.y, 1)))
	)
	if _extra_hit_rect_provider.is_valid():
		var rects_v: Variant = _extra_hit_rect_provider.call()
		if rects_v is Array:
			for r_v in (rects_v as Array):
				if r_v is Rect2 and (r_v as Rect2).has_point(vp_px):
					return true
	var ray_o: Vector3 = _camera.project_ray_origin(vp_px)
	var ray_d: Vector3 = _camera.project_ray_normal(vp_px)

	if _target_skel != null and _target_skel.get_bone_count() > 0:
		var sk_xf: Transform3D = _target_skel.global_transform
		var n_bones: int = _target_skel.get_bone_count()
		# Generous 15cm capsule radius around every bone covers full head, cloak, hair, limbs & tail
		var hit_r2: float = 0.155 * 0.155
		for bi in range(n_bones):
			var wp: Vector3 = sk_xf * _target_skel.get_bone_global_pose(bi).origin
			var to_p: Vector3 = wp - ray_o
			var proj: float = maxf(to_p.dot(ray_d), 0.0)
			if (to_p - ray_d * proj).length_squared() <= hit_r2:
				return true
		return false

	# Fallback for non-skeletal models (e.g. Sample Fox): ray vs grown world AABB
	var aabb: AABB = _compute_world_aabb(_target_root).grow(0.08)
	return aabb.intersects_ray(ray_o, ray_d) != null


static func _compute_world_aabb(root_node: Node3D) -> AABB:
	var has_any: bool = false
	var acc := AABB()
	var q: Array[Node] = [root_node]
	while not q.is_empty():
		var nd: Node = q.pop_front()
		if nd is MeshInstance3D:
			var mi := nd as MeshInstance3D
			if mi.visible and mi.mesh != null:
				var local_aabb: AABB = mi.mesh.get_aabb()
				var xf: Transform3D = mi.global_transform
				for i in range(8):
					var wp: Vector3 = xf * local_aabb.get_endpoint(i)
					if not has_any:
						acc = AABB(wp, Vector3.ZERO)
						has_any = true
					else:
						acc = acc.expand(wp)
		for ch in nd.get_children():
			q.append(ch)
	return acc
