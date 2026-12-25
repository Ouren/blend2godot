"""Blender 4.3-5.1+ bridge add-on for blend2godot.

Provides a 3D Viewport N-panel ('blend2godot') with:
- Scene preflight summary (frame range, FPS, cameras, armatures, markers, VSE strips, missing textures)
- One-click timeline marker authoring (SUBTITLE:, SHAKE:, EVENT:)
- Non-blocking export directly into a Godot project's blend2godot CLI
"""

bl_info = {
    "name": "blend2godot Bridge",
    "author": "Ouren",
    "version": (2, 5, 0),
    "blender": (4, 3, 0),
    "location": "View3D > Sidebar > blend2godot",
    "description": "Author cutscene timeline markers, run preflight checks, and export to Godot 4.",
    "category": "Import-Export",
}

import os
import subprocess
from typing import Any

_ACTIVE_PROCS: list[subprocess.Popen] = []


def format_marker_name(
    kind: str,
    text: str = "",
    speaker: str = "",
    duration: float = 2.5,
    intensity: float = 0.35,
    name: str = "",
    payload: str = "",
) -> str:
    """Format a Blender timeline marker name compatible with parse_timeline_marker()."""
    k = (kind or "").strip().lower()
    if k == "subtitle":
        clean_text = text.strip()
        clean_speaker = speaker.strip()
        dur = max(0.1, float(duration))
        if clean_speaker:
            return f"SUBTITLE: {clean_speaker} | {clean_text} | {dur:.2g}s"
        return f"SUBTITLE: {clean_text} | {dur:.2g}s"
    if k == "shake":
        inten = max(0.0, min(5.0, float(intensity)))
        dur = max(0.05, min(10.0, float(duration)))
        return f"SHAKE: {inten:.3g} | {dur:.2g}s"
    clean_name = (name or text).strip() or "Cue"
    clean_payload = payload.strip()
    if clean_payload:
        return f"EVENT: {clean_name} | {clean_payload}"
    return f"EVENT: {clean_name}"


def _iter_vse_strips(scene: Any) -> list[Any]:
    seq = getattr(scene, "sequence_editor", None)
    if seq is None:
        return []
    strips = getattr(seq, "strips_all", None)
    if strips is not None:
        return list(strips)
    seqs = getattr(seq, "sequences_all", None)
    if seqs is not None:
        return list(seqs)
    return []


def collect_scene_preflight(scene: Any) -> dict[str, Any]:
    """Collect a Blender 4.3-5.1+ compatible preflight summary for the active scene."""
    import bpy

    fps = float(scene.render.fps) / max(float(getattr(scene.render, "fps_base", 1.0)), 0.0001)
    frame_start = int(scene.frame_start)
    frame_end = int(scene.frame_end)
    duration = round(max(1, frame_end - frame_start + 1) / max(fps, 0.0001), 4)

    cameras = [o.name for o in scene.objects if o.type == "CAMERA"]
    armatures = []
    for o in scene.objects:
        if o.type == "ARMATURE":
            mesh_children = sum(1 for c in scene.objects if c.type == "MESH" and c.parent == o)
            armatures.append({"name": o.name, "meshes": mesh_children})

    markers = []
    for m in sorted(scene.timeline_markers, key=lambda x: x.frame):
        if frame_start <= m.frame <= frame_end:
            markers.append({"frame": int(m.frame), "name": m.name, "camera": m.camera.name if m.camera else None})

    vse_strips = _iter_vse_strips(scene)
    audio_strips = [s.name for s in vse_strips if getattr(s, "type", "") == "SOUND"]

    missing_textures = []
    for img in bpy.data.images:
        if img.users <= 0 or img.source != "FILE" or img.packed_file is not None:
            continue
        raw_fp = img.filepath or ""
        if not raw_fp:
            continue
        abs_fp = bpy.path.abspath(raw_fp)
        if not os.path.exists(abs_fp):
            missing_textures.append({"name": img.name, "filepath": raw_fp})

    return {
        "frame_start": frame_start,
        "frame_end": frame_end,
        "fps": round(fps, 4),
        "duration": duration,
        "cameras": cameras,
        "armatures": armatures,
        "markers": markers,
        "audio_strips": audio_strips,
        "missing_textures": missing_textures,
    }


