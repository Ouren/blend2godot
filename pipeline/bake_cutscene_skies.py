"""
Bakes seamless 2048x1024 equirectangular sky textures directly from reference
.mp4 renders for atmospheric cutscenes configured with ``sky_bake`` in
manifests.json, using Godot binary sky-visibility masks and exact camera-to-sky
dome backward projection.

Can run in two modes:
  1. Pipeline CLI (via python / blend2godot.py bake-skies): orchestrates VSE extraction,
     Godot mask pass, backward-projected bake, and Lossy WebP .import generation.
  2. Inside Blender (--vse-extract <CutsceneId>): extracts dense 1280x720 MP4 frames.
"""

import json
import math
import os
import re
import subprocess
import sys

_PIPELINE_DIR = os.path.dirname(os.path.abspath(__file__))
if _PIPELINE_DIR not in sys.path:
    sys.path.insert(0, _PIPELINE_DIR)
from pipeline_config import (  # noqa: E402
    BLENDER_EXE,
    DATA_DIR,
    GODOT_CONSOLE_EXE,
    GODOT_GUI_EXE,
    IMPORTED_DIR,
    REPO_ROOT,
    STAGING_ROOT,
    godot_env,
    load_manifests,
    load_material_rules,
    resolve_sky_bake_config,
    timeline_path,
)

SKY_BAKE_MASK_SCRIPT = "Tools/CutscenePipeline/bake_sky_masks.gd"
TEX_W = 2048
TEX_H = 1024
STRIP_ROWS = 128


def sky_bake_dir(cid: str) -> str:
    return os.path.join(STAGING_ROOT, "sky_bake", cid)


def output_sky_png_path(cid: str) -> str:
    return os.path.join(REPO_ROOT, "Cutscenes", "Textures", f"TEX_Sky_Baked_{cid}.png")


def _extract_mp4_vse_in_blender(cid: str) -> None:
    import bpy  # type: ignore

    manifests = load_manifests()
    rules = load_material_rules()
    mf = manifests[cid]
    sky_cfg = resolve_sky_bake_config(cid, mf, rules)
    mp4_path = os.path.join(DATA_DIR, mf["mp4"])
    tl_path = timeline_path(cid)
    out_dir = os.path.join(sky_bake_dir(cid), "mp4")
    os.makedirs(out_dir, exist_ok=True)

    fps = float(mf["fps"])
    frame_start = int(mf["frame_start"])
    frame_end = int(mf["frame_end"])
    total_frames = frame_end - frame_start + 1

    target_frames = set(range(1, total_frames + 1, 6))
    target_frames.add(total_frames)
    if sky_cfg["dense_intro_frames"] > 0:
        step = max(1, int(sky_cfg["dense_intro_step"]))
        target_frames.update(range(1, min(int(sky_cfg["dense_intro_frames"]), total_frames + 1), step))

    if os.path.exists(tl_path):
        with open(tl_path, "r", encoding="utf-8") as f:
            tl = json.load(f)
        for cut in tl.get("cameras", {}).get("cuts", []):
            cf = max(1, int(round(float(cut["time"]) * fps)) + 1)
            target_frames.add(cf)
            if cf + 2 <= total_frames:
                target_frames.add(cf + 2)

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
        name="RefMovieSky",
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
        assert abs(strip.transform.scale_x - expected_scale) <= 1e-3
        assert abs(strip.transform.scale_y - expected_scale) <= 1e-3

    max_f = min(strip.frame_final_duration, total_frames)
    saved = []
    for fnum in sorted(target_frames):
        if fnum > max_f:
            continue
        t = round((fnum - 1) / fps, 4)
        scene.frame_set(fnum)
        fname = f"frame_{fnum:04d}_t{t:06.3f}.png"
        out_png = os.path.join(out_dir, fname)
        scene.render.filepath = out_png
        bpy.ops.render.render(write_still=True)
        saved.append({"frame": fnum, "time": t, "file": fname})

    with open(os.path.join(out_dir, "index.json"), "w", encoding="utf-8") as f:
        json.dump(saved, f, indent=2)
    print(f"EXTRACTED {len(saved)} dense MP4 frames for {cid} -> {out_dir}")


