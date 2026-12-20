"""Generate a minimal 1-second 30 fps PBR sample cutscene .blend for Day-0 testing.

Usage:
  blender --background --factory-startup --python examples/generate_sample_blend.py -- <out.blend>
"""

import math
import os
import sys
import bpy
from mathutils import Vector


def build_sample_blend(out_path: str) -> None:
    bpy.ops.wm.read_factory_settings(use_empty=True)
    scene = bpy.context.scene
    scene.render.fps = 30
    scene.render.fps_base = 1.0
    scene.frame_start = 1
    scene.frame_end = 30
    scene.render.resolution_x = 1280
    scene.render.resolution_y = 720

    # Procedural 16x16 checkerboard image packed inside the .blend
    img = bpy.data.images.new("TEX_Sample_Checker", width=16, height=16, alpha=True)
    pixels = []
    for y in range(16):
        for x in range(16):
            light = ((x // 4) + (y // 4)) % 2 == 0
            if light:
                pixels.extend([0.92, 0.94, 0.97, 1.0])
            else:
                pixels.extend([0.16, 0.42, 0.78, 1.0])
    img.pixels.foreach_set(pixels)
    img.pack()

    # Standard Principled BSDF PBR material
    mat = bpy.data.materials.new(name="Mat_Sample_Checker")
    mat.use_nodes = True
    nt = mat.node_tree
    bsdf = nt.nodes.get("Principled BSDF")
    tex_node = nt.nodes.new("ShaderNodeTexImage")
    tex_node.image = img
    if bsdf is not None:
        nt.links.new(tex_node.outputs["Color"], bsdf.inputs["Base Color"])
        bsdf.inputs["Roughness"].default_value = 0.45

    # Animated PBR Cube prop
    bpy.ops.mesh.primitive_cube_add(size=1.4, location=(0.0, 0.0, 0.7))
    cube = bpy.context.active_object
    cube.name = "SampleProp_Cube"
    cube.data.materials.append(mat)
    cube.location = (-0.8, 0.0, 0.7)
    cube.rotation_euler = (0.0, 0.0, 0.0)
    cube.keyframe_insert(data_path="location", frame=1)
    cube.keyframe_insert(data_path="rotation_euler", frame=1)
    cube.location = (0.8, 0.0, 1.1)
    cube.rotation_euler = (0.25, 0.4, math.pi * 0.5)
    cube.keyframe_insert(data_path="location", frame=30)
    cube.keyframe_insert(data_path="rotation_euler", frame=30)

    # Static ground plane (open non-manifold mesh — verifies winding guard)
    bpy.ops.mesh.primitive_plane_add(size=8.0, location=(0.0, 0.0, 0.0))
    ground = bpy.context.active_object
    ground.name = "Sample_Ground"
    gmat = bpy.data.materials.new(name="Mat_Sample_Ground")
    gmat.use_nodes = True
    gbsdf = gmat.node_tree.nodes.get("Principled BSDF")
    if gbsdf is not None:
        gbsdf.inputs["Base Color"].default_value = (0.22, 0.25, 0.30, 1.0)
        gbsdf.inputs["Roughness"].default_value = 0.85
    ground.data.materials.append(gmat)

    # Animated Sun light
    light_data = bpy.data.lights.new(name="KeySun", type="SUN")
    light_data.energy = 3.5
    light_obj = bpy.data.objects.new(name="KeySun", object_data=light_data)
    scene.collection.objects.link(light_obj)
    light_obj.location = (4.0, -4.0, 6.0)
    light_obj.rotation_euler = (math.radians(48.0), 0.0, math.radians(35.0))

    # Animated Camera looking at origin
    cam_data = bpy.data.cameras.new(name="Cam_Main")
    cam_data.lens = 35.0
    cam_data.clip_start = 0.1
    cam_data.clip_end = 5000.0
    cam_obj = bpy.data.objects.new(name="Cam_Main", object_data=cam_data)
    scene.collection.objects.link(cam_obj)
    scene.camera = cam_obj

    def _aim(cam, target: Vector) -> None:
        direction = target - cam.location
        cam.rotation_euler = direction.to_track_quat("-Z", "Y").to_euler()

    cam_obj.location = (0.0, -5.2, 2.2)
    _aim(cam_obj, Vector((0.0, 0.0, 0.8)))
    cam_obj.keyframe_insert(data_path="location", frame=1)
    cam_obj.keyframe_insert(data_path="rotation_euler", frame=1)

    cam_obj.location = (2.0, -4.5, 2.6)
    _aim(cam_obj, Vector((0.0, 0.0, 0.9)))
    cam_obj.keyframe_insert(data_path="location", frame=30)
    cam_obj.keyframe_insert(data_path="rotation_euler", frame=30)

    # Timeline markers
    m1 = scene.timeline_markers.new("Intro", frame=1)
    m1.camera = cam_obj
    scene.timeline_markers.new("Beat", frame=15)

    out_abs = os.path.abspath(out_path)
    os.makedirs(os.path.dirname(out_abs), exist_ok=True)
    bpy.ops.wm.save_as_mainfile(filepath=out_abs)
    print(f"GENERATED SAMPLE BLEND -> {out_abs}")


if __name__ == "__main__":
    argv = sys.argv
    idx = argv.index("--") if "--" in argv else -1
    if idx == -1 or idx + 1 >= len(argv):
        raise SystemExit("Usage: blender --background --factory-startup --python examples/generate_sample_blend.py -- <out.blend>")
    build_sample_blend(argv[idx + 1])
