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
    cam_data.dof.use_dof = True
    cam_data.dof.focus_distance = 5.5
    cam_data.dof.aperture_fstop = 4.0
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

    # Self-contained rigged Auto-Actor (2-bone waving armature + skinned mesh + shape key)
    arm_data = bpy.data.armatures.new("SampleActor_Armature")
    arm_obj = bpy.data.objects.new("SampleActor_Rig", arm_data)
    scene.collection.objects.link(arm_obj)
    arm_obj.location = (0.0, 1.2, 0.0)
    bpy.context.view_layer.objects.active = arm_obj
    bpy.ops.object.mode_set(mode="EDIT")
    b_base = arm_data.edit_bones.new("Bone_Base")
    b_base.head = (0.0, 0.0, 0.0)
    b_base.tail = (0.0, 0.0, 0.9)
    b_tip = arm_data.edit_bones.new("Bone_Tip")
    b_tip.head = (0.0, 0.0, 0.9)
    b_tip.tail = (0.0, 0.0, 1.8)
    b_tip.parent = b_base
    b_tip.use_connect = True
    bpy.ops.object.mode_set(mode="OBJECT")

    bpy.ops.mesh.primitive_cube_add(size=0.5, location=(0.0, 1.2, 0.9))
    actor_mesh = bpy.context.active_object
    actor_mesh.name = "SampleActor_Mesh"
    actor_mesh.scale = (0.6, 0.6, 1.8)
    bpy.ops.object.transform_apply(location=False, rotation=False, scale=True)
    actor_mat = bpy.data.materials.new(name="Mat_Sample_Actor")
    actor_mat.use_nodes = True
    absdf = actor_mat.node_tree.nodes.get("Principled BSDF")
    if absdf is not None:
        absdf.inputs["Base Color"].default_value = (0.88, 0.42, 0.18, 1.0)
        absdf.inputs["Roughness"].default_value = 0.55
    actor_mesh.data.materials.append(actor_mat)

    vg_base = actor_mesh.vertex_groups.new(name="Bone_Base")
    vg_tip = actor_mesh.vertex_groups.new(name="Bone_Tip")
    for v in actor_mesh.data.vertices:
        if v.co.z >= 0.9:
            vg_tip.add([v.index], 1.0, "REPLACE")
        else:
            vg_base.add([v.index], 1.0, "REPLACE")
    actor_mesh.parent = arm_obj
    actor_mesh.matrix_parent_inverse = arm_obj.matrix_world.inverted()
    arm_mod = actor_mesh.modifiers.new(name="Armature", type="ARMATURE")
    arm_mod.object = arm_obj

    # Animated shape key (Pulse: 0 -> 1 -> 0)
    actor_mesh.shape_key_add(name="Basis", from_mix=False)
    sk_pulse = actor_mesh.shape_key_add(name="Pulse", from_mix=False)
    for idx_v, sv in enumerate(sk_pulse.data):
        base_co = actor_mesh.data.vertices[idx_v].co
        sv.co = (base_co.x * 1.4, base_co.y * 1.4, base_co.z)
    sk_pulse.value = 0.0
    sk_pulse.keyframe_insert(data_path="value", frame=1)
    sk_pulse.value = 1.0
    sk_pulse.keyframe_insert(data_path="value", frame=15)
    sk_pulse.value = 0.0
    sk_pulse.keyframe_insert(data_path="value", frame=30)

    # Animate Bone_Tip waving
    pb_tip = arm_obj.pose.bones["Bone_Tip"]
    pb_tip.rotation_mode = "XYZ"
    pb_tip.rotation_euler = (0.0, 0.0, 0.0)
    pb_tip.keyframe_insert(data_path="rotation_euler", frame=1)
    pb_tip.rotation_euler = (0.0, 0.75, 0.0)
    pb_tip.keyframe_insert(data_path="rotation_euler", frame=15)
    pb_tip.rotation_euler = (0.0, -0.55, 0.0)
    pb_tip.keyframe_insert(data_path="rotation_euler", frame=30)

    # Timeline markers (camera cut + subtitle + event signal)
    m1 = scene.timeline_markers.new("Intro", frame=1)
    m1.camera = cam_obj
    scene.timeline_markers.new("SUBTITLE:Guide|Welcome to blend2godot!|0.9", frame=1)
    scene.timeline_markers.new("SHAKE: 0.35 | 0.6s", frame=12)
    scene.timeline_markers.new("EVENT:wave_peak|intensity=1.0", frame=15)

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
