"""Fast pure-Python unit tests for cutscene_math_contract.py and pipeline configs.

Runs in milliseconds with zero Blender or Godot dependencies.
"""

import json
import math
import os
import pathlib
import re
import sys
import tempfile
import unittest
import numpy as np
from PIL import Image

_PIPELINE_DIR = os.path.dirname(os.path.abspath(__file__))
_REPO_ROOT = os.path.dirname(_PIPELINE_DIR)
if _PIPELINE_DIR not in sys.path:
    sys.path.insert(0, _PIPELINE_DIR)
if _REPO_ROOT not in sys.path:
    sys.path.insert(0, _REPO_ROOT)

import bake_enemy_atlases as bea  # noqa: E402
import cutscene_math_contract as cmc  # noqa: E402
import install as kit_install  # noqa: E402
from pipeline_config import (  # noqa: E402
    MANIFEST_PATH,
    MATERIAL_RULES_PATH,
    get_rig_catalog,
    get_supported_sky_cids,
    resolve_crowd_lod_specs,
    resolve_sky_bake_config,
)


def _euler_xyz_mat4(rx: float, ry: float, rz: float, pos=(0.0, 0.0, 0.0), scale=(1.0, 1.0, 1.0)) -> np.ndarray:
    cx, sx = math.cos(rx), math.sin(rx)
    cy, sy = math.cos(ry), math.sin(ry)
    cz, sz = math.cos(rz), math.sin(rz)
    rxm = np.array([[1, 0, 0], [0, cx, -sx], [0, sx, cx]], dtype=np.float64)
    rym = np.array([[cy, 0, sy], [0, 1, 0], [-sy, 0, cy]], dtype=np.float64)
    rzm = np.array([[cz, -sz, 0], [sz, cz, 0], [0, 0, 1]], dtype=np.float64)
    r = rzm @ rym @ rxm
    m = np.eye(4, dtype=np.float64)
    m[:3, :3] = r @ np.diag(scale)
    m[:3, 3] = pos
    return m


