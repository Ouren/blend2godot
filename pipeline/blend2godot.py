"""
Unified CLI for converting Blender cutscenes into native Godot 4.6 scenes
with per-cutscene anim-only .glb AnimationLibraries.

Usage:
  python Tools/CutscenePipeline/blend2godot.py doctor
  python Tools/CutscenePipeline/blend2godot.py list
  python Tools/CutscenePipeline/blend2godot.py inspect <CutsceneId_or_blend>
  python Tools/CutscenePipeline/blend2godot.py convert <CutsceneId|--all> [--qa] [--force] [--verbose]
  python Tools/CutscenePipeline/blend2godot.py build <CutsceneId|--all> [--qa] [--verbose]
  python Tools/CutscenePipeline/blend2godot.py extract-refs <CutsceneId|--all> [--force]
  python Tools/CutscenePipeline/blend2godot.py qa <CutsceneId|--all> [--verbose]
  python Tools/CutscenePipeline/blend2godot.py test
  python Tools/CutscenePipeline/blend2godot.py audit [--verbose]
  python Tools/CutscenePipeline/blend2godot.py verify-web [--verbose]
"""

import argparse
import glob
import hashlib
import json
import os
import pathlib
import re
import shutil
import struct
import subprocess
import sys
import time
import webbrowser

_PIPELINE_DIR = os.path.dirname(os.path.abspath(__file__))
if _PIPELINE_DIR not in sys.path:
    sys.path.insert(0, _PIPELINE_DIR)

from pipeline_config import (  # noqa: E402
    BLENDER_EXE,
    BUILD_SCRIPT,
    CATALOG_SCRIPT_PATH,
    CUTSCENE_ANIMS_DIR,
    DATA_DIR,
    EXPORT_SCRIPT,
    EXTRACT_REFS_SCRIPT,
    GODOT_CONSOLE_EXE,
    GODOT_GUI_EXE,
    IMPORTED_DIR,
    LAUNCHER_SCENE,
    MANIFEST_PATH,
    MATERIAL_RULES_PATH,
    PIPELINE_DIR,
    PROFILE_SCRIPT,
    QA_CAPTURE_SCRIPT,
    QA_DIFF_SCRIPT,
    REPO_ROOT,
    SHADER_COMPILE_SCRIPT,
    SHADING_SCRIPT_PATH,
    STAGING_ROOT,
    TEST_RUNTIME_SCRIPT,
    godot_env,
    get_supported_sky_cids,
    load_catalog_ids,
    load_manifests,
    load_material_rules,
    props_glb_path,
    qa_sheet_path,
    ref_frames_dir,
    resolve_cutscene_ids,
    staging_dir_for,
    timeline_path,
)

MAX_WEB_PCK_DELTA_MB = 10.0
MAX_TSCN_BYTES = 102400
FORBIDDEN_VIDEO_PATTERNS = ("VideoStreamPlayer", ".mp4", ".ogv", ".webm")
ALLOWED_GIT_PREFIXES = ("Cutscenes/", "Tools/", "export_presets.cfg")


def run_checked(cmd: list, env=None, capture: bool = False, stream_filter=None) -> str:
    print(">", " ".join(f'"{c}"' if " " in c else c for c in cmd))
    if stream_filter is not None or capture:
        res = subprocess.run(
            cmd,
            cwd=REPO_ROOT,
            env=env,
            text=True,
            capture_output=True,
        )
        out_text = res.stdout or ""
        err_text = res.stderr or ""
        if stream_filter is not None:
            for line in out_text.splitlines():
                if stream_filter(line):
                    print(line)
            if err_text:
                for line in err_text.splitlines():
                    if stream_filter(line):
                        print(line, file=sys.stderr)
        else:
            if out_text:
                print(out_text, end="" if out_text.endswith("\n") else "\n")
            if err_text:
                print(err_text, end="" if err_text.endswith("\n") else "\n", file=sys.stderr)
        if res.returncode != 0:
            if stream_filter is not None and res.returncode != 0:
                if out_text:
                    tail = "\n".join(out_text.splitlines()[-25:])
                    print(tail, file=sys.stderr)
                if err_text:
                    print(err_text, file=sys.stderr)
            raise SystemExit(f"Command failed with exit code {res.returncode}: {' '.join(cmd)}")
        return out_text + ("\n" + err_text if err_text else "")

    res = subprocess.run(cmd, cwd=REPO_ROOT, env=env, text=True)
    if res.returncode != 0:
        raise SystemExit(f"Command failed with exit code {res.returncode}: {' '.join(cmd)}")
    return ""


def _build_output_filter(verbose: bool):
    if verbose:
        return lambda _line: True
    noisy_prefixes = ("Scale Bounds ", "Original size:", "Compressed size:")
    return lambda line: not line.lstrip().startswith(noisy_prefixes)


def file_sha256(path: str) -> str:
    h = hashlib.sha256()
    with open(path, "rb") as f:
        while True:
            chunk = f.read(1024 * 1024)
            if not chunk:
                break
            h.update(chunk)
    return h.hexdigest()


def compute_export_hash(cid: str, blend_path: str, manifests: dict) -> str:
    """Hash inputs that actually affect Blender export_cutscene.py output."""
    h = hashlib.sha256()
    h.update(file_sha256(blend_path).encode("utf-8"))
    h.update(json.dumps(manifests[cid], sort_keys=True).encode("utf-8"))
    for py_dep in (EXPORT_SCRIPT, os.path.join(PIPELINE_DIR, "cutscene_math_contract.py")):
        if os.path.exists(py_dep):
            h.update(file_sha256(py_dep).encode("utf-8"))
    if os.path.exists(MATERIAL_RULES_PATH):
        with open(MATERIAL_RULES_PATH, "r", encoding="utf-8") as rf:
            rules = json.load(rf)
        relevant = {
            k: rules.get(k)
            for k in (
                "fade_materials",
                "fog_material_patterns",
                "rig_catalog",
                "enemy_catalog",
                "default_material_mode",
                "props_export_image_format",
                "point_light_energy_scale",
                "exact_or_prefix_rules",
                "asset_scan_dirs",
            )
            if k in rules
        }
        h.update(json.dumps(relevant, sort_keys=True).encode("utf-8"))
    return h.hexdigest()


