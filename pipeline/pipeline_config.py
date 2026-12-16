"""
Shared path, binary discovery, and environment configuration for the
IncrementalFighterZ Blender -> Godot cutscene pipeline.

Resolution order for each configurable setting:
  1. Environment variable (CUTSCENE_DATA_DIR, CUTSCENE_STAGING_DIR, BLENDER_EXE,
     GODOT_CONSOLE_EXE, GODOT_GUI_EXE)
  2. Optional Tools/CutscenePipeline/pipeline.local.json overrides
  3. Repo-relative / OS auto-discovery
"""

import glob
import json
import os
import shutil

PIPELINE_DIR = os.path.dirname(os.path.abspath(__file__))
REPO_ROOT = os.path.dirname(os.path.dirname(PIPELINE_DIR))
LOCAL_CONFIG_PATH = os.path.join(PIPELINE_DIR, "pipeline.local.json")

MANIFEST_PATH = os.path.join(PIPELINE_DIR, "manifests.json")
MATERIAL_RULES_PATH = os.path.join(PIPELINE_DIR, "material_rules.json")
EXPORT_SCRIPT = os.path.join(PIPELINE_DIR, "export_cutscene.py")
EXTRACT_REFS_SCRIPT = os.path.join(PIPELINE_DIR, "extract_mp4_refs.py")
QA_DIFF_SCRIPT = os.path.join(PIPELINE_DIR, "diff_cutscene_qa.py")

BUILD_SCRIPT = "Tools/CutscenePipeline/build_cutscene_scenes.gd"
QA_CAPTURE_SCRIPT = "Tools/CutscenePipeline/capture_cutscene_qa.gd"
SHADER_COMPILE_SCRIPT = "Tools/CutscenePipeline/compile_shaders.gd"
TEST_RUNTIME_SCRIPT = "Tools/CutscenePipeline/test_cutscene_runtime.gd"
PROFILE_SCRIPT = "Tools/CutscenePipeline/profile_cutscenes.gd"
LAUNCHER_SCENE = "res://Cutscenes/Debug/CutsceneDebugLauncher.tscn"

CUTSCENE_ANIMS_DIR = os.path.join(REPO_ROOT, "Cutscenes", "Animations")
IMPORTED_DIR = os.path.join(REPO_ROOT, ".godot", "imported")
CATALOG_SCRIPT_PATH = os.path.join(REPO_ROOT, "Cutscenes", "Runtime", "CutsceneCatalog.gd")
SHADING_SCRIPT_PATH = os.path.join(REPO_ROOT, "Cutscenes", "Runtime", "CutsceneShading.gd")


def _load_local_config() -> dict:
    if os.path.isfile(LOCAL_CONFIG_PATH):
        try:
            with open(LOCAL_CONFIG_PATH, "r", encoding="utf-8") as f:
                data = json.load(f)
                if isinstance(data, dict):
                    return data
        except Exception:
            pass
    return {}


_LOCAL_CFG = _load_local_config()


def _resolve_dir(env_key: str, cfg_key: str, default_path: str) -> str:
    val = os.environ.get(env_key) or _LOCAL_CFG.get(cfg_key) or default_path
    return os.path.normpath(os.path.expanduser(str(val)))


def _discover_blender() -> str:
    env_val = os.environ.get("BLENDER_EXE") or _LOCAL_CFG.get("blender_exe")
    if env_val:
        return os.path.normpath(str(env_val))
    which_val = shutil.which("blender")
    if which_val:
        return which_val
    candidates = sorted(glob.glob(r"C:\Program Files\Blender Foundation\Blender *\blender.exe"))
    for pref in ("4.3", "4.4", "4.5"):
        for c in reversed(candidates):
            if f"Blender {pref}" in c:
                return c
    if candidates:
        return candidates[-1]
    return r"C:\Program Files\Blender Foundation\Blender 4.3\blender.exe"


def _discover_godot_console() -> str:
    env_val = os.environ.get("GODOT_CONSOLE_EXE") or _LOCAL_CFG.get("godot_console_exe")
    if env_val:
        return os.path.normpath(str(env_val))
    for name in ("godot_console", "godot4_console", "godot-console"):
        w = shutil.which(name)
        if w:
            return w
    candidates = sorted(glob.glob(r"C:\Program Files\Godot_v4.*\Godot_*_win64_console.exe"))
    for pref in ("Godot_v4.6", "Godot_v4.7"):
        for c in reversed(candidates):
            if pref in c:
                return c
    if candidates:
        return candidates[-1]
    return r"C:\Program Files\Godot_v4.6.2-stable\Godot_v4.6.2-stable_win64_console.exe"