def _box_sum_int(arr2d, r: int):
    import numpy as np

    padded = np.pad(arr2d, r, mode="edge")
    h, w = arr2d.shape
    win = 2 * r + 1
    zero_top = np.zeros((1, padded.shape[1]), dtype=np.int64)
    cs_y = np.vstack([zero_top, np.cumsum(padded, axis=0, dtype=np.int64)])
    horiz = cs_y[win : win + h, :] - cs_y[0:h, :]
    zero_left = np.zeros((h, 1), dtype=np.int64)
    cs_x = np.hstack([zero_left, np.cumsum(horiz, axis=1, dtype=np.int64)])
    return cs_x[:, win : win + w] - cs_x[:, 0:w]


def _box_sum_float(arr2d, r: int):
    import numpy as np

    padded = np.pad(arr2d, r, mode="edge")
    h, w = arr2d.shape
    win = 2 * r + 1
    zero_top = np.zeros((1, padded.shape[1]), dtype=np.float64)
    cs_y = np.vstack([zero_top, np.cumsum(padded, axis=0, dtype=np.float64)])
    horiz = cs_y[win : win + h, :] - cs_y[0:h, :]
    zero_left = np.zeros((h, 1), dtype=np.float64)
    cs_x = np.hstack([zero_left, np.cumsum(horiz, axis=1, dtype=np.float64)])
    return (cs_x[:, win : win + w] - cs_x[:, 0:w]).astype(np.float32)


def _erode_mask(mask_bool, r: int = 5):
    win = 2 * r + 1
    return _box_sum_int(mask_bool.astype("int32"), r) == (win * win)


def _dilate_mask(mask_bool, r: int = 2):
    return _box_sum_int(mask_bool.astype("int32"), r) > 0


def _box_sum_int_periodic_x(arr2d, r: int):
    import numpy as np

    padded = np.pad(arr2d, ((r, r), (0, 0)), mode="edge")
    padded = np.pad(padded, ((0, 0), (r, r)), mode="wrap")
    h, w = arr2d.shape
    win = 2 * r + 1
    zero_top = np.zeros((1, padded.shape[1]), dtype=np.int64)
    cs_y = np.vstack([zero_top, np.cumsum(padded, axis=0, dtype=np.int64)])
    horiz = cs_y[win : win + h, :] - cs_y[0:h, :]
    zero_left = np.zeros((h, 1), dtype=np.int64)
    cs_x = np.hstack([zero_left, np.cumsum(horiz, axis=1, dtype=np.int64)])
    return cs_x[:, win : win + w] - cs_x[:, 0:w]


def _box_sum_float_periodic_x(arr2d, r: int):
    import numpy as np

    padded = np.pad(arr2d, ((r, r), (0, 0)), mode="edge")
    padded = np.pad(padded, ((0, 0), (r, r)), mode="wrap")
    h, w = arr2d.shape
    win = 2 * r + 1
    zero_top = np.zeros((1, padded.shape[1]), dtype=np.float64)
    cs_y = np.vstack([zero_top, np.cumsum(padded, axis=0, dtype=np.float64)])
    horiz = cs_y[win : win + h, :] - cs_y[0:h, :]
    zero_left = np.zeros((h, 1), dtype=np.float64)
    cs_x = np.hstack([zero_left, np.cumsum(horiz, axis=1, dtype=np.float64)])
    return (cs_x[:, win : win + w] - cs_x[:, 0:w]).astype(np.float32)


def _dilate_mask_periodic_x(mask_bool, r: int = 6):
    return _box_sum_int_periodic_x(mask_bool.astype("int32"), r) > 0