def clear_stale_imported_animlibs(cid: str) -> int:
    if not os.path.isdir(IMPORTED_DIR):
        return 0
    removed = 0
    for pattern in (f"{cid}_*_Anim.glb-*",):
        for p in glob.glob(os.path.join(IMPORTED_DIR, pattern)):
            try:
                os.remove(p)
                removed += 1
            except OSError:
                pass
    if removed:
        print(f"Cleared {removed} stale .godot/imported entries for {cid}")
    return removed


def _parse_build_metrics(build_out: str) -> dict:
    metrics = {}
    pat = re.compile(
        r"BUILT\s+([A-Za-z0-9_]+):\s+director_anim=(\d+)KB\s+(?:\+\s+cam_anim=\d+KB\s+)?\+\s+imported_libs=(\d+)KB\s+=\s+(\d+)KB.*,\s+\.tscn=(\d+)KB"
    )
    for m in pat.finditer(build_out):
        metrics[m.group(1)] = {
            "director_kb": int(m.group(2)),
            "lib_kb": int(m.group(3)),
            "anim_kb": int(m.group(4)),
            "tscn_kb": int(m.group(5)),
        }
    return metrics


def _parse_qa_metrics(qa_out: str) -> dict:
    m = re.search(r"QA SHEET\s+([A-Za-z0-9_]+):\s+rows=(\d+)\s+mean_edge_iou=([\d.]+)\s+mean_mae=([\d.]+)", qa_out)
    if not m:
        return {}
    return {
        "rows": int(m.group(2)),
        "edge_iou": float(m.group(3)),
        "mae": float(m.group(4)),
    }


def _print_summary_table(cids: list, build_metrics: dict, qa_metrics: dict, elapsed_s: float) -> None:
    print("\n=== SUMMARY ===")
    header = f"{'CutsceneId':<20} {'tscn':>8} {'Anim':>9} {'EdgeIoU':>8} {'MAE':>7} {'Status':<8}"
    print(header)
    print("-" * len(header))
    for cid in cids:
        bm = build_metrics.get(cid, {})
        qm = qa_metrics.get(cid, {})
        tscn_s = f"{bm['tscn_kb']} KB" if "tscn_kb" in bm else "-"
        anim_s = f"{bm['anim_kb']} KB" if "anim_kb" in bm else "-"
        iou_s = f"{qm['edge_iou']:.3f}" if "edge_iou" in qm else "-"
        mae_s = f"{qm['mae']:.3f}" if "mae" in qm else "-"
        print(f"{cid:<20} {tscn_s:>8} {anim_s:>9} {iou_s:>8} {mae_s:>7} {'PASS':<8}")
    print(f"Total elapsed: {elapsed_s:.2f}s")


def cmd_doctor():
    print("=== CUTSCENE PIPELINE DOCTOR ===")
    checks = []

    def record(name: str, ok: bool, detail: str):
        checks.append(ok)
        tag = "PASS" if ok else "FAIL"
        print(f"  [{tag}] {name}: {detail}")

    # 1. Blender executable
    if os.path.isfile(BLENDER_EXE) or shutil.which(BLENDER_EXE):
        r = subprocess.run([BLENDER_EXE, "--version"], capture_output=True, text=True)
        ver = (r.stdout or "").splitlines()[0] if r.stdout else f"exit {r.returncode}"
        record("Blender", r.returncode == 0, f"{BLENDER_EXE} ({ver})")
    else:
        record("Blender", False, f"Not found: {BLENDER_EXE}")

    # 2. Godot console & GUI executables
    env = godot_env()
    for label, exe in (("Godot Console", GODOT_CONSOLE_EXE), ("Godot GUI", GODOT_GUI_EXE)):
        if os.path.isfile(exe) or shutil.which(exe):
            r = subprocess.run([exe, "--version"], capture_output=True, text=True, env=env)
            ver = (r.stdout or "").strip()
            record(label, r.returncode == 0, f"{exe} ({ver})")
        else:
            record(label, False, f"Not found: {exe}")

    # 3. Python imaging packages
    for pkg in ("PIL", "numpy"):
        try:
            mod = __import__(pkg)
            record(f"Python {pkg}", True, getattr(mod, "__version__", "installed"))
        except Exception as e:
            record(f"Python {pkg}", False, str(e))

    # 4. Config JSON files & source media
    manifests = {}
    try:
        manifests = load_manifests()
        record("manifests.json", isinstance(manifests, dict) and len(manifests) > 0, f"{len(manifests)} cutscenes")
    except Exception as e:
        record("manifests.json", False, str(e))

    rules = {}
    try:
        with open(MATERIAL_RULES_PATH, "r", encoding="utf-8") as rf:
            rules = json.load(rf)
        record("material_rules.json", isinstance(rules, dict), f"{len(rules.get('exact_or_prefix_rules', []))} rules")
    except Exception as e:
        record("material_rules.json", False, str(e))

    for cid, mf in manifests.items():
        bp = os.path.join(DATA_DIR, mf["blend"])
        mp_rel = str(mf.get("mp4", "")).strip()
        if mp_rel:
            mp = os.path.join(DATA_DIR, mp_rel)
            record(f"Source {cid}", os.path.isfile(bp) and os.path.isfile(mp), f"blend={'OK' if os.path.isfile(bp) else 'MISSING'}, mp4={'OK' if os.path.isfile(mp) else 'MISSING'}")
        else:
            record(f"Source {cid}", os.path.isfile(bp), f"blend={'OK' if os.path.isfile(bp) else 'MISSING'}, mp4=OPTIONAL(unset)")

    # 5. Referenced res://Assets/... files on disk (including CutsceneShading.gd)
    asset_refs = set()
    for cfg_path in (MANIFEST_PATH, MATERIAL_RULES_PATH, SHADING_SCRIPT_PATH, os.path.join(REPO_ROOT, BUILD_SCRIPT)):
        if os.path.isfile(cfg_path):
            txt = open(cfg_path, "r", encoding="utf-8", errors="ignore").read()
            asset_refs.update(re.findall(r'"(res://Assets/[^"]+)"', txt))
            asset_refs.update(re.findall(r"'(res://Assets/[^']+)'", txt))
    missing_assets = [r for r in sorted(asset_refs) if not os.path.exists(os.path.join(REPO_ROOT, r[len("res://"):]))]
    record("Repo res://Assets refs", len(missing_assets) == 0, f"{len(asset_refs)} checked" + (f", missing={missing_assets}" if missing_assets else ""))

    # 5b. Canonical CutsceneCatalog.gd IDs match manifests.json
    cat_ids = load_catalog_ids()
    mf_ids = list(manifests.keys())
    record("CutsceneCatalog sync", cat_ids == mf_ids, f"catalog={cat_ids} vs manifests={mf_ids}")

    # 5c. Baked impostor atlas, quad, and shader exist when enemy_catalog is configured
    enemy_cat = rules.get("enemy_catalog", {}) if isinstance(rules, dict) else {}
    if enemy_cat:
        imp_req = (
            os.path.join(REPO_ROOT, "Cutscenes", "Textures", "TEX_Enemy_Impostor_Atlas.png"),
            os.path.join(REPO_ROOT, "Cutscenes", "Actors", "Meshes", "enemy_impostor_quad.res"),
            os.path.join(REPO_ROOT, "Cutscenes", "Shaders", "cutscene_impostor_fx.gdshader"),
        )
        missing_imp = [os.path.relpath(p, REPO_ROOT) for p in imp_req if not os.path.isfile(p)]
        record("Enemy impostor assets", len(missing_imp) == 0, "all 3 present" if not missing_imp else f"missing={missing_imp}")
    else:
        record("Enemy impostor assets", True, "skipped (no enemy_catalog entries)")

    # 6. Writable staging root
    try:
        os.makedirs(STAGING_ROOT, exist_ok=True)
        probe = os.path.join(STAGING_ROOT, ".doctor_write_probe")
        with open(probe, "w", encoding="utf-8") as pf:
            pf.write("ok")
        os.remove(probe)
        record("Staging writable", True, STAGING_ROOT)
    except Exception as e:
        record("Staging writable", False, f"{STAGING_ROOT}: {e}")

    passed = sum(1 for c in checks if c)
    print(f"\nDoctor summary: {passed}/{len(checks)} checks passed.")
    if passed != len(checks):
        raise SystemExit(1)


