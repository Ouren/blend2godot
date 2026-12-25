# Cutscene Pipeline (`blend2godot`)

Offline Blender 4.3–5.1+ -> Godot 4.6 (`GL Compatibility`) pipeline that converts real-time cutscene `.blend` files into sandboxed native Godot `.tscn` scenes under `res://Cutscenes/`, with zero video playback.

## 1. Prerequisites & Local Configuration

Required tools:
- Blender 4.3–5.1+ (tested on 4.3.2 and 5.1.0)
- Godot 4.6.2 (console + GUI binaries)
- Python 3.11+ with `Pillow` and `numpy`

Run the preflight check first:

```powershell
python Tools/CutscenePipeline/blend2godot.py doctor
```

Paths and tool binaries are resolved in `Tools/CutscenePipeline/pipeline_config.py` in this order:
1. Environment variables: `CUTSCENE_DATA_DIR`, `CUTSCENE_STAGING_DIR`, `BLENDER_EXE`, `GODOT_CONSOLE_EXE`, `GODOT_GUI_EXE`
2. Optional local overrides file `Tools/CutscenePipeline/pipeline.local.json` (git-ignored):
   ```json
   {
     "data_dir": "D:/CutsceneData",
     "staging_dir": "D:/CutsceneData/_staging",
     "blender_exe": "C:/Program Files/Blender Foundation/Blender 4.3/blender.exe",
     "godot_console_exe": "C:/Program Files/Godot_v4.6.2-stable/Godot_v4.6.2-stable_win64_console.exe",
     "godot_gui_exe": "C:/Program Files/Godot_v4.6.2-stable/Godot_v4.6.2-stable_win64.exe"
   }
   ```
3. Automatic OS discovery (default data dir: `<project>/CutsceneData`).

- `addons/blend2godot/` provides an optional Godot 4.6 bottom-panel dock (`Project Settings -> Plugins -> blend2godot`) that invokes `blend2godot.py` asynchronously and polls `<staging>/_live_reload.json`.
- `blender_addon/blend2godot_bridge.py` provides a Blender 4.3-5.1+ N-panel for `SUBTITLE:`, `SHAKE:`, and `EVENT:` marker authoring, missing-texture preflight checks, and one-click export.

`blend2godot.py` isolates Godot user data under `<staging>/godot_user` via `APPDATA`/`LOCALAPPDATA` and `XDG_DATA_HOME`/`XDG_CONFIG_HOME`/`XDG_CACHE_HOME`.

---

## 2. CLI Command Reference

| Command | Purpose |
| :--- | :--- |
| `python Tools/CutscenePipeline/blend2godot.py doctor` | Verify Blender, Godot, `PIL`/`numpy`, source `.blend`/`.mp4` files, referenced `res://Assets/...` files, and writable staging |
| `python Tools/CutscenePipeline/blend2godot.py list` | Show all cutscenes with frame count, Blender cache state (`HIT`/`STALE`/`MISSING`), `.tscn` size, ref frame count, and contact sheet status |
| `python Tools/CutscenePipeline/blend2godot.py inspect <CutsceneId_or_blend>` | Dump `.blend` rigs, actions, cameras, lights, materials, and GeoNodes JSON |
| `python Tools/CutscenePipeline/blend2godot.py add <file.blend> [--id <CutsceneId>]` | Inspect a `.blend` and register it in `manifests.json` and `CutsceneCatalog.gd` |
| `python Tools/CutscenePipeline/blend2godot.py convert <CutsceneId\|file.blend\|--all> [--qa] [--force] [--verbose]` | Export from Blender (auto-registering drop-in `.blend` files, cached by SHA-256), import `.glb` AnimationLibraries, and build `.tscn` scenes |
| `python Tools/CutscenePipeline/blend2godot.py watch <CutsceneId\|--all> [--interval 1.0]` | Watch `.blend` files and rules and auto-rebuild cutscenes on save |
| `python Tools/CutscenePipeline/blend2godot.py report <CutsceneId\|--all> [--out path] [--open]` | Generate a self-contained HTML report with budgets, Auto-Actors, Events, and QA wipe comparison |
| `python Tools/CutscenePipeline/blend2godot.py build <CutsceneId\|--all> [--qa] [--verbose]` | Fast Godot-only `.tscn` rebuild from cached staging data (skips Blender export) |
| `python Tools/CutscenePipeline/blend2godot.py extract-refs <CutsceneId\|--all> [--force]` | Extract 1280x720 MP4 reference PNG frames via Blender VSE |
| `python Tools/CutscenePipeline/blend2godot.py qa <CutsceneId\|--all> [--verbose]` | Capture Godot GL Compatibility frames and generate side-by-side contact sheets with Edge IoU & MAE metrics |
| `python Tools/CutscenePipeline/blend2godot.py test` | Run automated Godot runtime contract tests across all cataloged cutscenes, `CutsceneOverlay`, and `CutsceneDebugLauncher` |
| `python Tools/CutscenePipeline/blend2godot.py audit [--verbose] [--strict-sandbox]` | Run orphan scan, scene budget / inline-mesh / stale-texture checks, video-ref scan, launcher smoke boot, and optional git sandbox isolation check |
| `python Tools/CutscenePipeline/blend2godot.py verify-web [--verbose]` | Full release gate: compile cutscene shaders, check 0 video refs, export Web `.pck` and check footprint/leaks, run `--main-pack` smoke boot, orphan scan, and launcher check |

