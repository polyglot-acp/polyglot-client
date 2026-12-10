extends CanvasLayer

## Pluggable Status HUD host & custom GDScript plugin loader for Polyglot Pet Runtime.
##
## Supports two levels of customization with zero host edits:
##   1. Declarative metadata via pet.json["status_hud"], CLI flags, or IPC config patch:
##      {
##        "enabled": true,
##        "anchor": "head_left" | "head_right" | "shoulder_left" | "bottom_center" | "hidden",
##        "bone": "Head",
##        "offset_px": [0, 0],
##        "hide_when_idle": true,
##        "max_width": 236,
##        "bg_texture": "bubbles/bubble_comic.png",
##        "script": "hud/custom_hud.gd"
##      }
##   2. Full custom GDScript plugin (pet.json["status_hud"]["script"] or --pet-hud-script):
##      Any local .gd extending Node/Control implementing any subset of:
##        - signal action_requested(action: String, payload: Dictionary)
##        - func setup(ctx: Dictionary) -> void
##        - func on_status_update(payload: Dictionary) -> void
##        - func on_config_changed(hud_cfg: Dictionary) -> void
##        - func get_interactive_rects() -> Array
##      If a custom script fails to load or compile, the host logs a warning and
##      fails open cleanly to the built-in lightweight HUD.

signal action_requested(action: String, payload: Dictionary)

const VALID_ANCHORS: PackedStringArray = [
	"head_left", "head_right", "shoulder_left", "bottom_center", "hidden"
]

var _camera: Camera3D
var _skel: Skeleton3D
var _bounds: AABB = AABB(Vector3(-0.35, 0.0, -0.35), Vector3(0.7, 1.4, 0.7))
var _pack_dir: String = ""
var _manifest: Dictionary = {}
var _window: Window
var _anchor_bone_idx: int = -1

var _hud_cfg: Dictionary = {
	"enabled": true,
	"anchor": "head_left",
	"bone": "Head",
	"offset_px": [0.0, 0.0],
	"hide_when_idle": true,
	"replace_state_bubbles": false,
	"max_width": 232.0,
	"script": "",
	"bg_texture": "",
}
var _last_payload: Dictionary = {}

# Active custom .gd plugin instance (null -> use built-in fallback HUD)
var _custom_node: Node = null
var _loaded_script_path: String = ""

# Built-in lightweight fallback HUD nodes
var _root_ctrl: Control
var _panel: PanelContainer
var _panel_style: StyleBoxFlat
var _vbox: VBoxContainer
var _primary_row: HBoxContainer
var _dot_rect: ColorRect
var _title_lbl: Label
var _count_lbl: Label
var _summary_lbl: Label
var _perm_row: HBoxContainer
var _allow_btn: Button
var _allow_sb: StyleBoxFlat
var _allow_hov_sb: StyleBoxFlat
var _deny_btn: Button
var _deny_sb: StyleBoxFlat
var _deny_hov_sb: StyleBoxFlat
var _extra_box: VBoxContainer
var _hovering: bool = false
var _perm_sid: String = ""
var _perm_allow_id: String = ""
var _perm_reject_id: String = ""
var _ui_scale: float = 1.0
var _applied_dpi_key: int = -1


func _ready() -> void:
	layer = 10
	_build_builtin_hud()