def cmd_list():
    manifests = load_manifests()
    print(f"Data dir   : {DATA_DIR}")
    print(f"Staging dir: {STAGING_ROOT}\n")
    hdr = f"{'CutsceneId':<18} {'Blend':<32} {'Frames':<14} {'Cache':<8} {'Scene':<10} {'Refs':>5} {'Sheet':<5}"
    print(hdr)
    print("-" * len(hdr))
    for cid, mf in manifests.items():
        blend_name = mf["blend"]
        blend_path = os.path.join(DATA_DIR, blend_name)
        f_cnt = int(mf["frame_end"]) - int(mf["frame_start"]) + 1
        dur = f_cnt / float(mf["fps"])
        frames_s = f"{f_cnt}f ({dur:.1f}s)"

        stage_dir = staging_dir_for(cid)
        hash_file = os.path.join(stage_dir, ".export_hash")
        tl_path = timeline_path(cid)
        props_path = props_glb_path(cid)
        if not (os.path.isfile(tl_path) and os.path.isfile(props_path) and os.path.isfile(hash_file)):
            cache_s = "MISSING"
        elif os.path.isfile(blend_path):
            cached = open(hash_file, "r", encoding="utf-8").read().strip()
            cache_s = "HIT" if compute_export_hash(cid, blend_path, manifests) == cached else "STALE"
        else:
            cache_s = "NO_BLEND"

        tscn_path = os.path.join(REPO_ROOT, "Cutscenes", "Scenes", f"{cid}.tscn")
        scene_s = f"{os.path.getsize(tscn_path) / 1024:.1f} KB" if os.path.isfile(tscn_path) else "UNBUILT"

        idx_path = os.path.join(ref_frames_dir(cid), "index.json")
        ref_cnt = 0
        if os.path.isfile(idx_path):
            try:
                ref_cnt = len(json.load(open(idx_path, "r", encoding="utf-8")))
            except Exception:
                ref_cnt = 0

        sheet_path = qa_sheet_path(cid)
        sheet_s = "YES" if os.path.isfile(sheet_path) else "NO"
        print(f"{cid:<18} {blend_name:<32} {frames_s:<14} {cache_s:<8} {scene_s:<10} {ref_cnt:>5} {sheet_s:<5}")


def cmd_inspect(target: str) -> dict:
    manifests = load_manifests()
    if target in manifests:
        blend_path = os.path.join(DATA_DIR, manifests[target]["blend"])
        inspect_arg = target
    else:
        blend_path = target if os.path.isfile(target) else (target if os.path.isabs(target) else os.path.join(DATA_DIR, target))
        inspect_arg = os.path.splitext(os.path.basename(blend_path))[0]
    if not os.path.exists(blend_path):
        raise SystemExit(f"Missing .blend file: {blend_path}")

    out = run_checked(
        [BLENDER_EXE, "--background", "--factory-startup", "--python-exit-code", "1", blend_path, "--python", EXPORT_SCRIPT, "--", "--inspect", inspect_arg],
        env=godot_env(),
        capture=True,
    )
    m = re.search(r"INSPECT_JSON_START\s*(\{.*\})\s*INSPECT_JSON_END", out, re.S)
    if not m:
        raise SystemExit("Did not receive INSPECT_JSON output from Blender.")
    data = json.loads(m.group(1))
    print(json.dumps(data, indent=2))
    return data


def _sanitize_cutscene_id(raw: str) -> str:
    cid = re.sub(r"[^A-Za-z0-9_]+", "_", str(raw or "").strip()).strip("_")
    return cid or "Cutscene"