class TestCutsceneMathContract(unittest.TestCase):
    def test_basis_roundtrip_and_points(self):
        self.assertTrue(np.allclose(cmc.C_B2G @ cmc.C_G2B, np.eye(4)))
        v_b = np.array([2.0, -5.0, 3.0, 1.0])
        v_g = cmc.C_B2G @ v_b
        self.assertTrue(np.allclose(v_g, [2.0, 3.0, 5.0, 1.0]))
        self.assertTrue(np.allclose(cmc.C_G2B @ v_g, v_b))

    def test_decompose_positive_and_negative_det(self):
        for scl in ((1.0, 1.0, 1.0), (2.0, 3.0, 4.0), (-1.0, 1.0, 1.0), (-2.0, 3.0, 4.0), (1.0, -2.0, 3.0)):
            m = _euler_xyz_mat4(0.3, -0.7, 1.1, pos=(1.0, 2.0, 3.0), scale=scl)
            pos, rot, out_s = cmc.decompose_trs(m)
            self.assertTrue(np.allclose(pos, [1.0, 2.0, 3.0]))
            rebuilt = cmc.compose_trs(pos, rot, out_s)
            self.assertTrue(np.allclose(rebuilt, m, atol=1e-6), f"Failed TRS rebuild for scale={scl}")
            if np.linalg.det(m[:3, :3]) < 0.0:
                self.assertTrue(all(v < 0.0 for v in out_s))

    def test_mat_to_godot_cam_strips_scale(self):
        m = _euler_xyz_mat4(0.4, -0.2, 0.9, pos=(1.0, -4.0, 2.0), scale=(5.0, 5.0, 5.0))
        pos, rot = cmc.mat_to_godot_cam(m)
        self.assertTrue(np.allclose(pos, [1.0, 2.0, 4.0]))
        # Basis should be pure orthonormal rotation
        r3 = cmc.quat_xyzw_to_mat3(rot)
        self.assertTrue(np.allclose(r3 @ r3.T, np.eye(3), atol=1e-6))

    def test_mat_to_godot_obj_and_3x4_parity(self):
        m = _euler_xyz_mat4(0.25, -0.5, 0.8, pos=(3.0, -7.0, 1.5), scale=(2.0, 3.0, 4.0))
        pos, rot, scl = cmc.mat_to_godot_obj(m)
        self.assertTrue(np.allclose(pos, [3.0, 1.5, 7.0]))
        self.assertTrue(np.allclose(scl, [2.0, 4.0, 3.0]))
        mg_from_trs = cmc.compose_trs(pos, rot, scl)
        xf_3x4 = np.vstack([np.array(cmc.mat_to_godot_3x4(m)).reshape(3, 4), [0, 0, 0, 1]])
        self.assertTrue(np.allclose(mg_from_trs, xf_3x4, atol=1e-6))

        # Negative determinant scale swizzles Y/Z properly without corrupting rotation
        m_neg = _euler_xyz_mat4(0.5, 0.2, -0.9, pos=(1.0, -2.0, 4.0), scale=(-1.0, 2.0, 3.0))
        npos, nrot, nscl = cmc.mat_to_godot_obj(m_neg)
        self.assertTrue(np.allclose(npos, [1.0, 4.0, 2.0]))
        self.assertTrue(np.allclose(nscl, [-1.0, -3.0, -2.0]))
        self.assertAlmostEqual(np.linalg.det(cmc.quat_xyzw_to_mat3(nrot)), 1.0, places=6)

    def test_mat_to_godot_3x4_yup_src_and_bone_child(self):
        m_yup = _euler_xyz_mat4(0.0, 0.0, 0.5, pos=(0.0, 2.0, 4.0))
        xf = np.vstack([np.array(cmc.mat_to_godot_3x4_yup_src(m_yup)).reshape(3, 4), [0, 0, 0, 1]])
        self.assertTrue(np.allclose(xf, cmc.C_B2G @ m_yup))

        m_rel = _euler_xyz_mat4(0.1, 0.2, -0.3, pos=(0.5, -0.2, 0.4), scale=(-1.0, 1.0, 1.0))
        bp, br, bs = cmc.mat_to_godot_bone_child(m_rel)
        self.assertTrue(np.allclose(bp, [0.5, -0.2, 0.4]))
        self.assertTrue(np.allclose(bs, [-1.0, -1.0, -1.0]))
        self.assertAlmostEqual(np.linalg.det(cmc.quat_xyzw_to_mat3(br)), 1.0, places=6)

    def test_crowd_world_matrix_exact_vertex_parity(self):
        # Verify BOTH mirrored meter-scale AND cm-scale Y-up/Z-up meshes match C_B2G @ mw @ v_b identically
        pts_m = np.array([[0.2, 0.1, 0.8], [-0.4, 0.3, 1.4], [0.0, -0.2, 0.1]], dtype=np.float64)
        key_m, piv_m, ns_m, is_cm_m, norm_m = cmc.compute_crowd_pose_signature_and_norm(pts_m)
        self.assertFalse(is_cm_m)
        self.assertEqual(ns_m, 1.0)
        self.assertTrue(key_m.startswith("pose_"))

        # Mirrored world transform (scale=(-1, 1, 1))
        mw_mir = _euler_xyz_mat4(-1.1, 0.2, 0.4, pos=(1.0, -23.0, 1.3), scale=(-1.0, 1.0, 1.0))
        mw_eff = cmc.compute_crowd_world_matrix(mw_mir, piv_m, ns_m, is_mirrored=True)
        pos, rot, scl = cmc.mat_to_godot_obj(mw_eff)
        mg = cmc.compose_trs(pos, rot, [abs(v) for v in scl])
        # Runtime _negate_and_flip_mesh negates vertices in Godot local space: -(C_B2G @ norm_m)
        v_godot_local = -(cmc.C_B2G[:3, :3] @ norm_m.T)
        w_godot = (mg[:3, :3] @ v_godot_local + mg[:3, 3:4]).T
        w_blender_mapped = (cmc.C_B2G[:3, :3] @ (mw_mir[:3, :3] @ pts_m.T + mw_mir[:3, 3:4])).T
        self.assertTrue(np.allclose(w_godot, w_blender_mapped, atol=1e-6))

        # Cm-scale Y-up ocean crowd mesh with huge local Z offset (-956 cm)
        pts_cm = np.array([[-45.0, 5.0, -980.0], [45.0, 145.0, -930.0], [10.0, 75.0, -955.0]], dtype=np.float64)
        corners = np.array([[x, y, z] for x in (-45.0, 45.0) for y in (5.0, 145.0) for z in (-980.0, -930.0)])
        key_cm, piv_cm, ns_cm, is_cm_cm, norm_cm = cmc.compute_crowd_pose_signature_and_norm(pts_cm, corners)
        self.assertTrue(is_cm_cm)
        self.assertTrue(key_cm.startswith("pose_"))
        mw_cm = _euler_xyz_mat4(0.95, 0.15, -0.35, pos=(6.8, -17.7, -33.7), scale=(0.01, 0.01, 0.01))
        mw_eff_cm = cmc.compute_crowd_world_matrix(mw_cm, piv_cm, ns_cm, is_mirrored=False)
        pos_c, rot_c, scl_c = cmc.mat_to_godot_obj(mw_eff_cm)
        mg_cm = cmc.compose_trs(pos_c, rot_c, [abs(v) for v in scl_c])
        w_godot_cm = (mg_cm[:3, :3] @ (cmc.C_B2G[:3, :3] @ norm_cm.T) + mg_cm[:3, 3:4]).T
        w_blender_cm = (cmc.C_B2G[:3, :3] @ (mw_cm[:3, :3] @ pts_cm.T + mw_cm[:3, 3:4])).T
        self.assertTrue(np.allclose(w_godot_cm, w_blender_cm, atol=1e-6))

    def test_bbox_dims_yup_ignores_cm_magnitude(self):
        # Z-up cm-scale mesh (dx=80, dy=92, dz=145) MUST report is_yup=False
        corners = np.array([[x, y, z] for x in (0.0, 80.0) for y in (0.0, 92.0) for z in (0.0, 145.0)])
        dx, dy, dz, piv, is_yup = cmc.bbox_dims_and_pivot(corners)
        self.assertFalse(is_yup)
        self.assertEqual((dx, dy, dz), (80.0, 92.0, 145.0))
        self.assertTrue(np.allclose(piv, [40.0, 46.0, 0.0]))

    def test_align_quat_continuity_vfov_and_srgb(self):
        q1 = cmc.align_quat_continuity([-0.1, -0.2, -0.3, -0.92], [0.1, 0.2, 0.3, 0.92])
        self.assertGreater(q1[3], 0.0)
        q2 = cmc.align_quat_continuity([0.1, 0.2, 0.3, 0.92], None)
        self.assertEqual(q2, [0.1, 0.2, 0.3, 0.92])

        vfov = cmc.compute_vfov_deg(50.0, 36.0, 20.25, "HORIZONTAL", 16.0 / 9.0)
        self.assertAlmostEqual(vfov, 22.895, places=2)
        srgb = cmc.linear_to_srgb([0.0, 0.5, 1.0])
        self.assertEqual(srgb[0], 0.0)
        self.assertGreater(srgb[1], 0.72)
        self.assertEqual(srgb[2], 1.0)
        self.assertEqual(srgb[3], 1.0)

    def test_normalize_posed_lod_and_dedup(self):
        verts_yup = np.array([[-20.0, 0.0, -10.0], [20.0, 160.0, 10.0]], dtype=np.float64)
        out, tag = cmc.normalize_posed_lod_vertices(verts_yup, target_height_m=1.57)
        self.assertEqual(tag, "Y-up->Z-up")
        self.assertAlmostEqual(float(out[:, 2].min()), 0.0, places=5)
        self.assertAlmostEqual(float(out[:, 2].max()), 1.57, places=5)
        self.assertAlmostEqual(float(out[:, 0].mean()), 0.0, places=5)

        samples = [
            (0.0, [0, 0, 0], [0, 0, 0, 1], [1, 1, 1]),
            (0.1, [0, 0, 0], [0, 0, 0, 1], [1, 1, 1]),
            (0.2, [0, 0, 0], [0, 0, 0, 1], [1, 1, 1]),
            (0.3, [1, 0, 0], [0, 0, 0, 1], [1, 1, 1]),
        ]
        dedup = cmc.dedup_transform_samples(samples)
        self.assertEqual(len(dedup), 3)  # drops interior sample at 0.1

    def test_timeline_contract_and_repo_configs(self):
        valid = {k: ([] if "track" in k or k in ("lights", "geonodes", "crowd_static", "crowd_animated", "audio_cues") else {}) for k in cmc.TIMELINE_REQUIRED_KEYS}
        valid.update({
            "cutscene_id": "Test",
            "duration": 2.0,
            "fps": 30.0,
            "frame_start": 1,
            "frame_end": 60,
            "cameras": {"cuts": [{"time": 0.0, "camera": "Cam"}], "cameras": {"Cam": {"pos": [[0.0, 0.0, 0.0]]}}},
        })
        cmc.validate_timeline_payload(valid)

        bad_missing = dict(valid)
        bad_missing.pop("cameras")
        with self.assertRaises(ValueError):
            cmc.validate_timeline_payload(bad_missing)

        bad_nan = json.loads(json.dumps(valid))
        bad_nan["cameras"]["cameras"]["Cam"]["pos"][0][0] = float("nan")
        with self.assertRaises(ValueError):
            cmc.validate_timeline_payload(bad_nan)

        repo_root = os.path.dirname(_PIPELINE_DIR)
        mf_path = MANIFEST_PATH if os.path.isfile(MANIFEST_PATH) else os.path.join(repo_root, "templates", "manifests.example.json")
        mr_path = MATERIAL_RULES_PATH if os.path.isfile(MATERIAL_RULES_PATH) else os.path.join(repo_root, "templates", "material_rules.example.json")
        with open(mf_path, "r", encoding="utf-8") as f:
            manifests = json.load(f)
        self.assertGreaterEqual(len(manifests), 1)
        with open(mr_path, "r", encoding="utf-8") as f:
            rules = json.load(f)
        self.assertGreaterEqual(len(rules.get("exact_or_prefix_rules", [])), 5)