---

## 3. Artist Workflow: Adding or Updating a Cutscene

1. Place the `.blend` (and optional ground-truth `.mp4` render) in `CUTSCENE_DATA_DIR`.
2. Add or update the cutscene entry in `Tools/CutscenePipeline/manifests.json` (`blend`, `mp4`, `fps`, `frame_start`, `frame_end`, `exclude_collections`, `sky_texture`, `world_bg_color`, `ambient_energy`, `actors`, `fade_objects`).
3. Run inspection and full conversion with QA:
   ```powershell
   python Tools/CutscenePipeline/blend2godot.py inspect <CutsceneId>
   python Tools/CutscenePipeline/blend2godot.py convert <CutsceneId> --qa
   ```
4. Inspect `<staging>/qa_sheets/<CutsceneId>_contact_sheet.png` (left = MP4 target, middle = Godot OpenGL3 Compatibility, right = normalized diff).
5. Run release gates before committing:
   ```powershell
   python Tools/CutscenePipeline/blend2godot.py audit
   python Tools/CutscenePipeline/blend2godot.py verify-web
   ```

---

## 4. Fast Iteration Tips

- **`build` vs `convert` vs `convert --force`**:
  - Edited `material_rules.json` (keys not hashed for export), `cutscene_scene_compiler.gd`, `build_cutscene_scenes.gd`, `CutsceneController.gd`, shaders, or non-fade `manifests.json` shader settings? Run **`build <CutsceneId> --qa`** to rebuild Godot scenes in seconds without re-running Blender.
  - Note: `compute_export_hash` invalidates Blender export when the `.blend`, `manifests[cid]`, `export_cutscene.py`, `cutscene_math_contract.py`, or any export-relevant `material_rules.json` key (`fade_materials`, `fog_material_patterns`, `rig_catalog`, `enemy_catalog`, `default_material_mode`, `props_export_image_format`, `point_light_energy_scale`, `exact_or_prefix_rules`, `asset_scan_dirs`) changes.
  - Edited the `.blend` file? Run **`convert <CutsceneId> --qa`** (`convert` detects the new `.blend` SHA-256 automatically; pass `--force` to bypass the cache explicitly).
- **`--verbose`**: Pass `--verbose` to `convert`, `build`, `qa`, or `verify-web` to see unfiltered Godot `Scale Bounds` and capture logs.

---

## 5. Repo Asset Reuse & Web Budgets

Cutscenes reuse existing game project assets wherever matching models/textures/audio exist via `rig_catalog`, `enemy_catalog`, `shared_textures`, `repo_mesh_replacements`, and `Assets/SFX/` (configured in `Tools/CutscenePipeline/material_rules.json`). Never copy raw `.glb` sources manually into `Cutscenes/`—anim-only `.glb`s live in `Cutscenes/Animations/` and are excluded from Web PCK exports via `export_presets.cfg`.

Enforced Web & scene budgets:
- Each `.tscn` scene: `<= 100 KB` (`0` inline `ArrayMesh` sub-resources)
- Director `Animation` + imported actor `AnimationLibrary` `.res`: `<= 1228 KB` (`1.2 MB`) per cutscene
- Cutscene shaders live in `Cutscenes/Shaders/` (`10` GL Compatibility / WebGL2 shaders registered in `shader_registry`)
- Total compiled `Cutscenes/` Web PCK runtime footprint: `<= 10.0 MB`
- Video dependencies (`VideoStreamPlayer`, `.mp4`, `.ogv`, `.webm`) in `Cutscenes/`: `0`

---

## 6. Previewing in Godot & Gameplay Integration

Open `res://Cutscenes/Debug/CutsceneDebugLauncher.tscn` (`F6` in Godot) to interactively test all cutscenes:
- **UI**: Select any cutscene, toggle `Test via CutsceneOverlay`, Pause/Resume/Replay, Restart, Stop, or scrub the timeline slider.
- **Keyboard shortcuts** (when `CutsceneOverlay` is hidden):
  - `Space`: Play / Pause / Resume / Replay
  - `R`: Restart active cutscene
  - `Left` / `Right`: Step 1 frame (`±1/60s`; hold `Shift` for `±0.5s`)
  - `1`–`9`: Launch cataloged cutscenes `1`–`9`

To trigger a cutscene inside gameplay without modifying cutscene scenes:
- Instance `res://Cutscenes/Runtime/CutsceneOverlay.tscn` (`CutsceneOverlay`), call `play_cutscene("res://Cutscenes/Scenes/<CutsceneId>.tscn", "<CutsceneId>")`, and await `cutscene_completed(cutscene_id, was_skipped)`.
