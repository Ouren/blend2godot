r"""
Blender 4.3 CLI cutscene exporter (`blend2godot` stage 1).
Usage:
  blender.exe --background --factory-startup <file.blend> --python export_cutscene.py -- <CutsceneId>
  blender.exe --background --factory-startup <file.blend> --python export_cutscene.py -- --inspect [CutsceneId]

Writes:
  - res://Cutscenes/Animations/<CutsceneId>_<Rig>_Anim.glb (+ .glb.import) when custom clips exist
  - <CUTSCENE_STAGING_DIR>\<CutsceneId>\props_vfx_<CutsceneId>.glb
  - <CUTSCENE_STAGING_DIR>\<CutsceneId>\timeline_<CutsceneId>.json
"""

import hashlib
import json
import math
import os
import struct
import sys
import numpy as np
import bpy
import bmesh
from mathutils import Matrix, Vector

_PIPELINE_DIR = os.path.dirname(os.path.abspath(__file__))
if _PIPELINE_DIR not in sys.path:
    sys.path.insert(0, _PIPELINE_DIR)
from cutscene_math_contract import (  # noqa: E402
    C_B2G,
    align_quat_continuity,
    bbox_dims_and_pivot,
    compute_crowd_pose_signature_and_norm,
    compute_crowd_world_matrix,
    compute_vfov_deg,
    decompose_trs,
    dedup_scalar_track,
    dedup_transform_samples,
    linear_to_srgb,
    mat_to_godot_3x4,
    mat_to_godot_3x4_yup_src,
    mat_to_godot_bone_child,
    mat_to_godot_cam,
    mat_to_godot_obj,
    parse_timeline_marker,
    validate_timeline_payload,
)
from pipeline_config import (  # noqa: E402
    CUTSCENE_ANIMS_DIR,
    DATA_DIR,
    MANIFEST_PATH,
    MATERIAL_RULES_PATH,
    REPO_ROOT,
    STAGING_ROOT,
    get_rig_catalog,
    index_repo_assets,
    load_material_rules,
    res_to_abs,
)


def clean_name(n: str) -> str:
    return n.replace(".", "_").replace(" ", "_")


def read_glb_metadata(glb_path: str) -> dict:
    with open(glb_path, "rb") as f:
        data = f.read()
    clen, _ctype = struct.unpack_from("<2I", data, 12)
    gltf = json.loads(data[20:20 + clen])
    nodes = gltf.get("nodes", [])
    skins = gltf.get("skins", [])
    joints = []
    if skins:
        joints = [nodes[idx].get("name", "") for idx in skins[0].get("joints", []) if idx < len(nodes)]
    anims = [a.get("name", "") for a in gltf.get("animations", []) if a.get("name")]
    return {"joints": set(joints), "animations": set(anims)}


def load_canonical_rigs(rules: dict = None) -> dict:
    rules = rules if rules is not None else _load_material_rules()
    rig_catalog = get_rig_catalog(rules)
    rigs = {}
    for rig_kind, rspec in rig_catalog.items():
        model_res = str(rspec.get("model_glb", "")).strip()
        anim_res = str(rspec.get("anim_glb", "")).strip()
        model_abs = res_to_abs(model_res, REPO_ROOT) if model_res else ""
        anim_abs = res_to_abs(anim_res, REPO_ROOT) if anim_res else ""
        bones = set()
        if model_abs and os.path.isfile(model_abs):
            meta = read_glb_metadata(model_abs)
            bones = {b for b in meta["joints"] if not b.endswith("_end")}
        repo_clips = set()
        if anim_abs and os.path.isfile(anim_abs):
            anim_meta = read_glb_metadata(anim_abs)
            repo_clips = set(anim_meta["animations"])
        rigs[rig_kind] = {
            "bones": bones,
            "repo_clips": repo_clips,
            "actor_scene": str(rspec.get("actor_scene", "")),
            "role": str(rspec.get("role", "hero")),
        }
    return rigs


def detect_armature_rig(arm_obj, canonical_rigs: dict, cfg: dict = None, enemy_catalog: dict = None) -> dict:
    arm_bones = {b.name for b in arm_obj.data.bones if not b.name.endswith("_end")}
    best_kind = "unknown"
    best_parity = 0.0
    missing_bones = []
    for kind, cmeta in canonical_rigs.items():
        c_bones = cmeta["bones"]
        if not c_bones:
            continue
        inter = arm_bones & c_bones
        parity = len(inter) / float(len(c_bones))
        if parity > best_parity:
            best_parity = parity
            best_kind = kind
            missing_bones = sorted(c_bones - arm_bones)
    if best_parity < 0.90 and cfg:
        explicit = str(cfg.get("rig_kind", ""))
        if not explicit:
            cfg_kind = str(cfg.get("kind", ""))
            if cfg_kind in canonical_rigs:
                explicit = cfg_kind
            elif enemy_catalog and cfg_kind in enemy_catalog and "enemy" in canonical_rigs:
                explicit = "enemy"
        if not explicit:
            cfg_scene = str(cfg.get("scene", ""))
            if cfg_scene:
                for rk, cmeta in canonical_rigs.items():
                    if cmeta.get("actor_scene") and cmeta["actor_scene"] == cfg_scene:
                        explicit = rk
                        break
        if explicit in canonical_rigs and not canonical_rigs[explicit]["bones"]:
            return {
                "kind": explicit,
                "bone_parity": 1.0,
                "bone_count": len(arm_bones),
                "missing_canonical_bones": [],
                "rest_pose_ok": True,
            }
    return {
        "kind": best_kind if best_parity >= 0.90 else "unknown",
        "bone_parity": round(best_parity, 4),
        "bone_count": len(arm_bones),
        "missing_canonical_bones": missing_bones[:10],
        "rest_pose_ok": best_parity >= 0.90 and len(missing_bones) == 0,
    }


def _load_material_rules() -> dict:
    return load_material_rules(MATERIAL_RULES_PATH)


def resolve_actor_identity(arm_obj, rig_kind: str, cfg: dict, scene, frame_start: int, rules: dict = None) -> dict:
    scene.frame_set(frame_start)
    child_meshes = [o for o in scene.objects if o.parent == arm_obj and o.type == "MESH"]
    name_blob_parts = [arm_obj.name]
    vis_mesh_names = []
    tex_stems = []
    for cm in child_meshes:
        name_blob_parts.append(cm.name)
        if not cm.hide_render and not cm.hide_viewport:
            vis_mesh_names.append(cm.name)
        for slot in cm.material_slots:
            if slot.material:
                name_blob_parts.append(slot.material.name)
                if slot.material.use_nodes and slot.material.node_tree:
                    for n in slot.material.node_tree.nodes:
                        if n.type == "TEX_IMAGE" and n.image:
                            tex_stems.append(os.path.splitext(os.path.basename((n.image.filepath or n.image.name).replace("\\", "/")))[0])
    blob = (" ".join(name_blob_parts + tex_stems)).lower()

    rules = rules if rules is not None else _load_material_rules()
    rig_catalog = get_rig_catalog(rules)
    rspec = rig_catalog.get(rig_kind, {})
    role = str(rspec.get("role", "enemy" if rig_kind == "enemy" else "hero"))

    if role == "hero":
        form = str(cfg.get("initial_form", ""))
        if not form:
            vis_blob = " ".join(vis_mesh_names).lower()
            for rule in rspec.get("form_detection_rules", []):
                if not isinstance(rule, dict):
                    continue
                haystack = vis_blob if str(rule.get("match_in", "blob")).lower() == "visible_meshes" else blob
                kw = str(rule.get("keyword", "")).lower()
                if kw and kw in haystack:
                    form = str(rule.get("form", "Base"))
                    break
            if not form:
                form = "Base"
        return {
            "kind": str(cfg.get("kind", rig_kind)),
            "scene": str(cfg.get("scene", rspec.get("actor_scene", ""))),
            "initial_form": form,
            "variant": "",
        }

    # Enemy resolution driven by material_rules.json enemy_catalog
    cat = rules.get("enemy_catalog", {})
    scene_path = cfg.get("scene", "")
    species = ""
    for sp_key, sp_spec in cat.items():
        kws = sp_spec.get("match_keywords", [sp_key])
        if sp_key in scene_path.lower() or any(kw.lower() in blob for kw in kws):
            species = sp_key
            scene_path = scene_path or str(sp_spec.get("actor_scene", ""))
            break
    if not species:
        raise RuntimeError(f"Ambiguous enemy species for armature {arm_obj.name}; cannot determine enemy species from meshes/materials.")

    variant = cfg.get("variant", "")
    if not variant:
        sp_spec = cat.get(species, {})
        variant_candidates = [v.get("name", "") for v in sp_spec.get("variants", []) if v.get("name")]
        for cand in variant_candidates:
            if cand.lower() in blob:
                variant = cand
                break
        if not variant:
            variant = str(sp_spec.get("default_variant", variant_candidates[0] if variant_candidates else ""))

    return {
        "kind": species,
        "scene": scene_path,
        "initial_form": "",
        "variant": variant,
    }


def unhide_bone_collections(arm_obj):
    if hasattr(arm_obj.data, "collections_all"):
        for bc in arm_obj.data.collections_all:
            bc.is_visible = True
    elif hasattr(arm_obj.data, "collections"):
        for bc in arm_obj.data.collections:
            bc.is_visible = True


def collect_collection_visibility(layer_coll, parent_excluded: bool, unhide_names: set, exclude_names: set, active_colls: set, excluded_colls: set):
    cname = layer_coll.collection.name
    is_excl = parent_excluded or layer_coll.exclude or layer_coll.collection.hide_render or (cname in exclude_names)
    if cname in unhide_names:
        is_excl = False
        layer_coll.exclude = False
        layer_coll.hide_viewport = False
        layer_coll.collection.hide_render = False
        layer_coll.collection.hide_viewport = False
    elif cname in exclude_names:
        layer_coll.exclude = True
        layer_coll.collection.hide_render = True

    if is_excl:
        excluded_colls.add(cname)
    else:
        active_colls.add(cname)

    for ch in layer_coll.children:
        collect_collection_visibility(ch, is_excl, unhide_names, exclude_names, active_colls, excluded_colls)


def is_obj_excluded_by_collections(obj, active_colls: set, excluded_colls: set, unhide_names: set) -> bool:
    if not obj.users_collection:
        return False
    if any(c.name in unhide_names for c in obj.users_collection):
        return False
    if any(c.name in active_colls for c in obj.users_collection):
        return False
    return all(c.name in excluded_colls for c in obj.users_collection)


def make_single_user_action(obj):
    if obj.animation_data and obj.animation_data.action and obj.animation_data.action.users > 1:
        obj.animation_data.action = obj.animation_data.action.copy()


