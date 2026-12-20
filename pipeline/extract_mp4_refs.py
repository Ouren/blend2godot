"""
Extracts reference PNG frames from the ground-truth .mp4 files using Blender 4.3's
Video Sequence Editor (no external ffmpeg binary required).
Usage:
  blender.exe --background --factory-startup --python extract_mp4_refs.py -- <CutsceneId>
"""

import json
import os
import sys
import bpy

_PIPELINE_DIR = os.path.dirname(os.path.abspath(__file__))
if _PIPELINE_DIR not in sys.path:
    sys.path.insert(0, _PIPELINE_DIR)
from pipeline_config import (  # noqa: E402
    DATA_DIR,
    load_manifests,
    ref_frames_dir,
    timeline_path,
)


def extract_refs(cutscene_id: str):
    manifests = load_manifests()
    mf = manifests[cutscene_id]
    mp4_path = os.path.join(DATA_DIR, mf["mp4"])
    tl_path = timeline_path(cutscene_id)
    out_dir = ref_frames_dir(cutscene_id)
    os.makedirs(out_dir, exist_ok=True)

    fps = float(mf["fps"])
    frame_start = int(mf["frame_start"])
    frame_end = int(mf["frame_end"])

    # Collect timestamps every 0.5s + every camera cut + 1 frame after each cut
    target_frames = set(range(1, (frame_end - frame_start + 1) + 1, 15))
    if os.path.exists(tl_path):
        with open(tl_path, "r", encoding="utf-8") as f:
            tl = json.load(f)
        for cut in tl.get("cameras", {}).get("cuts", []):
            cf = max(1, int(round(cut["time"] * fps)) + 1)
            target_frames.add(cf)
            if cf + 2 <= (frame_end - frame_start + 1):
                target_frames.add(cf + 2)
    target_frames.add(frame_end - frame_start + 1)

    scene = bpy.context.scene
    scene.view_settings.view_transform = "Standard"
    scene.view_settings.look = "None"
    scene.view_settings.exposure = 0.0
    scene.view_settings.gamma = 1.0
    scene.render.resolution_x = 1280
    scene.render.resolution_y = 720
    scene.render.resolution_percentage = 100
    scene.render.image_settings.file_format = "PNG"
    scene.render.image_settings.color_mode = "RGB"
    scene.sequence_editor_create()
    seq = scene.sequence_editor
    vse_strips = getattr(seq, "strips", None)
    if vse_strips is None:
        vse_strips = seq.sequences
    strip = vse_strips.new_movie(
        name="RefMovie",
        filepath=mp4_path,
        channel=1,
        frame_start=1,
        fit_method="FIT",
    )
    orig_w = int(strip.elements[0].orig_width) if strip.elements else 0
    orig_h = int(strip.elements[0].orig_height) if strip.elements else 0
    if orig_w > 0 and orig_h > 0:
        expected_scale = min(1280.0 / orig_w, 720.0 / orig_h)
        if abs(strip.transform.scale_x - expected_scale) > 1e-3 or abs(strip.transform.scale_y - expected_scale) > 1e-3:
            strip.transform.scale_x = expected_scale
            strip.transform.scale_y = expected_scale
        assert abs(strip.transform.scale_x - expected_scale) <= 1e-3, (
            f"Unexpected VSE X scale {strip.transform.scale_x} vs {expected_scale}"
        )
        assert abs(strip.transform.scale_y - expected_scale) <= 1e-3, (
            f"Unexpected VSE Y scale {strip.transform.scale_y} vs {expected_scale}"
        )
    print(
        f"VSE REF {cutscene_id}: src={orig_w}x{orig_h} -> 1280x720 "
        f"scale=({strip.transform.scale_x:.4f}, {strip.transform.scale_y:.4f})"
    )

    max_f = min(strip.frame_final_duration, frame_end - frame_start + 1)
    saved = []
    for fnum in sorted(target_frames):
        if fnum > max_f:
            continue
        t = round((fnum - 1) / fps, 4)
        scene.frame_set(fnum)
        out_png = os.path.join(out_dir, f"frame_{fnum:04d}_t{t:06.3f}.png")
        scene.render.filepath = out_png
        bpy.ops.render.render(write_still=True)
        saved.append({"frame": fnum, "time": t, "file": os.path.basename(out_png)})

    with open(os.path.join(out_dir, "index.json"), "w", encoding="utf-8") as f:
        json.dump(saved, f, indent=2)
    print(f"EXTRACTED {len(saved)} ref frames for {cutscene_id} -> {out_dir}")


if __name__ == "__main__":
    argv = sys.argv
    idx = argv.index("--") if "--" in argv else -1
    if idx == -1 or idx + 1 >= len(argv):
        raise SystemExit("Usage: blender --background --python extract_mp4_refs.py -- <CutsceneId>")
    extract_refs(argv[idx + 1])
