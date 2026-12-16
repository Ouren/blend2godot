# Coordinate Math, Rigs, Cameras & Bone Attachments

## 1. Blender-to-Godot Transform Contract (`cutscene_math_contract.py`)

- **World axis change (`C_B2G`)**: Blender `+Z-up, -Y forward` maps to Godot `+Y-up, -Z forward` via `(x, y, z)_B -> (x, z, -y)_G`, similarity transform `M_G = C_B2G @ M_B @ C_G2B`.
- **Cameras & lights**: strip scale first, normalize basis, transform columns/origin with `C_B2G @ M_no_scale` (`mat_to_godot_cam`), and keep negative `-Z` forward alignment intact.
- **Negative-determinant mirrors (`scale = (-1, 1, 1)` or `(-1, -1, -1)`)**: `decompose_trs()` negates all three scale channels when `det(R) < 0`. For `det < 0` objects or crowd poses, apply `negate_and_flip_mesh()` in Godot local space (`cutscene_mesh_geometry.gd`) paired with `compute_crowd_world_matrix(..., is_mirrored=True)` so vertex winding stays outward without inverted-normal blackness.
- **Telephoto camera accuracy**: isolate camera `position`, `rotation_quaternion`, `fov` (from Blender `calc_matrix_camera()`, `keep_aspect = KEEP_HEIGHT`), and `current` cuts into a lossless `<id>_cam_anim.res` played by `Cameras/CameraAnimPlayer` without `Animation.compress()`.

## 2. Actors, Anim-Only GLBs & 60 FPS Alignment

- **Reuse repo meshes + attach animations**: keep canonical character `.glb` scenes clean; export custom animations into `Cutscenes/Animations/<id>_<rig>_Anim.glb` with `.glb.import` sidecar `animation/fps=60` and `cutscene_animlib_post_import.gd` enforcing `step = 1.0 / 60.0` (`GLTFState.set_bake_fps(60.0)`).
- **Per-frame crowd sampling**: sample fast-moving animated crowd objects on **every** `.blend` frame (`export_cutscene.py` without frame skipping), then pack at `1/60s` cadence in `CutsceneMeshGeometry.pack_crowd_anim_frames()`.
- **Synchronous bone attachments**: Godot `BoneAttachment3D` updates one frame behind `AnimationPlayer.seek()`. Use `CutsceneBoneRig` (`skel.global_transform * skel.get_bone_global_pose(bone_idx)`) inside `CutsceneController._apply_frame(t)` to keep handheld props (`Phone`, weapons) frame-locked.
- **Frustum-gated multi-actor rigs**: compute `active_windows` per actor in `CutsceneTrackCompiler` and toggle `visible` at runtime; keep `MeshInstance3D` nodes inside `ShaderPrewarmRig` initialized with `used_mesh_names` only so off-form rigs incur zero skinning cost.
