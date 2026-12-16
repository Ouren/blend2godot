# blend2godot-cutscenes

Portable **Blender 4.3+ to Godot 4.6 (`GL Compatibility`)** pipeline, real-time 60 FPS runtime, WebGL2-safe toon/VFX/crowd shaders, visual QA contact-sheet harness, and **Antigravity agent skills** for converting `.blend` cutscenes into sandboxed native Godot `.tscn` scenes without video playback.

## Repository Layout

| Path | Purpose |
| :--- | :--- |
| `pipeline/` | CLI (`blend2godot.py`), Blender exporter (`export_cutscene.py`), Godot scene compiler, math contract tests, profiler, Web `.pck` verifier |
| `runtime/` | Sandboxed 60 FPS `CutsceneController`, `CutsceneOverlay`, `CutsceneCatalog`, `CutsceneShading`, `CutsceneBoneRig`, and typed `Config/` resources |
| `debug/` | Interactive `CutsceneDebugLauncher` scene (`Play/Pause`, scrubbing, frame stepping at 60 FPS, overlay toggle) |
| `shaders/` | 10 GL Compatibility / WebGL2 shaders (`cutscene_toon`, `cutscene_vfx_uber`, `cutscene_multimesh_fx`, `cutscene_impostor_fx`, `cutscene_toon_water`, `cutscene_cloud_shader`, `cutscene_sky_blender`, `cutscene_planet_blender`, `cutscene_portal_blender`, `cutscene_space_blender`) |
| `templates/` | Starter `manifests.example.json`, `material_rules.example.json` (data-driven `rig_catalog`, `enemy_catalog`, `shared_textures`, `repo_mesh_replacements`, `crowd_lod_specs`), `pipeline.local.example.json`, `CutsceneCatalog.example.gd` |
| `skills/` | Antigravity agent skills (`blend2godot-cutscenes`, `blend2godot-qa-parity`) + technical references |
| `plugin.json` | Antigravity plugin manifest for bundling the toolkit skills |
| `install.py` | Installer/upgrader targeting any Godot 4 project |

## Quick Install Into a Godot 4 Project

```powershell
python install.py --target C:\Path\To\YourGodotProject
# Later updates (preserves your manifests.json, material_rules.json, CutsceneCatalog.gd):
python install.py --target C:\Path\To\YourGodotProject --upgrade
```

Requirements: Blender 4.3+, Godot 4.6 (`console` + `GUI`), Python 3.11+ with `numpy` and `Pillow`.

Configure paths via environment variables (`CUTSCENE_DATA_DIR`, `CUTSCENE_STAGING_DIR`, `BLENDER_EXE`, `GODOT_CONSOLE_EXE`, `GODOT_GUI_EXE`) or `Tools/CutscenePipeline/pipeline.local.json`, and exclude `Tools/*,*.mp4,*.blend,*.json` in your Web export preset (`export_presets.cfg`).

## Workflow Commands

```powershell
python Tools/CutscenePipeline/blend2godot.py doctor
python Tools/CutscenePipeline/blend2godot.py inspect MyCutscene.blend
python Tools/CutscenePipeline/blend2godot.py convert --all --qa
python Tools/CutscenePipeline/blend2godot.py build --all --qa
python Tools/CutscenePipeline/blend2godot.py profile --all --check
python Tools/CutscenePipeline/blend2godot.py test
python Tools/CutscenePipeline/blend2godot.py audit
python Tools/CutscenePipeline/blend2godot.py verify-web
```

## Using the Agent Skills (Antigravity)

Install or clone this repo as a plugin/workspace skill source. Two model-invoked skills are included:
- `blend2godot-cutscenes`: guides installation, `.blend` inspection, manifest/material authoring, anim-only `.glb` reuse, shader/transform parity, and enemy MultiMesh batching.
- `blend2godot-qa-parity`: guides MP4-vs-Godot contact-sheet diffing (`EdgeIoU`/`MAE`), 3-run uncapped 60 FPS WebGL2 profiling, and release gating (`test`, `audit`, `verify-web`).

Run pure-Python contract & hygiene tests standalone inside this repo (also run automatically via `.github/workflows/ci.yml`):

```powershell
python -m unittest discover -s pipeline -p "test_*.py" -v
```