class TestToolkitGeneralizationAndHygiene(unittest.TestCase):
    def test_rig_catalog_and_sky_bake_helpers(self):
        with open(os.path.join(_REPO_ROOT, "templates", "material_rules.example.json"), "r", encoding="utf-8") as f:
            rules = json.load(f)
        with open(os.path.join(_REPO_ROOT, "templates", "manifests.example.json"), "r", encoding="utf-8") as f:
            manifests = json.load(f)

        rigs = get_rig_catalog(rules)
        self.assertIn("hero", rigs)
        self.assertIn("enemy", rigs)
        self.assertEqual(rigs["hero"]["role"], "hero")
        self.assertEqual(rigs["enemy"]["role"], "enemy")

        lod_specs = resolve_crowd_lod_specs(rules)
        self.assertAlmostEqual(lod_specs["target_height_m"], 1.57, places=2)
        self.assertAlmostEqual(lod_specs["decimate_ratio"], 0.28, places=2)
        self.assertIsInstance(lod_specs["by_blend"], dict)

        # Template manifest explicitly disables sky_bake despite baked sky prefix
        self.assertEqual(get_supported_sky_cids(manifests, rules), [])

        synth_manifests = {
            "Scene_A": {"sky_texture": "res://Cutscenes/Textures/TEX_Sky_Baked_Scene_A.png", "ocean_preset": "day"},
            "Scene_B": {
                "sky_texture": "",
                "sky_bake": {
                    "enabled": True,
                    "preset": "evening",
                    "dense_intro_frames": 91,
                    "speedline_mask_until": 2.95,
                    "percentile": 45.0,
                },
            },
            "Scene_C": {"sky_texture": "res://Cutscenes/Textures/TEX_Sky_Baked_Scene_C.png", "sky_bake": {"enabled": False}},
        }
        supported = get_supported_sky_cids(synth_manifests, rules)
        self.assertEqual(supported, ["Scene_A", "Scene_B"])
        cfg_a = resolve_sky_bake_config("Scene_A", synth_manifests["Scene_A"], rules)
        self.assertTrue(cfg_a["enabled"])
        self.assertEqual(cfg_a["preset"], "day")
        self.assertEqual(cfg_a["percentile"], 50.0)
        cfg_b = resolve_sky_bake_config("Scene_B", synth_manifests["Scene_B"], rules)
        self.assertEqual(cfg_b["preset"], "evening")
        self.assertEqual(cfg_b["dense_intro_frames"], 91)
        self.assertAlmostEqual(cfg_b["speedline_mask_until"], 2.95)
        self.assertAlmostEqual(cfg_b["percentile"], 45.0)

    def test_bake_enemy_atlases_temp_dir(self):
        with tempfile.TemporaryDirectory() as tmp:
            tex_dir = os.path.join(tmp, "Assets", "Tex")
            os.makedirs(tex_dir, exist_ok=True)
            colors = [
                (255, 0, 0, 255),
                (0, 255, 0, 255),
                (0, 0, 255, 255),
                (255, 255, 0, 255),
            ]
            variants = []
            for idx, col in enumerate(colors):
                fn = f"var_{idx}.png"
                Image.new("RGBA", (64, 64), col).save(os.path.join(tex_dir, fn))
                variants.append({"name": f"V{idx}", "texture": f"res://Assets/Tex/{fn}"})

            rules = {
                "enemy_catalog": {
                    "slime": {
                        "variant_atlas": "res://Cutscenes/Textures/TEX_Slime_Atlas.png",
                        "atlas_tile_size": [64, 64],
                        "variants": variants,
                    }
                }
            }
            written = bea.bake_atlases_from_rules(rules, tmp)
            self.assertEqual(len(written), 1)
            out_img = Image.open(written[0]).convert("RGBA")
            self.assertEqual(out_img.size, (128, 128))
            self.assertEqual(out_img.getpixel((10, 10)), colors[0])
            self.assertEqual(out_img.getpixel((74, 10)), colors[1])
            self.assertEqual(out_img.getpixel((10, 74)), colors[2])
            self.assertEqual(out_img.getpixel((74, 74)), colors[3])

    def test_install_and_upgrade_idempotency(self):
        with tempfile.TemporaryDirectory() as tmp:
            target = pathlib.Path(tmp)
            dry = kit_install.install_kit(target, upgrade=False, dry_run=True)
            self.assertGreater(dry["copied"], 20)
            self.assertFalse((target / "Tools" / "CutscenePipeline" / "blend2godot.py").exists())

            res1 = kit_install.install_kit(target, upgrade=False, dry_run=False)
            self.assertGreater(res1["copied"], 20)
            mf_path = target / "Tools" / "CutscenePipeline" / "manifests.json"
            mr_path = target / "Tools" / "CutscenePipeline" / "material_rules.json"
            cat_path = target / "Cutscenes" / "Runtime" / "CutsceneCatalog.gd"
            self.assertTrue(mf_path.is_file())
            self.assertTrue(mr_path.is_file())
            self.assertTrue(cat_path.is_file())
            self.assertTrue((target / "Cutscenes" / "Scenes").is_dir())

            mf_path.write_text('{"Custom": {}}', encoding="utf-8")
            mr_path.write_text('{"custom_rule": true}', encoding="utf-8")
            cat_path.write_text("# custom catalog\n", encoding="utf-8")

            res2 = kit_install.install_kit(target, upgrade=True, dry_run=False)
            self.assertGreaterEqual(res2["skipped"], 3)
            self.assertEqual(mf_path.read_text(encoding="utf-8"), '{"Custom": {}}')
            self.assertEqual(mr_path.read_text(encoding="utf-8"), '{"custom_rule": true}')
            self.assertEqual(cat_path.read_text(encoding="utf-8"), "# custom catalog\n")

    def test_json_templates_and_plugin_manifest(self):
        plugin = json.loads((pathlib.Path(_REPO_ROOT) / "plugin.json").read_text(encoding="utf-8"))
        for k in ("name", "description", "author", "repository"):
            self.assertTrue(plugin.get(k), f"Missing plugin.json field: {k}")

        local_ex = json.loads((pathlib.Path(_REPO_ROOT) / "templates" / "pipeline.local.example.json").read_text(encoding="utf-8"))
        for k in ("data_dir", "staging_dir", "blender_exe", "godot_console_exe", "godot_gui_exe"):
            self.assertIn(k, local_ex)

        rules = json.loads((pathlib.Path(_REPO_ROOT) / "templates" / "material_rules.example.json").read_text(encoding="utf-8"))
        for k in ("rig_catalog", "enemy_catalog", "shared_textures", "repo_mesh_replacements", "crowd_lod_specs", "shader_registry"):
            self.assertIn(k, rules)

    def test_skill_markdown_links(self):
        skills_dir = pathlib.Path(_REPO_ROOT) / "skills"
        md_files = list(skills_dir.rglob("*.md"))
        self.assertGreaterEqual(len(md_files), 2)
        link_re = re.compile(r"\[[^\]]+\]\(([^)]+)\)")
        for md in md_files:
            txt = md.read_text(encoding="utf-8")
            for raw_target in link_re.findall(txt):
                if raw_target.startswith(("http://", "https://", "#")):
                    continue
                target_path = raw_target.split("#", 1)[0]
                resolved = (md.parent / target_path).resolve()
                self.assertTrue(resolved.exists(), f"Broken link in {md}: {raw_target}")

    def test_shader_no_fragment_return_and_runtime_isolation(self):
        shaders_dir = pathlib.Path(_REPO_ROOT) / "shaders"
        sh_files = sorted(shaders_dir.glob("*.gdshader"))
        self.assertGreaterEqual(len(sh_files), 10)
        for sh in sh_files:
            txt = sh.read_text(encoding="utf-8")
            m = re.search(r"void\s+fragment\s*\(\s*\)\s*\{", txt)
            if m:
                depth = 1
                pos = m.end()
                while pos < len(txt) and depth > 0:
                    if txt[pos] == "{":
                        depth += 1
                    elif txt[pos] == "}":
                        depth -= 1
                    pos += 1
                frag_body = txt[m.end():pos - 1]
                self.assertIsNone(re.search(r"\breturn\s*;", frag_body), f"Forbidden return; in fragment() of {sh.name}")

        for sub in ("runtime", "debug"):
            for f in (pathlib.Path(_REPO_ROOT) / sub).rglob("*"):
                if f.is_file():
                    self.assertNotIn("res://Tools/", f.read_text(encoding="utf-8", errors="ignore"), f"Runtime isolation leak in {f}")

    def test_no_game_specific_leaks(self):
        forbidden = (
            "Tato",
            "GrassMan",
            "Gummie",
            "Parasite",
            "Milestone_0",
            "JourneyMode",
            "IncrementalFighterZ",
            "Hyper Hero",
            "GameBoy",
            "Eniroment_Sky",
            r"C:\Users\wolf",
        )
        exts = {".py", ".gd", ".gdshader", ".json", ".md", ".tscn", ".yml", ".yaml"}
        leaks = []
        for f in pathlib.Path(_REPO_ROOT).rglob("*"):
            if not f.is_file() or f.suffix.lower() not in exts:
                continue
            if any(part in (".git", "__pycache__") for part in f.parts):
                continue
            if f.name == "test_cutscene_pipeline.py":
                continue
            txt = f.read_text(encoding="utf-8", errors="ignore")
            for tok in forbidden:
                if tok in txt:
                    leaks.append(f"{f.relative_to(_REPO_ROOT)}: {tok}")
        self.assertEqual(leaks, [], "Game-specific tokens found:\n" + "\n".join(leaks))


if __name__ == "__main__":
    unittest.main()