func _build_builtin_hud() -> void:
	_root_ctrl = Control.new()
	_root_ctrl.name = "BuiltinStatusHudRoot"
	_root_ctrl.set_anchors_preset(Control.PRESET_FULL_RECT)
	_root_ctrl.mouse_filter = Control.MOUSE_FILTER_IGNORE
	add_child(_root_ctrl)

	_panel = PanelContainer.new()
	_panel.name = "StatusHudPanel"
	_panel.visible = false
	_panel.mouse_filter = Control.MOUSE_FILTER_STOP
	_panel.mouse_entered.connect(_on_panel_hover_changed.bind(true))
	_panel.mouse_exited.connect(_on_panel_hover_changed.bind(false))
	_panel.gui_input.connect(_on_panel_gui_input)

	_panel_style = StyleBoxFlat.new()
	_panel_style.bg_color = Color(0.11, 0.13, 0.18, 0.88)
	_panel_style.border_color = Color(0.86, 0.72, 0.44, 0.55)
	_panel_style.set_border_width_all(1)
	_panel_style.set_corner_radius_all(12)
	_panel_style.content_margin_left = 10
	_panel_style.content_margin_right = 10
	_panel_style.content_margin_top = 7
	_panel_style.content_margin_bottom = 7
	_panel.add_theme_stylebox_override("panel", _panel_style)
	_root_ctrl.add_child(_panel)

	_vbox = VBoxContainer.new()
	_vbox.add_theme_constant_override("separation", 3)
	_panel.add_child(_vbox)

	_primary_row = HBoxContainer.new()
	_primary_row.add_theme_constant_override("separation", 6)
	_vbox.add_child(_primary_row)

	_dot_rect = ColorRect.new()
	_dot_rect.custom_minimum_size = Vector2(7, 7)
	_dot_rect.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	_dot_rect.color = Color(0.22, 0.74, 0.97, 1.0)
	_primary_row.add_child(_dot_rect)

	_title_lbl = Label.new()
	_title_lbl.text = ""
	_title_lbl.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	_title_lbl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_title_lbl.add_theme_font_size_override("font_size", 11)
	_title_lbl.add_theme_color_override("font_color", Color(0.90, 0.78, 0.50, 1.0))
	_primary_row.add_child(_title_lbl)

	_count_lbl = Label.new()
	_count_lbl.text = ""
	_count_lbl.add_theme_font_size_override("font_size", 11)
	_count_lbl.add_theme_color_override("font_color", Color(0.76, 0.80, 0.88, 0.85))
	_primary_row.add_child(_count_lbl)

	_summary_lbl = Label.new()
	_summary_lbl.text = ""
	_summary_lbl.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	_summary_lbl.add_theme_font_size_override("font_size", 12)
	_summary_lbl.add_theme_color_override("font_color", Color(0.95, 0.94, 0.97, 0.95))
	_vbox.add_child(_summary_lbl)

	_perm_row = HBoxContainer.new()
	_perm_row.visible = false
	_perm_row.add_theme_constant_override("separation", 6)
	_vbox.add_child(_perm_row)

	_allow_btn = Button.new()
	_allow_btn.text = "Approve"
	_allow_btn.focus_mode = Control.FOCUS_NONE
	_allow_btn.add_theme_font_size_override("font_size", 11)
	_allow_btn.add_theme_color_override("font_color", Color(0.98, 0.99, 1.0, 1.0))
	_allow_sb = StyleBoxFlat.new()
	_allow_sb.bg_color = Color(0.08, 0.65, 0.45, 0.95)
	_allow_sb.set_corner_radius_all(6)
	_allow_sb.content_margin_left = 9
	_allow_sb.content_margin_right = 9
	_allow_sb.content_margin_top = 3
	_allow_sb.content_margin_bottom = 3
	_allow_btn.add_theme_stylebox_override("normal", _allow_sb)
	_allow_hov_sb = _allow_sb.duplicate() as StyleBoxFlat
	_allow_hov_sb.bg_color = Color(0.11, 0.74, 0.52, 1.0)
	_allow_btn.add_theme_stylebox_override("hover", _allow_hov_sb)
	_allow_btn.add_theme_stylebox_override("pressed", _allow_sb)
	_allow_btn.pressed.connect(_on_builtin_perm_decision.bind("allow"))
	_perm_row.add_child(_allow_btn)

	_deny_btn = Button.new()
	_deny_btn.text = "Deny"
	_deny_btn.focus_mode = Control.FOCUS_NONE
	_deny_btn.add_theme_font_size_override("font_size", 11)
	_deny_btn.add_theme_color_override("font_color", Color(1.0, 0.68, 0.72, 1.0))
	_deny_sb = StyleBoxFlat.new()
	_deny_sb.bg_color = Color(0.85, 0.22, 0.32, 0.22)
	_deny_sb.border_color = Color(0.92, 0.30, 0.40, 0.55)
	_deny_sb.set_border_width_all(1)
	_deny_sb.set_corner_radius_all(6)
	_deny_sb.content_margin_left = 9
	_deny_sb.content_margin_right = 9
	_deny_sb.content_margin_top = 3
	_deny_sb.content_margin_bottom = 3
	_deny_btn.add_theme_stylebox_override("normal", _deny_sb)
	_deny_hov_sb = _deny_sb.duplicate() as StyleBoxFlat
	_deny_hov_sb.bg_color = Color(0.88, 0.24, 0.34, 0.36)
	_deny_btn.add_theme_stylebox_override("hover", _deny_hov_sb)
	_deny_btn.add_theme_stylebox_override("pressed", _deny_sb)
	_deny_btn.pressed.connect(_on_builtin_perm_decision.bind("reject"))
	_perm_row.add_child(_deny_btn)

	_extra_box = VBoxContainer.new()
	_extra_box.visible = false
	_extra_box.add_theme_constant_override("separation", 2)
	_vbox.add_child(_extra_box)


