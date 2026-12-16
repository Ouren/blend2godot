"""Bakes 2x2 per-species enemy color variant atlases from material_rules.json.

Each species in enemy_catalog with a non-empty ``variant_atlas`` packs up to 4
variant textures into a single 2x2 RGBA PNG grid so MultiMeshes and
CrowdAnimated batches can render all variants per species in one draw call via
INSTANCE_CUSTOM.w indexing.
"""

import os
import sys
from PIL import Image

_PIPELINE_DIR = os.path.dirname(os.path.abspath(__file__))
if _PIPELINE_DIR not in sys.path:
    sys.path.insert(0, _PIPELINE_DIR)
from pipeline_config import REPO_ROOT, load_material_rules, res_to_abs  # noqa: E402

DEFAULT_TILE_W = 200
DEFAULT_TILE_H = 200


def bake_atlases_from_rules(rules: dict, repo_root: str = REPO_ROOT) -> list:
    """Bake 2x2 variant atlases for every species in enemy_catalog."""
    catalog = (rules or {}).get("enemy_catalog", {})
    written = []
    for species, spec in catalog.items():
        if not isinstance(spec, dict):
            continue
        atlas_res = str(spec.get("variant_atlas", "")).strip()
        if not atlas_res:
            continue
        out_path = res_to_abs(atlas_res, repo_root)
        tile_sz = spec.get("atlas_tile_size", [DEFAULT_TILE_W, DEFAULT_TILE_H])
        tile_w = int(tile_sz[0]) if len(tile_sz) >= 1 else DEFAULT_TILE_W
        tile_h = int(tile_sz[1]) if len(tile_sz) >= 2 else DEFAULT_TILE_H
        variants = spec.get("variants", [])
        if not (1 <= len(variants) <= 4):
            raise SystemExit(f"Expected 1..4 variants for '{species}', got {len(variants)}")
        atlas = Image.new("RGBA", (tile_w * 2, tile_h * 2), (0, 0, 0, 255))
        for idx, var in enumerate(variants):
            tex_abs = res_to_abs(var["texture"], repo_root)
            if not os.path.isfile(tex_abs):
                raise SystemExit(f"Missing enemy texture: {tex_abs}")
            tile = Image.open(tex_abs).convert("RGBA")
            if tile.size != (tile_w, tile_h):
                tile = tile.resize((tile_w, tile_h), Image.NEAREST)
            qx = (idx % 2) * tile_w
            qy = (idx // 2) * tile_h
            atlas.paste(tile, (qx, qy))
        os.makedirs(os.path.dirname(out_path), exist_ok=True)
        atlas.save(out_path)
        written.append(out_path)
        print(f"BAKED {os.path.relpath(out_path, repo_root)} ({atlas.size[0]}x{atlas.size[1]})")
    return written


def main() -> None:
    rules = load_material_rules()
    written = bake_atlases_from_rules(rules, REPO_ROOT)
    if not written:
        print("No enemy_catalog entries with variant_atlas configured; nothing to bake.")


if __name__ == "__main__":
    main()
