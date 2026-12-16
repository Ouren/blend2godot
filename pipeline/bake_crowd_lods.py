"""
Bake decimated (~28% triangle) artist-posed 3D crowd LOD GLB meshes directly from
the cutscene .blend files (4 distinct artist poses per species, normalized to Godot
+Y up, centered X/Z, feet at y=0, ~1.57m tall, preserving UVs).

Usage:
  blender.exe --background --factory-startup --python-exit-code 1 --python Tools/CutscenePipeline/bake_crowd_lods.py
"""

import os
import shutil
import sys
import numpy as np
import bpy
from mathutils import Matrix, Vector

_PIPELINE_DIR = os.path.dirname(os.path.abspath(__file__))
if _PIPELINE_DIR not in sys.path:
    sys.path.insert(0, _PIPELINE_DIR)
from cutscene_math_contract import normalize_posed_lod_vertices  # noqa: E402
from pipeline_config import DATA_DIR, STAGING_ROOT  # noqa: E402

TARGET_HEIGHT_M = 1.57
DECIMATE_RATIO = 0.28

# Grouped by .blend filename under DATA_DIR -> list of (out_stem, object_name, yaw_deg, is_canonical)
POSE_SPECS_BY_BLEND = {
    "Milestone_02_01.blend": [
        ("grassman_pose0_lod", "GrassMan_Green.005", 0.0, True),
        ("grassman_pose1_lod", "GrassMan_Green.006", 0.0, False),
        ("grassman_pose2_lod", "GrassMan_Green.007", 0.0, False),
        ("parasite_pose0_lod", "Parasite_Blue.004", 0.0, True),
    ],
    "Milestone_03_04.blend": [
        ("gummie_pose0_lod", "Gummie_MESH.004", 0.0, True),
    ],
    "Milestone_04_06.blend": [
        ("grassman_pose3_lod", "GrassMan_Green.014", 0.0, False),
        ("gummie_pose1_lod", "Gummie_MESH.012", 0.0, False),
        ("gummie_pose2_lod", "Gummie_MESH.013", 0.0, False),
        ("gummie_pose3_lod", "Gummie_MESH.014", 0.0, False),
        ("parasite_pose1_lod", "Parasite_Blue.012", 0.0, False),
        ("parasite_pose2_lod", "Parasite_Blue.013", 0.0, False),
        ("parasite_pose3_lod", "Parasite_Blue.014", 0.0, False),
    ],
}


def _normalize_posed_mesh(mesh: bpy.types.Mesh, yaw_deg: float) -> tuple:
    if not mesh.vertices:
        raise SystemExit(f"Empty vertex buffer in mesh {mesh.name}")
    verts = np.array([[v.co.x, v.co.y, v.co.z] for v in mesh.vertices], dtype=np.float64)
    norm_verts, axis_tag = normalize_posed_lod_vertices(verts, target_height_m=TARGET_HEIGHT_M, yaw_deg=yaw_deg)
    for i, v in enumerate(mesh.vertices):
        v.co = Vector((float(norm_verts[i, 0]), float(norm_verts[i, 1]), float(norm_verts[i, 2])))
    mesh.update()
    return axis_tag, len(mesh.uv_layers)


def bake_pose(out_stem: str, obj_name: str, yaw_deg: float, is_canonical: bool, out_dir: str) -> None:
    src_obj = bpy.data.objects.get(obj_name)
    if src_obj is None or src_obj.type != "MESH":
        raise SystemExit(f"Missing posed mesh object '{obj_name}' in {bpy.data.filepath}")

    tmp_obj = bpy.data.objects.new(out_stem, src_obj.data.copy())
    bpy.context.scene.collection.objects.link(tmp_obj)
    tmp_obj.matrix_world = Matrix.Identity(4)

    for mod in list(tmp_obj.modifiers):
        tmp_obj.modifiers.remove(mod)
    if tmp_obj.data.shape_keys is not None:
        bpy.ops.object.select_all(action="DESELECT")
        tmp_obj.select_set(True)
        bpy.context.view_layer.objects.active = tmp_obj
        tmp_obj.shape_key_clear()

    axis_tag, uv_count = _normalize_posed_mesh(tmp_obj.data, yaw_deg)
    if uv_count < 1:
        raise SystemExit(f"UV layer missing on '{obj_name}' before decimation")

    bpy.ops.object.select_all(action="DESELECT")
    tmp_obj.select_set(True)
    bpy.context.view_layer.objects.active = tmp_obj

    orig_polys = len(tmp_obj.data.polygons)
    dec = tmp_obj.modifiers.new(name="CrowdDecimate", type="DECIMATE")
    dec.decimate_type = "COLLAPSE"
    dec.ratio = DECIMATE_RATIO
    dec.use_collapse_triangulate = True
    bpy.ops.object.modifier_apply(modifier=dec.name)
    new_polys = len(tmp_obj.data.polygons)
    if len(tmp_obj.data.uv_layers) < 1:
        raise SystemExit(f"UV layer lost after decimation on '{obj_name}'")

    out_glb = os.path.join(out_dir, f"{out_stem}.glb")
    bpy.ops.export_scene.gltf(
        filepath=out_glb,
        export_format="GLB",
        use_selection=True,
        export_yup=True,
        export_apply=True,
        export_animations=False,
        export_skins=False,
        export_morph=False,
        export_materials="NONE",
    )

    kind = out_stem.split("_", 1)[0]
    if is_canonical:
        canonical_glb = os.path.join(out_dir, f"{kind}_lod.glb")
        shutil.copy2(out_glb, canonical_glb)

    bpy.data.objects.remove(tmp_obj, do_unlink=True)
    print(f"BAKED POSED LOD {out_stem} ({obj_name}, {axis_tag}, uvs={uv_count}): {orig_polys} -> {new_polys} polys -> {out_glb}")


def main() -> None:
    out_dir = os.path.join(STAGING_ROOT, "crowd_lods")
    os.makedirs(out_dir, exist_ok=True)
    for blend_name, specs in POSE_SPECS_BY_BLEND.items():
        blend_path = os.path.join(DATA_DIR, blend_name)
        if not os.path.isfile(blend_path):
            raise SystemExit(f"Missing source blend file: {blend_path}")
        bpy.ops.wm.open_mainfile(filepath=blend_path)
        for out_stem, obj_name, yaw_deg, is_canonical in specs:
            bake_pose(out_stem, obj_name, yaw_deg, is_canonical, out_dir)


if __name__ == "__main__":
    main()