def bake_objects(objs, frame_start: int, frame_end: int, bake_types: set, clear_parents: bool = False):
    vl = bpy.context.view_layer
    for o in objs:
        make_single_user_action(o)
        o.hide_select = False
        o.hide_viewport = False
        o.hide_set(False)
    bpy.ops.object.select_all(action="DESELECT")
    for o in objs:
        o.select_set(True)
    if objs:
        vl.objects.active = objs[0]
        with bpy.context.temp_override(selected_objects=objs, active_object=objs[0]):
            bpy.ops.nla.bake(
                frame_start=frame_start,
                frame_end=frame_end,
                only_selected=False,
                visual_keying=True,
                clear_constraints=True,
                clear_parents=clear_parents,
                use_current_action=True,
                bake_types=bake_types,
            )


def _iter_action_fcurve_owners(action, slot=None):
    """Yield (fcurves_collection, fcurve) pairs for legacy 4.3 and 4.4+/5.0 slotted actions."""
    if action is None:
        return
    layers = getattr(action, "layers", None)
    if layers and len(layers) > 0:
        slot_handle = getattr(slot, "handle", None) if slot is not None else None
        for layer in layers:
            for strip in getattr(layer, "strips", ()):
                for bag in getattr(strip, "channelbags", ()):
                    if slot_handle is not None and getattr(bag, "slot_handle", None) != slot_handle:
                        continue
                    bag_fcs = getattr(bag, "fcurves", ())
                    for fc in bag_fcs:
                        yield bag_fcs, fc
        return
    legacy_fcs = getattr(action, "fcurves", None)
    if legacy_fcs is not None:
        for fc in legacy_fcs:
            yield legacy_fcs, fc


def _iter_action_fcurves(action, slot=None):
    """Yield FCurves from both legacy Blender 4.3 actions and 4.4+/5.0 slotted actions."""
    for _owner, fc in _iter_action_fcurve_owners(action, slot):
        yield fc


def _new_key_action_fcurves(name: str):
    """Create a shape-key Action and return (action, fcurves_collection) for Blender 4.3-5.x."""
    act = bpy.data.actions.new(name=name)
    if hasattr(act, "slots") and hasattr(act, "layers") and not hasattr(act, "fcurves"):
        slot = act.slots.new(id_type="KEY", name="Key")
        layer = act.layers.new("Layer")
        strip = layer.strips.new(type="KEYFRAME")
        bag = strip.channelbag(slot, ensure=True)
        return act, bag.fcurves
    if hasattr(act, "id_root"):
        act.id_root = "KEY"
    return act, act.fcurves


def _bind_nla_strip_slot(strip, action) -> None:
    """Bind the first Action slot onto an NLA strip on Blender 4.4+/5.0+ slotted actions."""
    if hasattr(strip, "action_slot") and strip.action_slot is None:
        slots = getattr(action, "slots", None)
        if slots and len(slots) > 0:
            strip.action_slot = slots[0]


def strip_enemy_end_bones(arm_obj, expected_bones: int = 0):
    vl = bpy.context.view_layer
    bpy.ops.object.select_all(action="DESELECT")
    arm_obj.hide_select = False
    arm_obj.select_set(True)
    vl.objects.active = arm_obj
    bpy.ops.object.mode_set(mode="EDIT")
    eb = arm_obj.data.edit_bones
    to_del = [b for b in eb if b.name.endswith("_end")]
    for b in to_del:
        eb.remove(b)
    bpy.ops.object.mode_set(mode="OBJECT")
    if expected_bones > 0:
        assert len(arm_obj.data.bones) == expected_bones, f"{arm_obj.name} expected {expected_bones} bones, got {len(arm_obj.data.bones)}"


def shift_action_keyframes(action, frame_offset: int):
    if action is None:
        return
    for fc in _iter_action_fcurves(action):
        for kp in fc.keyframe_points:
            kp.co[0] += frame_offset
            kp.handle_left[0] += frame_offset
            kp.handle_right[0] += frame_offset
        fc.update()


def sample_evaluated_shape_keys(
    child_meshes: list,
    scene,
    frame_start: int,
    frame_end: int,
    clip_name: str,
    active_colls: set = None,
    excluded_colls: set = None,
    unhide_names: set = None,
):
    """Sample evaluated kb.value from active/visible child meshes so hidden form shape keys never bleed."""
    meshes_with_sk = [cm for cm in child_meshes if cm.data and cm.data.shape_keys and len(cm.data.shape_keys.key_blocks) > 1]
    if not meshes_with_sk:
        return None, []

    if active_colls is not None and excluded_colls is not None:
        non_excluded = [
            cm for cm in meshes_with_sk
            if (not is_obj_excluded_by_collections(cm, active_colls, excluded_colls, unhide_names or set()))
            or (cm.data.shape_keys.animation_data and (cm.data.shape_keys.animation_data.action or cm.data.shape_keys.animation_data.drivers))
        ]
        if non_excluded:
            meshes_with_sk = non_excluded

    body_meshes = [cm for cm in meshes_with_sk if "body_mesh" in cm.name.lower()]
    if body_meshes:
        extra_anim = [
            cm for cm in meshes_with_sk
            if cm not in body_meshes and cm.data.shape_keys.animation_data and (
                cm.data.shape_keys.animation_data.action or cm.data.shape_keys.animation_data.drivers
            )
        ]
        meshes_with_sk = body_meshes + extra_anim

    key_samples = {}
    all_key_names = []
    has_anim_or_driver = set()
    mesh_has_anim = {}
    for cm in meshes_with_sk:
        sk = cm.data.shape_keys
        for kb in sk.key_blocks[1:]:
            if kb.name not in all_key_names:
                all_key_names.append(kb.name)
        ad = sk.animation_data
        animated_here = bool(ad and (ad.action or ad.drivers))
        mesh_has_anim[cm.name] = animated_here
        if ad:
            if ad.action:
                for fc in _iter_action_fcurves(ad.action, getattr(ad, "action_slot", None)):
                    if 'key_blocks["' in fc.data_path:
                        has_anim_or_driver.add(fc.data_path.split('key_blocks["')[1].split('"]')[0])
            for drv in ad.drivers:
                if 'key_blocks["' in drv.data_path:
                    has_anim_or_driver.add(drv.data_path.split('key_blocks["')[1].split('"]')[0])

    n_frames = frame_end - frame_start + 1
    for kname in all_key_names:
        key_samples[kname] = [0.0] * n_frames

    anim_meshes = [cm for cm in meshes_with_sk if mesh_has_anim.get(cm.name, False)]
    for idx_f, f in enumerate(range(frame_start, frame_end + 1)):
        scene.frame_set(f)
        depsgraph = bpy.context.evaluated_depsgraph_get()
        rendered = [cm for cm in meshes_with_sk if not cm.hide_render]
        if rendered:
            anim_rendered = [cm for cm in rendered if mesh_has_anim.get(cm.name, False)]
            source_meshes = anim_rendered if anim_rendered else rendered
        else:
            source_meshes = anim_meshes if anim_meshes else meshes_with_sk[:1]

        frame_vals = {}
        for cm in source_meshes:
            eval_obj = cm.evaluated_get(depsgraph)
            esk = eval_obj.data.shape_keys if (eval_obj and eval_obj.data) else None
            if esk is None:
                continue
            for kb in esk.key_blocks[1:]:
                v = float(kb.value)
                prev = frame_vals.get(kb.name, 0.0)
                if abs(v) > abs(prev):
                    frame_vals[kb.name] = v
        for kname, v in frame_vals.items():
            key_samples[kname][idx_f] = v

    kept_keys = [
        k for k, vals in key_samples.items()
        if (k in has_anim_or_driver) or any(abs(v) > 1e-4 for v in vals)
    ]
    if not kept_keys:
        return None, []

    morph_action, morph_fcurves = _new_key_action_fcurves(f"{clip_name}_MorphAction")
    for k in kept_keys:
        vals = key_samples[k]
        dp = f'key_blocks["{k}"].value'
        fc = morph_fcurves.new(data_path=dp)
        fc.keyframe_points.add(len(vals))
        for i, v in enumerate(vals):
            kp = fc.keyframe_points[i]
            kp.co = (float(i), round(v, 5))
            kp.interpolation = "LINEAR"
        fc.update()
    return morph_action, kept_keys


def create_canonical_morph_proxy(proxy_name: str, shape_names: list, arm_obj, scene):
    mesh = bpy.data.meshes.new(proxy_name + "_Mesh")
    bm = bmesh.new()
    v0 = bm.verts.new((0.0, 0.0, 0.0))
    v1 = bm.verts.new((0.01, 0.0, 0.0))
    v2 = bm.verts.new((0.0, 0.01, 0.0))
    bm.faces.new((v0, v1, v2))
    uv_layer = bm.loops.layers.uv.verify()
    for face in bm.faces:
        for loop in face.loops:
            loop[uv_layer].uv = (0.0, 0.0)
    bm.to_mesh(mesh)
    bm.free()

    proxy = bpy.data.objects.new(proxy_name, mesh)
    scene.collection.objects.link(proxy)
    proxy.parent = arm_obj

    vg_name = arm_obj.data.bones[0].name if len(arm_obj.data.bones) > 0 else "spine"
    vg = proxy.vertex_groups.new(name=vg_name)
    vg.add([0, 1, 2], 1.0, "REPLACE")
    mod = proxy.modifiers.new(name="Armature", type="ARMATURE")
    mod.object = arm_obj

    proxy.shape_key_add(name="Basis", from_mix=False)
    for idx, kname in enumerate(shape_names, start=1):
        nkb = proxy.shape_key_add(name=kname, from_mix=False)
        nkb.data[0].co = Vector((0.0, 0.0, 1e-4 * (1 + (idx % 5))))
        nkb.value = 0.0
    proxy.data.shape_keys.animation_data_create()
    proxy.data.shape_keys.animation_data.action = None
    return proxy


def write_animlib_import_sidecar(glb_path: str, _source_fps: float = 30.0):
    import_path = glb_path + ".import"
    content = (
        '[remap]\n\n'
        'importer="animation_library"\n'
        'type="AnimationLibrary"\n\n'
        '[params]\n\n'
        'nodes/apply_root_scale=true\n'
        'nodes/root_scale=1.0\n'
        'nodes/import_as_skeleton_bones=false\n'
        'meshes/ensure_tangents=false\n'
        'meshes/generate_lods=false\n'
        'animation/import=true\n'
        'animation/fps=60\n'
        'animation/trimming=false\n'
        'animation/remove_immutable_tracks=false\n'
        'animation/import_rest_as_RESET=true\n'
        'import_script/path="res://Tools/CutscenePipeline/cutscene_animlib_post_import.gd"\n'
        'gltf/naming_version=2\n'
    )
    with open(import_path, "w", encoding="utf-8") as f:
        f.write(content)


def effective_visibility(obj) -> bool:
    curr = obj
    while curr is not None:
        if curr.hide_render or curr.hide_viewport:
            return False
        curr = curr.parent
    return True