def register_blend_cutscene(
    blend_path: str,
    inspect_report: dict,
    manifests_path: str,
    catalog_path: str,
    data_dir: str,
    cutscene_id: str = "",
    refresh_manifest: bool = False,
) -> str:
    """Non-destructively register a .blend file in manifests.json and CutsceneCatalog.gd."""
    blend_abs = os.path.abspath(blend_path)
    stem = os.path.splitext(os.path.basename(blend_abs))[0]
    cid = _sanitize_cutscene_id(cutscene_id or stem)
    label = cid.replace("_", " ").strip()

    try:
        data_abs = os.path.abspath(data_dir)
        common = os.path.commonpath([blend_abs, data_abs])
        if os.path.normcase(common) == os.path.normcase(data_abs):
            blend_val = os.path.relpath(blend_abs, data_abs).replace("\\", "/")
        else:
            blend_val = blend_abs.replace("\\", "/")
    except ValueError:
        blend_val = blend_abs.replace("\\", "/")

    manifests = {}
    if os.path.isfile(manifests_path):
        with open(manifests_path, "r", encoding="utf-8") as f:
            manifests = json.load(f) or {}

    if cid not in manifests or refresh_manifest:
        manifests[cid] = {
            "blend": blend_val,
            "mp4": "",
            "fps": float(inspect_report.get("fps", 30.0)),
            "frame_start": int(inspect_report.get("frame_start", 1)),
            "frame_end": int(inspect_report.get("frame_end", 30)),
            "exclude_collections": [],
            "sky_texture": "",
            "sky_bake": {
                "enabled": False,
                "preset": "none",
                "dense_intro_frames": 0,
                "speedline_mask_until": 0.0,
                "percentile": 50.0,
            },
            "world_bg_color": inspect_report.get("world_bg_color", [0.16, 0.20, 0.28]),
            "ambient_energy": float(inspect_report.get("ambient_energy", 0.45)),
            "fade_objects": [],
            "actors": {},
        }
        os.makedirs(os.path.dirname(os.path.abspath(manifests_path)), exist_ok=True)
        with open(manifests_path, "w", encoding="utf-8") as f:
            json.dump(manifests, f, indent=2)
            f.write("\n")

    if os.path.isfile(catalog_path):
        with open(catalog_path, "r", encoding="utf-8") as cf:
            cat_txt = cf.read()
        if not re.search(rf'"id"\s*:\s*"{re.escape(cid)}"', cat_txt):
            entry_line = f'\t{{"id": "{cid}", "label": "{label}", "scene_path": "res://Cutscenes/Scenes/{cid}.tscn"}},'
            m_arr = re.search(r"(const\s+_ENTRIES\s*:\s*Array\[Dictionary\]\s*=\s*\[)(.*?)(\n\])", cat_txt, re.S)
            if m_arr:
                body = m_arr.group(2).rstrip()
                new_body = f"{body}\n{entry_line}" if body else f"\n{entry_line}"
                cat_txt = cat_txt[:m_arr.start(2)] + new_body + cat_txt[m_arr.end(2):]
                with open(catalog_path, "w", encoding="utf-8") as f:
                    f.write(cat_txt)
    return cid


def cmd_add_blend(blend_arg: str, cutscene_id: str = "", refresh_manifest: bool = False) -> str:
    blend_path = blend_arg if os.path.isfile(blend_arg) else (blend_arg if os.path.isabs(blend_arg) else os.path.join(DATA_DIR, blend_arg))
    if not os.path.isfile(blend_path):
        raise SystemExit(f"Missing .blend file: {blend_path}")
    print(f"=== INSPECTING DROP-IN BLEND: {blend_path} ===")
    report = cmd_inspect(blend_path)
    cat_path = os.path.join(REPO_ROOT, "Cutscenes", "Runtime", "CutsceneCatalog.gd")
    cid = register_blend_cutscene(
        blend_path,
        report,
        MANIFEST_PATH,
        cat_path,
        DATA_DIR,
        cutscene_id=cutscene_id,
        refresh_manifest=refresh_manifest,
    )
    print(f"REGISTERED {cid} -> manifests.json & CutsceneCatalog.gd")
    return cid


def cmd_extract_refs(cids: list, force: bool = False):
    manifests = load_manifests()
    env = godot_env()
    for cid in cids:
        idx_path = os.path.join(ref_frames_dir(cid), "index.json")
        if not force and os.path.isfile(idx_path):
            print(f"=== REF FRAMES CACHE HIT: {cid} (use --force to re-extract) ===")
            continue
        mp4_rel = str(manifests[cid].get("mp4", "")).strip()
        if not mp4_rel:
            raise SystemExit(f"No reference 'mp4' configured for '{cid}' in manifests.json (required for extract-refs/qa).")
        mp4_path = os.path.join(DATA_DIR, mp4_rel)
        if not os.path.isfile(mp4_path):
            raise SystemExit(f"Missing reference .mp4: {mp4_path}")
        print(f"=== EXTRACTING MP4 REF FRAMES: {cid} ===")
        run_checked(
            [BLENDER_EXE, "--background", "--factory-startup", "--python-exit-code", "1", "--python", EXTRACT_REFS_SCRIPT, "--", cid],
            env=env,
        )


def cmd_qa(cids: list, verbose: bool = False, _standalone: bool = True) -> dict:
    t0 = time.monotonic()
    env = godot_env()
    cmd_extract_refs(cids, force=False)
    qa_metrics = {}
    for cid in cids:
        print(f"=== QA: {cid} ===")
        cap_out = run_checked(
            [GODOT_GUI_EXE, "--rendering-driver", "opengl3", "--path", REPO_ROOT, "--script", QA_CAPTURE_SCRIPT, "--", cid],
            env=env,
            capture=not verbose,
        )
        if not verbose:
            for line in cap_out.splitlines():
                if line.startswith("CAPTURED ") or "ERROR" in line:
                    print(line)
        diff_out = run_checked([sys.executable, QA_DIFF_SCRIPT, cid], env=env, capture=True)
        parsed = _parse_qa_metrics(diff_out)
        if parsed:
            qa_metrics[cid] = parsed
    if _standalone:
        _print_summary_table(cids, {}, qa_metrics, time.monotonic() - t0)
    return qa_metrics


def cmd_build(cids: list, do_qa: bool = False, verbose: bool = False):
    t0 = time.monotonic()
    env = godot_env()
    for cid in cids:
        tl_path = timeline_path(cid)
        props_path = props_glb_path(cid)
        if not os.path.isfile(tl_path) or not os.path.isfile(props_path):
            raise SystemExit(
                f"Missing staging exports for '{cid}' under {staging_dir_for(cid)}.\n"
                f"Run first: python Tools/CutscenePipeline/blend2godot.py convert {cid}"
            )

    print(f"=== GODOT BUILD SCENES: {', '.join(cids)} ===")
    build_out = run_checked(
        [GODOT_CONSOLE_EXE, "--rendering-driver", "opengl3", "--path", REPO_ROOT, "--script", BUILD_SCRIPT, "--", *cids],
        env=env,
        stream_filter=_build_output_filter(verbose),
    )
    build_metrics = _parse_build_metrics(build_out)
    qa_metrics = cmd_qa(cids, verbose=verbose, _standalone=False) if do_qa else {}
    _print_summary_table(cids, build_metrics, qa_metrics, time.monotonic() - t0)