def _clean_observed_outliers(preset: str, out_rgb, observed):
    import numpy as np

    preset_key = str(preset or "").lower()
    r_ch = out_rgb[:, :, 0]
    g_ch = out_rgb[:, :, 1]
    b_ch = out_rgb[:, :, 2]
    max_c = out_rgb.max(axis=2)
    min_c = out_rgb.min(axis=2)
    luma = 0.299 * r_ch + 0.587 * g_ch + 0.114 * b_ch

    if preset_key == "day":
        bad = observed & ((b_ch < 155.0) | (g_ch < 115.0) | (r_ch > b_ch + 12.0))
    elif preset_key == "evening":
        bad = observed & (
            (g_ch > r_ch * 0.90)
            | (b_ch > r_ch * 0.96)
            | (r_ch < 115.0)
            | (((max_c - min_c) < 28.0) & (luma > 185.0))
        )
        obs_clean = (observed & (~bad)).astype(np.float32)
        wsum = _box_sum_float_periodic_x(obs_clean, r=15)
        loc_mean = np.stack(
            [_box_sum_float_periodic_x(out_rgb[:, :, c] * obs_clean, r=15) / np.maximum(wsum, 1.0) for c in range(3)],
            axis=2,
        )
        dist = np.linalg.norm(out_rgb - loc_mean, axis=2)
        bad |= observed & (wsum >= 40.0) & (dist > 42.0)
    elif preset_key == "night":
        bad = observed & (((max_c - min_c) > 26.0) | (luma > 165.0) | (luma < 8.0))
        obs_clean = (observed & (~bad)).astype(np.float32)
        wsum = _box_sum_float_periodic_x(obs_clean, r=15)
        loc_mean = np.stack(
            [_box_sum_float_periodic_x(out_rgb[:, :, c] * obs_clean, r=15) / np.maximum(wsum, 1.0) for c in range(3)],
            axis=2,
        )
        dist = np.linalg.norm(out_rgb - loc_mean, axis=2)
        bad |= observed & (wsum >= 40.0) & (dist > 30.0)
    else:
        bad = np.zeros_like(observed, dtype=bool)

    bad_dilated = _dilate_mask_periodic_x(bad, r=6)
    removed_mask = observed & bad_dilated
    outliers_removed = int(np.sum(removed_mask))
    return observed & (~bad_dilated), outliers_removed


def _inpaint_elevation_and_diffuse(img_rgb, observed):
    import numpy as np

    h, _w, _ = img_rgb.shape
    row_med = np.zeros((h, 3), dtype=np.float32)
    row_valid = np.zeros(h, dtype=bool)
    for y in range(h):
        obs_y = observed[y]
        if int(np.sum(obs_y)) >= 16:
            row_med[y] = np.median(img_rgb[y, obs_y], axis=0)
            row_valid[y] = True

    vy = np.flatnonzero(row_valid)
    if vy.size == 0:
        return np.clip(np.rint(img_rgb), 0, 255).astype(np.uint8)

    top_fill = np.median(row_med[vy[: min(8, vy.size)]], axis=0)
    bot_fill = np.median(row_med[vy[max(0, vy.size - 8) :]], axis=0)
    row_med[: vy[0]] = top_fill
    row_med[vy[-1] + 1 :] = bot_fill

    # Linearly interpolate any sparse interior invalid rows between valid neighbors
    for idx in range(vy.size - 1):
        y_a = int(vy[idx])
        y_b = int(vy[idx + 1])
        if y_b - y_a > 1:
            col_a = row_med[y_a]
            col_b = row_med[y_b]
            span = float(y_b - y_a)
            for yy in range(y_a + 1, y_b):
                t = float(yy - y_a) / span
                row_med[yy] = col_a * (1.0 - t) + col_b * t

    # Smooth row_med vertically with a 15-row edge-padded box average
    pad_rm = np.pad(row_med, ((7, 7), (0, 0)), mode="edge")
    cs_rm = np.vstack([np.zeros((1, 3), dtype=np.float64), np.cumsum(pad_rm, axis=0, dtype=np.float64)])
    row_med = ((cs_rm[15 : 15 + h] - cs_rm[0:h]) / 15.0).astype(np.float32)

    cur = np.where(observed[..., None], img_rgb, row_med[:, None, :]).astype(np.float32)
    obs3 = observed[..., None]
    for _it in range(80):
        left = np.roll(cur, 1, axis=1)
        right = np.roll(cur, -1, axis=1)
        up = np.concatenate([cur[:1], cur[:-1]], axis=0)
        dn = np.concatenate([cur[1:], cur[-1:]], axis=0)
        blended = 0.36 * left + 0.36 * right + 0.14 * up + 0.14 * dn
        cur = np.where(obs3, img_rgb, blended)

    # Soft 2-pixel feather ONLY on the 2-pixel ring immediately outside observed
    obs_u8 = observed.astype(np.uint8)
    ring1 = (~observed) & (
        (np.roll(obs_u8, 1, axis=1) > 0)
        | (np.roll(obs_u8, -1, axis=1) > 0)
        | (np.concatenate([obs_u8[:1], obs_u8[:-1]], axis=0) > 0)
        | (np.concatenate([obs_u8[1:], obs_u8[-1:]], axis=0) > 0)
    )
    r1_u8 = (observed | ring1).astype(np.uint8)
    ring2 = (~observed) & (
        ring1
        | (np.roll(r1_u8, 1, axis=1) > 0)
        | (np.roll(r1_u8, -1, axis=1) > 0)
        | (np.concatenate([r1_u8[:1], r1_u8[:-1]], axis=0) > 0)
        | (np.concatenate([r1_u8[1:], r1_u8[-1:]], axis=0) > 0)
    )
    avg4 = 0.25 * (
        np.roll(cur, 1, axis=1)
        + np.roll(cur, -1, axis=1)
        + np.concatenate([cur[:1], cur[:-1]], axis=0)
        + np.concatenate([cur[1:], cur[-1:]], axis=0)
    )
    cur = np.where(ring2[..., None], 0.5 * cur + 0.5 * avg4, cur)
    cur = np.where(obs3, img_rgb, cur)
    return np.clip(np.rint(cur), 0, 255).astype(np.uint8)


