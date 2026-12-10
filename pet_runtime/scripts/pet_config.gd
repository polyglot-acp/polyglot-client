extends RefCounted

## Character-agnostic runtime performance & presentation configuration.
## Mirrors the host-level settings Polyglot can pass over CLI or IPC.

enum Preset { ECO, BALANCED, HIGH }
enum PhysicsLevel { OFF, LITE, FULL }
enum InteractionLevel { OFF, LOOK_AT_ONLY, FULL }

var preset: int = Preset.BALANCED
var active_fps: int = 60
var idle_fps: int = 30
var idle_after_sec: float = 5.0
var pause_on_fullscreen: bool = true
var msaa_3d: int = Viewport.MSAA_4X
var render_scale: float = 1.0
var shadows_enabled: bool = false
var glow_enabled: bool = false
var physics_level: int = PhysicsLevel.FULL
var interaction_level: int = InteractionLevel.FULL
var max_texture_size: int = 2048
var max_extra_material_passes: int = 6
var outline_enabled: bool = true
var outline_scale: float = 0.72
var stylize_materials: bool = true

# Window & framing (generous transparent safe margin around character so wide motions never clip)
var window_size: Vector2i = Vector2i(560, 580)
var scale_factor: float = 1.0
var has_initial_pos: bool = false
var initial_pos: Vector2i = Vector2i.ZERO
var frameless: bool = true
var always_on_top: bool = true
var click_through_empty: bool = true
var upper_body_mode: bool = false
var fov_deg: float = 30.0

# Optional opt-in notification audio / pack voice clips (strictly off by default)
var audio_enabled: bool = false
var audio_volume: float = 0.6
var audio_mute_when_focused: bool = true

# External pet loading (strictly runtime arguments; never bundled in public repo)
var model_path: String = ""
var pack_path: String = ""
var physics_path: String = ""
var physics_key: String = ""
var extra_anim_paths: PackedStringArray = PackedStringArray()
var initial_anim: String = ""

# Optional localhost agent-state event IPC (TCP NDJSON port; 0 = disabled)
var ipc_port: int = 0
var host_ipc_port: int = 0

# Pluggable Status HUD defaults (overrideable via pet.json["status_hud"], CLI, or IPC config patch)
var hud_enabled: bool = true
var hud_anchor: String = "" # "" -> inherit pet.json or default "head_left"
var hud_script: String = "" # "" -> inherit pet.json or built-in fallback HUD

# Debug / verification mode (disables frameless passthrough when capturing offscreen)
var capture_mode: bool = false


func apply_preset(p: int) -> void:
	preset = p
	match p:
		Preset.ECO:
			active_fps = 30
			idle_fps = 20
			idle_after_sec = 4.0
			msaa_3d = Viewport.MSAA_2X
			render_scale = 0.85
			shadows_enabled = false
			glow_enabled = false
			physics_level = PhysicsLevel.LITE
			max_texture_size = 1024
			max_extra_material_passes = 2
			outline_enabled = true
			outline_scale = 0.65
		Preset.BALANCED:
			active_fps = 60
			idle_fps = 30
			idle_after_sec = 5.0
			msaa_3d = Viewport.MSAA_4X
			render_scale = 1.0
			shadows_enabled = false
			glow_enabled = false
			physics_level = PhysicsLevel.FULL
			max_texture_size = 2048
			max_extra_material_passes = 6
			outline_enabled = true
			outline_scale = 0.72
		Preset.HIGH:
			active_fps = 60
			idle_fps = 30
			idle_after_sec = 8.0
			msaa_3d = Viewport.MSAA_4X
			render_scale = 1.25
			shadows_enabled = true
			# Keep post-process glow disabled on transparent desktop windows: bloom writes
			# HDR RGB into A=0 background pixels, creating additive halos on D3D12/Metal.
			glow_enabled = false
			physics_level = PhysicsLevel.FULL
			max_texture_size = 0 # original
			max_extra_material_passes = 16
			outline_enabled = true
			outline_scale = 0.78