def cmd_convert(cids: list, do_qa: bool, force: bool, verbose: bool = False):
    t0 = time.monotonic()
    manifests = load_manifests()
    env = godot_env()
    exported_any = False

    for cid in cids:
        blend_path = os.path.join(DATA_DIR, manifests[cid]["blend"])
        if not os.path.exists(blend_path):
            raise SystemExit(f"Missing .blend file: {blend_path}")

        stage_dir = staging_dir_for(cid)
        os.makedirs(stage_dir, exist_ok=True)
        hash_file = os.path.join(stage_dir, ".export_hash")
        cur_hash = compute_export_hash(cid, blend_path, manifests)
        cached = ""
        if os.path.exists(hash_file):
            with open(hash_file, "r", encoding="utf-8") as hf:
                cached = hf.read().strip()

        tl_path = timeline_path(cid)
        props_path = props_glb_path(cid)
        if force or cur_hash != cached or not os.path.exists(tl_path) or not os.path.exists(props_path):
            print(f"=== BLENDER EXPORT: {cid} ===")
            run_checked(
                [BLENDER_EXE, "--background", "--factory-startup", "--python-exit-code", "1", blend_path, "--python", EXPORT_SCRIPT, "--", cid],
                env=env,
            )
            with open(hash_file, "w", encoding="utf-8") as hf:
                hf.write(cur_hash)
            clear_stale_imported_animlibs(cid)
            exported_any = True
        else:
            print(f"=== BLENDER CACHE HIT: {cid} (use --force to re-export) ===")

    # Run Godot headless --import so any new/updated AnimationLibrary .glb sidecars compile via EditorScenePostImport
    if exported_any or not os.path.isdir(IMPORTED_DIR):
        print("=== GODOT HEADLESS IMPORT ===")
        run_checked([GODOT_CONSOLE_EXE, "--headless", "--path", REPO_ROOT, "--import"], env=env)

    # Build Godot cutscene scenes with opengl3 so MultiMesh buffers persist cleanly, then enforce validation & budgets
    print(f"=== GODOT BUILD SCENES: {', '.join(cids)} ===")
    build_out = run_checked(
        [GODOT_CONSOLE_EXE, "--rendering-driver", "opengl3", "--path", REPO_ROOT, "--script", BUILD_SCRIPT, "--", *cids],
        env=env,
        stream_filter=_build_output_filter(verbose),
    )
    build_metrics = _parse_build_metrics(build_out)
    qa_metrics = cmd_qa(cids, verbose=verbose, _standalone=False) if do_qa else {}
    _print_summary_table(cids, build_metrics, qa_metrics, time.monotonic() - t0)


def _check_video_refs() -> None:
    cutscenes_root = os.path.join(REPO_ROOT, "Cutscenes")
    hits = []
    for root_dir, _, files in os.walk(cutscenes_root):
        for fn in files:
            if not fn.endswith((".gd", ".tscn", ".tres", ".gdshader")):
                continue
            fp = os.path.join(root_dir, fn)
            with open(fp, "r", encoding="utf-8", errors="ignore") as f:
                txt = f.read()
            for pat in FORBIDDEN_VIDEO_PATTERNS:
                if pat in txt:
                    hits.append(f"{fp}: {pat}")
    if hits:
        raise SystemExit("VIDEO REF CHECK FAIL:\n" + "\n".join(hits))
    print("Video reference check: PASS (0 hits)")


def _check_orphans() -> None:
    cut_dir = os.path.join(REPO_ROOT, "Cutscenes")
    referenced = set()
    scan_files = []
    for dp, _, files in os.walk(REPO_ROOT):
        if any(part in (".git", ".godot", "_staging", "__pycache__") for part in pathlib.Path(dp).parts):
            continue
        for f in files:
            if f.endswith((".tscn", ".tres", ".gd", ".res", ".json", ".py")):
                scan_files.append(os.path.join(dp, f))

    pat = re.compile(rb"res://Cutscenes/[A-Za-z0-9_./-]+")
    for sf in scan_files:
        try:
            data = open(sf, "rb").read()
            for m in pat.findall(data):
                referenced.add(m.decode("utf-8", errors="ignore"))
        except OSError:
            pass

    orphans = []
    for dp, _, files in os.walk(cut_dir):
        for f in sorted(files):
            if f.endswith((".import", ".uid")):
                continue
            rel = "res://" + os.path.relpath(os.path.join(dp, f), REPO_ROOT).replace("\\", "/")
            if rel == LAUNCHER_SCENE:
                continue
            if rel not in referenced:
                orphans.append(rel)

    props_dir = os.path.join(cut_dir, "Props")
    tex_dir = os.path.join(cut_dir, "Textures")
    props_files = [f for f in os.listdir(props_dir) if f.endswith(".res")] if os.path.isdir(props_dir) else []
    props_bytes = sum(os.path.getsize(os.path.join(props_dir, f)) for f in props_files)
    tex_files = [f for f in os.listdir(tex_dir) if not f.endswith(".import")] if os.path.isdir(tex_dir) else []
    tex_bytes = sum(os.path.getsize(os.path.join(tex_dir, f)) for f in tex_files)
    print(f"Cutscenes/Props   : {len(props_files)} files, {props_bytes / 1024:.1f} KB")
    print(f"Cutscenes/Textures: {len(tex_files)} files, {tex_bytes / 1024:.1f} KB")
    print(f"Orphan audit      : ORPHANS={len(orphans)}")
    if orphans:
        for o in orphans:
            print("  ORPHAN:", o)
        raise SystemExit(f"ORPHAN AUDIT FAIL: {len(orphans)} unreferenced files under Cutscenes/")


def _check_launcher_smoke(verbose: bool = False) -> None:
    env = godot_env()
    out = run_checked(
        [GODOT_CONSOLE_EXE, "--headless", "--path", REPO_ROOT, LAUNCHER_SCENE, "--quit-after", "30"],
        env=env,
        capture=not verbose,
    )
    if not verbose:
        for line in out.splitlines():
            if "SCRIPT ERROR" in line or "Failed loading" in line:
                print(line, file=sys.stderr)
    if "Failed loading" in out or "SCRIPT ERROR" in out:
        raise SystemExit("LAUNCHER SMOKE BOOT FAIL: Errors reported while loading CutsceneDebugLauncher.tscn")
    print(f"Launcher smoke boot ({LAUNCHER_SCENE}): PASS")


def cmd_test():
    print("=== CUTSCENE PYTHON UNIT TESTS ===")
    py_test = os.path.join(_PIPELINE_DIR, "test_cutscene_pipeline.py")
    run_checked([sys.executable, py_test, "-v"])
    print("=== CUTSCENE RUNTIME TESTS ===")
    env = godot_env()
    run_checked(
        [GODOT_CONSOLE_EXE, "--rendering-driver", "opengl3", "--path", REPO_ROOT, "--script", TEST_RUNTIME_SCRIPT],
        env=env,
    )


