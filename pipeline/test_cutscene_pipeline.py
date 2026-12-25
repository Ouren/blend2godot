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
import blend2godot as b2g  # noqa: E402
import cutscene_math_contract as cmc  # noqa: E402
import diff_cutscene_qa as dcq  # noqa: E402
import pipeline_config as pcfg  # noqa: E402
from pipeline_config import (  # noqa: E402
    MANIFEST_PATH,
    MATERIAL_RULES_PATH,
    get_rig_catalog,
    get_supported_sky_cids,
    godot_env,
    resolve_crowd_lod_specs,
    resolve_sky_bake_config,
)

_IS_KIT_REPO = (pathlib.Path(_REPO_ROOT) / "install.py").is_file()
kit_install = None
if _IS_KIT_REPO:
    import install as kit_install  # noqa: E402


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

    def test_sobel_edges_aligned_and_symmetric(self):
        img_v = np.zeros((20, 20), dtype=np.float32)
        img_v[:, 10:] = 100.0
        ev = dcq.sobel_edges(img_v, thresh=28.0)
        self.assertEqual(ev.shape, (18, 18))
        self.assertTrue(np.all(ev[:, 8]))
        self.assertTrue(np.all(ev[:, 9]))
        self.assertFalse(np.any(ev[:, 6]))
        self.assertFalse(np.any(ev[:, 11]))
        eh = dcq.sobel_edges(img_v.T, thresh=28.0)
        self.assertTrue(np.array_equal(eh, ev.T))

    def test_cross_platform_env_and_export_hash(self):
        with tempfile.TemporaryDirectory() as tmp:
            orig_user_dir = pcfg.GODOT_USER_DIR
            orig_rules_path = b2g.MATERIAL_RULES_PATH
            try:
                pcfg.GODOT_USER_DIR = os.path.join(tmp, "godot_user")
                env = godot_env()
                for key in ("APPDATA", "LOCALAPPDATA", "XDG_DATA_HOME", "XDG_CONFIG_HOME", "XDG_CACHE_HOME"):
                    self.assertIn(key, env)
                    self.assertEqual(env[key], pcfg.GODOT_USER_DIR)

                blend_f = os.path.join(tmp, "scene.blend")
                rules_f = os.path.join(tmp, "material_rules.json")
                with open(blend_f, "wb") as f:
                    f.write(b"fake-blend-data")
                b2g.MATERIAL_RULES_PATH = rules_f
                mf = {"Intro": {"blend": "scene.blend", "fps": 30}}
                with open(rules_f, "w", encoding="utf-8") as rf:
                    json.dump({"default_material_mode": "pbr", "rig_catalog": {}}, rf)
                h1 = b2g.compute_export_hash("Intro", blend_f, mf)

                with open(rules_f, "w", encoding="utf-8") as rf:
                    json.dump({"default_material_mode": "toon", "rig_catalog": {}}, rf)
                h2 = b2g.compute_export_hash("Intro", blend_f, mf)
                self.assertNotEqual(h1, h2)

                with open(rules_f, "w", encoding="utf-8") as rf:
                    json.dump({"default_material_mode": "toon", "rig_catalog": {"hero": {"role": "hero"}}}, rf)
                h3 = b2g.compute_export_hash("Intro", blend_f, mf)
                self.assertNotEqual(h2, h3)

                with open(rules_f, "w", encoding="utf-8") as rf:
                    json.dump({"default_material_mode": "toon", "rig_catalog": {"hero": {"role": "hero"}}, "asset_scan_dirs": ["CustomArt"]}, rf)
                h4 = b2g.compute_export_hash("Intro", blend_f, mf)
                self.assertNotEqual(h3, h4)
            finally:
                pcfg.GODOT_USER_DIR = orig_user_dir
                b2g.MATERIAL_RULES_PATH = orig_rules_path

    def test_dedup_scalar_track_global_error_bound(self):
        def _interp(pts, t):
            for i in range(len(pts) - 1):
                t0, v0 = pts[i]
                t1, v1 = pts[i + 1]
                if t0 <= t <= t1:
                    return v0 + (v1 - v0) * ((t - t0) / (t1 - t0)) if t1 > t0 else v0
            return pts[-1][1]

        eps = 1e-4
        hold_ramp = [[float(t), 0.0] for t in range(100)] + [[float(100 + k), k * 1e-4] for k in range(1, 501)]
        smooth = [[float(f) / 30.0, (f / 600.0) ** 2 * (3.0 - 2.0 * (f / 600.0))] for f in range(601)]
        for name, samples in (("hold_ramp", hold_ramp), ("smoothstep", smooth)):
            out = cmc.dedup_scalar_track(samples, eps=eps)
            self.assertEqual(out[0], samples[0])
            self.assertEqual(out[-1], samples[-1])
            max_err = max(abs(v - _interp(out, t)) for t, v in samples)
            self.assertLessEqual(max_err, eps + 1e-12, f"{name} exceeded eps: {max_err}")

    def test_index_repo_assets_case_preserving_and_no_duplicates(self):
        with tempfile.TemporaryDirectory() as tmp:
            orig_root = pcfg.REPO_ROOT
            try:
                pcfg.REPO_ROOT = tmp
                os.makedirs(os.path.join(tmp, "assets"), exist_ok=True)
                with open(os.path.join(tmp, "assets", "tex.png"), "wb") as f:
                    f.write(b"png")
                imgs, _ = pcfg.index_repo_assets(include_cutscene_textures=False, multi=False)
                self.assertEqual(imgs.get("tex.png"), "res://assets/tex.png")
                imgs_m, _ = pcfg.index_repo_assets(include_cutscene_textures=False, multi=True)
                self.assertEqual(imgs_m.get("tex.png"), ["res://assets/tex.png"])
            finally:
                pcfg.REPO_ROOT = orig_root

    def test_rig_catalog_empty_keywords_and_extract_refs_optional_mp4(self):
        rc = get_rig_catalog({"rig_catalog": {"hero": {}}})
        self.assertEqual(rc["hero"]["body_mesh_keywords"], [])

        orig_load = b2g.load_manifests
        orig_staging = b2g.STAGING_ROOT
        orig_user_dir = pcfg.GODOT_USER_DIR
        try:
            with tempfile.TemporaryDirectory() as tmp:
                b2g.STAGING_ROOT = tmp
                pcfg.GODOT_USER_DIR = os.path.join(tmp, "godot_user")
                b2g.load_manifests = lambda: {"NoMp4": {"blend": "NoMp4.blend"}, "EmptyMp4": {"blend": "EmptyMp4.blend", "mp4": ""}}
                with self.assertRaises(SystemExit) as cm1:
                    b2g.cmd_extract_refs(["NoMp4"])
                self.assertIn("mp4", str(cm1.exception).lower())
                with self.assertRaises(SystemExit) as cm2:
                    b2g.cmd_extract_refs(["EmptyMp4"])
                self.assertIn("mp4", str(cm2.exception).lower())
        finally:
            b2g.load_manifests = orig_load
            b2g.STAGING_ROOT = orig_staging
            pcfg.GODOT_USER_DIR = orig_user_dir

    def test_parse_timeline_marker(self):
        s3 = cmc.parse_timeline_marker("SUBTITLE:Hero|Watch out!|1.5", 31, 1, 30.0)
        self.assertEqual(s3["time"], 1.0)
        self.assertEqual(s3["kind"], "subtitle")
        self.assertEqual(s3["payload"], {"speaker": "Hero", "text": "Watch out!", "duration": 1.5})

        s2d = cmc.parse_timeline_marker("SUBTITLE:Heads up|2.0", 1, 1, 30.0)
        self.assertEqual(s2d["payload"], {"speaker": "", "text": "Heads up", "duration": 2.0})

        s2s = cmc.parse_timeline_marker("SUBTITLE:Guide|Hello there", 1, 1, 30.0)
        self.assertEqual(s2s["payload"], {"speaker": "Guide", "text": "Hello there", "duration": 2.5})

        s1 = cmc.parse_timeline_marker("SUBTITLE:Line only", 0, 1, 30.0)
        self.assertEqual(s1["time"], 0.0)
        self.assertEqual(s1["payload"], {"speaker": "", "text": "Line only", "duration": 2.5})

        sh = cmc.parse_timeline_marker("SHAKE:0.75|0.4", 16, 1, 30.0)
        self.assertEqual(sh["kind"], "shake")
        self.assertEqual(sh["payload"], {"intensity": 0.75, "duration": 0.4})

        ev = cmc.parse_timeline_marker("EVENT:hit_stop|power=12|crit=true|tag=slash", 16, 1, 30.0)
        self.assertEqual(ev["kind"], "signal")
        self.assertEqual(ev["name"], "hit_stop")
        self.assertEqual(ev["payload"], {"power": 12, "crit": True, "tag": "slash"})

        sig = cmc.parse_timeline_marker("SIGNAL:door_open", 16, 1, 30.0)
        self.assertEqual(sig["kind"], "signal")
        self.assertEqual(sig["name"], "door_open")

        sh_s = cmc.parse_timeline_marker("SHAKE: 0.4 | 0.6s", 16, 1, 30.0)
        self.assertEqual(sh_s["kind"], "shake")
        self.assertAlmostEqual(sh_s["payload"]["intensity"], 0.4, places=3)
        self.assertAlmostEqual(sh_s["payload"]["duration"], 0.6, places=3)

        sh_def = cmc.parse_timeline_marker("SHAKE: 99", 16, 1, 30.0)
        self.assertAlmostEqual(sh_def["payload"]["intensity"], 5.0, places=3)
        self.assertAlmostEqual(sh_def["payload"]["duration"], 0.45, places=3)

        sub_s = cmc.parse_timeline_marker("SUBTITLE: Hero | Ready | 2s", 1, 1, 30.0)
        self.assertEqual(sub_s["payload"]["speaker"], "Hero")
        self.assertEqual(sub_s["payload"]["text"], "Ready")
        self.assertAlmostEqual(sub_s["payload"]["duration"], 2.0, places=3)

        plain = cmc.parse_timeline_marker("Beat 1", 16, 1, 30.0)
        self.assertEqual(plain["kind"], "marker")
        self.assertEqual(plain["name"], "Beat 1")

    def test_register_blend_cutscene_idempotent_and_report_and_watch_once(self):
        import generate_report
        with tempfile.TemporaryDirectory() as tmp:
            data_dir = os.path.join(tmp, "CutsceneData")
            staging_dir = os.path.join(data_dir, "_staging")
            os.makedirs(os.path.join(staging_dir, "My_Shot"), exist_ok=True)
            os.makedirs(os.path.join(tmp, "Cutscenes", "Scenes"), exist_ok=True)
            blend_p = os.path.join(data_dir, "My-Shot.blend")
            with open(blend_p, "wb") as bf:
                bf.write(b"fake-blend")
            mf_p = os.path.join(tmp, "manifests.json")
            cat_p = os.path.join(tmp, "CutsceneCatalog.gd")
            with open(mf_p, "w", encoding="utf-8") as f:
                json.dump({}, f)
            with open(cat_p, "w", encoding="utf-8") as f:
                f.write('const _ENTRIES: Array[Dictionary] = [\n]\n')

            rep = {"fps": 24, "frame_start": 1, "frame_end": 48, "world_bg_color": [0.1, 0.2, 0.3], "ambient_energy": 0.5}
            cid1 = b2g.register_blend_cutscene(blend_p, rep, mf_p, cat_p, data_dir)
            cid2 = b2g.register_blend_cutscene(blend_p, rep, mf_p, cat_p, data_dir)
            self.assertEqual(cid1, "My_Shot")
            self.assertEqual(cid2, "My_Shot")
            with open(mf_p, "r", encoding="utf-8") as mf_rf:
                mfs = json.load(mf_rf)
            self.assertIn("My_Shot", mfs)
            self.assertEqual(mfs["My_Shot"]["blend"], "My-Shot.blend")
            self.assertEqual(mfs["My_Shot"]["frame_end"], 48)
            with open(cat_p, "r", encoding="utf-8") as cat_rf:
                cat_txt = cat_rf.read()
            self.assertEqual(cat_txt.count('"id": "My_Shot"'), 1)

            with open(os.path.join(tmp, "Cutscenes", "Scenes", "My_Shot.tscn"), "w", encoding="utf-8") as sf:
                sf.write("[gd_scene format=3]\n")
            with open(os.path.join(staging_dir, "My_Shot", "timeline_My_Shot.json"), "w", encoding="utf-8") as tf:
                json.dump({
                    "duration": 2.0,
                    "fps": 24.0,
                    "cameras": {"cameras": {"Cam": {}}, "cuts": [{"time": 0.0, "camera": "Cam"}]},
                    "actors": {},
                    "auto_actors": [{"name": "SampleActor_Rig"}],
                    "events": [{"time": 0.5, "kind": "subtitle", "name": "subtitle", "payload": {"speaker": "Guide", "text": "Hi", "duration": 1.0}}],
                }, tf)
            out_html = os.path.join(staging_dir, "report.html")
            generate_report.generate_html_report(["My_Shot"], tmp, staging_dir, mfs, out_html)
            with open(out_html, "r", encoding="utf-8") as hf:
                html_txt = hf.read()
            self.assertIn("My_Shot", html_txt)
            self.assertIn("SampleActor_Rig", html_txt)
            self.assertIn("Guide: Hi", html_txt)

            orig_load, orig_data, orig_stage = b2g.load_manifests, b2g.DATA_DIR, b2g.STAGING_ROOT
            try:
                b2g.load_manifests = lambda: mfs
                b2g.DATA_DIR = data_dir
                b2g.STAGING_ROOT = staging_dir
                b2g.cmd_watch(["My_Shot"], interval=0.1, once=True)
            finally:
                b2g.load_manifests, b2g.DATA_DIR, b2g.STAGING_ROOT = orig_load, orig_data, orig_stage


