"""Installs or upgrades blend2godot-cutscenes inside a target Godot 4 project.

Usage:
  python install.py --target C:/Path/To/GodotProject [--upgrade] [--dry-run]
"""

import argparse
import os
import pathlib
import shutil

KIT_ROOT = pathlib.Path(__file__).resolve().parent

COPY_DIRS = (
    ("pipeline", pathlib.Path("Tools") / "CutscenePipeline"),
    ("runtime", pathlib.Path("Cutscenes") / "Runtime"),
    ("debug", pathlib.Path("Cutscenes") / "Debug"),
    ("shaders", pathlib.Path("Cutscenes") / "Shaders"),
)

STARTER_TEMPLATES = (
    (pathlib.Path("templates") / "manifests.example.json", pathlib.Path("Tools") / "CutscenePipeline" / "manifests.json"),
    (pathlib.Path("templates") / "material_rules.example.json", pathlib.Path("Tools") / "CutscenePipeline" / "material_rules.json"),
    (pathlib.Path("templates") / "pipeline.local.example.json", pathlib.Path("Tools") / "CutscenePipeline" / "pipeline.local.example.json"),
    (pathlib.Path("templates") / "CutsceneCatalog.example.gd", pathlib.Path("Cutscenes") / "Runtime" / "CutsceneCatalog.gd"),
)

ENSURE_DIRS = (
    pathlib.Path("Cutscenes") / "Actors",
    pathlib.Path("Cutscenes") / "Animations",
    pathlib.Path("Cutscenes") / "Data",
    pathlib.Path("Cutscenes") / "Props",
    pathlib.Path("Cutscenes") / "Scenes",
    pathlib.Path("Cutscenes") / "Textures",
)


ADDON_COPY = (pathlib.Path("addons") / "blend2godot", pathlib.Path("addons") / "blend2godot")


def install_kit(target: pathlib.Path, upgrade: bool = False, dry_run: bool = False, with_addon: bool = True) -> dict:
    target = target.resolve()
    if not target.is_dir():
        raise SystemExit(f"Target directory does not exist: {target}")
    if not (target / "project.godot").is_file():
        print(f"WARNING: No project.godot found in {target}; installing anyway.")

    copied = 0
    skipped = 0

    for src_rel, dst_rel in COPY_DIRS:
        src_dir = KIT_ROOT / src_rel
        for src_file in sorted(src_dir.rglob("*")):
            if not src_file.is_file() or "__pycache__" in src_file.parts:
                continue
            rel_inside = src_file.relative_to(src_dir)
            # CutsceneCatalog.gd is managed solely by STARTER_TEMPLATES so it is never overwritten or double-counted
            if src_rel == "runtime" and rel_inside == pathlib.Path("CutsceneCatalog.gd"):
                continue
            dst_file = target / dst_rel / rel_inside
            if not dry_run:
                dst_file.parent.mkdir(parents=True, exist_ok=True)
                shutil.copy2(src_file, dst_file)
            copied += 1

    if with_addon:
        addon_src = KIT_ROOT / ADDON_COPY[0]
        if addon_src.is_dir():
            for src_file in sorted(addon_src.rglob("*")):
                if not src_file.is_file() or "__pycache__" in src_file.parts:
                    continue
                rel_inside = src_file.relative_to(addon_src)
                dst_file = target / ADDON_COPY[1] / rel_inside
                if not dry_run:
                    dst_file.parent.mkdir(parents=True, exist_ok=True)
                    shutil.copy2(src_file, dst_file)
                copied += 1

    for src_rel, dst_rel in STARTER_TEMPLATES:
        src_file = KIT_ROOT / src_rel
        dst_file = target / dst_rel
        if dst_file.exists():
            skipped += 1
            continue
        if not dry_run:
            dst_file.parent.mkdir(parents=True, exist_ok=True)
            shutil.copy2(src_file, dst_file)
        copied += 1

    for d_rel in ENSURE_DIRS:
        if not dry_run:
            (target / d_rel).mkdir(parents=True, exist_ok=True)

    return {"target": str(target), "copied": copied, "skipped": skipped, "dry_run": dry_run}


def main() -> None:
    parser = argparse.ArgumentParser(description="Install blend2godot-cutscenes into a Godot 4 project.")
    parser.add_argument("--target", required=True, help="Path to target Godot 4 project root (containing project.godot)")
    parser.add_argument("--upgrade", action="store_true", help="Preserve existing CutsceneCatalog.gd, manifests.json, and material_rules.json")
    parser.add_argument("--dry-run", action="store_true", help="Print actions without modifying files")
    parser.add_argument("--no-addon", action="store_true", help="Skip installing the Godot editor plugin under addons/blend2godot/")
    args = parser.parse_args()

    res = install_kit(pathlib.Path(args.target), upgrade=args.upgrade, dry_run=args.dry_run, with_addon=not args.no_addon)
    mode = "DRY-RUN " if res["dry_run"] else ""
    print(f"{mode}Installed blend2godot-cutscenes -> {res['target']} (copied={res['copied']}, preserved={res['skipped']})")
    print("\nNext steps inside your Godot project:")
    print("  1. Copy Tools/CutscenePipeline/pipeline.local.example.json -> Tools/CutscenePipeline/pipeline.local.json and set data_dir/binaries")
    print("  2. Exclude 'Tools/*,*.mp4,*.blend,*.json,Cutscenes/Animations/*.glb' in export_presets.cfg (Web preset exclude_filter)")
    print("  3. Run: python Tools/CutscenePipeline/blend2godot.py doctor")
    print("  4. Inspect .blend files: python Tools/CutscenePipeline/blend2godot.py inspect MyScene.blend")
    print("  5. Convert a .blend: python Tools/CutscenePipeline/blend2godot.py convert MyScene.blend")
    if not args.no_addon:
        print("  6. Optional: enable Project Settings -> Plugins -> blend2godot in the Godot editor")


if __name__ == "__main__":
    main()