static func from_cmdline():
	var cfg = new()
	cfg.apply_preset(Preset.BALANCED)
	var args: PackedStringArray = OS.get_cmdline_user_args()
	if args.is_empty():
		args = OS.get_cmdline_args()
	var i: int = 0
	while i < args.size():
		var a: String = args[i]
		var next_val: String = args[i + 1] if (i + 1) < args.size() else ""
		if a == "--pet-preset" and next_val != "":
			match next_val.to_lower():
				"eco", "low", "performance":
					cfg.apply_preset(Preset.ECO)
				"high", "ultra":
					cfg.apply_preset(Preset.HIGH)
				_:
					cfg.apply_preset(Preset.BALANCED)
			i += 2; continue
		elif a == "--pet-model" and next_val != "":
			cfg.model_path = next_val; i += 2; continue
		elif a == "--pet-pack" and next_val != "":
			cfg.pack_path = next_val; i += 2; continue
		elif a == "--pet-physics" and next_val != "":
			cfg.physics_path = next_val; i += 2; continue
		elif a == "--pet-physics-key" and next_val != "":
			cfg.physics_key = next_val; i += 2; continue
		elif a == "--pet-anims" and next_val != "":
			for part in next_val.split(",", false):
				var p_clean: String = part.strip_edges()
				if p_clean != "":
					cfg.extra_anim_paths.append(p_clean)
			i += 2; continue
		elif a == "--pet-anim" and next_val != "":
			cfg.initial_anim = next_val; i += 2; continue
		elif a == "--pet-size" and next_val != "":
			var parts := next_val.to_lower().split("x")
			if parts.size() == 2:
				cfg.window_size = Vector2i(clampi(int(parts[0]), 220, 1920), clampi(int(parts[1]), 260, 1920))
			i += 2; continue
		elif a == "--pet-scale" and next_val != "":
			if next_val.is_valid_float():
				cfg.scale_factor = clampf(float(next_val), 0.70, 1.40)
			i += 2; continue
		elif a == "--pet-pos" and next_val != "":
			var coords := next_val.split(",")
			if coords.size() == 2:
				var sx := coords[0].strip_edges()
				var sy := coords[1].strip_edges()
				if sx.is_valid_int() and sy.is_valid_int():
					cfg.has_initial_pos = true
					cfg.initial_pos = Vector2i(int(sx), int(sy))
			i += 2; continue
		elif a == "--pet-fps" and next_val != "":
			cfg.active_fps = clampi(int(next_val), 15, 240); i += 2; continue
		elif a == "--pet-idle-fps" and next_val != "":
			cfg.idle_fps = clampi(int(next_val), 10, 120); i += 2; continue
		elif a == "--pet-max-tex" and next_val != "":
			cfg.max_texture_size = maxi(0, int(next_val)); i += 2; continue
		elif a == "--pet-max-passes" and next_val != "":
			cfg.max_extra_material_passes = maxi(0, int(next_val)); i += 2; continue
		elif a == "--pet-physics-level" and next_val != "":
			match next_val.to_lower():
				"off": cfg.physics_level = PhysicsLevel.OFF
				"lite", "low": cfg.physics_level = PhysicsLevel.LITE
				_: cfg.physics_level = PhysicsLevel.FULL
			i += 2; continue
		elif a == "--pet-interaction" and next_val != "":
			match next_val.to_lower():
				"off": cfg.interaction_level = InteractionLevel.OFF
				"look", "look_at": cfg.interaction_level = InteractionLevel.LOOK_AT_ONLY
				_: cfg.interaction_level = InteractionLevel.FULL
			i += 2; continue
		elif a == "--pet-ipc-port" and next_val != "":
			cfg.ipc_port = clampi(int(next_val), 0, 65535); i += 2; continue
		elif a == "--pet-host-port" and next_val != "":
			cfg.host_ipc_port = clampi(int(next_val), 0, 65535); i += 2; continue
		elif a == "--pet-hud-anchor" and next_val != "":
			cfg.hud_anchor = next_val.strip_edges().to_lower(); i += 2; continue
		elif a == "--pet-hud-script" and next_val != "":
			cfg.hud_script = next_val.strip_edges(); i += 2; continue
		elif a == "--pet-hud-off":
			cfg.hud_enabled = false
		elif a == "--pet-no-topmost":
			cfg.always_on_top = false
		elif a == "--pet-audio":
			cfg.audio_enabled = true
		elif a == "--pet-audio-volume" and next_val != "":
			if next_val.is_valid_float():
				cfg.audio_volume = clampf(float(next_val), 0.0, 1.0)
			i += 2; continue
		elif a == "--pet-audio-when-focused":
			cfg.audio_mute_when_focused = false
		elif a == "--pet-upper-body":
			cfg.upper_body_mode = true
		elif a == "--pet-windowed":
			cfg.frameless = false
			cfg.always_on_top = false
			cfg.click_through_empty = false
		elif a == "--pet-no-stylize":
			cfg.stylize_materials = false
		elif a == "--pet-no-outline":
			cfg.outline_enabled = false
		elif a == "--pet-capture-mode":
			cfg.capture_mode = true
			cfg.click_through_empty = false
		i += 1
	return cfg


func preset_name() -> String:
	match preset:
		Preset.ECO: return "Eco"
		Preset.HIGH: return "High"
		_: return "Balanced"