func setup(
	cfg,
	window: Window,
	camera: Camera3D,
	skel: Skeleton3D,
	bounds: AABB,
	pack_dir: String,
	manifest: Dictionary
) -> void:
	_window = window
	_camera = camera
	_skel = skel
	_bounds = bounds
	_pack_dir = pack_dir
	_manifest = manifest.duplicate(true)

	# Start from clean defaults -> layer pet.json["status_hud"] -> layer CLI overrides
	_hud_cfg = {
		"enabled": cfg.hud_enabled if cfg != null else true,
		"anchor": "head_left",
		"bone": "Head",
		"offset_px": [0.0, 0.0],
		"hide_when_idle": true,
		"replace_state_bubbles": false,
		"max_width": 232.0,
		"script": "",
		"bg_texture": "",
	}
	var man_hud: Variant = _manifest.get("status_hud", null)
	if man_hud is Dictionary:
		_merge_hud_config(man_hud as Dictionary)
	if cfg != null:
		if not cfg.hud_enabled:
			_hud_cfg["enabled"] = false
		if cfg.hud_anchor != "":
			_hud_cfg["anchor"] = cfg.hud_anchor
		if cfg.hud_script != "":
			_hud_cfg["script"] = cfg.hud_script

	_resolve_anchor_bone()
	_reload_plugin_if_needed(true)
	_refresh_builtin_view()


func get_hud_config() -> Dictionary:
	return _hud_cfg.duplicate(true)


func get_anchor() -> String:
	return String(_hud_cfg.get("anchor", "head_left"))


func replaces_state_bubbles() -> bool:
	return (
		bool(_hud_cfg.get("enabled", true))
		and get_anchor() != "hidden"
		and _custom_node != null
		and bool(_hud_cfg.get("replace_state_bubbles", false))
	)


func apply_config_patch(patch: Dictionary) -> void:
	if patch.is_empty():
		return
	var prev_script: String = String(_hud_cfg.get("script", ""))
	_merge_hud_config(patch)
	_resolve_anchor_bone()
	var next_script: String = String(_hud_cfg.get("script", ""))
	if next_script != prev_script or bool(patch.get("reload_script", false)):
		_reload_plugin_if_needed(true)
	elif _custom_node != null and _custom_node.has_method("on_config_changed"):
		_custom_node.call("on_config_changed", _hud_cfg.duplicate(true))
	_refresh_builtin_view()


func apply_status_update(payload: Dictionary) -> void:
	_last_payload = payload.duplicate(true)
	if _custom_node != null and _custom_node.has_method("on_status_update"):
		_custom_node.call("on_status_update", _last_payload.duplicate(true))
		return
	_refresh_builtin_view()


func notify_drop_received(file_count: int) -> void:
	if _custom_node != null and _custom_node.has_method("on_drop_received"):
		_custom_node.call("on_drop_received", file_count)


func get_interactive_rects() -> Array:
	if not bool(_hud_cfg.get("enabled", true)) or get_anchor() == "hidden":
		return []
	if _custom_node != null:
		if _custom_node.has_method("get_interactive_rects"):
			var res: Variant = _custom_node.call("get_interactive_rects")
			if res is Array:
				return res as Array
		if _custom_node is Control and (_custom_node as Control).visible:
			return [(_custom_node as Control).get_global_rect()]
		return []
	if _panel != null and _panel.visible:
		return [_panel.get_global_rect()]
	return []