def cmd_profile(cids: list, check: bool = False):
    env = godot_env()
    extra = ["--check"] if check else []
    print(f"=== PROFILE OPENGL3 (UNVSYNC 1280x720): {', '.join(cids)} ===")
    run_checked(
        [GODOT_CONSOLE_EXE, "--rendering-driver", "opengl3", "--disable-vsync", "--max-fps", "0", "--path", REPO_ROOT, "--script", PROFILE_SCRIPT, "--", "--mode", "opengl3", *extra, *cids],
        env=env,
    )
    print(f"=== PROFILE HEADLESS CPU: {', '.join(cids)} ===")
    run_checked(
        [GODOT_CONSOLE_EXE, "--headless", "--path", REPO_ROOT, "--script", PROFILE_SCRIPT, "--", "--mode", "headless", *extra, *cids],
        env=env,
    )


def cmd_audit(verbose: bool = False, strict_sandbox: bool = False):
    print("=== CUTSCENE PIPELINE AUDIT ===")
    manifests = load_manifests()
    rules = load_material_rules()
    forbidden_tokens = [str(t) for t in rules.get("forbidden_scene_tokens", []) if str(t)]

    # 1. Zero-orphan check + Props/Textures summary
    _check_orphans()

    # 2. Scene budgets, inline ArrayMesh, and stale deleted texture refs
    scene_errors = []
    for cid in manifests.keys():
        p = os.path.join(REPO_ROOT, "Cutscenes", "Scenes", f"{cid}.tscn")
        if not os.path.isfile(p):
            scene_errors.append(f"Missing scene: {p}")
            continue
        sz = os.path.getsize(p)
        txt = open(p, "r", encoding="utf-8").read()
        arr_cnt = len(re.findall(r'\[sub_resource type="ArrayMesh"', txt))
        stale = [tok for tok in forbidden_tokens if tok in txt]
        if sz > MAX_TSCN_BYTES:
            scene_errors.append(f"{cid}.tscn exceeds {MAX_TSCN_BYTES} B: {sz} B")
        if arr_cnt > 0:
            scene_errors.append(f"{cid}.tscn has {arr_cnt} inline ArrayMesh blocks")
        if stale:
            scene_errors.append(f"{cid}.tscn references forbidden tokens: {stale}")
        print(f"  {cid:<18} .tscn={sz:6d} B (inline_ArrayMesh={arr_cnt}, stale_tex={len(stale)})")
    if scene_errors:
        raise SystemExit("SCENE BUDGET CHECK FAIL:\n  " + "\n  ".join(scene_errors))

    # 3. Video reference check
    _check_video_refs()

    # 4. Headless CutsceneDebugLauncher smoke boot
    _check_launcher_smoke(verbose=verbose)

    # 5. Git sandbox isolation check (enforced only with --strict-sandbox)
    r = subprocess.run(["git", "status", "--porcelain"], cwd=REPO_ROOT, capture_output=True, text=True)
    if r.returncode != 0:
        if strict_sandbox:
            raise SystemExit(f"git status failed: {r.stderr}")
        print("Sandbox isolation check: skipped (not a git repository)")
    else:
        bad_paths = []
        for line in r.stdout.splitlines():
            if not line.strip():
                continue
            rel = line[3:].strip().strip('"')
            if " -> " in rel:
                rel = rel.split(" -> ")[-1].strip('"')
            if not rel.startswith(ALLOWED_GIT_PREFIXES):
                bad_paths.append(rel)
        if bad_paths:
            msg = "Unexpected files modified outside Cutscenes/, Tools/, export_presets.cfg:\n  " + "\n  ".join(bad_paths)
            if strict_sandbox:
                raise SystemExit("SANDBOX ISOLATION FAIL: " + msg)
            print("Sandbox isolation note (pass --strict-sandbox to fail): " + msg)
        else:
            print("Sandbox isolation (git status --porcelain): PASS")
    print("Audit: ALL PASS")


def parse_pck_header(pck_path: str) -> tuple:
    """Verify Godot 4 .pck magic/version header."""
    with open(pck_path, "rb") as f:
        header = f.read(20)
        if len(header) < 20 or header[:4] != b"GDPC":
            raise RuntimeError(f"Not a Godot PCK file: {pck_path}")
        pack_ver, major, minor, patch = struct.unpack_from("<4I", header, 4)
    return pack_ver, major, minor, patch


def cmd_bake_skies(cids: list, force: bool = False):
    from bake_cutscene_skies import bake_cutscene_sky

    for cid in cids:
        bake_cutscene_sky(cid, force=force)


