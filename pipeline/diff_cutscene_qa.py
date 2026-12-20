"""
Computes Sobel gradient edge-IoU and luminance MAE between MP4 reference frames
and Godot GL Compatibility captures, and generates one side-by-side Contact Sheet PNG
(MP4 Target | Godot Scene | Edge/Abs Diff) per cutscene.
Usage:
  python diff_cutscene_qa.py <CutsceneId>
"""

import json
import os
import sys
import numpy as np
from PIL import Image, ImageDraw

_PIPELINE_DIR = os.path.dirname(os.path.abspath(__file__))
if _PIPELINE_DIR not in sys.path:
    sys.path.insert(0, _PIPELINE_DIR)
from pipeline_config import godot_frames_dir, qa_sheet_path, ref_frames_dir  # noqa: E402


def sobel_edges(gray: np.ndarray, thresh: float = 28.0) -> np.ndarray:
    """Aligned 3x3 Sobel gradient edge detector."""
    g = gray.astype(np.float32)
    if g.shape[0] < 3 or g.shape[1] < 3:
        return np.zeros_like(g, dtype=bool)
    gx = (
        -g[:-2, :-2] + g[:-2, 2:]
        - 2.0 * g[1:-1, :-2] + 2.0 * g[1:-1, 2:]
        - g[2:, :-2] + g[2:, 2:]
    )
    gy = (
        -g[:-2, :-2] - 2.0 * g[:-2, 1:-1] - g[:-2, 2:]
        + g[2:, :-2] + 2.0 * g[2:, 1:-1] + g[2:, 2:]
    )
    mag = np.sqrt(gx * gx + gy * gy) * 0.25
    return mag > thresh


def make_contact_sheet(cid: str):
    ref_dir = ref_frames_dir(cid)
    gd_dir = godot_frames_dir(cid)
    out_png = qa_sheet_path(cid)
    os.makedirs(os.path.dirname(out_png), exist_ok=True)

    with open(os.path.join(ref_dir, "index.json"), "r", encoding="utf-8") as f:
        entries = json.load(f)

    # Sample up to 16 evenly spaced + cut frames so contact sheet stays readable at 1:1 inspection
    if len(entries) > 16:
        idxs = np.linspace(0, len(entries) - 1, 16, dtype=int)
        chosen = [entries[i] for i in idxs]
    else:
        chosen = entries

    tw, th = 320, 180
    pad_y = 22
    header_h = 52
    cols = 3

    ious = []
    maes = []
    rows_data = []
    for entry in chosen:
        fn = entry["file"]
        t = entry["time"]
        rp = os.path.join(ref_dir, fn)
        gp = os.path.join(gd_dir, fn)
        if not os.path.exists(rp) or not os.path.exists(gp):
            continue
        im_r = Image.open(rp).convert("RGB").resize((tw, th), Image.Resampling.BILINEAR)
        im_g = Image.open(gp).convert("RGB").resize((tw, th), Image.Resampling.BILINEAR)

        ar = np.array(im_r, dtype=np.float32)
        ag = np.array(im_g, dtype=np.float32)
        diff = np.clip(np.abs(ar - ag) * 1.5, 0, 255).astype(np.uint8)
        im_d = Image.fromarray(diff, "RGB")

        gr = np.mean(ar, axis=2)
        gg = np.mean(ag, axis=2)
        er = sobel_edges(gr)
        eg = sobel_edges(gg)
        inter = np.logical_and(er, eg).sum()
        union = np.logical_or(er, eg).sum()
        iou = float(inter / union) if union > 0 else 1.0
        mae = float(np.mean(np.abs(ar - ag)) / 255.0)
        ious.append(iou)
        maes.append(mae)
        rows_data.append((t, iou, mae, im_r, im_g, im_d))

    mean_iou = float(np.mean(ious)) if ious else 0.0
    mean_mae = float(np.mean(maes)) if maes else 1.0

    sheet = Image.new("RGB", (tw * cols, header_h + len(rows_data) * (th + pad_y)), (20, 22, 26))
    draw = ImageDraw.Draw(sheet)

    draw.rectangle([(0, 0), (tw * cols, header_h - 1)], fill=(14, 16, 20))
    draw.line([(0, header_h - 1), (tw * cols, header_h - 1)], fill=(55, 62, 74))
    draw.text(
        (6, 6),
        f"{cid}  |  60 FPS Godot GL Compatibility vs MP4 Target  |  Mean EdgeIoU={mean_iou:.3f}  |  Mean MAE={mean_mae:.3f}",
        fill=(240, 244, 248),
    )
    draw.text((6, 30), "MP4 Target (30 fps Reference)", fill=(185, 195, 210))
    draw.text((tw + 6, 30), "Godot 4.6 GL Compatibility (60 FPS)", fill=(185, 195, 210))
    draw.text((tw * 2 + 6, 30), "Abs Diff (1.5x Amplified)", fill=(185, 195, 210))

    for r, (t, iou, mae, im_r, im_g, im_d) in enumerate(rows_data):
        y0 = header_h + r * (th + pad_y)
        draw.text((6, y0 + 4), f"t={t:.2f}s | EdgeIoU={iou:.2f} | MAE={mae:.2f}", fill=(235, 240, 245))
        sheet.paste(im_r, (0, y0 + pad_y))
        sheet.paste(im_g, (tw, y0 + pad_y))
        sheet.paste(im_d, (tw * 2, y0 + pad_y))

    sheet.save(out_png)
    print(f"QA SHEET {cid}: rows={len(rows_data)} mean_edge_iou={mean_iou:.3f} mean_mae={mean_mae:.3f} -> {out_png}")


if __name__ == "__main__":
    if len(sys.argv) < 2:
        raise SystemExit("Usage: python diff_cutscene_qa.py <CutsceneId>")
    make_contact_sheet(sys.argv[1])
