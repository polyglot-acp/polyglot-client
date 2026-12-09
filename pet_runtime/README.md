# Polyglot Pet Runtime (M5 Milestone 1)

Character-agnostic, transparent 3D desktop pet runtime built with **Godot 4.7 (Forward Mobile — D3D12 DirectComposition on Windows, native Metal on macOS, Vulkan on Linux)** for [Polyglot](../README.md) (see [ADR 0001](../docs/adr/0001-flutter-host-godot-pets.md)).

## What's included

- **Borderless, transparent, always-on-top HiDPI desktop window** with native D3D12 DirectComposition transparency on Windows and native `CAMetalLayer` / Retina backing-scale support on macOS, zero-crop dynamic click-through (`WINDOW_FLAG_MOUSE_PASSTHROUGH`), and smooth drag-to-carry with live cloth/hair inertia.
- **Built-in Sample Fox fallback mascot** (`scripts/pet_sample_fox.gd`) — zero external binary assets needed to launch and test out of the box.
- **Generic `.glb` / `.gltf` / `.zip` pet loader** (`scripts/pet_loader.gd`) with host-level performance safeguards:
  - Universal quality presets: **Eco / Balanced / High**
  - Adaptive idle FPS throttling (`60 -> 30/20 FPS` after idle; `4 FPS` when minimized)
  - Max texture resolution cap on load
  - Multi-pass material chain limiter (`next_pass` cap)
  - Wallpaper-proof 2-light portrait studio rig + Fresnel stylized shaders + viewport-scaled outlines
- **High-performance typed secondary physics** (`scripts/pet_physics_solver.gd`) with `Off / Lite / Full` quality levels and live cursor brush & soft spring grab APIs.
- **Body & cloth interaction + procedural look-at** (`scripts/pet_interaction.gd`, `scripts/pet_expression_driver.gd`):
  - Smooth cursor eye & head tracking (runs before cloth physics so hair/ears react naturally)
  - Hover brush impulses on cloth, hair, ribbons, and tails
  - Click-and-drag soft spring grab & release on free cloth/tail/hair
  - Headpat rub, tail fluff, cheek poke, and gentle torso tap reactions with auto-blink & blush
- **Daily state machine, expressions & animated status bubbles** (`scripts/pet_expression_driver.gd`, `scripts/pet_bubble_overlay.gd`, `shaders/pet_face_overlay.gdshader`):
  - Persistent per-state facial expressions + natural double-blinks + conversational mouth movement + optional 3D curved face decals (blush lines, sweat drops, gloom lines)
  - Floating billboard emoji/status bubbles (`thinking`, `talking`, `working`, `needs_permission`, `done`, `error`, `sleep`, plus touch reactions) with pack-supplied PNG support and crisp built-in procedural fallbacks
  - `enter → loop` daily motion sequencing and curated `Daily Emotes` menu via `pet.json`
- **Localhost NDJSON IPC bridge** (`scripts/pet_ipc_bridge.gd`) ready for Polyglot's `AgentStateEventBus` (`idle`, `thinking`, `talking`, `working`, `needs_permission`, `done`, `error`) and runtime config patches.

## Running standalone

### 1. Built-in Sample Fox (no external assets required)
```bash
godot --path pet_runtime
```

> **Platform transparency notes:**
> - **Windows:** Defaults to `d3d12` (native DirectComposition premultiplied-alpha swapchains) because NVIDIA's default Vulkan DXGI-layered present mode drops DWM window alpha. For older GPUs, append `--rendering-driver opengl3 --rendering-method gl_compatibility`.
> - **macOS:** Defaults to native `metal` (`CAMetalLayer` per-pixel transparency + Retina backing-scale sizing). Trackpad pinch-to-zoom and `Ctrl+Click` context menus are supported natively.

### 2. Load any external `.pet.zip` pack or `.glb` character locally
```bash
# Self-contained .pet.zip bundle (macOS / Linux / Windows)
godot --path pet_runtime -- --pet-pack "/path/to/character.pet.zip"

# Or raw .glb + optional physics sidecar
godot --path pet_runtime -- \
  --pet-model "/path/to/character.glb" \
  --pet-physics "/path/to/physics.json" \
  --pet-preset balanced \
  --pet-size 420x520
```

