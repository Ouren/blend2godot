import bpy
import json
import os
import sys

_PIPELINE_DIR = os.path.dirname(os.path.abspath(__file__))
if _PIPELINE_DIR not in sys.path:
    sys.path.insert(0, _PIPELINE_DIR)
from pipeline_config import REPO_ROOT, STAGING_ROOT, index_repo_assets  # noqa: E402

STAGING_DIR = STAGING_ROOT
OUT_JSON = os.path.join(STAGING_DIR, "texture_audit.json")
OUT_SFX = os.path.join(STAGING_DIR, "missing_sfx_report.txt")

repo_imgs, repo_audio = index_repo_assets(include_cutscene_textures=False, multi=True)

blend_path = bpy.data.filepath
blend_name = os.path.basename(blend_path)

# Load existing aggregate if invoked per-blend
data = {"blends": {}, "summary": {}}
if os.path.exists(OUT_JSON) and "--reset" not in sys.argv:
    try:
        with open(OUT_JSON, "r", encoding="utf-8") as f:
            data = json.load(f)
    except Exception:
        pass

img_records = []
for img in bpy.data.images:
    has_pf = bool(img.packed_file)
    pf_count = len(img.packed_files) if hasattr(img, "packed_files") else 0
    size = list(img.size)
    has_pixels = False
    pix_len = 0
    try:
        pix_len = len(img.pixels)
        has_pixels = pix_len > 0
    except Exception:
        has_pixels = False
    fp = img.filepath or ""
    bn = os.path.basename(fp.replace("\\", "/"))
    stem = os.path.splitext(bn)[0].lower() if bn else os.path.splitext(img.name)[0].lower()
    repo_match = repo_imgs.get(bn.lower()) or repo_imgs.get(stem) or []
    img_records.append({
        "name": img.name,
        "filepath": fp,
        "basename": bn,
        "source": img.source,
        "packed_file": has_pf,
        "packed_files_count": pf_count,
        "size": size,
        "has_pixels": has_pixels,
        "users": img.users,
        "repo_matches": repo_match,
    })

snd_records = []
for snd in bpy.data.sounds:
    fp = snd.filepath or ""
    bn = os.path.basename(fp.replace("\\", "/"))
    stem = os.path.splitext(bn)[0].lower() if bn else os.path.splitext(snd.name)[0].lower()
    # Strip .001 etc suffixes on sound name
    clean_name = snd.name.split(".")[0].lower() if "." in snd.name and snd.name.split(".")[-1].isdigit() else snd.name.lower()
    clean_stem = os.path.splitext(clean_name)[0].lower()
    repo_match = (
        repo_audio.get(bn.lower())
        or repo_audio.get(stem)
        or repo_audio.get(clean_name)
        or repo_audio.get(clean_stem)
        or []
    )
    snd_records.append({
        "name": snd.name,
        "filepath": fp,
        "packed": bool(snd.packed_file),
        "repo_matches": repo_match,
    })

data["blends"][blend_name] = {
    "images": img_records,
    "sounds": snd_records,
}

# Recompute summary across all audited blends
packed_anywhere = {}
missing_everywhere = {}
missing_sfx = []
matched_sfx = []

for bname, bdata in data["blends"].items():
    for im in bdata["images"]:
        key = im["basename"].lower() if im["basename"] else im["name"].lower()
        if im["packed_file"] or im["packed_files_count"] > 0 or im["has_pixels"]:
            packed_anywhere.setdefault(key, []).append(f"{bname}:{im['name']}({im['size']})")
    for sd in bdata["sounds"]:
        if sd["repo_matches"]:
            matched_sfx.append(f"{bname}: {sd['name']} -> {sd['repo_matches'][0]}")
        else:
            missing_sfx.append(f"{bname}: {sd['name']} (filepath={sd['filepath']})")

for bname, bdata in data["blends"].items():
    for im in bdata["images"]:
        if im["source"] in ("VIEWER", "GENERATED"):
            continue
        key = im["basename"].lower() if im["basename"] else im["name"].lower()
        if not im["repo_matches"] and key not in packed_anywhere:
            missing_everywhere.setdefault(key, []).append(f"{bname}:{im['name']}({im['filepath']})")

data["summary"] = {
    "packed_anywhere": packed_anywhere,
    "missing_everywhere": missing_everywhere,
    "matched_sfx_count": len(matched_sfx),
    "missing_sfx_count": len(missing_sfx),
}

os.makedirs(STAGING_DIR, exist_ok=True)
with open(OUT_JSON, "w", encoding="utf-8") as f:
    json.dump(data, f, indent=2)

with open(OUT_SFX, "w", encoding="utf-8") as f:
    f.write("=== MATCHED REPO SFX ===\n")
    for line in sorted(set(matched_sfx)):
        f.write(line + "\n")
    f.write("\n=== UNMATCHED EXTERNAL BLEND AUDIO ===\n")
    for line in sorted(set(missing_sfx)):
        f.write(line + "\n")

print(f"AUDITED {blend_name}: imgs={len(img_records)}, packed_or_pixels={sum(1 for i in img_records if i['packed_file'] or i['has_pixels'])}, missing_everywhere_so_far={len(missing_everywhere)}, sfx_matched={sum(1 for s in snd_records if s['repo_matches'])}/{len(snd_records)}")
