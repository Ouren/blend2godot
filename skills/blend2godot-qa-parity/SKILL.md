---
name: blend2godot-qa-parity
description: >-
  Verifies Blender-to-Godot cutscene visual parity (MP4 vs Godot contact sheets) and 60 FPS Web
  performance budgets. Use when comparing rendered Godot scenes against MP4 targets, diagnosing
  Abs Diff contact-sheet regressions, profiling uncapped OpenGL3/headless frame times, or gating Web PCK releases.
---

# Cutscene Visual QA Parity & 60 FPS Release Gating

Measure visual fidelity and uncapped frame time directly against ground-truth MP4 renders and Godot `GL Compatibility` captures before shipping.

## Workflow

1. **Generate titled QA contact sheets**:
   - Run `python Tools/CutscenePipeline/blend2godot.py build --all --qa` (or `convert --all --qa` after `.blend` or exporter changes).
   - `extract_mp4_refs.py` extracts 1280×720 RGB frames (`fit_method='FIT'`, `Standard` view transform); `capture_cutscene_qa.gd` seeks deterministically in Godot OpenGL3 Compatibility; `diff_cutscene_qa.py` emits 16-row `MP4 | Godot | 1.5x Abs Diff` sheets with `EdgeIoU` and `MAE`.
   - Optionally generate `python Tools/CutscenePipeline/blend2godot.py report --all` for a self-contained HTML summary (budgets, timeline marker bar, missing external textures, and Before/After wipe).
   - Visually inspect every generated `*_contact_sheet.png`. Criterion: every row renders cleanly with `0` blank/corrupt frames and no unplanned color, pose, or eye/face artifacts.

2. **Triage `Abs Diff` by root cause**:
   - Inspect failing timestamps directly in the source `.blend` (`blender --background --python-expr`) rather than tuning blind scalars.
   - Check in order: (a) object/camera world transform parity (`world_to_camera_view`), (b) unpacked missing `.png` dependencies (`packed=False`), (c) GL Compatibility linear-vs-sRGB uniform mismatches in `cutscene_toon.gdshader`, (d) Perlin noise dynamic-range compression or HDR ramp clamping in VFX shaders, and (e) accidental `crowd_haze` or `variant_atlas` name collisions.

3. **Benchmark uncapped 60 FPS performance (3 consecutive runs)**:
   - Run `python Tools/CutscenePipeline/blend2godot.py profile --all --check` **three times** on the same machine (`--disable-vsync --max-fps 0` on OpenGL3 Compatibility 1280×720 + headless `step_playback` CPU).
   - Compare Draws, Triangles, OpenGL3 `avg`/`p95`, and Headless CPU `avg`/`p95` across all 3 runs. Criterion: `0` `PERF CHECK FAIL` lines (`<= 65` draws, `<= 350,000` tris, OpenGL3 `p95 <= 8.0 ms`, headless CPU `p95 <= 3.0 ms`), plus note that real-device WebGL2 testing confirms browser playback.

4. **Run all release & sandbox verification gates**:
   - Run sequentially after the final edit:
     - `python Tools/CutscenePipeline/blend2godot.py test` (Python math contract unit tests + Godot runtime contract suite, `0` failures)
     - `python Tools/CutscenePipeline/blend2godot.py doctor` (`100% PASS`)
     - `python Tools/CutscenePipeline/blend2godot.py audit` (`ORPHANS=0`, `0` video refs, `0` inline `ArrayMesh` blocks, launcher smoke boot `PASS`)
     - `python Tools/CutscenePipeline/blend2godot.py verify-web` (`<= 10.0 MB` compiled `Cutscenes/` footprint inside Web `.pck`, headless `--main-pack` smoke boot `PASS`)
   - Criterion: all 4 commands exit `0`, and `git status --short` shows cutscene work confined cleanly to cutscene directories and export presets.
