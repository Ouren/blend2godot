---
name: blend2godot-cutscenes
description: >-
  Converts Blender 4.3+ cutscene .blend files into sandboxed, real-time 60 FPS Godot 4.6
  (GL Compatibility) scenes reusing repo rigs, anim-only GLBs, and shaders. Use when installing
  the blend2godot toolkit into a Godot project, inspecting or exporting .blend timelines, configuring
  manifests/material rules, or fixing Blender-to-Godot rig, shader, or crowd batching mismatches.
---

# Converting Blender Cutscenes to Real-Time 60 FPS Godot Scenes

Convert authored `.blend` timelines into deterministic, video-free `CutsceneController` scenes under `res://Cutscenes/` with zero edits to gameplay code.

## Workflow

1. **Bootstrap and preflight** (if `Tools/CutscenePipeline/blend2godot.py` is absent in the target project):
   - Install via `python <kit>/install.py --target <project_root>` (also installs `addons/blend2godot/`; pass `--no-addon` to skip). For Blender authoring, install `blender_addon/blend2godot_bridge.py` in Blender 4.3-5.1+.
   - Configure `Tools/CutscenePipeline/pipeline.local.json` (`data_dir`, `staging_dir`, `blender_exe`, `godot_console_exe`, `godot_gui_exe`) and add `Tools/*,*.mp4,*.blend,*.json` to the Web export `exclude_filter` in `export_presets.cfg`.
   - Run `python Tools/CutscenePipeline/blend2godot.py doctor`. Criterion: every tool, directory, and `res://Assets/` check reports PASS.

2. **Inspect `.blend` sources directly**:
   - Run `python Tools/CutscenePipeline/blend2godot.py inspect <CutsceneId_or_blend>` and `audit_packed_textures.py` against every source `.blend`.
   - Record exact object names, active/excluded collections, canonical rig bone parity (`>= 0.90`), camera cuts/FOVs, light energies, morph targets, and unpacked missing image paths before authoring config. Criterion: every armature, GeoNodes parent, camera, and missing external texture is accounted for.

3. **Configure manifests, material rules, and catalog**:
   - Edit `Tools/CutscenePipeline/manifests.json` (`blend`, `mp4`, `fps`, `frame_start`, `frame_end`, `exclude_collections`, `actors`, `fade_objects`, optional `sky_bake`), `material_rules.json` (`rig_catalog`, `enemy_catalog`, `shared_textures`, `repo_mesh_replacements`, `crowd_lod_specs`), and `Cutscenes/Runtime/CutsceneCatalog.gd`.
   - Reuse existing repository `.glb` character rigs, environment meshes, noise/water textures, and `SFX` streams; assign custom animations via 60 FPS anim-only `<id>_<rig>_Anim.glb` `AnimationLibrary` sidecars.
   - Generate per-species 2×2 variant atlases when batching multi-color enemy crowds (`python Tools/CutscenePipeline/bake_enemy_atlases.py`), then run Godot `--import`.

4. **Convert from `.blend` and build**:
   - Run `python Tools/CutscenePipeline/blend2godot.py convert <CutsceneId|--all> --qa` whenever `.blend`, `export_cutscene.py`, `manifests.json`, or `material_rules.json["fade_materials"]` changed.
   - Run `python Tools/CutscenePipeline/blend2godot.py build <CutsceneId|--all> --qa` for fast Godot-only rebuilds after editing shaders, non-fade `material_rules.json`, or compiler scripts. Criterion: `.tscn <= 100 KB`, combined animations `<= 1228 KB`, `0` shader compile errors, and all contact sheets generated.

5. **Run QA parity and Web release checks**:
   - Activate `blend2godot-qa-parity` for contact-sheet visual diff diagnosis, 3-run uncapped 60 FPS profiling, and `test` / `audit` / `verify-web`.

## Guardrails

- Isolate cutscene files under `Cutscenes/`, `Tools/CutscenePipeline/`, and `export_presets.cfg` exclude filters so gameplay scripts remain untouched.
- Omit `class_name` from `Tools/CutscenePipeline/*.gd` (only `pipeline_paths.gd` declares one) and keep `Cutscenes/Runtime/` free of `res://Tools/` references so exported builds work when `Tools/*` is excluded.
- Replace any `return;` inside `.gdshader` `fragment()` with `if / else` blocks (forbidden in Godot Shading Language).
- Invoke Godot CLI scripts via `pipeline_config.godot_env()` on Windows to prevent user-dir permission crashes (`0xC0000005`).
- Run `export_cutscene.py` (`convert`) directly from `.blend` files rather than guessing camera shifts, FOVs, `Principled BSDF` emission strengths, or `ColorRamp` stops from thumbnails.

## Disclosed Technical References

- Read [references/math-and-rigs.md](references/math-and-rigs.md) when debugging Blender-to-Godot axis transforms (`C_B2G`), negative-scale mirrored props, telephoto camera drift, anim-only GLB import parity, or bone-attached prop lag.
- Read [references/shaders-and-vfx.md](references/shaders-and-vfx.md) when aligning `GL Compatibility` sRGB/linear toon shadows, compressed noise maps, `Principled BSDF` emissive ramps, baked equirectangular skies, or WebGL2 water/cloud ports.
- Read [references/crowd-batching.md](references/crowd-batching.md) when draw calls, triangle counts, or CPU frame times exceed budget on large enemy crowds (2×2 variant atlases, shared-delta GeoNodes merging, impostor LODs, 16-float `MultiMesh.buffer` stride, `O(1)` track hints).