def _reap_finished_procs() -> None:
    alive = []
    for p in _ACTIVE_PROCS:
        if p.poll() is None:
            alive.append(p)
    _ACTIVE_PROCS[:] = alive


try:
    import bpy
    from bpy.props import FloatProperty, PointerProperty, StringProperty
    from bpy.types import Operator, Panel, PropertyGroup

    class Blend2GodotSceneSettings(PropertyGroup):
        godot_project_dir: StringProperty(
            name="Godot Project",
            description="Root directory of the target Godot 4 project (containing Tools/CutscenePipeline/blend2godot.py)",
            subtype="DIR_PATH",
            default="",
        )
        python_executable: StringProperty(
            name="Python",
            description="Python executable used to invoke blend2godot.py",
            default="python",
        )

    class BLEND2GODOT_OT_add_subtitle_marker(Operator):
        bl_idname = "blend2godot.add_subtitle_marker"
        bl_label = "Add Subtitle Marker"
        bl_description = "Insert a SUBTITLE timeline marker at the current frame"
        bl_options = {"REGISTER", "UNDO"}

        speaker: StringProperty(name="Speaker", default="")
        text: StringProperty(name="Text", default="Subtitle text")
        duration: FloatProperty(name="Duration (s)", default=2.5, min=0.1, max=30.0)

        def invoke(self, context, _event):
            return context.window_manager.invoke_props_dialog(self)

        def execute(self, context):
            scene = context.scene
            mname = format_marker_name("subtitle", text=self.text, speaker=self.speaker, duration=self.duration)
            scene.timeline_markers.new(mname, frame=int(scene.frame_current))
            self.report({"INFO"}, f"Added marker: {mname}")
            return {"FINISHED"}

    class BLEND2GODOT_OT_add_shake_marker(Operator):
        bl_idname = "blend2godot.add_shake_marker"
        bl_label = "Add Camera Shake"
        bl_description = "Insert a SHAKE timeline marker at the current frame"
        bl_options = {"REGISTER", "UNDO"}

        intensity: FloatProperty(name="Intensity", default=0.35, min=0.05, max=5.0)
        duration: FloatProperty(name="Duration (s)", default=0.5, min=0.05, max=10.0)

        def invoke(self, context, _event):
            return context.window_manager.invoke_props_dialog(self)

        def execute(self, context):
            scene = context.scene
            mname = format_marker_name("shake", intensity=self.intensity, duration=self.duration)
            scene.timeline_markers.new(mname, frame=int(scene.frame_current))
            self.report({"INFO"}, f"Added marker: {mname}")
            return {"FINISHED"}

    class BLEND2GODOT_OT_add_event_marker(Operator):
        bl_idname = "blend2godot.add_event_marker"
        bl_label = "Add Custom Event"
        bl_description = "Insert an EVENT timeline marker at the current frame"
        bl_options = {"REGISTER", "UNDO"}

        event_name: StringProperty(name="Event Name", default="Beat")
        payload: StringProperty(name="Payload", default="")

        def invoke(self, context, _event):
            return context.window_manager.invoke_props_dialog(self)

        def execute(self, context):
            scene = context.scene
            mname = format_marker_name("event", name=self.event_name, payload=self.payload)
            scene.timeline_markers.new(mname, frame=int(scene.frame_current))
            self.report({"INFO"}, f"Added marker: {mname}")
            return {"FINISHED"}

    class BLEND2GODOT_OT_export_to_godot(Operator):
        bl_idname = "blend2godot.export_to_godot"
        bl_label = "Export to Godot"
        bl_description = "Save this .blend file and run blend2godot.py convert in the background"

        def execute(self, context):
            _reap_finished_procs()
            settings = context.scene.blend2godot_settings
            proj_dir = bpy.path.abspath(settings.godot_project_dir).strip()
            if not proj_dir:
                self.report({"ERROR"}, "Set Godot Project directory first.")
                return {"CANCELLED"}
            cli_path = os.path.join(proj_dir, "Tools", "CutscenePipeline", "blend2godot.py")
            if not os.path.isfile(cli_path):
                self.report({"ERROR"}, f"Missing pipeline CLI: {cli_path}")
                return {"CANCELLED"}
            blend_path = bpy.data.filepath
            if not blend_path:
                self.report({"ERROR"}, "Save the .blend file before exporting.")
                return {"CANCELLED"}
            if bpy.data.is_dirty:
                bpy.ops.wm.save_mainfile()
            py_bin = settings.python_executable.strip() or "python"
            proc = subprocess.Popen([py_bin, cli_path, "convert", blend_path, "--force"], cwd=proj_dir)
            _ACTIVE_PROCS.append(proc)
            self.report({"INFO"}, f"Started export (PID {proc.pid})")
            return {"FINISHED"}

    class BLEND2GODOT_PT_panel(Panel):
        bl_label = "blend2godot"
        bl_idname = "BLEND2GODOT_PT_panel"
        bl_space_type = "VIEW_3D"
        bl_region_type = "UI"
        bl_category = "blend2godot"

        def draw(self, context):
            layout = self.layout
            scene = context.scene
            settings = scene.blend2godot_settings
            pf = collect_scene_preflight(scene)

            info = layout.box()
            info.label(text="Preflight")
            col = info.column(align=True)
            col.label(text=f"Frames: {pf['frame_start']}-{pf['frame_end']} @ {pf['fps']} fps ({pf['duration']}s)")
            col.label(text=f"Cameras: {len(pf['cameras'])}  Armatures: {len(pf['armatures'])}")
            col.label(text=f"Markers: {len(pf['markers'])}  Audio strips: {len(pf['audio_strips'])}")
            if pf["missing_textures"]:
                warn = layout.box()
                warn.alert = True
                warn.label(text=f"Missing textures: {len(pf['missing_textures'])}")
                for item in pf["missing_textures"][:4]:
                    warn.label(text=item["name"])

            m_box = layout.box()
            m_box.label(text="Timeline Markers")
            m_col = m_box.column(align=True)
            m_col.operator("blend2godot.add_subtitle_marker", text="+ Subtitle Marker")
            m_col.operator("blend2godot.add_shake_marker", text="+ Camera Shake")
            m_col.operator("blend2godot.add_event_marker", text="+ Custom Event")

            e_box = layout.box()
            e_box.label(text="Export")
            e_box.prop(settings, "godot_project_dir", text="Project")
            e_box.prop(settings, "python_executable", text="Python")
            e_box.operator("blend2godot.export_to_godot", text="Export to Godot")

    _CLASSES = (
        Blend2GodotSceneSettings,
        BLEND2GODOT_OT_add_subtitle_marker,
        BLEND2GODOT_OT_add_shake_marker,
        BLEND2GODOT_OT_add_event_marker,
        BLEND2GODOT_OT_export_to_godot,
        BLEND2GODOT_PT_panel,
    )

    def register():
        for cls in _CLASSES:
            bpy.utils.register_class(cls)
        bpy.types.Scene.blend2godot_settings = PointerProperty(type=Blend2GodotSceneSettings)

    def unregister():
        _reap_finished_procs()
        if hasattr(bpy.types.Scene, "blend2godot_settings"):
            del bpy.types.Scene.blend2godot_settings
        for cls in reversed(_CLASSES):
            bpy.utils.unregister_class(cls)

except ImportError:
    # Allow pure-Python unit tests to import format_marker_name() outside Blender.
    def register():
        raise RuntimeError("Blender bpy module is not available.")

    def unregister():
        raise RuntimeError("Blender bpy module is not available.")
