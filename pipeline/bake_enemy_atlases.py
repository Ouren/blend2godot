"""Bakes 2x2 per-species enemy color variant atlases (400x400 RGBA PNGs) from material_rules.json.

Each species (grassman, gummie, parasite) packs its 4 200x200 variant textures into a
single 400x400 2x2 grid so MultiMeshes and CrowdAnimated batches can render all 4 color
variants per species in one draw call via INSTANCE_CUSTOM.w indexing.
"""

import json
import os
from PIL import Image

PIPELINE_DIR = os.path.dirname(os.path.abspath(__file__))
REPO_ROOT = os.path.dirname(os.path.dirname(PIPELINE_DIR))
RULES_PATH = os.path.join(PIPELINE_DIR, "material_rules.json")

ATLAS_OUTPUTS = {
    "grassman": os.path.join(REPO_ROOT, "Cutscenes", "Textures", "TEX_GrassMan_Atlas.png"),
    "gummie": os.path.join(REPO_ROOT, "Cutscenes", "Textures", "TEX_Gummie_Atlas.png"),
    "parasite": os.path.join(REPO_ROOT, "Cutscenes", "Textures", "TEX_Parasite_Atlas.png"),
}

TILE_W = 200
TILE_H = 200


def _res_to_abs(res_path: str) -> str:
    if res_path.startswith("res://"):
        return os.path.join(REPO_ROOT, res_path[len("res://"):].replace("/", os.sep))
    return res_path


def main() -> None:
    with open(RULES_PATH, "r", encoding="utf-8") as f:
        rules = json.load(f)
    catalog = rules.get("enemy_catalog", {})
    for species, out_path in ATLAS_OUTPUTS.items():
        spec = catalog.get(species)
        if not spec:
            raise SystemExit(f"Missing species '{species}' in enemy_catalog")
        variants = spec.get("variants", [])
        if len(variants) != 4:
            raise SystemExit(f"Expected 4 variants for '{species}', got {len(variants)}")
        atlas = Image.new("RGBA", (TILE_W * 2, TILE_H * 2), (0, 0, 0, 255))
        for idx, var in enumerate(variants):
            tex_abs = _res_to_abs(var["texture"])
            if not os.path.isfile(tex_abs):
                raise SystemExit(f"Missing enemy texture: {tex_abs}")
            tile = Image.open(tex_abs).convert("RGBA")
            if tile.size != (TILE_W, TILE_H):
                tile = tile.resize((TILE_W, TILE_H), Image.NEAREST)
            qx = (idx % 2) * TILE_W
            qy = (idx // 2) * TILE_H
            atlas.paste(tile, (qx, qy))
        os.makedirs(os.path.dirname(out_path), exist_ok=True)
        atlas.save(out_path)
        print(f"BAKED {os.path.relpath(out_path, REPO_ROOT)} ({atlas.size[0]}x{atlas.size[1]})")


if __name__ == "__main__":
    main()