def cmd_verify_web(verbose: bool = False):
    env = godot_env()

    # 1. Shader compile check
    print("=== 1. SHADER COMPILE CHECK ===")
    run_checked([GODOT_CONSOLE_EXE, "--headless", "--path", REPO_ROOT, "--script", SHADER_COMPILE_SCRIPT], env=env)

    # 2. Zero video references check in Cutscenes/
    print("=== 2. VIDEO REFERENCE CHECK ===")
    _check_video_refs()

    # 3. Export temporary Web .pck and inspect contents
    print("=== 3. WEB PCK EXPORT & AUDIT ===")
    tmp_pck = os.path.join(STAGING_ROOT, "verify_web_tmp.pck")
    if os.path.exists(tmp_pck):
        os.remove(tmp_pck)
    try:
        export_out = run_checked([GODOT_CONSOLE_EXE, "--headless", "--path", REPO_ROOT, "--export-pack", "Web", tmp_pck], env=env, capture=True)
        pck_bytes = os.path.getsize(tmp_pck)
        pack_ver, major, minor, _patch = parse_pck_header(tmp_pck)
        pck_paths = re.findall(r"Storing File:\s+(res://[^\r\n]+)", export_out)
        print(f"PCK header: version={pack_ver}, godot={major}.{minor}")

        leaks = [
            p for p in pck_paths
            if p.startswith("res://Tools/") or p.endswith(".mp4") or p.endswith(".blend") or (p.startswith("res://Cutscenes/Animations/") and p.endswith(".glb"))
        ]
        cutscene_entries = [p for p in pck_paths if p.startswith("res://Cutscenes/") or "_Anim.glb-" in p]
        print(f"Web PCK size={pck_bytes / (1024*1024):.2f} MB ({pck_bytes} bytes), stored_entries={len(pck_paths)}, cutscene_entries={len(cutscene_entries)}")
        if leaks:
            print("WARNING/FAIL leaked paths in Web PCK:")
            for lk in leaks[:20]:
                print("  LEAK:", lk)
            raise SystemExit(f"Web PCK leak check FAILED ({len(leaks)} forbidden entries)")

        # Compute on-disk Cutscenes/ + imported cutscene animlib size (matches PCK contribution upper bound)
        cutscenes_root = os.path.join(REPO_ROOT, "Cutscenes")
        cutscene_disk_bytes = 0
        for root_dir, _, files in os.walk(cutscenes_root):
            for fn in files:
                if fn.endswith(".glb"):
                    continue
                cutscene_disk_bytes += os.path.getsize(os.path.join(root_dir, fn))
        for p in glob.glob(os.path.join(IMPORTED_DIR, "*_Anim.glb-*.res")):
            cutscene_disk_bytes += os.path.getsize(p)
        print(f"Cutscenes on-disk compiled/runtime footprint: {cutscene_disk_bytes / (1024*1024):.2f} MB (cap {MAX_WEB_PCK_DELTA_MB:.1f} MB)")
        if cutscene_disk_bytes > MAX_WEB_PCK_DELTA_MB * 1024 * 1024:
            raise SystemExit(f"Cutscene footprint exceeds {MAX_WEB_PCK_DELTA_MB} MB cap")

        # 4. Headless --main-pack smoke boot
        print("=== 4. HEADLESS MAIN-PACK SMOKE BOOT ===")
        run_checked([GODOT_CONSOLE_EXE, "--headless", "--main-pack", tmp_pck, "--quit-after", "300"], env=env)

        # 5. Orphan & launcher release gates
        print("=== 5. ORPHAN & LAUNCHER GATES ===")
        _check_orphans()
        _check_launcher_smoke(verbose=verbose)
        print("Web verification: ALL PASS")
    finally:
        if os.path.exists(tmp_pck):
            os.remove(tmp_pck)


def _stat_sig(path: str) -> tuple:
    try:
        st = os.stat(path)
        return (st.st_mtime_ns, st.st_size)
    except OSError:
        return (0, 0)


def _write_live_reload_marker(cids: list) -> str:
    os.makedirs(STAGING_ROOT, exist_ok=True)
    marker_path = os.path.join(STAGING_ROOT, "_live_reload.json")
    with open(marker_path, "w", encoding="utf-8") as f:
        json.dump({"updated_at": time.time(), "cutscenes": list(cids)}, f, indent=2)
    return marker_path


def cmd_watch(cids: list, interval: float = 1.0, once: bool = False) -> None:
    manifests = load_manifests()
    blend_paths = {cid: os.path.join(DATA_DIR, manifests[cid]["blend"]) for cid in cids}
    watch_blends = {cid: _stat_sig(p) for cid, p in blend_paths.items()}
    watch_rules = _stat_sig(MATERIAL_RULES_PATH)
    watch_mf = _stat_sig(MANIFEST_PATH)
    print(f"=== WATCHING {len(cids)} CUTSCENE(S): {', '.join(cids)} (Ctrl+C to stop) ===")
    if once:
        print("Watch check (once): OK")
        return
    try:
        while True:
            time.sleep(max(0.2, interval))
            dirty_blends = []
            for cid, p in blend_paths.items():
                sig = _stat_sig(p)
                if sig != watch_blends[cid] and sig != (0, 0):
                    dirty_blends.append(cid)
            rules_sig = _stat_sig(MATERIAL_RULES_PATH)
            mf_sig = _stat_sig(MANIFEST_PATH)
            rules_changed = (rules_sig != watch_rules and rules_sig != (0, 0))
            mf_changed = (mf_sig != watch_mf and mf_sig != (0, 0))
            if not dirty_blends and not rules_changed and not mf_changed:
                continue
            # Brief debounce so Blender finishes writing .blend
            time.sleep(0.35)
            for cid in dirty_blends:
                watch_blends[cid] = _stat_sig(blend_paths[cid])
            watch_rules = _stat_sig(MATERIAL_RULES_PATH)
            watch_mf = _stat_sig(MANIFEST_PATH)
            if dirty_blends or mf_changed:
                targets = cids if mf_changed else dirty_blends
                cmd_convert(targets, do_qa=False, force=False, verbose=False)
                _write_live_reload_marker(targets)
            elif rules_changed:
                cmd_build(cids, do_qa=False, verbose=False)
                _write_live_reload_marker(cids)
    except KeyboardInterrupt:
        print("\nWatch stopped.")


def cmd_report(cids: list, out_path: str = "", open_browser: bool = False) -> str:
    import generate_report
    manifests = load_manifests()
    target = out_path or os.path.join(STAGING_ROOT, "cutscene_report.html")
    saved = generate_report.generate_html_report(cids, REPO_ROOT, STAGING_ROOT, manifests, target)
    print(f"REPORT GENERATED: {saved}")
    if open_browser:
        webbrowser.open(pathlib.Path(saved).as_uri())
    return saved