func _merge_hud_config(patch: Dictionary) -> void:
	for k in ["enabled", "hide_when_idle", "replace_state_bubbles"]:
		if patch.has(k):
			_hud_cfg[k] = bool(patch[k])
	for k in ["anchor", "bone", "script", "bg_texture", "style"]:
		if patch.has(k):
			_hud_cfg[k] = String(patch[k]).strip_edges()
	if patch.has("max_width"):
		_hud_cfg["max_width"] = clampf(float(patch["max_width"]), 120.0, 460.0)
	if patch.has("offset_px"):
		var off_v: Variant = patch["offset_px"]
		if off_v is Array and (off_v as Array).size() >= 2:
			_hud_cfg["offset_px"] = [float(off_v[0]), float(off_v[1])]


func _resolve_script_path(raw_path: String) -> String:
	var clean: String = raw_path.strip_edges().replace("\\", "/")
	if clean == "":
		return ""
	if FileAccess.file_exists(clean):
		return clean
	if _pack_dir != "":
		var joined: String = _pack_dir.path_join(clean).simplify_path()
		if FileAccess.file_exists(joined):
			return joined
	return ""


func _reload_plugin_if_needed(force: bool = false) -> void:
	var raw_script: String = String(_hud_cfg.get("script", ""))
	var resolved: String = _resolve_script_path(raw_script)
	if not force and resolved == _loaded_script_path:
		return

	# Clean up previous custom HUD plugin if any
	if _custom_node != null and is_instance_valid(_custom_node):
		_custom_node.queue_free()
	_custom_node = null
	_loaded_script_path = ""

	if raw_script == "":
		if _root_ctrl != null:
			_root_ctrl.visible = true
		return

	if resolved == "":
		push_warning("[PetStatusHud] Custom HUD script not found: '%s'; falling back to built-in HUD." % raw_script)
		if _root_ctrl != null:
			_root_ctrl.visible = true
		return

	var src: String = FileAccess.get_file_as_string(resolved)
	if src.strip_edges() == "":
		push_warning("[PetStatusHud] Custom HUD script is empty: '%s'; falling back to built-in HUD." % resolved)
		if _root_ctrl != null:
			_root_ctrl.visible = true
		return

	var script := GDScript.new()
	script.source_code = src
	var err: int = script.reload()
	if err != OK:
		push_warning("[PetStatusHud] Failed to compile custom HUD script '%s' (err=%d); falling back to built-in HUD." % [resolved, err])
		if _root_ctrl != null:
			_root_ctrl.visible = true
		return

	var inst: Variant = script.new()
	if not (inst is Node):
		push_warning("[PetStatusHud] Custom HUD script '%s' must extend Node or Control; falling back to built-in HUD." % resolved)
		if _root_ctrl != null:
			_root_ctrl.visible = true
		return

	_custom_node = inst as Node
	_custom_node.name = "CustomStatusHudPlugin"
	_loaded_script_path = resolved
	add_child(_custom_node)
	if _root_ctrl != null:
		_root_ctrl.visible = false

	if _custom_node.has_signal("action_requested"):
		_custom_node.connect("action_requested", _on_custom_action_requested)

	var ctx: Dictionary = {
		"camera": _camera,
		"skeleton": _skel,
		"bounds": _bounds,
		"pack_dir": _pack_dir,
		"manifest": _manifest.duplicate(true),
		"window": _window,
		"hud_config": _hud_cfg.duplicate(true),
	}
	if _custom_node.has_method("setup"):
		_custom_node.call("setup", ctx)
	if _custom_node.has_method("on_config_changed"):
		_custom_node.call("on_config_changed", _hud_cfg.duplicate(true))
	if not _last_payload.is_empty() and _custom_node.has_method("on_status_update"):
		_custom_node.call("on_status_update", _last_payload.duplicate(true))
	print("[PolyglotPet] Loaded custom Status HUD script: %s" % resolved)


func _on_custom_action_requested(action: String, payload: Dictionary = {}) -> void:
	action_requested.emit(action, payload)


func _resolve_anchor_bone() -> void:
	_anchor_bone_idx = -1
	if _skel == null:
		return
	var bone_pref: String = String(_hud_cfg.get("bone", "Head")).to_lower()
	if get_anchor() == "shoulder_left" and bone_pref == "head":
		bone_pref = "spine2"
	var candidates: Array[String] = [bone_pref, "head", "neck", "spine2", "upperchest"]
	var n: int = _skel.get_bone_count()
	for pat in candidates:
		if pat == "":
			continue
		for bi in range(n):
			if _skel.get_bone_name(bi).to_lower() == pat:
				_anchor_bone_idx = bi
				return
	for pat in candidates:
		if pat == "":
			continue
		for bi in range(n):
			var low: String = _skel.get_bone_name(bi).to_lower()
			if low.contains(pat) and not low.contains("cloth") and not low.contains("hair"):
				_anchor_bone_idx = bi
				return