def _bbox_dims_and_pivot(obj) -> tuple:
    bb = [list(c) for c in obj.bound_box] if getattr(obj, "bound_box", None) else []
    dx, dy, dz, piv, _is_yup = bbox_dims_and_pivot(bb)
    return dx, dy, dz, Vector(piv)


def _bbox_dims(obj) -> tuple:
    dx, dy, dz, _ = _bbox_dims_and_pivot(obj)
    return dx, dy, dz


def _extract_gn_from_depsgraph(depsgraph, parent_filter, active_colls: set, excluded_colls: set, unhide_names: set, groups: dict, species_keys: tuple) -> None:
    for inst in depsgraph.object_instances:
        if not inst.is_instance or inst.parent is None:
            continue
        parent = inst.parent
        if parent_filter is not None and parent.name not in parent_filter:
            continue
        if is_obj_excluded_by_collections(parent, active_colls, excluded_colls, unhide_names):
            continue
        if not any(m.type == "NODES" for m in parent.modifiers):
            continue
        src = inst.object.original
        if src.type != "MESH":
            continue
        mat_name = src.data.materials[0].name if (src.data.materials and src.data.materials[0]) else "default"
        ln_chk = (src.name + " " + mat_name).lower()
        if not any(k in ln_chk for k in species_keys):
            continue
        has_parent_anim = bool(parent.animation_data and parent.animation_data.action)
        m_inst = (parent.matrix_world.inverted() @ inst.matrix_world) if has_parent_anim else inst.matrix_world
        dx, dy, dz = _bbox_dims(src)
        src_max_extent = max(dx, dy, dz)
        is_yup_src = dy > dz
        src_height = dy if is_yup_src else dz
        xf_list = mat_to_godot_3x4_yup_src(m_inst) if is_yup_src else mat_to_godot_3x4(m_inst)
        key = (parent.name, src.name, mat_name)
        g = groups.setdefault(key, {
            "parent": parent.name,
            "source_mesh": src.name,
            "material": mat_name,
            "src_max_extent": round(float(src_max_extent), 4),
            "src_height": round(float(src_height), 4),
            "transforms": [],
        })
        g["transforms"].append([round(x, 5) for x in xf_list])


def extract_geonodes_rest(scene, frame_start: int, frame_end: int, active_colls: set, excluded_colls: set, unhide_names: set, enemy_catalog: dict = None) -> tuple:
    species_keys = tuple((enemy_catalog or {}).keys())
    gn_objs = []
    for o in bpy.context.view_layer.objects:
        if is_obj_excluded_by_collections(o, active_colls, excluded_colls, unhide_names):
            continue
        if any(m.type == "NODES" for m in o.modifiers):
            o.hide_viewport = False
            o.hide_set(False)
            gn_objs.append(o)

    groups = {}
    scene.frame_set(frame_start)
    depsgraph = bpy.context.evaluated_depsgraph_get()
    _extract_gn_from_depsgraph(depsgraph, None, active_colls, excluded_colls, unhide_names, groups, species_keys)

    found_parents = {g["parent"] for g in groups.values()}
    missing_parents = [o for o in gn_objs if o.name not in found_parents]
    if missing_parents:
        missing_names = {o.name for o in missing_parents}
        sample_frames = list(range(frame_start, frame_end + 1, 10))
        if frame_end - 5 > frame_start and (frame_end - 5) not in sample_frames:
            sample_frames.append(frame_end - 5)
        if frame_end not in sample_frames:
            sample_frames.append(frame_end)
        for o in missing_parents:
            if o.name in {g["parent"] for g in groups.values()}:
                continue
            vis_frame = None
            for fn in sample_frames:
                scene.frame_set(fn)
                if not o.hide_render:
                    vis_frame = fn
                    break
            if vis_frame is None and sample_frames:
                vis_frame = sample_frames[-1]
            if vis_frame is not None:
                scene.frame_set(vis_frame)
                deps2 = bpy.context.evaluated_depsgraph_get()
                _extract_gn_from_depsgraph(deps2, {o.name} & missing_names, active_colls, excluded_colls, unhide_names, groups, species_keys)

    scene.frame_set(frame_start)
    animated_parents = []
    for g in groups.values():
        pobj = bpy.data.objects.get(g["parent"])
        if pobj and pobj.animation_data and pobj.animation_data.action and pobj.name not in animated_parents:
            animated_parents.append(pobj.name)
    return list(groups.values()), animated_parents


def _export_crowd_pose_meshes(crowd_anim_objs: list, out_dir: str) -> dict:
    """Export unique posed crowd mesh datablocks preserving exact local orientation."""
    pose_dir = os.path.join(out_dir, "crowd_poses")
    os.makedirs(pose_dir, exist_ok=True)
    pose_map = {}
    exported_keys = set()
    for o in crowd_anim_objs:
        if any(m.type == "ARMATURE" for m in o.modifiers):
            continue
        bb = [list(c) for c in o.bound_box] if getattr(o, "bound_box", None) else []
        pts = np.array([[v.co.x, v.co.y, v.co.z] for v in o.data.vertices], dtype=np.float64)
        pose_key, pivot, norm_scale, is_cm, norm_pts = compute_crowd_pose_signature_and_norm(pts, bb)
        pose_map[o.name] = {
            "key": pose_key,
            "pivot": pivot,
            "norm_scale": norm_scale,
        }
        if pose_key in exported_keys:
            continue
        exported_keys.add(pose_key)
        tmp_obj = bpy.data.objects.new(pose_key, o.data.copy())
        bpy.context.scene.collection.objects.link(tmp_obj)
        tmp_obj.matrix_world = Matrix.Identity(4)
        for mod in list(tmp_obj.modifiers):
            tmp_obj.modifiers.remove(mod)
        if tmp_obj.data.shape_keys is not None:
            bpy.ops.object.select_all(action="DESELECT")
            tmp_obj.select_set(True)
            bpy.context.view_layer.objects.active = tmp_obj
            tmp_obj.shape_key_clear()
        if is_cm:
            for i, v in enumerate(tmp_obj.data.vertices):
                v.co = Vector((float(norm_pts[i, 0]), float(norm_pts[i, 1]), float(norm_pts[i, 2])))
            tmp_obj.data.update()
        bpy.ops.object.select_all(action="DESELECT")
        tmp_obj.select_set(True)
        bpy.context.view_layer.objects.active = tmp_obj
        if len(tmp_obj.data.polygons) > 300:
            dec = tmp_obj.modifiers.new(name="PoseDecimate", type="DECIMATE")
            dec.decimate_type = "COLLAPSE"
            dec.ratio = 0.65
            dec.use_collapse_triangulate = True
            bpy.ops.object.modifier_apply(modifier=dec.name)
        pose_glb = os.path.join(pose_dir, f"{pose_key}.glb")
        bpy.ops.export_scene.gltf(
            filepath=pose_glb,
            export_format="GLB",
            use_selection=True,
            export_yup=True,
            export_apply=True,
            export_animations=False,
            export_skins=False,
            export_morph=False,
            export_materials="NONE",
        )
        bpy.data.objects.remove(tmp_obj, do_unlink=True)
    bpy.ops.object.select_all(action="DESELECT")
    return pose_map