def main():
    parser = argparse.ArgumentParser(description="blend2godot cutscene pipeline CLI")
    sub = parser.add_subparsers(dest="cmd", required=True)

    sub.add_parser("doctor", help="Verify Blender, Godot, Python packages, source files, and asset paths")
    sub.add_parser("list", help="List all cutscenes with cache, scene size, and QA status")

    p_insp = sub.add_parser("inspect", help="Inspect rig/actions/materials in a .blend or CutsceneId")
    p_insp.add_argument("target")

    p_add = sub.add_parser("add", help="Register a .blend file in manifests.json and CutsceneCatalog.gd")
    p_add.add_argument("blend_file")
    p_add.add_argument("--id", dest="cutscene_id", default="", help="Optional CutsceneId override")
    p_add.add_argument("--refresh-manifest", action="store_true", help="Overwrite existing manifest entry timing/world metadata")

    p_conv = sub.add_parser("convert", help="Export from Blender, import animlibs, and build Godot scenes")
    p_conv.add_argument("target", nargs="?", default="", help="CutsceneId or path to a .blend file")
    p_conv.add_argument("--all", action="store_true", help="Convert all cutscenes in manifests.json")
    p_conv.add_argument("--qa", action="store_true", help="Run OpenGL3 QA frame capture and diff")
    p_conv.add_argument("--force", action="store_true", help="Ignore SHA-256 export cache")
    p_conv.add_argument("--verbose", action="store_true", help="Show full unfiltered Godot build output")
    p_conv.add_argument("--refresh-manifest", action="store_true", help="Refresh manifest entry when converting a .blend directly")

    p_bld = sub.add_parser("build", help="Rebuild Godot scenes directly from cached staging exports")
    p_bld.add_argument("target", nargs="?", default="", help="CutsceneId")
    p_bld.add_argument("--all", action="store_true", help="Build all cutscenes in manifests.json")
    p_bld.add_argument("--qa", action="store_true", help="Run OpenGL3 QA frame capture and diff")
    p_bld.add_argument("--verbose", action="store_true", help="Show full unfiltered Godot build output")

    p_ext = sub.add_parser("extract-refs", help="Extract ground-truth MP4 reference frames via Blender VSE")
    p_ext.add_argument("target", nargs="?", default="", help="CutsceneId")
    p_ext.add_argument("--all", action="store_true", help="Extract refs for all cutscenes in manifests.json")
    p_ext.add_argument("--force", action="store_true", help="Re-extract even if index.json exists")

    p_qa = sub.add_parser("qa", help="Run OpenGL3 QA capture + diff against MP4 frames")
    p_qa.add_argument("target", nargs="?", default="", help="CutsceneId")
    p_qa.add_argument("--all", action="store_true", help="QA all cutscenes in manifests.json")
    p_qa.add_argument("--verbose", action="store_true", help="Show full unfiltered Godot QA capture output")

    p_aud = sub.add_parser("audit", help="Run orphan, budget, video-ref, launcher smoke, and optional sandbox isolation checks")
    p_aud.add_argument("--verbose", action="store_true", help="Show verbose Godot launcher output")
    p_aud.add_argument("--strict-sandbox", action="store_true", help="Fail if git has modified files outside Cutscenes/, Tools/, export_presets.cfg")

    sub.add_parser("test", help="Run automated Godot runtime test suite across cutscenes, overlay, and launcher")

    p_prof = sub.add_parser("profile", help="Profile OpenGL3 frame time/draws/tris and headless CPU per cutscene")
    p_prof.add_argument("target", nargs="?", default="", help="CutsceneId")
    p_prof.add_argument("--all", action="store_true", help="Profile all cutscenes in manifests.json")
    p_prof.add_argument("--check", action="store_true", help="Enforce 60 FPS Web headroom thresholds")

    p_web = sub.add_parser("verify-web", help="Compile shaders, check video refs, audit Web .pck, and smoke boot")
    p_web.add_argument("--verbose", action="store_true", help="Show full unfiltered Godot launcher output")

    p_sky = sub.add_parser("bake-skies", help="Bake 2048x1024 equirectangular skies from MP4 refs via Godot masks")
    p_sky.add_argument("target", nargs="?", default="", help="CutsceneId")
    p_sky.add_argument("--all", action="store_true", help="Bake skies for all supported atmospheric cutscenes")
    p_sky.add_argument("--force", action="store_true", help="Force re-extraction of dense MP4 frames")

    p_watch = sub.add_parser("watch", help="Watch .blend files and rules and auto-rebuild cutscenes on save")
    p_watch.add_argument("target", nargs="?", default="", help="CutsceneId")
    p_watch.add_argument("--all", action="store_true", help="Watch all cutscenes in manifests.json")
    p_watch.add_argument("--interval", type=float, default=1.0, help="Polling interval in seconds")
    p_watch.add_argument("--once", action="store_true", help="Check watch setup once and exit")

    p_rep = sub.add_parser("report", help="Generate a self-contained HTML cutscene report")
    p_rep.add_argument("target", nargs="?", default="", help="CutsceneId")
    p_rep.add_argument("--all", action="store_true", help="Include all cutscenes in manifests.json")
    p_rep.add_argument("--out", default="", help="Output HTML file path")
    p_rep.add_argument("--open", action="store_true", help="Open report in default browser")

    args = parser.parse_args()
    manifests = load_manifests()

    if args.cmd == "doctor":
        cmd_doctor()
    elif args.cmd == "list":
        cmd_list()
    elif args.cmd == "inspect":
        cmd_inspect(args.target)
    elif args.cmd == "add":
        cmd_add_blend(args.blend_file, cutscene_id=args.cutscene_id, refresh_manifest=args.refresh_manifest)
    elif args.cmd == "convert":
        if args.target and args.target.lower().endswith(".blend") and not args.all:
            cid = cmd_add_blend(args.target, refresh_manifest=args.refresh_manifest)
            cmd_convert([cid], args.qa, args.force, verbose=args.verbose)
        else:
            cids = resolve_cutscene_ids(args.target, args.all, manifests)
            cmd_convert(cids, args.qa, args.force, verbose=args.verbose)
    elif args.cmd == "build":
        cids = resolve_cutscene_ids(args.target, args.all, manifests)
        cmd_build(cids, do_qa=args.qa, verbose=args.verbose)
    elif args.cmd == "extract-refs":
        cids = resolve_cutscene_ids(args.target, args.all, manifests)
        cmd_extract_refs(cids, force=args.force)
    elif args.cmd == "qa":
        cids = resolve_cutscene_ids(args.target, args.all, manifests)
        cmd_qa(cids, verbose=args.verbose)
    elif args.cmd == "audit":
        cmd_audit(verbose=args.verbose, strict_sandbox=args.strict_sandbox)
    elif args.cmd == "test":
        cmd_test()
    elif args.cmd == "profile":
        cids = resolve_cutscene_ids(args.target, args.all if (args.all or not args.target) else False, manifests)
        cmd_profile(cids, check=args.check)
    elif args.cmd == "verify-web":
        cmd_verify_web(verbose=args.verbose)
    elif args.cmd == "bake-skies":
        if args.all:
            cids = get_supported_sky_cids(manifests, load_material_rules())
        else:
            cids = resolve_cutscene_ids(args.target, False, manifests)
        cmd_bake_skies(cids, force=args.force)
    elif args.cmd == "watch":
        cids = resolve_cutscene_ids(args.target, args.all if (args.all or not args.target) else False, manifests)
        cmd_watch(cids, interval=args.interval, once=args.once)
    elif args.cmd == "report":
        cids = resolve_cutscene_ids(args.target, args.all if (args.all or not args.target) else False, manifests)
        cmd_report(cids, out_path=args.out, open_browser=args.open)


if __name__ == "__main__":
    main()