@unittest.skipUnless(_IS_KIT_REPO, "Toolkit repository-only tests")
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
            self.assertTrue((target / "addons" / "blend2godot" / "plugin.cfg").is_file())
            self.assertTrue((target / "addons" / "blend2godot" / "cutscene_dock.gd").is_file())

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
        exts = {".py", ".gd", ".gdshader", ".json", ".md", ".tscn", ".yml", ".yaml", ".cfg", ".toml"}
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

    def test_overlay_guards_inputmap_and_installer_copies_local_example(self):
        ov_txt = (pathlib.Path(_REPO_ROOT) / "runtime" / "CutsceneOverlay.gd").read_text(encoding="utf-8")
        self.assertIn("InputMap.has_action", ov_txt)
        for dead_act in ("TOGGLE_DEBUG_MENU", "pan_left", "zoom_in"):
            self.assertNotIn(dead_act, ov_txt)

        with tempfile.TemporaryDirectory() as tmp:
            target = pathlib.Path(tmp)
            kit_install.install_kit(target, upgrade=False, dry_run=False)
            self.assertTrue((target / "Tools" / "CutscenePipeline" / "pipeline.local.example.json").is_file())
            cat_p = target / "Cutscenes" / "Runtime" / "CutsceneCatalog.gd"
            cat_p.write_text("# user catalog\n", encoding="utf-8")
            # Even without --upgrade, existing CutsceneCatalog.gd must not be clobbered or double-counted
            res2 = kit_install.install_kit(target, upgrade=False, dry_run=False)
            self.assertEqual(cat_p.read_text(encoding="utf-8"), "# user catalog\n")
            self.assertEqual(res2["skipped"], 4)

        with tempfile.TemporaryDirectory() as tmp2:
            target2 = pathlib.Path(tmp2)
            kit_install.install_kit(target2, upgrade=False, dry_run=False, with_addon=False)
            self.assertFalse((target2 / "addons" / "blend2godot" / "plugin.cfg").exists())

    def test_no_hardcoded_bone_assert_or_plane011(self):
        exp_txt = (pathlib.Path(_REPO_ROOT) / "pipeline" / "export_cutscene.py").read_text(encoding="utf-8")
        self.assertNotIn("== 56", exp_txt)
        self.assertNotIn('"Plane.011"', exp_txt)
        self.assertNotIn('"Mix.001"', exp_txt)
        self.assertNotIn('"Color Ramp.001"', exp_txt)

    def test_blender5_action_and_vse_compat(self):
        exp_txt = (pathlib.Path(_REPO_ROOT) / "pipeline" / "export_cutscene.py").read_text(encoding="utf-8")
        for legacy in (".action.fcurves", "morph_action.id_root", "morph_action.fcurves", "sequence_editor.sequences_all"):
            self.assertNotIn(legacy, exp_txt, f"Legacy Blender 4.x attribute in export_cutscene.py: {legacy}")
        for fname in ("extract_mp4_refs.py", "bake_cutscene_skies.py"):
            txt = (pathlib.Path(_REPO_ROOT) / "pipeline" / fname).read_text(encoding="utf-8")
            self.assertNotIn("seq.sequences.new_movie", txt, f"Legacy VSE API in {fname}")

    def test_toon_vector4_and_compat_linear_shadow_math(self):
        shading_txt = (pathlib.Path(_REPO_ROOT) / "runtime" / "CutsceneShading.gd").read_text(encoding="utf-8")
        self.assertIn('set_shader_parameter(&"shadow_color", Vector4(', shading_txt)
        self.assertIn('set_shader_parameter(&"rim_color", Vector4(', shading_txt)

        toon_txt = (pathlib.Path(_REPO_ROOT) / "shaders" / "cutscene_toon.gdshader").read_text(encoding="utf-8")
        compat_part = toon_txt.split("RENDERER_COMPATIBILITY", 1)[1].split("#else", 1)[0]
        self.assertIn("v_shadow_mult = clamp(target_shadow_lin / max(col_lin,", compat_part)
        self.assertNotIn("target_shadow / max(col,", compat_part)

    def test_fade_empty_parent_and_cam_parent_world_space(self):
        exp_txt = (pathlib.Path(_REPO_ROOT) / "pipeline" / "export_cutscene.py").read_text(encoding="utf-8")
        self.assertIn('not (o.parent and o.parent.type == "EMPTY") and any(s.material and s.material.name in fade_mat_names', exp_txt)

        comp_txt = (pathlib.Path(_REPO_ROOT) / "pipeline" / "cutscene_scene_compiler.gd").read_text(encoding="utf-8")
        cam_block = comp_txt.split("elif prop_cam_parents.has(", 1)[1].split("var final_node", 1)[0]
        self.assertIn("target_parent = ctx.props_dir_node", cam_block)
        self.assertNotIn("target_parent = ctx.cam_nodes", cam_block)

    def test_baked_shaders_no_scroll_and_uniforms(self):
        root = pathlib.Path(_REPO_ROOT)
        planet_txt = (root / "shaders" / "cutscene_planet_blender.gdshader").read_text(encoding="utf-8")
        self.assertNotIn("cutscene_time * 0.002", planet_txt)
        cloud_txt = (root / "shaders" / "cutscene_cloud_shader.gdshader").read_text(encoding="utf-8")
        self.assertNotIn("cutscene_time * 0.004", cloud_txt)
        portal_txt = (root / "shaders" / "cutscene_portal_blender.gdshader").read_text(encoding="utf-8")
        self.assertNotIn("UV.x + cutscene_time * sp", portal_txt)
        self.assertIn("uniform float emission_boost", portal_txt)
        space_txt = (root / "shaders" / "cutscene_space_blender.gdshader").read_text(encoding="utf-8")
        self.assertIn("uniform vec3 ambient_lift", space_txt)
        mc_txt = (root / "pipeline" / "cutscene_material_compiler.gd").read_text(encoding="utf-8")
        self.assertIn("ambient_lift", mc_txt)
        self.assertIn("emission_boost", mc_txt)

    def test_blender_bridge_addon_roundtrip_and_godot_addon_files(self):
        root = pathlib.Path(_REPO_ROOT)
        self.assertTrue((root / "blender_addon" / "blender_manifest.toml").is_file())
        self.assertTrue((root / "addons" / "blend2godot" / "plugin.cfg").is_file())
        self.assertTrue((root / "addons" / "blend2godot" / "plugin.gd").is_file())
        self.assertTrue((root / "addons" / "blend2godot" / "cutscene_dock.gd").is_file())

        addon_dir = str(root / "blender_addon")
        if addon_dir not in sys.path:
            sys.path.insert(0, addon_dir)
        import blend2godot_bridge as bridge

        m_sub = bridge.format_marker_name("subtitle", speaker="Hero", text="Ready", duration=2.0)
        p_sub = cmc.parse_timeline_marker(m_sub, 1, 1, 30.0)
        self.assertEqual(p_sub["kind"], "subtitle")
        self.assertEqual(p_sub["payload"]["speaker"], "Hero")
        self.assertEqual(p_sub["payload"]["text"], "Ready")
        self.assertAlmostEqual(p_sub["payload"]["duration"], 2.0, places=2)

        m_sh = bridge.format_marker_name("shake", intensity=0.4, duration=0.6)
        p_sh = cmc.parse_timeline_marker(m_sh, 10, 1, 30.0)
        self.assertEqual(p_sh["kind"], "shake")
        self.assertAlmostEqual(p_sh["payload"]["intensity"], 0.4, places=2)
        self.assertAlmostEqual(p_sh["payload"]["duration"], 0.6, places=2)

        m_ev = bridge.format_marker_name("event", name="Impact", payload="power=3")
        p_ev = cmc.parse_timeline_marker(m_ev, 20, 1, 30.0)
        self.assertEqual(p_ev["kind"], "signal")
        self.assertEqual(p_ev["name"], "Impact")
        self.assertEqual(p_ev["payload"]["power"], 3)


if __name__ == "__main__":
    unittest.main()