def sample_timeline_single_pass(
    scene,
    frame_start: int,
    frame_end: int,
    fps: float,
    cam_objs: list,
    vis_targets: list,
    lights: list,
    geonode_parents: list,
    crowd_anim_objs: list,
    actor_world_objs: list,
    pose_mesh_map: dict = None,
    point_light_energy_scale: float = 0.001,
) -> dict:
    res_x = max(int(scene.render.resolution_x), 1)
    res_y = max(int(scene.render.resolution_y), 1)
    aspect = res_x / float(res_y)
    depsgraph = bpy.context.evaluated_depsgraph_get()

    def _extract_cam_dof(cam_obj):
        dof = getattr(cam_obj.data, "dof", None)
        if dof is None or not getattr(dof, "use_dof", False):
            return None
        focus_obj = getattr(dof, "focus_object", None)
        if focus_obj is not None:
            try:
                dist = (cam_obj.matrix_world.translation - focus_obj.matrix_world.translation).length
            except Exception:
                dist = float(getattr(dof, "focus_distance", 10.0))
        else:
            dist = float(getattr(dof, "focus_distance", 10.0))
        fstop = float(getattr(dof, "aperture_fstop", 2.8))
        return {
            "enabled": True,
            "focus_distance": round(max(dist, 0.1), 4),
            "fstop": round(max(fstop, 0.1), 3),
        }

    cam_tracks = {}
    for c in cam_objs:
        entry = {
            "times": [], "pos": [], "rot": [], "fov": [],
            "near": float(c.data.clip_start),
            "far": max(float(c.data.clip_end), 5000.0),
            "shift_x": round(float(c.data.shift_x), 6),
            "shift_y": round(float(c.data.shift_y), 6),
            "sensor_fit": str(c.data.sensor_fit),
            "aspect": round(aspect, 6),
        }
        dof_info = _extract_cam_dof(c)
        if dof_info is not None:
            entry["dof"] = dof_info
        cam_tracks[c.name] = entry
    cam_prev_q = {}
    active_cam_cuts = []

    actor_root_tracks = {a.name: {"times": [], "pos": [], "rot": [], "scale": [], "neg_scale_warn": False} for a in actor_world_objs}
    actor_prev_q = {}

    vis_tracks = {}
    vis_prev = {}

    anim_lights = []
    static_lights = []
    for lobj in lights:
        ld = lobj.data
        is_anim = bool(lobj.animation_data and (lobj.animation_data.action or lobj.animation_data.drivers)) or bool(ld.animation_data and (ld.animation_data.action or ld.animation_data.drivers))
        entry = {
            "name": lobj.name, "type": ld.type,
            "color": linear_to_srgb(ld.color)[:3],
            "spot_deg": round(math.degrees(ld.spot_size), 2) if ld.type == "SPOT" else 45.0,
            "times": [], "pos": [], "rot": [], "energy": [],
        }
        if is_anim:
            anim_lights.append((lobj, entry))
        else:
            static_lights.append((lobj, entry))
    light_prev_q = {}

    gn_anims = {pname: {"times": [], "pos": [], "rot": [], "scale": []} for pname in geonode_parents}
    gn_prev_q = {}

    crowd_samples = {}
    crowd_prev_q = {}
    crowd_yup_src = {}
    crowd_pivots = {}
    crowd_mirrored = {}
    pose_mesh_map = pose_mesh_map or {}
    for o in crowd_anim_objs:
        mat_name = o.data.materials[0].name if (o.data.materials and o.data.materials[0]) else ""
        dx, dy, dz, pivot = _bbox_dims_and_pivot(o)
        pose_info = pose_mesh_map.get(o.name)
        pose_key = pose_info["key"] if isinstance(pose_info, dict) else str(pose_info or "")
        is_yup = False if pose_key else (dy > dz)
        mir = bool(o.matrix_world.determinant() < 0.0)
        crowd_yup_src[o.name] = is_yup
        crowd_pivots[o.name] = pivot
        crowd_mirrored[o.name] = mir
        crowd_samples[o.name] = {
            "name": o.name,
            "material": mat_name,
            "pose_mesh": pose_key,
            "mirrored": mir,
            "src_max_extent": round(float(max(dx, dy, dz)), 4),
            "src_height": round(float(dy if is_yup else dz), 4),
            "times": [], "pos": [], "rot": [], "scale": [],
        }

    for f in range(frame_start, frame_end + 1):
        scene.frame_set(f)
        depsgraph.update()
        t = round((f - frame_start) / fps, 6)

        ac = scene.camera
        if ac is not None and ac.name in cam_tracks:
            if not active_cam_cuts or active_cam_cuts[-1]["camera"] != ac.name:
                active_cam_cuts.append({"time": t, "frame": f, "camera": ac.name})

        for a in actor_world_objs:
            if a.matrix_world.determinant() < 0.0:
                actor_root_tracks[a.name]["neg_scale_warn"] = True
            apos, arot, ascl = mat_to_godot_obj(a.matrix_world)
            arot = align_quat_continuity(arot, actor_prev_q.get(a.name))
            actor_prev_q[a.name] = arot
            actor_root_tracks[a.name]["times"].append(t)
            actor_root_tracks[a.name]["pos"].append([round(v, 5) for v in apos])
            actor_root_tracks[a.name]["rot"].append([round(v, 6) for v in arot])
            actor_root_tracks[a.name]["scale"].append([round(abs(float(v)), 5) for v in ascl])

        for c in cam_objs:
            c_ev = c.evaluated_get(depsgraph)
            pos, rot = mat_to_godot_cam(c_ev.matrix_world)
            rot = align_quat_continuity(rot, cam_prev_q.get(c.name))
            cam_prev_q[c.name] = rot
            P = c_ev.calc_matrix_camera(depsgraph, x=res_x, y=res_y)
            if abs(P[1][1]) > 1e-6:
                vfov = math.degrees(2.0 * math.atan(1.0 / P[1][1]))
            else:
                cd = c_ev.data
                vfov = compute_vfov_deg(cd.lens, cd.sensor_width, cd.sensor_height, cd.sensor_fit, aspect)
            cam_tracks[c.name]["times"].append(t)
            cam_tracks[c.name]["pos"].append([round(v, 6) for v in pos])
            cam_tracks[c.name]["rot"].append([round(v, 7) for v in rot])
            cam_tracks[c.name]["fov"].append(round(vfov, 5))

        for o in vis_targets:
            v = effective_visibility(o)
            if o.name not in vis_prev or vis_prev[o.name] != v:
                vis_tracks.setdefault(o.name, []).append([t, v])
                vis_prev[o.name] = v

        l_list = anim_lights + (static_lights if f == frame_start else [])
        for lobj, entry in l_list:
            l_ev = lobj.evaluated_get(depsgraph)
            ld = l_ev.data
            pos, rot = mat_to_godot_cam(l_ev.matrix_world)
            rot = align_quat_continuity(rot, light_prev_q.get(lobj.name))
            light_prev_q[lobj.name] = rot
            raw_e = float(ld.energy)
            if ld.type == "SUN":
                clamped_e = round((0.8 / math.pi) * raw_e, 4)
            else:
                clamped_e = round(min(max(raw_e * point_light_energy_scale, 0.05), 8.0), 4)
            entry["times"].append(t)
            entry["pos"].append([round(v, 4) for v in pos])
            entry["rot"].append([round(v, 5) for v in rot])
            entry["energy"].append(clamped_e)

        for pname in geonode_parents:
            pobj = bpy.data.objects.get(pname)
            if not pobj:
                continue
            pos, rot, scl = mat_to_godot_obj(pobj.matrix_world)
            rot = align_quat_continuity(rot, gn_prev_q.get(pname))
            gn_prev_q[pname] = rot
            gn_anims[pname]["times"].append(t)
            gn_anims[pname]["pos"].append([round(v, 4) for v in pos])
            gn_anims[pname]["rot"].append([round(v, 5) for v in rot])
            gn_anims[pname]["scale"].append([round(v, 4) for v in scl])

        for o in crowd_anim_objs:
            is_mir = crowd_mirrored.get(o.name, False)
            pose_info = pose_mesh_map.get(o.name)
            if isinstance(pose_info, dict):
                mw_eff = compute_crowd_world_matrix(o.matrix_world, pose_info["pivot"], pose_info["norm_scale"], is_mir)
                pos, rot, scl = mat_to_godot_obj(mw_eff)
            elif pose_info:
                mw_eff = compute_crowd_world_matrix(o.matrix_world, (0.0, 0.0, 0.0), 1.0, is_mir)
                pos, rot, scl = mat_to_godot_obj(mw_eff)
            else:
                mw_piv = compute_crowd_world_matrix(o.matrix_world, crowd_pivots[o.name], 1.0, is_mir)
                if crowd_yup_src.get(o.name, False):
                    pos, rot, scl = decompose_trs(C_B2G @ mw_piv)
                else:
                    pos, rot, scl = mat_to_godot_obj(mw_piv)
            rot = align_quat_continuity(rot, crowd_prev_q.get(o.name))
            crowd_prev_q[o.name] = rot
            cs = crowd_samples[o.name]
            cs["times"].append(t)
            cs["pos"].append([round(v, 4) for v in pos])
            cs["rot"].append([round(v, 5) for v in rot])
            cs["scale"].append([round(abs(float(v)), 4) for v in scl])

    return {
        "cameras": cam_tracks,
        "camera_cuts": active_cam_cuts,
        "actor_root_tracks": actor_root_tracks,
        "visibility": vis_tracks,
        "lights": [e for _, e in anim_lights + static_lights],
        "geonode_anims": gn_anims,
        "crowd_animated": list(crowd_samples.values()),
    }


def extract_vse_cues(scene, frame_start: int, fps: float, sfx_map: dict) -> list:
    cues = []
    if not scene.sequence_editor:
        return cues
    vse_strips = getattr(scene.sequence_editor, "strips_all", None)
    if vse_strips is None:
        vse_strips = getattr(scene.sequence_editor, "sequences_all", ())
    for st in sorted(vse_strips, key=lambda s: s.frame_final_start):
        if st.type != "SOUND" or not st.sound:
            continue
        fp = st.sound.filepath or ""
        bn = os.path.basename(fp.replace("\\", "/")).lower()
        stem = os.path.splitext(bn)[0]
        clean = st.sound.name.split(".")[0].lower() if "." in st.sound.name and st.sound.name.split(".")[-1].isdigit() else st.sound.name.lower()
        repo_path = sfx_map.get(bn) or sfx_map.get(stem) or sfx_map.get(clean) or ""
        if not repo_path:
            continue
        vol = max(float(getattr(st, "volume", 1.0)), 0.001)
        vol_db = max(min(20.0 * math.log10(vol), 6.0), -40.0)
        cues.append({
            "name": st.sound.name,
            "res_path": repo_path,
            "start": round(max(0, st.frame_final_start - frame_start) / fps, 4),
            "end": round(max(0, st.frame_final_end - frame_start) / fps, 4),
            "volume_db": round(vol_db, 2),
        })
    return cues


def collect_reachable_nodes(node, visited_ids: set, out_nodes: list):
    if node is None or id(node) in visited_ids:
        return
    visited_ids.add(id(node))
    out_nodes.append(node)
    if node.type == "GROUP" and getattr(node, "node_tree", None):
        g_out = next((gn for gn in node.node_tree.nodes if gn.type == "GROUP_OUTPUT"), None)
        if g_out:
            collect_reachable_nodes(g_out, visited_ids, out_nodes)
    for inp in getattr(node, "inputs", []):
        for lnk in getattr(inp, "links", []):
            collect_reachable_nodes(lnk.from_node, visited_ids, out_nodes)