func _refresh_builtin_view() -> void:
	if _panel == null:
		return
	if _custom_node != null:
		_panel.visible = false
		return

	var enabled: bool = bool(_hud_cfg.get("enabled", true))
	var anchor: String = get_anchor()
	if not enabled or anchor == "hidden":
		_panel.visible = false
		return

	var state_str: String = String(_last_payload.get("state", "idle")).to_lower()
	var primary_v: Variant = _last_payload.get("primary", null)
	var hide_idle: bool = bool(_hud_cfg.get("hide_when_idle", true))
	if hide_idle and (primary_v == null or not (primary_v is Dictionary) or state_str == "idle" or state_str == "sleep"):
		_panel.visible = false
		return

	var primary: Dictionary = primary_v as Dictionary if primary_v is Dictionary else {}
	var title: String = String(primary.get("title", "Polyglot"))
	var summary: String = String(primary.get("summary", state_str))
	var active_cnt: int = int(_last_payload.get("activeCount", 1))
	var theme_str: String = String(_last_payload.get("theme", "dark")).to_lower()

	_title_lbl.text = title
	_summary_lbl.text = summary
	_count_lbl.text = ("+%d" % (active_cnt - 1)) if active_cnt > 1 else ""
	_count_lbl.visible = active_cnt > 1
	_dot_rect.color = _state_accent_color(state_str)

	var is_light: bool = (theme_str == "light")
	if is_light:
		_panel_style.bg_color = Color(0.99, 0.98, 0.96, 0.93)
		_title_lbl.add_theme_color_override("font_color", Color(0.48, 0.34, 0.14, 1.0))
		_summary_lbl.add_theme_color_override("font_color", Color(0.18, 0.15, 0.20, 0.95))
		_count_lbl.add_theme_color_override("font_color", Color(0.38, 0.34, 0.42, 0.85))
	else:
		_panel_style.bg_color = Color(0.10, 0.12, 0.18, 0.86)
		_title_lbl.add_theme_color_override("font_color", Color(0.90, 0.78, 0.50, 1.0))
		_summary_lbl.add_theme_color_override("font_color", Color(0.95, 0.94, 0.97, 0.95))
		_count_lbl.add_theme_color_override("font_color", Color(0.76, 0.80, 0.88, 0.85))

	if state_str == "needs_permission" or state_str == "error" or state_str == "done":
		_panel_style.border_color = _state_accent_color(state_str)
	else:
		_panel_style.border_color = Color(0.85, 0.72, 0.44, 0.48)

	# Optional one-click hover approval buttons when primary session awaits permission
	_perm_sid = String(primary.get("sessionId", ""))
	_perm_allow_id = ""
	_perm_reject_id = ""
	var perm_v: Variant = primary.get("permission", null)
	if state_str == "needs_permission" and perm_v is Dictionary:
		var pd: Dictionary = perm_v as Dictionary
		_perm_allow_id = String(pd.get("allowOptionId", ""))
		_perm_reject_id = String(pd.get("rejectOptionId", ""))
		var allow_lbl: String = String(pd.get("allowLabel", "")).strip_edges()
		var reject_lbl: String = String(pd.get("rejectLabel", "")).strip_edges()
		_allow_btn.text = allow_lbl if allow_lbl != "" else "Approve"
		_deny_btn.text = reject_lbl if reject_lbl != "" else "Deny"
		_allow_btn.visible = _perm_allow_id != ""
		_deny_btn.visible = true
	var has_perm_actions: bool = (state_str == "needs_permission" and perm_v is Dictionary and _perm_sid != "")
	_perm_row.visible = _hovering and has_perm_actions

	_sync_builtin_dpi_scale()

	# Rebuild hover extra sessions rows
	for ch in _extra_box.get_children():
		ch.queue_free()
	var sessions_v: Variant = _last_payload.get("sessions", [])
	var primary_sid: String = String(primary.get("sessionId", ""))
	var extra_added: int = 0
	if sessions_v is Array:
		for item_v in (sessions_v as Array):
			if not (item_v is Dictionary):
				continue
			var item: Dictionary = item_v as Dictionary
			var sid: String = String(item.get("sessionId", ""))
			if sid == primary_sid:
				continue
			var btn := Button.new()
			btn.flat = true
			btn.alignment = HORIZONTAL_ALIGNMENT_LEFT
			btn.text = "• %s — %s" % [String(item.get("title", "Session")), String(item.get("summary", item.get("state", "")))]
			btn.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
			btn.add_theme_font_size_override("font_size", int(round(11.0 * _ui_scale)))
			btn.add_theme_color_override(
				"font_color",
				Color(0.24, 0.20, 0.28, 0.92) if is_light else Color(0.86, 0.88, 0.94, 0.92)
			)
			btn.pressed.connect(_emit_open_chat.bind(sid))
			_extra_box.add_child(btn)
			extra_added += 1
			if extra_added >= 4:
				break
	_extra_box.visible = _hovering and extra_added > 0

	var max_w: float = float(_hud_cfg.get("max_width", 232.0)) * _ui_scale
	_panel.custom_minimum_size = Vector2(minf(max_w, 196.0 * _ui_scale), 0.0)
	_panel.size = Vector2(max_w, 0.0)
	_panel.visible = true
	_reposition_builtin_panel()