def _patch_import_to_webp_with_mipmaps(png_path: str) -> None:
    imp_path = png_path + ".import"
    if not os.path.isfile(imp_path):
        raise RuntimeError(f"Missing .import file after Godot import: {imp_path}")
    txt = open(imp_path, "r", encoding="utf-8").read()
    repls = {
        r"compress/mode=\d+": "compress/mode=1",
        r"compress/lossy_quality=[0-9.]+": "compress/lossy_quality=0.88",
        r"mipmaps/generate=(true|false)": "mipmaps/generate=true",
        r"detect_3d/compress_to=\d+": "detect_3d/compress_to=1",
    }
    for pat, rep in repls.items():
        if re.search(pat, txt):
            txt = re.sub(pat, rep, txt)
        else:
            txt += f"\n{rep}\n"
    with open(imp_path, "w", encoding="utf-8") as f:
        f.write(txt)


def _ctex_size_kb(png_path: str) -> float:
    imp_path = png_path + ".import"
    if not os.path.isfile(imp_path):
        return 0.0
    txt = open(imp_path, "r", encoding="utf-8").read()
    m = re.search(r'path="(res://\.godot/imported/[^"]+)"', txt)
    if not m:
        return 0.0
    rel = m.group(1)[len("res://"):]
    fp = os.path.join(REPO_ROOT, rel)
    return os.path.getsize(fp) / 1024.0 if os.path.isfile(fp) else 0.0