def extract_materials_meta(tex_map: dict, frame_start: int, frame_end: int, fps: float, mat_user_counts: dict) -> dict:
    mats = {}
    for m in bpy.data.materials:
        if m.users == 0:
            continue
        info = {
            "blend_method": getattr(m, "blend_method", "OPAQUE"),
            "textures": [],
            "colors": [],
            "radial_mode": False,
            "is_unshaded": False,
            "has_toon_lit": False,
            "emission_strength": 1.0,
            "ramp_colors": [],
            "shadow_mix": 0.5,
            "shadow_color": [0.001, 0.002, 0.065],
            "shadow_threshold": 0.523,
            "rim_color": [0.0, 0.0, 0.0],
            "rim_strength": 0.0,
            "rim_ior": 0.99,
            "fade_track": [],
            "opacity_track": [],
            "dissolve_track": [],
            "additive_stack_count": int(mat_user_counts.get(m.name, 1)),
            "additive_opacity_scale": round(1.0 / max(1, int(mat_user_counts.get(m.name, 1))), 4),
        }
        if m.use_nodes and m.node_tree:
            out_node = next((n for n in m.node_tree.nodes if n.type == "OUTPUT_MATERIAL" and n.is_active_output), None)
            if out_node is None:
                out_node = next((n for n in m.node_tree.nodes if n.type == "OUTPUT_MATERIAL"), None)
            out_src_type = ""
            if out_node is not None and out_node.inputs[0].links:
                out_src_type = out_node.inputs[0].links[0].from_node.type
            nodes_to_scan = []
            if out_node is not None:
                collect_reachable_nodes(out_node, set(), nodes_to_scan)
            else:
                nodes_to_scan = list(m.node_tree.nodes)

            has_toon_lit = any(nn.type in ("SHADERTORGB", "BSDF_DIFFUSE") for nn in nodes_to_scan)
            info["has_toon_lit"] = bool(has_toon_lit)
            info["is_unshaded"] = bool(not has_toon_lit and (out_src_type == "EMISSION" or "unshaded" in m.name.lower()))

            for n in nodes_to_scan:
                if n.type == "TEX_IMAGE" and n.image:
                    bn = os.path.basename((n.image.filepath or "").replace("\\", "/")).lower()
                    stem = os.path.splitext(bn)[0] if bn else os.path.splitext(n.image.name)[0].lower()
                    res = tex_map.get(bn) or tex_map.get(stem) or tex_map.get(n.image.name.lower()) or ""
                    if res and res not in info["textures"]:
                        info["textures"].append(res)
                elif n.type == "TEX_GRADIENT":
                    info["radial_mode"] = True
                elif n.type == "VECT_MATH" and getattr(n, "operation", "") == "LENGTH":
                    info["radial_mode"] = True
                elif n.type == "FRESNEL":
                    info["rim_ior"] = round(float(n.inputs["IOR"].default_value), 4)
                elif has_toon_lit and n.type == "MIX" and getattr(n, "data_type", "") == "RGBA":
                    fac_in = n.inputs[0]
                    if not fac_in.is_linked and len(n.inputs) > 7:
                        out_links = []
                        for osock in n.outputs:
                            if osock.enabled:
                                out_links.extend(osock.links)
                        if any(l.to_node.type in ("MIX", "MIX_SHADER", "OUTPUT_MATERIAL") for l in out_links):
                            info["shadow_mix"] = round(float(fac_in.default_value), 4)
                            info["shadow_color"] = [round(float(c), 4) for c in n.inputs[7].default_value[:3]]
                elif n.type == "EMISSION":
                    srgb_c = linear_to_srgb(n.inputs["Color"].default_value)
                    info["colors"].append(srgb_c)
                    info.setdefault("fade_color", srgb_c)
                elif n.type == "RGB":
                    srgb_c = linear_to_srgb(n.outputs[0].default_value)
                    info["colors"].append(srgb_c)
                    info.setdefault("fade_color", srgb_c)
                elif n.type == "BSDF_PRINCIPLED":
                    em_str_in = n.inputs.get("Emission Strength")
                    if em_str_in is not None:
                        info["emission_strength"] = round(float(em_str_in.default_value), 4)
                    em_col_in = n.inputs.get("Emission Color") or n.inputs.get("Emission")
                    if em_col_in is not None:
                        if not em_col_in.is_linked and max(em_col_in.default_value[:3]) > 0.05:
                            info["emission_color_linear"] = [round(float(c), 4) for c in em_col_in.default_value[:3]]
                        em_srgb = linear_to_srgb(em_col_in.default_value)
                        if max(em_srgb[:3]) > 0.05:
                            info["fade_color"] = em_srgb
                    if "Base Color" in n.inputs:
                        srgb_c = linear_to_srgb(n.inputs["Base Color"].default_value)
                        info["colors"].append(srgb_c)
                        info.setdefault("fade_color", srgb_c)
                elif n.type == "VALTORGB":
                    if has_toon_lit and n.color_ramp.interpolation == "CONSTANT" and len(n.color_ramp.elements) >= 2:
                        info["shadow_threshold"] = round(float(n.color_ramp.elements[-1].position), 4)
                    elif has_toon_lit and n.color_ramp.interpolation == "LINEAR" and any(l.from_node.type in ("FRESNEL", "MATH") for l in n.inputs[0].links):
                        rc = n.color_ramp.elements[-1].color
                        info["rim_color"] = [round(float(c), 4) for c in rc[:3]]
                        info["rim_strength"] = 1.0
                    elif not has_toon_lit and len(n.color_ramp.elements) >= 2:
                        c0 = list(n.color_ramp.elements[0].color[:3])
                        c1 = list(n.color_ramp.elements[-1].color[:3])
                        if not (max(c0) < 0.02 and min(c1) > 0.98):
                            info["ramp_colors"] = [[round(float(c), 4) for c in c0], [round(float(c), 4) for c in c1]]
                    for elem in n.color_ramp.elements:
                        c = elem.color
                        if abs(c[0] - c[1]) < 0.02 and abs(c[1] - c[2]) < 0.02 and (c[0] < 0.08 or c[0] > 0.92):
                            continue
                        info["colors"].append(linear_to_srgb(c))

            ad = m.node_tree.animation_data
            if ad and ad.action:
                action_fcs = list(_iter_action_fcurves(ad.action, getattr(ad, "action_slot", None)))
                mix_fcs = [
                    fc for fc in action_fcs
                    if "default_value" in fc.data_path and 'nodes["' in fc.data_path
                ]
                alpha_fc = None
                invert_fac = False
                for fc in mix_fcs:
                    node_name = fc.data_path.split('nodes["')[1].split('"]')[0]
                    node_obj = m.node_tree.nodes.get(node_name)
                    if node_obj and node_obj.type == "MIX_SHADER" and "inputs[0]" in fc.data_path:
                        alpha_fc = fc
                        s1_trans = any(l.from_node.type == "BSDF_TRANSPARENT" for l in node_obj.inputs[1].links)
                        s2_trans = any(l.from_node.type == "BSDF_TRANSPARENT" for l in node_obj.inputs[2].links)
                        invert_fac = bool(s2_trans and not s1_trans)
                        break
                    if node_obj and node_obj.type == "BSDF_PRINCIPLED":
                        alpha_idx = node_obj.inputs.find("Alpha")
                        if "Alpha" in fc.data_path or (alpha_idx >= 0 and f"inputs[{alpha_idx}]" in fc.data_path):
                            alpha_fc = fc
                            invert_fac = False
                            break
                if alpha_fc is None and mix_fcs:
                    for fc in mix_fcs:
                        node_name = fc.data_path.split('nodes["')[1].split('"]')[0]
                        node_obj = m.node_tree.nodes.get(node_name)
                        if node_obj and node_obj.type == "VALUE":
                            alpha_fc = fc
                            invert_fac = False
                            break
                if alpha_fc is not None:
                    raw_opac = []
                    for f in range(frame_start, frame_end + 1):
                        t = round((f - frame_start) / fps, 4)
                        raw_v = float(alpha_fc.evaluate(f))
                        opac = max(0.0, min(1.0, (1.0 - raw_v) if invert_fac else raw_v))
                        raw_opac.append([t, round(opac, 4)])
                    info["opacity_track"] = dedup_scalar_track(raw_opac)
                    info["fade_track"] = list(info["opacity_track"])
                else:
                    ramp_fc = None
                    for fc in action_fcs:
                        if "color_ramp.elements[" in fc.data_path and "].position" in fc.data_path and 'nodes["' in fc.data_path:
                            rname = fc.data_path.split('nodes["')[1].split('"]')[0]
                            rnode = m.node_tree.nodes.get(rname)
                            if rnode and rnode.type == "VALTORGB":
                                ramp_fc = fc
                                break
                    if ramp_fc is not None:
                        raw_diss = []
                        for f in range(frame_start, frame_end + 1):
                            t = round((f - frame_start) / fps, 4)
                            dv = max(0.0, min(1.0, float(ramp_fc.evaluate(f))))
                            raw_diss.append([t, round(dv, 4)])
                        info["dissolve_track"] = dedup_scalar_track(raw_diss)
        mats[m.name] = info
    return mats


def derive_material_swaps(actor_meshes_by_actor: dict, vis_tracks: dict, rules: dict = None) -> list:
    """Detect material swaps from rig_catalog form_swap_triggers before OR-merging sub-meshes."""
    rig_catalog = get_rig_catalog(rules or {})
    triggers = []
    for rspec in rig_catalog.values():
        for trig in rspec.get("form_swap_triggers", []):
            if isinstance(trig, dict):
                triggers.append(trig)
    if not triggers:
        return []
    swaps = []
    for arm_name, meshes in actor_meshes_by_actor.items():
        for trig in triggers:
            mesh_prefix = str(trig.get("mesh_prefix", ""))
            tex_kw = str(trig.get("texture_keyword", "")).lower()
            form_after = str(trig.get("form_after", "Alternate"))
            target_mesh = str(trig.get("target_mesh", mesh_prefix))
            body_meshes = [cm for cm in meshes if (not mesh_prefix or cm.name.startswith(mesh_prefix))]
            if len(body_meshes) < 2:
                continue
            for cm in body_meshes:
                vt = vis_tracks.get(cm.name, [])
                if len(vt) >= 2 and not vt[0][1] and vt[1][1]:
                    tex_tag = ""
                    for slot in cm.material_slots:
                        if slot.material and slot.material.use_nodes and slot.material.node_tree:
                            for n in slot.material.node_tree.nodes:
                                if n.type == "TEX_IMAGE" and n.image:
                                    tex_tag += (n.image.filepath or n.image.name).lower()
                    if (tex_kw and tex_kw in tex_tag) or (target_mesh and cm.name != target_mesh):
                        swaps.append({
                            "actor": clean_name(arm_name),
                            "mesh": target_mesh,
                            "time": round(float(vt[1][0]), 4),
                            "form_after": form_after if (tex_kw and tex_kw in tex_tag) else "Alternate",
                        })
    return swaps


def _collect_missing_textures() -> list:
    missing = []
    for img in bpy.data.images:
        if img.users <= 0 or img.source != "FILE" or img.packed_file is not None:
            continue
        raw_fp = img.filepath or ""
        if not raw_fp:
            continue
        abs_fp = bpy.path.abspath(raw_fp)
        if not os.path.exists(abs_fp):
            missing.append({"name": img.name, "filepath": raw_fp})
    return missing


def inspect_blend(target_arg: str) -> dict:
    with open(MANIFEST_PATH, "r", encoding="utf-8") as f:
        manifests = json.load(f)
    mf = manifests.get(target_arg, {})
    rules = _load_material_rules()
    enemy_catalog = rules.get("enemy_catalog", {})
    canonical_rigs = load_canonical_rigs(rules)
    scene = bpy.context.scene
    frame_start = int(mf.get("frame_start", scene.frame_start))
    frame_end = int(mf.get("frame_end", scene.frame_end))
    fps = float(mf.get("fps", scene.render.fps))
    actor_cfg_map = mf.get("actors", {})

    armatures = []
    for o in scene.objects:
        if o.type != "ARMATURE":
            continue
        cfg = actor_cfg_map.get(o.name, {})
        rig = detect_armature_rig(o, canonical_rigs, cfg, enemy_catalog)
        action_name = o.animation_data.action.name if (o.animation_data and o.animation_data.action) else ""
        child_meshes = [c for c in scene.objects if c.parent == o and c.type == "MESH"]
        sk_count = sum(
            1 for c in child_meshes if c.data and c.data.shape_keys and len(c.data.shape_keys.key_blocks) > 1
        )
        ident = resolve_actor_identity(o, rig["kind"], cfg, scene, frame_start, rules) if rig["kind"] != "unknown" else {}
        repo_match = bool(action_name and rig["kind"] in canonical_rigs and action_name in canonical_rigs[rig["kind"]]["repo_clips"])
        armatures.append({
            "name": o.name,
            "rig": rig,
            "identity": ident,
            "action": action_name,
            "repo_exact_match": repo_match,
            "morph_meshes": sk_count,
            "root_scale": [round(float(s), 4) for s in o.scale],
        })

    cams = [o.name for o in scene.objects if o.type == "CAMERA"]
    unmapped_autos = []
    for o in scene.objects:
        if o.type != "ARMATURE" or o.name in actor_cfg_map:
            continue
        kids = [
            c for c in scene.objects
            if c.type == "MESH" and (
                c.parent == o or any(m.type == "ARMATURE" and m.object == o for m in c.modifiers)
            )
        ]
        if kids:
            unmapped_autos.append({"name": o.name, "mesh_count": len(kids)})

    world_bg = [0.16, 0.20, 0.28]
    ambient_energy = 0.45
    if scene.world and scene.world.use_nodes and scene.world.node_tree:
        bg_node = next((n for n in scene.world.node_tree.nodes if n.type == "BACKGROUND"), None)
        if bg_node is not None:
            try:
                world_bg = [round(float(c), 4) for c in bg_node.inputs[0].default_value[:3]]
                ambient_energy = round(max(0.05, float(bg_node.inputs[1].default_value)), 4)
            except Exception:
                pass

    events_count = 0
    for m in scene.timeline_markers:
        if frame_start <= m.frame <= frame_end:
            up = m.name.strip().upper()
            if m.camera is None or up.startswith(("EVENT:", "SIGNAL:", "SUBTITLE:", "SHAKE:")):
                events_count += 1

    report = {
        "blend_file": bpy.data.filepath,
        "cutscene_id": target_arg if target_arg in manifests else os.path.splitext(os.path.basename(bpy.data.filepath))[0],
        "frame_start": frame_start,
        "frame_end": frame_end,
        "fps": fps,
        "duration": round((frame_end - frame_start + 1) / fps, 4),
        "world_bg_color": world_bg,
        "ambient_energy": ambient_energy,
        "events_count": events_count,
        "auto_actors": unmapped_autos,
        "armatures": armatures,
        "cameras": cams,
        "materials_count": sum(1 for m in bpy.data.materials if m.users > 0),
        "missing_textures": _collect_missing_textures(),
    }
    print("INSPECT_JSON_START")
    print(json.dumps(report, indent=2))
    print("INSPECT_JSON_END")
    return report


