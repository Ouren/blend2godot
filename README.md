# blend2godot

[![CI](https://github.com/Ouren/blend2godot/actions/workflows/ci.yml/badge.svg)](https://github.com/Ouren/blend2godot/actions/workflows/ci.yml)

Offline **Blender 4.3+ to Godot 4.6 (`GL Compatibility` / WebGL2)** cutscene conversion pipeline, sandboxed 60 FPS runtime, custom shaders, visual QA parity harness, and Antigravity agent skills.

`blend2godot` converts authored `.blend` cutscene timelines into native Godot `.tscn` scenes under `res://Cutscenes/` with zero video playback (`VideoStreamPlayer`, `.mp4`, `.ogv`, `.webm`), keeping gameplay code untouched.

---

## How It Works

1. **Stage 1 — Blender Export (`export_cutscene.py`)**
   Evaluates `.blend` timelines across Blender 4.3–5.1+ (legacy and slotted Actions), camera cuts/FOVs, lights, bone-parented props, material node parameters, Geometry Nodes instances, **timeline markers** (`SUBTITLE:`, `SHAKE:`, `EVENT:`/`SIGNAL:`), self-contained rigged **Auto-Actors**, and VSE audio cues into staging JSON + `.glb` sidecars.
2. **Stage 2 — Godot Cutscene Scene Compiler (`cutscene_scene_compiler.gd` & `build_cutscene_scenes.gd`)**
   `CutsceneSceneCompiler` compiles a single **Cutscene Timeline** with its exported props, **Auto-Actors** (skeleton + blendshapes), **Cutscene Events**, and rules into a validated, Web-budgeted **Cutscene Scene** (compressed `Animation` resources, typed `CutsceneConfig` `.res` configs, batched `MultiMesh` / billboard impostor crowds, and `.tscn` scenes under `res://Cutscenes/Scenes/`), returning a structured `CompileResult` consumed by both the thin `build_cutscene_scenes.gd` CLI adapter and synthetic headless tests.
3. **Stage 3 — Sandboxed Runtime (`CutsceneController` & `CutsceneOverlay`)**
   Drives deterministic 60 FPS playback, camera switching, analytical scrub-safe `SHAKE:` camera shake, camera Depth-of-Field (`CameraAttributesPractical`), optional cinematic letterboxing, `AnimationLibrary` clips, `CutsceneBoneRig` attachments, material swaps, shader `cutscene_time`, timed `cutscene_event` signals, built-in subtitles (`SubtitlePanel`, optional `translate_subtitles`), and audio cues without touching `res://Tools/` or reading `.json` files at runtime.

---

## Requirements

- **Blender**: 4.3–5.1+ (tested on Blender 4.3.2 and 5.1.0)
- **Godot**: 4.6+ (`console` and `GUI` binaries, `GL Compatibility` renderer)
- **Python**: 3.11+ with `numpy` and `Pillow`

---

## Quick Install & Upgrade

Clone this repository and run `install.py` against any Godot 4 project root:

```powershell
git clone https://github.com/Ouren/blend2godot.git
cd blend2godot

# Fresh install into a Godot 4 project
python install.py --target C:\Path\To\YourGodotProject

# Preview changes without modifying files
python install.py --target C:\Path\To\YourGodotProject --dry-run

# Upgrade toolkit scripts/shaders while preserving project manifests, material rules, and catalog
python install.py --target C:\Path\To\YourGodotProject --upgrade
```

`install.py` copies:
- `pipeline/` -> `Tools/CutscenePipeline/`
- `runtime/` -> `Cutscenes/Runtime/`
- `debug/` -> `Cutscenes/Debug/`
- `shaders/` -> `Cutscenes/Shaders/`
- `addons/blend2godot/` -> `addons/blend2godot/` (skip with `--no-addon`)
- Starter templates (`manifests.json`, `material_rules.json`, `pipeline.local.example.json`, `CutsceneCatalog.gd`) when absent, plus `Cutscenes/{Actors,Animations,Data,Props,Scenes,Textures}`.

### Local Paths & Web Export Exclusions

1. Configure source `.blend` (and optional `.mp4`) and tool paths via environment variables (`CUTSCENE_DATA_DIR`, `CUTSCENE_STAGING_DIR`, `BLENDER_EXE`, `GODOT_CONSOLE_EXE`, `GODOT_GUI_EXE`) or copy `Tools/CutscenePipeline/pipeline.local.example.json` to `Tools/CutscenePipeline/pipeline.local.json`:
   ```json
   {
     "data_dir": "C:/Path/To/CutsceneData",
     "staging_dir": "C:/Path/To/CutsceneData/_staging",
     "blender_exe": "C:/Program Files/Blender Foundation/Blender 4.3/blender.exe",
     "godot_console_exe": "C:/Program Files/Godot_v4.6.2-stable/Godot_v4.6.2-stable_win64_console.exe",
     "godot_gui_exe": "C:/Program Files/Godot_v4.6.2-stable/Godot_v4.6.2-stable_win64.exe"
   }
   ```
   Defaults if unset: `<ProjectRoot>/CutsceneData` (`_staging` inside it) and automatic OS binary discovery.
2. Exclude pipeline-only files from your Web preset in `export_presets.cfg`:
   ```text
   exclude_filter="Tools/*,*.mp4,*.blend,*.json,Cutscenes/Animations/*.glb"
   ```

To generate a self-contained 1-second rigged PBR sample `.blend` (with a waving 2-bone Auto-Actor, animated shape key, subtitle, and event marker) and convert it in one command with zero config:

```powershell
blender --background --factory-startup --python examples/generate_sample_blend.py -- C:\Path\To\YourGodotProject\CutsceneData\Intro_01.blend
python Tools/CutscenePipeline/blend2godot.py convert CutsceneData\Intro_01.blend
```

---

## Configuration

All project-specific conventions live in three files inside your Godot project (never overwritten on `--upgrade`):

- **`Tools/CutscenePipeline/manifests.json`** ([template](templates/manifests.example.json)):
  Per-cutscene `blend`, optional `mp4` (only required for `extract-refs`, `qa`, and `bake-skies`), `fps`, `frame_start`, `frame_end`, `unhide_collections`, `exclude_collections`, `sky_texture`, optional `sky_bake` (`enabled`, `preset`, `dense_intro_frames`, `speedline_mask_until`, `percentile`), `world_bg_color`, `ambient_energy`, `actors` (with optional per-actor `shading_mode`: `"pbr"` or `"toon"`), `form_swaps`, `fade_objects`, and `crowd_prefix`.
- **`Tools/CutscenePipeline/material_rules.json`** ([template](templates/material_rules.example.json)):
  - `default_material_mode`: `"pbr"` (default — preserves standard glTF `StandardMaterial3D` and packed textures) or `"toon"` (opt-in cel-shaded conversion).
  - `audio_bus`: target Godot audio bus for VSE cues (defaults to `"Master"`).
  - `point_light_energy_scale`: scale factor for non-SUN Blender lights (defaults to `0.001`).
  - `asset_scan_dirs`: optional extra repository directories scanned alongside `Assets/` and `Art/` (preserving on-disk casing).
  - `rig_catalog`: hero/enemy rig GLB paths (`model_glb`, `anim_glb`), `skeleton_path`, `mesh_prefixes`, `morph_targets`, `form_detection_rules`, `form_mesh_suffixes`, `material_candidates`, `body_textures`, `face_textures`, `form_rim_colors`, `form_swap_triggers`, and `strip_end_bones`.
  - `enemy_catalog`: species keywords, `actor_scene`, `morph_mesh`, `proxy_prefix`, `variant_atlas`, `atlas_row`, `material_candidates`, and color `variants`.
  - `shared_textures`: optional `res://` paths for `noise_perlin`, `noise_voronoi`, `water_tile`, `water_deep`, and `water_wave`.
  - `repo_mesh_replacements`: rules mapping Blender node names to reusable repository `.glb` meshes (`equals`, `startswith`, `equals_or_prefix`, `contains` with `exact`, `aabb_scale`, or `sky_neg_radius`).
  - `exact_or_prefix_rules`, `vfx_overrides`, `texture_fallbacks`, `alpha_scissor_material_patterns`, `crowd_tints`, `crowd_haze`, `crowd_lod_specs`, `forbidden_scene_tokens`, and `shader_registry`.
- **`Cutscenes/Runtime/CutsceneCatalog.gd`** ([template](templates/CutsceneCatalog.example.gd)):
  Canonical IDs, display labels, and scene paths used by the runtime, debug launcher, and `doctor` check.

---

## CLI Reference

Run commands from your Godot project root via `Tools/CutscenePipeline/blend2godot.py`:

| Command | Purpose |
| :--- | :--- |
| `python Tools/CutscenePipeline/blend2godot.py doctor` | Verify Blender, Godot, `numpy`/`Pillow`, source `.blend`/`.mp4` files, `res://Assets/` refs, catalog sync, and writable staging |
| `python Tools/CutscenePipeline/blend2godot.py list` | List cutscenes with frame counts, SHA-256 export cache state, `.tscn` size, reference frame count, and QA sheet status |
| `python Tools/CutscenePipeline/blend2godot.py inspect <CutsceneId_or_blend>` | Inspect `.blend` armatures, canonical bone parity, actions, cameras, and materials as JSON |
| `python Tools/CutscenePipeline/blend2godot.py add <file.blend> [--id <CutsceneId>]` | Inspect a `.blend` and non-destructively register it in `manifests.json` and `CutsceneCatalog.gd` |
| `python Tools/CutscenePipeline/blend2godot.py convert <CutsceneId\|file.blend\|--all> [--qa] [--force] [--verbose]` | Export from Blender (auto-registering drop-in `.blend` files, cached by SHA-256), run Godot `--import`, and build `.tscn` scenes |
| `python Tools/CutscenePipeline/blend2godot.py watch <CutsceneId\|--all> [--interval 1.0]` | Watch `.blend` files and rules and auto-rebuild cutscenes on save |
| `python Tools/CutscenePipeline/blend2godot.py report <CutsceneId\|--all> [--out path] [--open]` | Generate a self-contained HTML report with budget bars, Auto-Actors, Events, and QA wipe comparison |
| `python Tools/CutscenePipeline/blend2godot.py build <CutsceneId\|--all> [--qa] [--verbose]` | Rebuild `.tscn` scenes from cached staging data without re-running Blender |
| `python Tools/CutscenePipeline/blend2godot.py extract-refs <CutsceneId\|--all> [--force]` | Extract 1280x720 RGB reference PNGs from `.mp4` renders via Blender VSE |
| `python Tools/CutscenePipeline/blend2godot.py qa <CutsceneId\|--all> [--verbose]` | Capture Godot OpenGL3 Compatibility frames and generate `MP4 \| Godot \| 1.5x Abs Diff` contact sheets with `EdgeIoU` and `MAE` |
| `python Tools/CutscenePipeline/blend2godot.py bake-skies <CutsceneId\|--all> [--force]` | Bake 2048x1024 equirectangular sky textures from `.mp4` frames using Godot sky-visibility masks |
| `python Tools/CutscenePipeline/blend2godot.py profile <CutsceneId\|--all> [--check]` | Profile uncapped OpenGL3 (1280x720) and headless CPU frame times, draw calls, and triangle counts |
| `python Tools/CutscenePipeline/blend2godot.py test` | Run Python unit tests plus Godot runtime and synthetic `CutsceneSceneCompiler` seam tests (`test_cutscene_runtime.gd`) |
| `python Tools/CutscenePipeline/blend2godot.py audit [--verbose] [--strict-sandbox]` | Verify zero orphans under `Cutscenes/`, `.tscn` budgets, `0` inline `ArrayMesh` blocks, `0` video refs, launcher smoke boot (and fail on unrelated git edits with `--strict-sandbox`) |
| `python Tools/CutscenePipeline/blend2godot.py verify-web [--verbose]` | Compile shaders, verify `0` video refs, export a temporary Web `.pck`, check leaks/footprint, and smoke-boot with `--main-pack` |

Additional helper scripts in `Tools/CutscenePipeline/`:
- `audit_packed_textures.py`: inspect `.blend` image dependencies for unpacked/missing textures (`packed=False`).
- `bake_enemy_atlases.py`: pack 2x2 per-species variant atlases from `enemy_catalog`.
- `bake_crowd_lods.py`: decimate and normalize posed crowd LOD `.glb` meshes inside Blender from `crowd_lod_specs`.
- `bake_enemy_impostors.gd`: render billboard impostor atlases (`TEX_Enemy_Impostor_Atlas.png`) and `enemy_impostor_quad.res` in Godot.

---

## Gameplay Integration & Debug Launcher

### Playing a Cutscene in Gameplay

Instance `res://Cutscenes/Runtime/CutsceneOverlay.tscn` (`CutsceneOverlay`), start playback, and await `cutscene_completed`:

```gdscript
const CUTSCENE_OVERLAY_SCENE := preload("res://Cutscenes/Runtime/CutsceneOverlay.tscn")

func play_story_cutscene(cutscene_id: String) -> void:
	var overlay := CUTSCENE_OVERLAY_SCENE.instantiate() as CutsceneOverlay
	add_child(overlay)
	var scene_path := CutsceneCatalog.scene_path_for(cutscene_id)
	if overlay.play_cutscene(scene_path, cutscene_id):
		var result: Array = await overlay.cutscene_completed
		var _finished_id: String = str(result[0])
		var _was_skipped: bool = bool(result[1])
	overlay.queue_free()
```

### Timeline Markers, Camera Shake, DoF & Letterboxing

Author timed cues directly as Blender timeline markers:
- `SUBTITLE: Speaker | Text | 2.5s` (trailing `s` optional; emits `subtitle_changed` and renders in `SubtitlePanel`; set `CutsceneController.translate_subtitles = true` to pass speaker/text through `tr()`)
- `SHAKE: 0.35 | 0.6s` (intensity clamped to `0..5`, duration `0.05..10s`, default `0.45s`; deterministic, scrub-safe quadratic trauma offset on the active `Camera3D`)
- `EVENT: door_open | power=2` (emits `cutscene_event(name, payload)` and supports `CutsceneController.jump_to_event("door_open")`)

Additional runtime options:
- **Letterboxing**: `CutsceneOverlay.set_letterbox(0.1)` (or export `letterbox_height` in `0.0..0.25`) toggles black top/bottom bars behind subtitles and the skip bar.
- **Depth of Field**: Blender camera DoF (`use_dof = True`) exports `focus_distance` and `fstop` and compiles to `CameraAttributesPractical` (renders on Forward+/Mobile; degrades gracefully with a benign warning on `GL Compatibility`).

### Editor Integrations

- **Godot 4.6 Plugin (`addons/blend2godot/`)**: Installed by default with `install.py` (skip with `--no-addon`). Enable **Project Settings -> Plugins -> blend2godot** to open the bottom-panel `Cutscenes` dock with Refresh, Convert, Rebuild, Inspect, Report, Test, Open Scene, async CLI execution, and `Auto-reload` polling `<staging>/_live_reload.json`.
- **Blender 4.3–5.1+ Bridge Add-on (`blender_addon/`)**: Install `blender_addon/blend2godot_bridge.py` (extension metadata in `blender_addon/blender_manifest.toml`) to get the `View3D > Sidebar > blend2godot` panel with scene preflight checks (frame range/FPS, cameras, armatures, VSE strips, missing external textures), one-click `SUBTITLE:` / `SHAKE:` / `EVENT:` marker operators, and non-blocking `Export to Godot`.

### Interactive Debug Launcher

Run `res://Cutscenes/Debug/CutsceneDebugLauncher.tscn` (`F6` in the Godot editor) to launch cataloged scenes standalone or via `CutsceneOverlay`, pause/resume/replay, scrub the timeline, or step frame by frame at 60 FPS (`Space` play/pause/replay, `R` restart, `Left`/`Right` step, `1`-`9` launch).

---

## Shaders Included

All 10 shaders in `shaders/` target Godot 4.6 `GL Compatibility` (WebGL2-safe, no early `return;` inside `fragment()`):

| Shader | Purpose |
| :--- | :--- |
| `cutscene_toon.gdshader` | Stepped toon lighting with linear-space shadow mixing, Fresnel rim curve, variant atlas indexing, iris unshading/recoloring, and ocean/noise ramp modes |
| `cutscene_vfx_uber.gdshader` | Premultiplied alpha/additive VFX shader with Perlin/Voronoi noise dissolve, radial twist, Fresnel emission, aura mode, and camera-wrapped rain streaks |
| `cutscene_multimesh_fx.gdshader` | Instanced `MultiMesh` toon crowd shader with 2x2 `variant_atlas` UV indexing (`INSTANCE_CUSTOM.w`), tinting, and atmospheric haze |
| `cutscene_impostor_fx.gdshader` | View-aligned billboard impostor shader for distant crowds with atlas grid indexing and subtle idle bobbing |
| `cutscene_toon_water.gdshader` | Dual-scrolling stylized water shader with wave vertex displacement and foam masking |
| `cutscene_cloud_shader.gdshader` | Layered scrolling dual-noise cloud shader with offset self-shadowing |
| `cutscene_sky_blender.gdshader` | Sky dome shader supporting Day, Evening, Night presets and seam-free equirectangular baked sky sampling |
| `cutscene_planet_blender.gdshader` | Procedural or baked-texture planet surface shader with cloud streaks and atmospheric rim glow |
| `cutscene_portal_blender.gdshader` | Animated radial swirl portal shader with noise distortion |
| `cutscene_space_blender.gdshader` | Procedural or baked deep-space starfield and nebula backdrop shader |

---

## Enforced Budgets & Release Gates

`CutsceneSceneCompiler` (`build_cutscene_scenes.gd`), `blend2godot.py audit`, `blend2godot.py profile --check`, and `blend2godot.py verify-web` enforce:

- `.tscn` scene size: `<= 100 KB` with `0` inline `ArrayMesh` sub-resources
- Combined animations (`director_anim + cam_anim + imported_libs`): `<= 1.2 MB` (`1228 KB`) per cutscene
- Compiled `Cutscenes/` footprint inside Web `.pck`: `<= 10.0 MB` (with `Tools/*`, `.mp4`, `.blend`, `.json`, and `Cutscenes/Animations/*.glb` excluded)
- Video dependencies under `Cutscenes/`: `0`
- Unreferenced files under `Cutscenes/`: `0` (`ORPHANS=0`)
- Runtime isolation: `0` references to `res://Tools/` inside `runtime/` or `debug/`

---

## Repository Layout

| Path | Contents |
| :--- | :--- |
| [install.py](install.py) | Installs or upgrades the toolkit inside a target Godot 4 project |
| [GLOSSARY.md](GLOSSARY.md) | Canonical domain terminology (`Cutscene Scene Compiler`, `Cutscene Timeline`, `Cutscene Scene`, `Cutscene Event`, `Auto-Actor`) |
| [examples/](examples/) | Day-0 sample generator (`generate_sample_blend.py`) |
| [pipeline/](pipeline/) | Python CLI, Blender exporter, `CutsceneSceneCompiler` + thin CLI adapter, stage modules, QA diff/capture, profiler, and test suites |
| [runtime/](runtime/) | `CutsceneController`, `CutsceneOverlay`, `CutsceneCatalog`, `CutsceneShading`, `CutsceneBoneRig`, and typed `Config/` resources |
| [addons/blend2godot/](addons/blend2godot/) | Optional Godot 4.6 EditorPlugin bottom-panel dock with async CLI actions and `_live_reload.json` auto-reload |
| [blender_addon/](blender_addon/) | Blender 4.3–5.1+ sidebar extension for timeline markers, preflight checks, and one-click export |
| [debug/](debug/) | `CutsceneDebugLauncher.tscn` and `CutsceneDebugLauncher.gd` |
| [shaders/](shaders/) | 10 `GL Compatibility` / WebGL2 `.gdshader` files |
| [templates/](templates/) | Starter `manifests.example.json`, `material_rules.example.json`, `pipeline.local.example.json`, and `CutsceneCatalog.example.gd` |
| [skills/](skills/) | Antigravity agent skills (`blend2godot-cutscenes`, `blend2godot-qa-parity`) and technical reference guides |
| [plugin.json](plugin.json) | Antigravity plugin metadata |
| [.github/workflows/ci.yml](.github/workflows/ci.yml) | Cross-platform Python syntax and unit-test CI workflow |

---

## Antigravity Agent Skills

Register or clone this repository as an Antigravity plugin (`plugin.json`) or workspace skill source. Included skills:
- [`blend2godot-cutscenes`](skills/blend2godot-cutscenes/SKILL.md): installation, `.blend` inspection, manifest/material configuration, anim-only `.glb` reuse, plus reference guides on [math & rigs](skills/blend2godot-cutscenes/references/math-and-rigs.md), [shaders & VFX](skills/blend2godot-cutscenes/references/shaders-and-vfx.md), and [crowd batching](skills/blend2godot-cutscenes/references/crowd-batching.md).
- [`blend2godot-qa-parity`](skills/blend2godot-qa-parity/SKILL.md): MP4-vs-Godot contact-sheet parity triage (`EdgeIoU`/`MAE`), 3-run uncapped 60 FPS profiling, and release gates (`test`, `doctor`, `audit`, `verify-web`).

---

## Testing & CI

Run the standalone Python contract, installer, config, shader, and hygiene tests from the repository root:

```powershell
python -m unittest discover -s pipeline -p "test_*.py" -v
```

[ci.yml](.github/workflows/ci.yml) runs `py_compile` across `install.py`, `pipeline/*.py`, `examples/*.py`, and `blender_addon/*.py` followed by the `unittest` suite on both `ubuntu-latest` and `windows-latest` (Python 3.11) on every push to `main` and pull request.

---

## License

[MIT](LICENSE)