def bake_cutscene_sky(cid: str, force: bool = False) -> None:
    import numpy as np
    from PIL import Image

    manifests = load_manifests()
    rules = load_material_rules()
    if cid not in manifests:
        raise SystemExit(f"Unknown CutsceneId '{cid}' in manifests.json")
    sky_cfg = resolve_sky_bake_config(cid, manifests[cid], rules)
    if not sky_cfg["enabled"]:
        print(f"SKIP sky bake for {cid} (sky_bake.enabled=false and sky_texture is not a baked sky)")
        return

    env = godot_env()
    bake_root = sky_bake_dir(cid)
    mp4_dir = os.path.join(bake_root, "mp4")
    masks_dir = os.path.join(bake_root, "masks")
    mp4_idx_path = os.path.join(mp4_dir, "index.json")
    masks_meta_path = os.path.join(masks_dir, "masks_meta.json")

    need_mp4 = force or not os.path.isfile(mp4_idx_path)
    if not need_mp4:
        try:
            idx_list = json.load(open(mp4_idx_path, "r", encoding="utf-8"))
            if not idx_list or not all(os.path.isfile(os.path.join(mp4_dir, e["file"])) for e in idx_list):
                need_mp4 = True
        except Exception:
            need_mp4 = True

    if need_mp4:
        print(f"=== SKY BAKE [1/3] DENSE MP4 EXTRACT: {cid} ===")
        cmd = [
            BLENDER_EXE,
            "--background",
            "--factory-startup",
            "--python-exit-code",
            "1",
            "--python",
            os.path.abspath(__file__),
            "--",
            "--vse-extract",
            cid,
        ]
        r = subprocess.run(cmd, env=env, cwd=REPO_ROOT)
        if r.returncode != 0:
            raise SystemExit(f"Dense MP4 extract failed for {cid} (exit {r.returncode})")
    else:
        print(f"=== SKY BAKE [1/3] DENSE MP4 CACHE HIT: {cid} ===")

    print(f"=== SKY BAKE [2/3] GODOT SKY VISIBILITY MASKS: {cid} ===")
    cmd_mask = [
        GODOT_GUI_EXE,
        "--rendering-driver",
        "opengl3",
        "--path",
        REPO_ROOT,
        "--script",
        SKY_BAKE_MASK_SCRIPT,
        "--",
        cid,
        mp4_idx_path,
        masks_dir,
    ]
    rm = subprocess.run(cmd_mask, env=env, cwd=REPO_ROOT)
    if rm.returncode != 0 or not os.path.isfile(masks_meta_path):
        raise SystemExit(f"Godot sky mask pass failed for {cid} (exit {rm.returncode})")

    print(f"=== SKY BAKE [3/3] BACKWARD PROJECTION & INPAINT ({TEX_W}x{TEX_H}): {cid} ===")
    meta = json.load(open(masks_meta_path, "r", encoding="utf-8"))
    w_img = int(meta["width"])
    h_img = int(meta["height"])
    sky_r = float(meta["sky_radius_local"])
    sky_origin = np.array(meta["sky_origin"], dtype=np.float64)
    sky_m = np.column_stack([
        np.array(meta["sky_bx"], dtype=np.float64),
        np.array(meta["sky_by"], dtype=np.float64),
        np.array(meta["sky_bz"], dtype=np.float64),
    ])

    all_frames = meta["frames"]
    usable_frames = []
    skipped_fade = 0
    for fmeta in all_frames:
        if float(fmeta.get("fade_alpha", 0.0)) > 0.02:
            skipped_fade += 1
            continue
        usable_frames.append(fmeta)

    if not usable_frames:
        raise SystemExit(f"No un-faded frames available to bake sky for {cid}")

    # Precompute valid eroded masks and MP4 RGB arrays once
    prepared = []
    for fmeta in usable_frames:
        fname = fmeta["file"]
        mp4_path = os.path.join(mp4_dir, fname)
        msk_path = os.path.join(masks_dir, fname)
        mp4_arr = np.asarray(Image.open(mp4_path).convert("RGB"), dtype=np.float32)
        msk_arr = np.asarray(Image.open(msk_path).convert("RGB"), dtype=np.uint8)
        eroded = _erode_mask(msk_arr[:, :, 0] > 240, r=5)

        if sky_cfg["speedline_mask_until"] > 0.0 and float(fmeta["time"]) < float(sky_cfg["speedline_mask_until"]):
            luma = 0.299 * mp4_arr[:, :, 0] + 0.587 * mp4_arr[:, :, 1] + 0.114 * mp4_arr[:, :, 2]
            local_mean = _box_sum_float(luma, r=7) / (15.0 * 15.0)
            max_rgb = mp4_arr.max(axis=2)
            min_rgb = mp4_arr.min(axis=2)
            sl_raw = ((luma - local_mean) > 10.0) & ((max_rgb - min_rgb) < 65.0) & (min_rgb > 140.0)
            eroded &= ~_dilate_mask(sl_raw, r=4)

        if not np.any(eroded):
            continue

        tan_y = math.tan(math.radians(float(fmeta["cam_fov"])) * 0.5)
        tan_x = tan_y * (float(w_img) / float(h_img))
        prepared.append({
            "mp4": mp4_arr,
            "mask": eroded,
            "cam_origin": np.array(fmeta["cam_origin"], dtype=np.float64),
            "cam_bx": np.array(fmeta["cam_bx"], dtype=np.float64),
            "cam_by": np.array(fmeta["cam_by"], dtype=np.float64),
            "cam_bz": np.array(fmeta["cam_bz"], dtype=np.float64),
            "tan_x": tan_x,
            "tan_y": tan_y,
        })

    u = (np.arange(TEX_W, dtype=np.float64) + 0.5) / TEX_W
    phi = (u - 0.5) * (2.0 * math.pi)
    cos_phi = np.cos(phi)
    sin_phi = np.sin(phi)

    max_v_row = int(math.ceil(0.65 * TEX_H))
    out_rgb = np.zeros((TEX_H, TEX_W, 3), dtype=np.float32)
    observed = np.zeros((TEX_H, TEX_W), dtype=bool)
    pct = float(sky_cfg["percentile"])
    use_custom_pct = abs(pct - 50.0) > 1e-3

    for y0 in range(0, min(max_v_row, TEX_H), STRIP_ROWS):
        y1 = min(y0 + STRIP_ROWS, min(max_v_row, TEX_H))
        sh = y1 - y0
        v_strip = (np.arange(y0, y1, dtype=np.float64) + 0.5) / TEX_H
        theta = v_strip * math.pi
        sin_th = np.sin(theta)[:, None]
        cos_th = np.cos(theta)[:, None]

        dx = sin_th * cos_phi[None, :]
        dy = np.broadcast_to(cos_th, (sh, TEX_W))
        dz = sin_th * sin_phi[None, :]
        dirs = np.stack([dx, dy, dz], axis=-1).reshape(-1, 3)
        p_world = (sky_r * dirs) @ sky_m.T + sky_origin[None, :]

        idx_chunks = []
        rgb_chunks = []
        for pf in prepared:
            rel = p_world - pf["cam_origin"][None, :]
            cz = -(rel @ pf["cam_bz"])
            valid_z = cz > 0.1
            if not np.any(valid_z):
                continue

            sub_idx = np.flatnonzero(valid_z)
            rel_s = rel[sub_idx]
            cz_s = cz[sub_idx]
            cx_s = rel_s @ pf["cam_bx"]
            cy_s = rel_s @ pf["cam_by"]

            ndc_x = cx_s / (cz_s * pf["tan_x"])
            ndc_y = cy_s / (cz_s * pf["tan_y"])
            px = (ndc_x * 0.5 + 0.5) * w_img - 0.5
            py = (0.5 - ndc_y * 0.5) * h_img - 0.5

            in_bounds = (px >= 1.0) & (px <= w_img - 2.0) & (py >= 1.0) & (py <= h_img - 2.0)
            if not np.any(in_bounds):
                continue

            sub_idx = sub_idx[in_bounds]
            px = px[in_bounds]
            py = py[in_bounds]

            ix0 = np.floor(px).astype(np.int32)
            iy0 = np.floor(py).astype(np.int32)
            ix1 = ix0 + 1
            iy1 = iy0 + 1

            msk = pf["mask"]
            all_sky = msk[iy0, ix0] & msk[iy0, ix1] & msk[iy1, ix0] & msk[iy1, ix1]
            if not np.any(all_sky):
                continue

            sub_idx = sub_idx[all_sky]
            px = px[all_sky]
            py = py[all_sky]
            ix0 = ix0[all_sky]
            iy0 = iy0[all_sky]
            ix1 = ix1[all_sky]
            iy1 = iy1[all_sky]

            fx = (px - ix0).astype(np.float32)[:, None]
            fy = (py - iy0).astype(np.float32)[:, None]
            mp4 = pf["mp4"]
            c00 = mp4[iy0, ix0]
            c10 = mp4[iy0, ix1]
            c01 = mp4[iy1, ix0]
            c11 = mp4[iy1, ix1]
            samp = (
                (c00 * (1.0 - fx) + c10 * fx) * (1.0 - fy)
                + (c01 * (1.0 - fx) + c11 * fx) * fy
            )

            idx_chunks.append(sub_idx.astype(np.int32))
            rgb_chunks.append(samp)

        if not idx_chunks:
            continue

        all_idx = np.concatenate(idx_chunks)
        all_rgb = np.vstack(rgb_chunks)
        order = np.argsort(all_idx, kind="mergesort")
        s_idx = all_idx[order]
        s_rgb = all_rgb[order]

        uniq_idx, starts, counts = np.unique(s_idx, return_index=True, return_counts=True)
        strip_out = np.zeros((sh * TEX_W, 3), dtype=np.float32)
        strip_obs = np.zeros(sh * TEX_W, dtype=bool)
        strip_obs[uniq_idx] = True

        # Vectorized fast paths for common small counts (1..4), exact sort/percentile for larger
        c1 = counts == 1
        if np.any(c1):
            strip_out[uniq_idx[c1]] = s_rgb[starts[c1]]
        c2 = counts == 2
        if np.any(c2):
            st2 = starts[c2]
            strip_out[uniq_idx[c2]] = 0.5 * (s_rgb[st2] + s_rgb[st2 + 1])
        c3 = counts == 3
        if np.any(c3):
            st3 = starts[c3]
            blk3 = np.stack([s_rgb[st3], s_rgb[st3 + 1], s_rgb[st3 + 2]], axis=1)
            blk3.sort(axis=1)
            strip_out[uniq_idx[c3]] = blk3[:, 1]
        c4 = counts == 4
        if np.any(c4):
            st4 = starts[c4]
            blk4 = np.stack([s_rgb[st4], s_rgb[st4 + 1], s_rgb[st4 + 2], s_rgb[st4 + 3]], axis=1)
            blk4.sort(axis=1)
            strip_out[uniq_idx[c4]] = 0.5 * (blk4[:, 1] + blk4[:, 2])

        c_hi = np.flatnonzero(counts >= 5)
        for gi in c_hi:
            st = int(starts[gi])
            cnt = int(counts[gi])
            grp = s_rgb[st : st + cnt]
            if use_custom_pct:
                strip_out[uniq_idx[gi]] = np.percentile(grp, pct, axis=0)
            else:
                strip_out[uniq_idx[gi]] = np.median(grp, axis=0)

        out_rgb[y0:y1] = strip_out.reshape(sh, TEX_W, 3)
        observed[y0:y1] = strip_obs.reshape(sh, TEX_W)

    observed, outliers_removed = _clean_observed_outliers(sky_cfg["preset"], out_rgb, observed)
    upper_rows = TEX_H // 2
    upper_cov = 100.0 * float(np.mean(observed[:upper_rows]))
    final_u8 = _inpaint_elevation_and_diffuse(out_rgb, observed)

    out_png = output_sky_png_path(cid)
    os.makedirs(os.path.dirname(out_png), exist_ok=True)
    Image.fromarray(final_u8, "RGB").save(out_png)

    # Generate valid .import via headless Godot, patch to Lossy WebP + mipmaps, then re-import
    subprocess.run([GODOT_CONSOLE_EXE, "--headless", "--path", REPO_ROOT, "--import"], env=env, check=True)
    _patch_import_to_webp_with_mipmaps(out_png)
    # Remove any old .ctex so Godot re-imports with the patched Lossy WebP + mipmap settings
    for old_ctex in os.listdir(IMPORTED_DIR):
        if old_ctex.startswith(os.path.basename(out_png) + "-"):
            try:
                os.remove(os.path.join(IMPORTED_DIR, old_ctex))
            except OSError:
                pass
    subprocess.run([GODOT_CONSOLE_EXE, "--headless", "--path", REPO_ROOT, "--import"], env=env, check=True)

    png_kb = os.path.getsize(out_png) / 1024.0
    ctex_kb = _ctex_size_kb(out_png)
    print(
        f"BAKED_SKY {cid}: frames_used={len(prepared)}, frames_skipped_fade={skipped_fade}, "
        f"outliers_removed={outliers_removed}, upper_hemi_coverage={upper_cov:.1f}%, "
        f"png={png_kb:.1f} KB, ctex={ctex_kb:.1f} KB -> {out_png}"
    )


if __name__ == "__main__":
    argv = sys.argv
    if "--vse-extract" in argv:
        idx = argv.index("--vse-extract")
        _extract_mp4_vse_in_blender(argv[idx + 1])
    else:
        for arg in argv[1:]:
            if not arg.startswith("-"):
                bake_cutscene_sky(arg, force="--force" in argv)