func _on_panel_hover_changed(inside: bool) -> void:
	_hovering = inside
	if _perm_row != null:
		var state_str: String = String(_last_payload.get("state", "")).to_lower()
		var primary_v: Variant = _last_payload.get("primary", null)
		var has_perm: bool = (
			state_str == "needs_permission"
			and primary_v is Dictionary
			and (primary_v as Dictionary).get("permission", null) is Dictionary
			and _perm_sid != ""
		)
		_perm_row.visible = _hovering and has_perm
	if _extra_box != null:
		_extra_box.visible = _hovering and _extra_box.get_child_count() > 0


func _on_builtin_perm_decision(decision: String) -> void:
	if _perm_sid == "":
		return
	var opt_id: String = _perm_allow_id if decision == "allow" else _perm_reject_id
	action_requested.emit("permission_decision", {
		"sessionId": _perm_sid,
		"optionId": opt_id,
		"decision": decision,
	})


func _on_panel_gui_input(event: InputEvent) -> void:
	if event is InputEventMouseButton:
		var mb := event as InputEventMouseButton
		if mb.button_index == MOUSE_BUTTON_LEFT and mb.pressed:
			var primary_v: Variant = _last_payload.get("primary", null)
			var sid: String = String((primary_v as Dictionary).get("sessionId", "")) if primary_v is Dictionary else ""
			if mb.double_click:
				action_requested.emit("open_main", {"sessionId": sid})
			else:
				_emit_open_chat(sid)


func _emit_open_chat(session_id: String) -> void:
	action_requested.emit("open_chat", {"sessionId": session_id})


static func _state_accent_color(state_str: String) -> Color:
	match state_str:
		"needs_permission": return Color(0.96, 0.62, 0.04, 1.0)
		"error": return Color(0.95, 0.25, 0.37, 1.0)
		"done": return Color(0.06, 0.73, 0.51, 1.0)
		"talking": return Color(0.92, 0.48, 0.65, 1.0)
		"thinking": return Color(0.65, 0.55, 0.98, 1.0)
		_: return Color(0.22, 0.74, 0.97, 1.0)


func _process(_delta: float) -> void:
	if _custom_node == null and _panel != null and _panel.visible:
		_reposition_builtin_panel()