def export_cutscene(cutscene_id: str):
    with open(MANIFEST_PATH, "r", encoding="utf-8") as f:
        manifests = json.load(f)
    if cutscene_id not in manifests:
        raise ValueError(f"Unknown cutscene_id: {cutscene_id}")
    mf = manifests[cutscene_id]

    rules = _load_material_rules()
    rig_catalog = get_rig_catalog(rules)
    enemy_catalog = rules.get("enemy_catalog", {})
    fog_patterns = tuple(rules.get("fog_material_patterns", ["DistanceFog"]))

    canonical_rigs = load_canonical_rigs(rules)
    scene = bpy.context.scene
    fps = float(mf["fps"])
    frame_start = int(mf["frame_start"])
    frame_end = int(mf["frame_end"])
    scene.frame_start = frame_start
    scene.frame_end = frame_end
    scene.render.fps = int(fps)
    scene.render.fps_base = 1.0

    out_dir = os.path.join(STAGING_ROOT, cutscene_id)
    os.makedirs(out_dir, exist_ok=True)
    os.makedirs(CUTSCENE_ANIMS_DIR, exist_ok=True)
    tex_map, sfx_map = index_repo_assets(include_cutscene_textures=True, multi=False, extra_dirs=rules.get("asset_scan_dirs"))

    unhide_set = set(mf.get("unhide_collections", []))
    exclude_set = set(mf.get("exclude_collections", []))
    preserve_flags = set(mf.get("unhide_preserve_object_flags", []))
    active_colls, excluded_colls = set(), set()
    collect_collection_visibility(bpy.context.view_layer.layer_collection, False, unhide_set, exclude_set, active_colls, excluded_colls)

    for cname in unhide_set:
        coll = bpy.data.collections.get(cname)
        if coll and cname not in preserve_flags:
            for o in coll.objects:
                o.hide_render = False
                o.hide_viewport = False

    # 1. GeoNodes rest evaluation
    geonodes, gn_anim_parents = extract_geonodes_rest(scene, frame_start, frame_end, active_colls, excluded_colls, unhide_set, enemy_catalog)

    # 2. Bake FOLLOW_PATH & Object constraints on cameras/lights/props
    crowd_prefix = mf.get("crowd_prefix", "")
    actor_map = mf.get("actors", {})
    gn_parent_set_early = {g["parent"] for g in geonodes}
    follow_objs = [
        o for o in scene.objects
        if o.name not in actor_map
        and not (crowd_prefix and o.type == "MESH" and o.name.startswith(crowd_prefix))
        and any(c.type == "FOLLOW_PATH" for c in o.constraints)
    ]
    if follow_objs:
        bake_objects(follow_objs, frame_start, frame_end, {"OBJECT"}, clear_parents=False)
    constrained_props = [
        o for o in scene.objects
        if o.type in ("MESH", "EMPTY")
        and len(o.constraints) > 0
        and o.name not in gn_parent_set_early
        and not (crowd_prefix and o.type == "MESH" and o.name.startswith(crowd_prefix))
        and not is_obj_excluded_by_collections(o, active_colls, excluded_colls, unhide_set)
        and not (o.parent and o.parent.name in actor_map and o.parent_type == "BONE")
    ]
    if constrained_props:
        bake_objects(constrained_props, frame_start, frame_end, {"OBJECT"}, clear_parents=True)

    # 3. Actors inspection, identity, repo clip reuse check
    actor_map = mf.get("actors", {})
    actor_objs = []
    original_actor_meshes = set()
    actor_meshes_by_actor = {}
    actor_meta = {}
    actor_clip_tracks = []
    name_map = {}

    rig_clips = {rk: [] for rk in rig_catalog.keys()}
    actor_prep = {}

    for arm_name, cfg in actor_map.items():
        arm = bpy.data.objects.get(arm_name)
        if arm is None or arm.type != "ARMATURE":
            raise RuntimeError(f"Missing actor armature {arm_name} in {bpy.data.filepath}")
        name_map[arm_name] = clean_name(arm_name)
        arm.hide_select = False
        arm.hide_viewport = False
        arm.hide_set(False)
        unhide_bone_collections(arm)

        rig_check = detect_armature_rig(arm, canonical_rigs, cfg, enemy_catalog)
        if rig_check["kind"] == "unknown":
            raise RuntimeError(f"Armature {arm_name} failed canonical bone parity check: {rig_check}")
        rig_kind = rig_check["kind"]
        rspec = rig_catalog.get(rig_kind, {})
        role = str(rspec.get("role", "enemy" if rig_kind == "enemy" else "hero"))
        identity = resolve_actor_identity(arm, rig_kind, cfg, scene, frame_start, rules)

        allowed_prefixes = [str(p).lower() for p in rspec.get("mesh_prefixes", []) if str(p)]
        if role == "enemy":
            for sp_key, sp_spec in enemy_catalog.items():
                if not isinstance(sp_spec, dict):
                    continue
                for p in sp_spec.get("mesh_prefixes", []):
                    if str(p):
                        allowed_prefixes.append(str(p).lower())
                if sp_spec.get("proxy_prefix"):
                    allowed_prefixes.append(str(sp_spec["proxy_prefix"]).lower())
                for kw in sp_spec.get("match_keywords", [sp_key]):
                    if str(kw):
                        allowed_prefixes.append(str(kw).lower())

        all_arm_children = [o for o in scene.objects if o.parent == arm and o.type == "MESH"]
        child_meshes = [
            cm for cm in all_arm_children
            if cm.parent_type != "BONE"
            and (not allowed_prefixes or any(cm.name.lower().startswith(pfx) for pfx in allowed_prefixes))
        ]
        actor_meshes_by_actor[arm_name] = child_meshes
        for cm in child_meshes:
            original_actor_meshes.add(cm.name)
            name_map[cm.name] = clean_name(cm.name)

        scene.frame_set(frame_start)
        arm_scale = [round(abs(float(s)), 5) for s in arm.scale]
        rpos, rrot, _rscl = mat_to_godot_obj(arm.matrix_world)
        actor_entry = {
            "scene": identity["scene"],
            "kind": identity["kind"],
            "rig_kind": rig_kind,
            "initial_form": identity["initial_form"],
            "variant": identity["variant"],
            "bone_parity": rig_check["bone_parity"],
            "root_pos": [round(float(v), 5) for v in rpos],
            "root_rot": [round(float(v), 6) for v in rrot],
            "root_scale": arm_scale,
        }
        if cfg.get("shading_mode"):
            actor_entry["shading_mode"] = str(cfg["shading_mode"])
        actor_meta[arm_name] = actor_entry

        # Explicit-only repo clip check (NO fuzzy matching)
        forced_repo = str(cfg.get("reuse_clip", ""))
        action_name = arm.animation_data.action.name if (arm.animation_data and arm.animation_data.action) else ""
        has_morph_anim = any(
            cm.data and cm.data.shape_keys and cm.data.shape_keys.animation_data and
            (cm.data.shape_keys.animation_data.action or cm.data.shape_keys.animation_data.drivers)
            for cm in child_meshes
        )
        has_pose_constraints = any(bool(pb.constraints) for pb in arm.pose.bones)
        exact_repo_clip = ""
        if forced_repo and forced_repo in canonical_rigs[rig_kind]["repo_clips"]:
            exact_repo_clip = forced_repo
        elif action_name in canonical_rigs[rig_kind]["repo_clips"] and not has_morph_anim and not has_pose_constraints:
            exact_repo_clip = action_name

        actor_objs.append(arm)
        actor_prep[arm_name] = {
            "arm": arm,
            "rig_kind": rig_kind,
            "child_meshes": child_meshes,
            "exact_repo_clip": exact_repo_clip,
            "species": identity["kind"],
        }

    # 4. Pre-pass: exact bone-parent offsets at frame_start BEFORE clearing constraints
    scene.frame_set(frame_start)
    bpy.context.view_layer.update()
    fade_set = set(mf.get("fade_objects", []))
    fade_mat_names = set(rules.get("fade_materials", ["White", "White_Fide", "White_Fide.001", "DarkFade", "DarkFade.001", "Dark_Fade"]))
    prop_bone_parents = {}
    prop_parents = {}
    prop_cam_parents = {}

    for o in bpy.context.view_layer.objects:
        if o.type in ("CAMERA", "LIGHT", "ARMATURE") or o.name in original_actor_meshes or o.name in fade_set:
            continue
        if o.parent and o.parent.name in actor_map:
            if o.parent_type == "BONE" and o.parent_bone:
                arm_p = o.parent
                if arm_p.pose.bones.get(o.parent_bone) is not None:
                    exact_kfs = set()
                    if o.animation_data and o.animation_data.action:
                        for fc in _iter_action_fcurves(o.animation_data.action, getattr(o.animation_data, "action_slot", None)):
                            for kp in fc.keyframe_points:
                                kf = int(round(kp.co.x))
                                if frame_start <= kf <= frame_end:
                                    exact_kfs.add(kf)
                    sample_fs = sorted(set(range(frame_start, frame_end + 1, 2)) | {frame_start, frame_end} | exact_kfs)
                    raw_samples = []
                    prev_q = None
                    for fn in sample_fs:
                        scene.frame_set(fn)
                        bpy.context.view_layer.update()
                        pbone = arm_p.pose.bones.get(o.parent_bone)
                        m_bone_world = arm_p.matrix_world @ pbone.matrix
                        m_rel = m_bone_world.inverted() @ o.matrix_world
                        lp, lr, ls = mat_to_godot_bone_child(m_rel)
                        lr = align_quat_continuity(lr, prev_q)
                        prev_q = lr
                        raw_samples.append((
                            round((fn - frame_start) / fps, 6),
                            [round(float(v), 5) for v in lp],
                            [round(float(v), 6) for v in lr],
                            [round(float(v), 5) for v in ls],
                        ))
                    scene.frame_set(frame_start)
                    bpy.context.view_layer.update()

                    lpos0, lrot0, lscl0 = raw_samples[0][1], raw_samples[0][2], raw_samples[0][3]
                    has_motion = any(
                        max(abs(x - y) for x, y in zip(s[k], base)) > 1e-4
                        for s in raw_samples[1:]
                        for k, base in ((1, lpos0), (2, lrot0), (3, lscl0))
                    )
                    entry_bp = {
                        "actor": arm_p.name,
                        "bone": o.parent_bone,
                        "local_pos": lpos0,
                        "local_rot": lrot0,
                        "local_scale": lscl0,
                    }
                    if has_motion:
                        dedup = dedup_transform_samples(raw_samples, eps=1e-4)
                        entry_bp["local_track"] = {
                            "times": [s[0] for s in dedup],
                            "pos": [s[1] for s in dedup],
                            "rot": [s[2] for s in dedup],
                            "scale": [s[3] for s in dedup],
                        }
                    prop_bone_parents[o.name] = entry_bp
            else:
                prop_parents[o.name] = o.parent.name
        elif o.parent and o.parent.type == "CAMERA":
            is_fade_plane = (o.name in fade_set) or (
                o.data and any(
                    s.material and (s.material.name in fade_mat_names or any(fp in s.material.name for fp in fog_patterns))
                    for s in o.material_slots
                )
            )
            if not is_fade_plane:
                prop_cam_parents[o.name] = o.parent.name

    # 5. Collect cameras, visibility targets, lights, crowd objects & sample single-pass BEFORE mutating actor transforms
    markers = sorted(scene.timeline_markers, key=lambda m: m.frame)
    cam_objs = []
    seen_cams = set()
    for m in markers:
        if m.camera and m.camera.name not in seen_cams:
            cam_objs.append(m.camera)
            seen_cams.add(m.camera.name)
            name_map[m.camera.name] = clean_name(m.camera.name)
    scene.frame_set(frame_start)
    if scene.camera and scene.camera.name not in seen_cams:
        cam_objs.insert(0, scene.camera)
        seen_cams.add(scene.camera.name)
        name_map[scene.camera.name] = clean_name(scene.camera.name)
    if not cam_objs and scene.camera:
        cam_objs.append(scene.camera)
        name_map[scene.camera.name] = clean_name(scene.camera.name)
    cuts = [{"time": round(max(0, m.frame - frame_start) / fps, 6), "frame": m.frame, "camera": m.camera.name} for m in markers if m.camera]
    if not cuts and cam_objs:
        cuts.append({"time": 0.0, "frame": frame_start, "camera": cam_objs[0].name})

    energy_matchers = []
    for rspec in rig_catalog.values():
        ekws = [str(k) for k in rspec.get("energy_mesh_keywords", []) if str(k)]
        if ekws:
            pfxs = [str(p) for p in rspec.get("mesh_prefixes", []) if str(p)]
            energy_matchers.append((pfxs, ekws))

    vis_targets = []
    vis_parents = {}
    animated_hr_names = set()
    for o in scene.objects:
        if is_obj_excluded_by_collections(o, active_colls, excluded_colls, unhide_set):
            continue
        name_map[o.name] = clean_name(o.name)
        ad = o.animation_data
        has_hr = bool(ad and ad.action and any("hide_render" in fc.data_path or "hide_viewport" in fc.data_path for fc in _iter_action_fcurves(ad.action, getattr(ad, "action_slot", None))))
        is_energy_mesh = (
            o.type == "MESH"
            and not o.hide_render
            and any(
                (not pfxs or any(o.name.startswith(p) for p in pfxs)) and any(k in o.name for k in ekws)
                for pfxs, ekws in energy_matchers
            )
        )
        if has_hr:
            animated_hr_names.add(o.name)
            vis_targets.append(o)
            if o.parent:
                vis_parents[o.name] = o.parent.name
        elif is_energy_mesh:
            vis_targets.append(o)
            if o.parent:
                vis_parents[o.name] = o.parent.name

    lights_objs = [o for o in scene.objects if o.type == "LIGHT"]
    for lo in lights_objs:
        name_map[lo.name] = clean_name(lo.name)

    crowd_static = []
    crowd_anim_objs = []
    if crowd_prefix:
        for o in scene.objects:
            if o.type == "MESH" and o.name.startswith(crowd_prefix) and o.name not in original_actor_meshes:
                if is_obj_excluded_by_collections(o, active_colls, excluded_colls, unhide_set):
                    continue
                if o.hide_render or (o.users_collection and all(c.hide_render for c in o.users_collection)):
                    continue
                name_map[o.name] = clean_name(o.name)
                if (o.animation_data and o.animation_data.action) or len(o.constraints) > 0:
                    crowd_anim_objs.append(o)
                else:
                    mat_name = o.data.materials[0].name if (o.data.materials and o.data.materials[0]) else ""
                    scene.frame_set(frame_start)
                    dx, dy, dz, pivot = _bbox_dims_and_pivot(o)
                    mw_piv = o.matrix_world @ Matrix.Translation(pivot)
                    is_yup_s = dy > dz
                    xf_list = mat_to_godot_3x4_yup_src(mw_piv) if is_yup_s else mat_to_godot_3x4(mw_piv)
                    crowd_static.append({
                        "name": o.name,
                        "material": mat_name,
                        "src_max_extent": round(float(max(dx, dy, dz)), 4),
                        "src_height": round(float(dy if is_yup_s else dz), 4),
                        "xform_3x4": [round(x, 5) for x in xf_list],
                    })

    scene.frame_set(frame_start)
    pose_mesh_map = _export_crowd_pose_meshes(crowd_anim_objs, out_dir)
    sampled = sample_timeline_single_pass(
        scene, frame_start, frame_end, fps,
        cam_objs, vis_targets, lights_objs, gn_anim_parents, crowd_anim_objs, actor_objs, pose_mesh_map,
        point_light_energy_scale=float(rules.get("point_light_energy_scale", 0.001)),
    )
    for g in geonodes:
        g["parent_anim"] = sampled["geonode_anims"].get(g["parent"])

    # 6. Export per-cutscene anim-only .glb via NLA_TRACKS for any actor without exact repo clip match
    clip_dur = round((frame_end - frame_start) / fps, 6)
    for arm_name, pinfo in actor_prep.items():
        aclean = clean_name(arm_name)
        rig_kind = pinfo["rig_kind"]
        if pinfo["exact_repo_clip"]:
            actor_clip_tracks.append({
                "actor": aclean,
                "library": "repo",
                "clip": pinfo["exact_repo_clip"],
                "start": 0.0,
                "end": round((frame_end - frame_start + 1) / fps, 4),
                "offset": 0.0,
                "rate": 1.0,
                "loop": True,
            })
            continue

        arm = pinfo["arm"]
        morph_action, morph_keys = sample_evaluated_shape_keys(
            pinfo["child_meshes"], scene, frame_start, frame_end, aclean,
            active_colls, excluded_colls, unhide_set,
        )
        bake_objects([arm], frame_start, frame_end, {"POSE"})
        pose_action = arm.animation_data.action.copy() if (arm.animation_data and arm.animation_data.action) else bpy.data.actions.new(name=f"{aclean}_PoseAction")
        arm_slot = getattr(arm.animation_data, "action_slot", None) if arm.animation_data else None
        for owner_fcs, fc in list(_iter_action_fcurve_owners(pose_action, arm_slot)):
            if not fc.data_path.startswith("pose.bones"):
                owner_fcs.remove(fc)
        shift_action_keyframes(pose_action, -frame_start)

        rspec_p = rig_catalog.get(rig_kind, {})
        if rspec_p.get("strip_end_bones", rspec_p.get("role") == "enemy"):
            strip_enemy_end_bones(arm, int(rspec_p.get("expected_bone_count", 0)))

        rig_clips.setdefault(rig_kind, []).append({
            "clip_name": aclean,
            "arm": arm,
            "pose_action": pose_action,
            "morph_action": morph_action,
            "morph_keys": morph_keys,
            "species": pinfo["species"],
        })
        actor_clip_tracks.append({
            "actor": aclean,
            "library": "cutscene",
            "clip": aclean,
            "start": 0.0,
            "end": round((frame_end - frame_start + 1) / fps, 4),
            "offset": 0.0,
            "rate": 1.0,
            "loop": False,
        })

    anim_libs = {}
    temp_anim_objs = []
    for rig_kind, entries in rig_clips.items():
        if not entries:
            continue
        rspec_lib = rig_catalog.get(rig_kind, {})
        rig_title = str(rspec_lib.get("title") or rig_kind.capitalize())
        rig_role_lib = str(rspec_lib.get("role", "enemy" if rig_kind == "enemy" else "hero"))
        src_arm = entries[0]["arm"]
        canon_data = src_arm.data.copy()
        canon_arm = bpy.data.objects.new(f"CutsceneCanon_{rig_title}_Rig", canon_data)
        scene.collection.objects.link(canon_arm)
        canon_arm.matrix_world = Matrix.Identity(4)
        bpy.context.view_layer.update()
        if canon_arm.pose:
            for pb in canon_arm.pose.bones:
                pb.location = (0.0, 0.0, 0.0)
                pb.rotation_quaternion = (1.0, 0.0, 0.0, 0.0)
                pb.rotation_euler = (0.0, 0.0, 0.0)
                pb.scale = (1.0, 1.0, 1.0)
        canon_arm.animation_data_clear()
        canon_arm.animation_data_create()
        canon_arm.animation_data.action = None
        temp_anim_objs.append(canon_arm)

        all_morph_keys = []
        for e in entries:
            for k in e["morph_keys"]:
                if k not in all_morph_keys:
                    all_morph_keys.append(k)

        sel_anim = [canon_arm]
        proxy = None
        if all_morph_keys:
            species_set = {e["species"] for e in entries}
            proxy_prefix = rig_title
            if rig_role_lib == "enemy" and len(species_set) == 1:
                sp = next(iter(species_set))
                proxy_prefix = str(enemy_catalog.get(sp, {}).get("proxy_prefix", sp.capitalize()))
            proxy = create_canonical_morph_proxy(f"{proxy_prefix}_MorphProxy", all_morph_keys, canon_arm, scene)
            temp_anim_objs.append(proxy)
            sel_anim.append(proxy)

        for e in entries:
            cname = e["clip_name"]
            tr = canon_arm.animation_data.nla_tracks.new()
            tr.name = cname
            st = tr.strips.new(cname, 0, e["pose_action"])
            _bind_nla_strip_slot(st, e["pose_action"])
            st.frame_start = 0
            st.frame_end = frame_end - frame_start
            tr.mute = False
            if proxy is not None and e["morph_action"] is not None:
                mtr = proxy.data.shape_keys.animation_data.nla_tracks.new()
                mtr.name = cname
                mst = mtr.strips.new(cname, 0, e["morph_action"])
                _bind_nla_strip_slot(mst, e["morph_action"])
                mst.frame_start = 0
                mst.frame_end = frame_end - frame_start
                mtr.mute = False

        bpy.ops.object.select_all(action="DESELECT")
        for o in sel_anim:
            o.hide_select = False
            o.hide_viewport = False
            o.hide_set(False)
            o.select_set(True)
        bpy.context.view_layer.objects.active = canon_arm

        scene.frame_start = 0
        scene.frame_end = frame_end - frame_start
        anim_glb_filename = f"{cutscene_id}_{rig_title}_Anim.glb"
        anim_glb_path = os.path.join(CUTSCENE_ANIMS_DIR, anim_glb_filename)
        bpy.ops.export_scene.gltf(
            filepath=anim_glb_path,
            export_format="GLB",
            use_selection=True,
            export_yup=True,
            export_apply=False,
            export_animations=True,
            export_animation_mode="NLA_TRACKS",
            export_nla_strips=True,
            export_anim_slide_to_zero=False,
            export_optimize_animation_size=False,
            export_force_sampling=True,
            export_def_bones=False,
            export_skins=True,
            export_morph=True,
            export_lights=False,
            export_cameras=False,
            export_materials="NONE",
        )
        write_animlib_import_sidecar(anim_glb_path, fps)
        anim_libs[rig_kind] = f"res://Cutscenes/Animations/{anim_glb_filename}"

    scene.frame_start = frame_start
    scene.frame_end = frame_end

    props_img_fmt = str(
        rules.get("props_export_image_format")
        or ("AUTO" if str(rules.get("default_material_mode", "pbr")).lower() == "pbr" else "NONE")
    )

    # 6b. Self-contained skinned Auto-Actors (rigged armatures not configured in manifests.actors)
    auto_actors = []
    auto_actor_names = set()
    configured_actor_names = {o.name for o in actor_objs}
    temp_anim_name_set = {o.name for o in temp_anim_objs}
    for arm in list(bpy.context.view_layer.objects):
        if arm.type != "ARMATURE" or arm.name in configured_actor_names or arm.name in temp_anim_name_set:
            continue
        if is_obj_excluded_by_collections(arm, active_colls, excluded_colls, unhide_set):
            continue
        if arm.hide_render and not any(c.name in unhide_set for c in arm.users_collection):
            continue
        child_meshes = [
            c for c in bpy.context.view_layer.objects
            if c.type == "MESH"
            and c.name not in original_actor_meshes
            and (c.parent == arm or any(m.type == "ARMATURE" and m.object == arm for m in c.modifiers))
            and not is_obj_excluded_by_collections(c, active_colls, excluded_colls, unhide_set)
            and (not c.hide_render or any(col.name in unhide_set for col in c.users_collection))
        ]
        if not child_meshes:
            continue
        clean_arm = clean_name(arm.name)
        auto_actor_names.add(arm.name)
        name_map[arm.name] = clean_arm
        for cm in child_meshes:
            original_actor_meshes.add(cm.name)
            name_map[cm.name] = clean_name(cm.name)

        bpy.ops.object.select_all(action="DESELECT")
        for obj in [arm] + child_meshes:
            obj.hide_select = False
            obj.hide_viewport = False
            obj.hide_set(False)
            obj.select_set(True)
        bpy.context.view_layer.objects.active = arm

        auto_glb_name = f"auto_actor_{clean_arm}.glb"
        auto_glb_path = os.path.join(out_dir, auto_glb_name)
        bpy.ops.export_scene.gltf(
            filepath=auto_glb_path,
            export_format="GLB",
            use_selection=True,
            export_yup=True,
            export_apply=False,
            export_animations=True,
            export_animation_mode="SCENE",
            export_frame_range=True,
            export_force_sampling=True,
            export_skins=True,
            export_morph=True,
            export_materials="EXPORT",
            export_image_format=props_img_fmt,
            export_lights=False,
            export_cameras=False,
        )
        auto_actors.append({
            "name": clean_arm,
            "raw_name": arm.name,
            "glb": auto_glb_path,
            "frame_start": frame_start,
            "fps": fps,
        })

    # 7. Export props_vfx_<cutscene>.glb (excluding actors, auto-actors, temp anim rigs, fades, geonodes; keeping non-fade camera VFX)
    gn_parent_set = {g["parent"] for g in geonodes}
    skip_names = set(original_actor_meshes) | {o.name for o in actor_objs} | auto_actor_names | {o.name for o in temp_anim_objs} | fade_set | gn_parent_set
    bpy.ops.object.select_all(action="DESELECT")
    prop_sel = []
    mat_user_counts = {}
    rain_excl = set(mf.get("rain_exclude_objects", ["Rain"]))
    for o in bpy.context.view_layer.objects:
        if o.name in skip_names or o.type in ("CAMERA", "LIGHT", "ARMATURE"):
            continue
        if any(m.type == "NODES" for m in o.modifiers):
            continue
        if o.type == "MESH" and o.data and not (o.parent and o.parent.type == "EMPTY") and any(s.material and s.material.name in fade_mat_names for s in o.material_slots):
            continue
        if o.parent and o.parent.type == "CAMERA" and o.data and any(s.material and any(fp in s.material.name for fp in fog_patterns) for s in o.material_slots):
            continue
        if is_obj_excluded_by_collections(o, active_colls, excluded_colls, unhide_set):
            continue
        if o.hide_render and o.name not in animated_hr_names and not any(c.name in unhide_set for c in o.users_collection):
            continue
        if crowd_prefix and o.name.startswith(crowd_prefix):
            continue
        if o.name in rain_excl and mf.get("has_rain", False):
            continue
        name_map[o.name] = clean_name(o.name)
        if o.type == "MESH" and o.data:
            for s in o.material_slots:
                if s.material:
                    mat_user_counts[s.material.name] = mat_user_counts.get(s.material.name, 0) + 1
        o.hide_select = False
        o.hide_viewport = False
        o.hide_set(False)
        o.select_set(True)
        prop_sel.append(o)

    if prop_sel:
        bpy.context.view_layer.objects.active = prop_sel[0]
    props_glb_path = os.path.join(out_dir, f"props_vfx_{cutscene_id}.glb")
    bpy.ops.export_scene.gltf(
        filepath=props_glb_path,
        export_format="GLB",
        use_selection=True,
        export_yup=True,
        export_apply=False,
        export_animations=True,
        export_animation_mode="SCENE",
        export_force_sampling=True,
        export_materials="EXPORT",
        export_image_format=props_img_fmt,
        export_lights=False,
        export_cameras=False,
    )

    vse_cues = extract_vse_cues(scene, frame_start, fps, sfx_map)
    mats_data = extract_materials_meta(tex_map, frame_start, frame_end, fps, mat_user_counts)
    material_swaps = derive_material_swaps(actor_meshes_by_actor, sampled["visibility"], rules)

    sky_obj = None
    sky_rules = [r for r in rules.get("exact_or_prefix_rules", []) if isinstance(r, dict) and r.get("kind") == "sky"]
    for sr in sky_rules:
        alt_eq = str(sr.get("alt_node_equals", ""))
        if alt_eq and bpy.data.objects.get(alt_eq) is not None:
            sky_obj = bpy.data.objects.get(alt_eq)
            break
    if sky_obj is None:
        sky_obj = bpy.data.objects.get("Sky")
    sky_flip_v = bool(sky_obj and (sky_obj.scale.y < 0.0 or sky_obj.scale.z < 0.0))

    final_cuts = sampled.get("camera_cuts") or cuts

    events = []
    event_prefixes = ("EVENT:", "SIGNAL:", "SUBTITLE:", "SHAKE:")
    for m in scene.timeline_markers:
        if m.frame < frame_start or m.frame > frame_end:
            continue
        m_name = m.name.strip()
        if not m_name:
            continue
        if m.camera is None or m_name.upper().startswith(event_prefixes):
            events.append(parse_timeline_marker(m_name, m.frame, frame_start, fps))
    events.sort(key=lambda e: (e["time"], e["name"]))

    timeline = {
        "cutscene_id": cutscene_id,
        "duration": round((frame_end - frame_start + 1) / fps, 4),
        "clip_duration": clip_dur,
        "fps": fps,
        "frame_start": frame_start,
        "frame_end": frame_end,
        "sky_texture": mf.get("sky_texture", ""),
        "sky_flip_v": sky_flip_v,
        "world_bg_color": mf.get("world_bg_color", [0.1, 0.4, 0.8]),
        "ambient_energy": mf.get("ambient_energy", 0.4),
        "has_rain": bool(mf.get("has_rain", False)),
        "anim_libs": anim_libs,
        "actors": actor_meta,
        "auto_actors": auto_actors,
        "actor_clip_tracks": actor_clip_tracks,
        "actor_root_tracks": sampled["actor_root_tracks"],
        "name_map": name_map,
        "prop_parents": prop_parents,
        "prop_cam_parents": prop_cam_parents,
        "prop_bone_parents": prop_bone_parents,
        "cameras": {"cuts": final_cuts, "cameras": sampled["cameras"]},
        "visibility": sampled["visibility"],
        "vis_parents": vis_parents,
        "material_swaps": material_swaps,
        "lights": sampled["lights"],
        "geonodes": geonodes,
        "crowd_static": crowd_static,
        "crowd_animated": sampled["crowd_animated"],
        "materials": mats_data,
        "audio_cues": vse_cues,
        "events": events,
        "fade_objects": list(fade_set),
        "missing_textures": _collect_missing_textures(),
    }
    validate_timeline_payload(timeline)
    tl_path = os.path.join(out_dir, f"timeline_{cutscene_id}.json")
    with open(tl_path, "w", encoding="utf-8") as f:
        json.dump(timeline, f, indent=2)

    anim_sizes = ", ".join(
        f"{k}={os.path.getsize(os.path.join(REPO_ROOT, v[6:].replace('/', os.sep))) // 1024}KB"
        for k, v in anim_libs.items()
    ) or "repo_only"
    print(
        f"EXPORTED {cutscene_id}: anim_libs=[{anim_sizes}] auto_actors={len(auto_actors)} "
        f"props_glb={os.path.getsize(props_glb_path)//1024}KB "
        f"cams={len(cam_objs)} cuts={len(final_cuts)} props={len(prop_sel)} "
        f"geonodes={len(geonodes)} crowd_anim={len(crowd_anim_objs)} sfx={len(vse_cues)} events={len(events)}"
    )


if __name__ == "__main__":
    argv = sys.argv
    idx = argv.index("--") if "--" in argv else -1
    if idx == -1 or idx + 1 >= len(argv):
        raise SystemExit("Usage: blender --background <blend> --python export_cutscene.py -- <CutsceneId|--inspect [CutsceneId]>")
    arg1 = argv[idx + 1]
    if arg1 == "--inspect":
        target = argv[idx + 2] if idx + 2 < len(argv) else ""
        inspect_blend(target)
    else:
        export_cutscene(arg1)