def _discover_godot_gui(console_exe: str) -> str:
    env_val = os.environ.get("GODOT_GUI_EXE") or _LOCAL_CFG.get("godot_gui_exe")
    if env_val:
        return os.path.normpath(str(env_val))
    w = shutil.which("godot") or shutil.which("godot4")
    if w and "_console" not in os.path.basename(w).lower():
        return w
    if console_exe and "_console" in console_exe:
        sibling = console_exe.replace("_win64_console.exe", "_win64.exe").replace("_console.exe", ".exe")
        if os.path.isfile(sibling):
            return sibling
    candidates = [
        p for p in sorted(glob.glob(r"C:\Program Files\Godot_v4.*\Godot_*_win64.exe"))
        if "_console" not in os.path.basename(p).lower()
    ]
    for pref in ("Godot_v4.6", "Godot_v4.7"):
        for c in reversed(candidates):
            if pref in c:
                return c
    if candidates:
        return candidates[-1]
    return r"C:\Program Files\Godot_v4.6.2-stable\Godot_v4.6.2-stable_win64.exe"


DATA_DIR = _resolve_dir(
    "CUTSCENE_DATA_DIR",
    "data_dir",
    os.path.join(REPO_ROOT, "CutsceneData"),
)
STAGING_ROOT = _resolve_dir(
    "CUTSCENE_STAGING_DIR",
    "staging_dir",
    os.path.join(DATA_DIR, "_staging"),
)
GODOT_USER_DIR = os.path.join(STAGING_ROOT, "godot_user")

BLENDER_EXE = _discover_blender()
GODOT_CONSOLE_EXE = _discover_godot_console()
GODOT_GUI_EXE = _discover_godot_gui(GODOT_CONSOLE_EXE)


def godot_env() -> dict:
    """Return environment dict with isolated Godot user dir and pipeline paths."""
    os.makedirs(GODOT_USER_DIR, exist_ok=True)
    env = os.environ.copy()
    env["APPDATA"] = GODOT_USER_DIR
    env["LOCALAPPDATA"] = GODOT_USER_DIR
    env["CUTSCENE_DATA_DIR"] = DATA_DIR
    env["CUTSCENE_STAGING_DIR"] = STAGING_ROOT
    return env


def load_manifests() -> dict:
    """Load the canonical cutscene manifests dictionary from manifests.json."""
    with open(MANIFEST_PATH, "r", encoding="utf-8") as f:
        return json.load(f)


def load_catalog_ids() -> list:
    """Parse canonical cutscene IDs from Cutscenes/Runtime/CutsceneCatalog.gd."""
    if not os.path.isfile(CATALOG_SCRIPT_PATH):
        return []
    import re
    txt = open(CATALOG_SCRIPT_PATH, "r", encoding="utf-8", errors="ignore").read()
    return re.findall(r'"id"\s*:\s*"([^"]+)"', txt)


def resolve_cutscene_ids(target: str, use_all: bool, manifests: dict | None = None) -> list:
    """Resolve CLI target or --all flag against manifests."""
    mf = manifests if manifests is not None else load_manifests()
    if use_all or target == "--all":
        return list(mf.keys())
    if not target:
        raise SystemExit(f"Provide a CutsceneId or --all. Available: {', '.join(mf.keys())}")
    if target not in mf:
        raise SystemExit(f"Unknown CutsceneId '{target}'. Available: {', '.join(mf.keys())}")
    return [target]


def staging_dir_for(cid: str) -> str:
    return os.path.join(STAGING_ROOT, cid)


def timeline_path(cid: str) -> str:
    return os.path.join(staging_dir_for(cid), f"timeline_{cid}.json")


def props_glb_path(cid: str) -> str:
    return os.path.join(staging_dir_for(cid), f"props_vfx_{cid}.glb")


def ref_frames_dir(cid: str) -> str:
    return os.path.join(STAGING_ROOT, "ref_frames", cid)


def godot_frames_dir(cid: str) -> str:
    return os.path.join(STAGING_ROOT, "godot_frames", cid)


def qa_sheet_path(cid: str) -> str:
    return os.path.join(STAGING_ROOT, "qa_sheets", f"{cid}_contact_sheet.png")


def index_repo_assets(include_cutscene_textures: bool = True, multi: bool = False) -> tuple:
    """Index image and audio assets under res://Assets (and optionally Cutscenes/Textures)."""
    images = {}
    audio = {}
    roots = ["Assets"]
    if include_cutscene_textures:
        roots.append(os.path.join("Cutscenes", "Textures"))

    for sub in roots:
        base = os.path.join(REPO_ROOT, sub)
        if not os.path.exists(base):
            continue
        for root, _, files in os.walk(base):
            for fn in files:
                if fn.endswith((".import", ".uid")):
                    continue
                rel = "res://" + os.path.relpath(os.path.join(root, fn), REPO_ROOT).replace("\\", "/")
                ext = os.path.splitext(fn)[1].lower()
                stem = os.path.splitext(fn)[0].lower()
                key_low = fn.lower()
                if ext in (".png", ".jpg", ".jpeg", ".bmp", ".webp"):
                    if multi:
                        images.setdefault(key_low, []).append(rel)
                        images.setdefault(stem, []).append(rel)
                    else:
                        images.setdefault(key_low, rel)
                        images.setdefault(stem, rel)
                elif ext in (".wav", ".ogg", ".mp3"):
                    if multi:
                        audio.setdefault(key_low, []).append(rel)
                        audio.setdefault(stem, []).append(rel)
                    else:
                        audio.setdefault(key_low, rel)
                        audio.setdefault(stem, rel)
    return images, audio