func _sync_builtin_dpi_scale() -> void:
	if _window == null or _panel == null:
		return
	var vp_sz: Vector2 = _window.get_visible_rect().size
	if vp_sz.y <= 1.0:
		return
	_ui_scale = clampf(vp_sz.y / 580.0, 0.85, 2.80)
	var key: int = int(round(_ui_scale * 100.0))
	if key == _applied_dpi_key:
		return
	_applied_dpi_key = key

	var s: float = _ui_scale
	var border_px: int = maxi(1, int(round(1.0 * s)))
	var rad_px: int = int(round(12.0 * s))
	_panel_style.set_border_width_all(border_px)
	_panel_style.set_corner_radius_all(rad_px)
	_panel_style.content_margin_left = roundf(10.0 * s)
	_panel_style.content_margin_right = roundf(10.0 * s)
	_panel_style.content_margin_top = roundf(7.0 * s)
	_panel_style.content_margin_bottom = roundf(7.0 * s)

	_vbox.add_theme_constant_override("separation", int(round(3.0 * s)))
	_primary_row.add_theme_constant_override("separation", int(round(6.0 * s)))
	_perm_row.add_theme_constant_override("separation", int(round(6.0 * s)))
	_extra_box.add_theme_constant_override("separation", int(round(2.0 * s)))

	var dot_sz: float = roundf(7.0 * s)
	_dot_rect.custom_minimum_size = Vector2(dot_sz, dot_sz)
	var fs_sm: int = int(round(11.0 * s))
	var fs_md: int = int(round(12.0 * s))
	_title_lbl.add_theme_font_size_override("font_size", fs_sm)
	_count_lbl.add_theme_font_size_override("font_size", fs_sm)
	_summary_lbl.add_theme_font_size_override("font_size", fs_md)
	_allow_btn.add_theme_font_size_override("font_size", fs_sm)
	_deny_btn.add_theme_font_size_override("font_size", fs_sm)

	var btn_rad: int = int(round(6.0 * s))
	for sb in [_allow_sb, _allow_hov_sb, _deny_sb, _deny_hov_sb]:
		if sb != null:
			sb.set_corner_radius_all(btn_rad)
			sb.content_margin_left = roundf(9.0 * s)
			sb.content_margin_right = roundf(9.0 * s)
			sb.content_margin_top = roundf(3.0 * s)
			sb.content_margin_bottom = roundf(3.0 * s)
	for sb in [_deny_sb, _deny_hov_sb]:
		if sb != null:
			sb.set_border_width_all(border_px)

	for ch in _extra_box.get_children():
		if ch is Button:
			(ch as Button).add_theme_font_size_override("font_size", fs_sm)


func _reposition_builtin_panel() -> void:
	if _panel == null or _window == null:
		return
	var vp_sz: Vector2 = _window.get_visible_rect().size
	if vp_sz.x <= 1.0 or vp_sz.y <= 1.0:
		return
	_sync_builtin_dpi_scale()
	var s: float = _ui_scale
	var p_sz: Vector2 = _panel.get_combined_minimum_size()
	var max_w: float = float(_hud_cfg.get("max_width", 232.0)) * s
	var box_w: float = minf(maxf(p_sz.x, 168.0 * s), max_w)
	var box_h: float = maxf(p_sz.y, 44.0 * s)
	_panel.size = Vector2(box_w, box_h)

	var off_arr: Array = _hud_cfg.get("offset_px", [0.0, 0.0]) as Array
	var off := Vector2(float(off_arr[0]), float(off_arr[1])) * s if off_arr.size() >= 2 else Vector2.ZERO
	var anchor: String = get_anchor()

	var screen_pt := Vector2(vp_sz.x * 0.5, vp_sz.y * 0.25)
	if _camera != null:
		var world_pt: Vector3
		if _skel != null and _anchor_bone_idx >= 0:
			world_pt = _skel.global_transform * _skel.get_bone_global_pose(_anchor_bone_idx).origin
		else:
			world_pt = Vector3(0.0, _bounds.position.y + _bounds.size.y * 0.80, 0.0)
		if not _camera.is_position_behind(world_pt):
			screen_pt = _camera.unproject_position(world_pt)

	var pos: Vector2
	match anchor:
		"head_right":
			pos = Vector2(screen_pt.x + 36.0 * s, screen_pt.y - box_h - 14.0 * s) + off
		"shoulder_left":
			pos = Vector2(screen_pt.x - box_w - 42.0 * s, screen_pt.y - box_h * 0.35) + off
		"bottom_center":
			pos = Vector2((vp_sz.x - box_w) * 0.5, vp_sz.y - box_h - 12.0 * s) + off
		_: # head_left
			pos = Vector2(screen_pt.x - box_w - 32.0 * s, screen_pt.y - box_h - 12.0 * s) + off

	var pad: float = 8.0 * s
	pos.x = clampf(pos.x, pad, maxf(pad, vp_sz.x - box_w - pad))
	pos.y = clampf(pos.y, pad, maxf(pad, vp_sz.y - box_h - pad))
	_panel.position = pos
