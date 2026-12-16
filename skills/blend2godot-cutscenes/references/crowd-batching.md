# Enemy Batching & 60 FPS Web Crowd Optimization

## 1. Per-Species 2×2 Variant Atlases (4 Draw Calls -> 1)

- Run `python bake_enemy_atlases.py` to pack all 4 color variants (`200x200` each -> `400x400` 2×2 RGBA) per species into `TEX_<Species>_Atlas.png` (declare `"variant_atlas"` on each `enemy_catalog` entry in `material_rules.json`).
- **Lookup priority pitfall**: in `detect_enemy_species_and_texture()`, always match variant names against `mat_name` **before** `src_name`. Blender instances named `GrassMan_Green.005` frequently carry `Mat_GrassMan_Orange_Body` or `Mat_GrassMan_Yellow`.
- In `cutscene_toon.gdshader` and `cutscene_multimesh_fx.gdshader`, pass variant index `0..3` in `INSTANCE_CUSTOM.w` (copied to a `varying float` in `vertex()`) and remap UVs into `(clamp(fract(uv), 0.002, 0.998) + q_off) * 0.5`.

## 2. GeoNodes Merging & Impostor Partitioning

- **Shared-delta parent merging (`build_cutscene_scenes.gd`)**: animated Geometry Nodes parents whose rotation and scale are constant and whose relative translation delta `pos[k] - pos[0]` matches within tolerance merge into a single holder node. Rebase each follower's local instances once at build time via `rel = leader_xf0.affine_inverse() * parent_xf0`.
- **Impostor threshold**: activate impostor billboard batching (`TEX_Enemy_Impostor_Atlas.png` via `cutscene_impostor_fx.gdshader`) when `total_bucket_insts >= 64` and screen height `< 96 px` (falls back to 3D `mesh_subgroups` when fewer than 20 impostor candidates exist alongside close-up meshes).

## 3. Packed `CrowdAnimated` Buffers & O(1) Controller Playback

- When `mm_anim.use_custom_data = true` and `use_colors = false`, Godot 4's `MultiMesh.buffer` stride is **16 floats per instance** (`12` floats 3×4 transform + `4` floats `custom_data`). Set `CutsceneCrowdTrack.has_custom_data = true` so `CutsceneController._setup_crowd_tracks()` slices `instance_count * 16` floats cleanly.
- Pre-bake `60 Hz` transform buffers in `pack_crowd_anim_frames()` (`cutscene_mesh_geometry.gd`) with `0.002` dedup tolerance rather than interpolating float arrays per frame in GDScript.
- Track active crowds in `CutsceneController` with parallel typed arrays (`_ct_mmis`, `_ct_times`, `_ct_bufs`, `_ct_last_idx`), guard on `mmi.visible` (avoiding `is_visible_in_tree()`), and check sequential frame hints (`prev_idx` / `prev_idx + 1`) before binary search.