### CLI Flags
- `--pet-model <path.glb>` — Load an external glTF/GLB rigged character directly from disk.
- `--pet-pack <dir-or-zip>` — Load a directory or `.zip` bundle containing `pet.json`, `model.glb`, and optional `physics.json`.
- `--pet-physics <path.json>` / `--pet-physics-key <stem>` — Optional secondary-physics sidecar definition.
- `--pet-anims <a.glb,b.glb>` — Optional comma-separated extra animation GLBs to merge.
- `--pet-anim <name>` — Initial animation clip name.
- `--pet-preset <eco|balanced|high>` — Host performance preset (default: `balanced`).
- `--pet-size <WxH>` — Window dimensions (default: `560x580`).
- `--pet-fps <N>` / `--pet-idle-fps <N>` — Active and idle FPS caps.
- `--pet-max-tex <N>` — Max texture dimension cap on load (`0` = original).
- `--pet-max-passes <N>` — Max extra `next_pass` material layers.
- `--pet-physics-level <off|lite|full>` — Secondary physics budget.
- `--pet-interaction <off|look|full>` — Cursor look-at & touch interaction mode.
- `--pet-upper-body` — Start in close-up portrait framing.
- `--pet-windowed` — Run in a standard decorated window instead of borderless overlay.
- `--pet-ipc-port <port>` — Listen on `127.0.0.1:<port>` for bidirectional NDJSON `AgentStateEvent`, `status_hud`, config patches, and outbound `action` events.
- `--pet-hud-anchor <head_left|head_right|shoulder_left|bottom_center|hidden>` — Override the pluggable Status HUD anchor slot at launch.
- `--pet-hud-script <path.gd>` — Load a custom local GDScript Status HUD plugin (overrides `pet.json["status_hud"]["script"]` and the built-in fallback HUD).
- `--pet-hud-off` — Disable the Status HUD layer.

## Pluggable Status HUD & Custom `.gd` Plugin API

Any `.pet.zip` pack (via `pet.json["status_hud"]`) or local user override (`--pet-hud-script` or IPC `{"type":"config","status_hud":{...}}`) can customize anchor placement or supply a full custom GDScript HUD (`extends Node` or `Control`):

```gdscript
extends Control
signal action_requested(action: String, payload: Dictionary)

func setup(ctx: Dictionary) -> void:
    # ctx: {camera, skeleton, bounds, pack_dir, manifest, window, hud_config}
    pass

func on_status_update(payload: Dictionary) -> void:
    # payload: {type:"status_hud", state, primary:{sessionId,title,agentId,state,summary,needsApproval,workspacePath}, sessions:[...], activeCount, theme}
    pass

func on_config_changed(hud_cfg: Dictionary) -> void:
    pass

func get_interactive_rects() -> Array:
    return [get_global_rect()] if visible else []
```

If a custom script is missing or fails to compile, `PetStatusHud` logs a warning and fails open cleanly to the built-in HUD.

## Controls
- **Hover quickly over cloth/tail/hair:** brush & swish physics
- **Left-drag on outer cloth/tail (or Shift + Left-drag):** grab, pull & release with soft spring tether
- **Left-drag on head:** headpat (head nod + ear wiggle + happy blush)
- **Left-click on cheek / tail / head:** tap reaction
- **Left-drag on body (or Alt + Left-drag / Middle-drag anywhere):** carry pet across your desktop
- **Mouse wheel / macOS trackpad pinch:** adjust zoom
- **Right-click (or `Ctrl+Click` on macOS):** open agent state, daily emotes, preset, framing, and bubble toggle menu
- **`Tab`:** cycle Agent States (`idle → thinking → talking → working → needs_permission → done → error → sleep`)
- **`F`:** toggle Full-Body ↔ Upper-Body framing · **`1/2/3`:** Eco / Balanced / High · **`R`:** reset · **`Esc`:** quit
