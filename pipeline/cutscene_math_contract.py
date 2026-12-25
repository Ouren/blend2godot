"""Pure-Python 3D coordinate conversion, crowd-pose normalization, and timeline contract.

Zero Blender (bpy/mathutils) dependencies so all pipeline math and schema validation
can be tested directly in standard Python and reused across exporters.
"""

import hashlib
import math
import numpy as np

# +Z-up (Blender) -> +Y-up (Godot): (x, y, z)_B -> (x, z, -y)_G
C_B2G = np.array(
    [
        [1.0, 0.0, 0.0, 0.0],
        [0.0, 0.0, 1.0, 0.0],
        [0.0, -1.0, 0.0, 0.0],
        [0.0, 0.0, 0.0, 1.0],
    ],
    dtype=np.float64,
)
C_G2B = np.linalg.inv(C_B2G)

TIMELINE_REQUIRED_KEYS = (
    "cutscene_id",
    "duration",
    "fps",
    "frame_start",
    "frame_end",
    "anim_libs",
    "actors",
    "actor_clip_tracks",
    "actor_root_tracks",
    "cameras",
    "visibility",
    "lights",
    "geonodes",
    "crowd_static",
    "crowd_animated",
    "materials",
    "audio_cues",
)


def _as_mat4(m) -> np.ndarray:
    arr = np.asarray(m, dtype=np.float64)
    if arr.shape != (4, 4):
        raise ValueError(f"Expected 4x4 matrix, got shape {arr.shape}")
    return arr


def _as_vec3(v) -> np.ndarray:
    arr = np.asarray(v, dtype=np.float64).reshape(-1)
    if arr.size < 3:
        raise ValueError(f"Expected 3D vector, got size {arr.size}")
    return arr[:3]


def linear_to_srgb_ch(c: float) -> float:
    c = max(0.0, float(c))
    if c <= 0.0031308:
        return c * 12.92
    return min(1.0, 1.055 * (c ** (1.0 / 2.4)) - 0.055)


def linear_to_srgb(col) -> list:
    return [
        round(linear_to_srgb_ch(col[0]), 4),
        round(linear_to_srgb_ch(col[1]), 4),
        round(linear_to_srgb_ch(col[2]), 4),
        round(max(0.0, min(1.0, float(col[3]))) if len(col) > 3 else 1.0, 4),
    ]


def mat3_to_quat_xyzw(r3: np.ndarray) -> list:
    """Convert a 3x3 proper rotation matrix (det > 0) to unit [x, y, z, w]."""
    m = np.asarray(r3, dtype=np.float64)
    tr = m[0, 0] + m[1, 1] + m[2, 2]
    if tr > 0.0:
        s = math.sqrt(max(tr + 1.0, 1e-18)) * 2.0
        w = 0.25 * s
        x = (m[2, 1] - m[1, 2]) / s
        y = (m[0, 2] - m[2, 0]) / s
        z = (m[1, 0] - m[0, 1]) / s
    elif m[0, 0] > m[1, 1] and m[0, 0] > m[2, 2]:
        s = math.sqrt(max(1.0 + m[0, 0] - m[1, 1] - m[2, 2], 1e-18)) * 2.0
        w = (m[2, 1] - m[1, 2]) / s
        x = 0.25 * s
        y = (m[0, 1] + m[1, 0]) / s
        z = (m[0, 2] + m[2, 0]) / s
    elif m[1, 1] > m[2, 2]:
        s = math.sqrt(max(1.0 + m[1, 1] - m[0, 0] - m[2, 2], 1e-18)) * 2.0
        w = (m[0, 2] - m[2, 0]) / s
        x = (m[0, 1] + m[1, 0]) / s
        y = 0.25 * s
        z = (m[1, 2] + m[2, 1]) / s
    else:
        s = math.sqrt(max(1.0 + m[2, 2] - m[0, 0] - m[1, 1], 1e-18)) * 2.0
        w = (m[1, 0] - m[0, 1]) / s
        x = (m[0, 2] + m[2, 0]) / s
        y = (m[1, 2] + m[2, 1]) / s
        z = 0.25 * s
    q = np.array([x, y, z, w], dtype=np.float64)
    n = float(np.linalg.norm(q))
    if n < 1e-15:
        return [0.0, 0.0, 0.0, 1.0]
    q /= n
    return [float(q[0]), float(q[1]), float(q[2]), float(q[3])]


def quat_xyzw_to_mat3(q_xyzw) -> np.ndarray:
    x, y, z, w = [float(v) for v in q_xyzw]
    n = math.sqrt(x * x + y * y + z * z + w * w)
    if n > 1e-15:
        x /= n
        y /= n
        z /= n
        w /= n
    return np.array(
        [
            [1.0 - 2.0 * (y * y + z * z), 2.0 * (x * y - z * w), 2.0 * (x * z + y * w)],
            [2.0 * (x * y + z * w), 1.0 - 2.0 * (x * x + z * z), 2.0 * (y * z - x * w)],
            [2.0 * (x * z - y * w), 2.0 * (y * z + x * w), 1.0 - 2.0 * (x * x + y * y)],
        ],
        dtype=np.float64,
    )


def decompose_trs(m4) -> tuple:
    """Decompose 4x4 affine matrix matching Blender Matrix.decompose() conventions.

    Returns (pos3_list, rot_xyzw_list, scale3_list). When det < 0, all three
    scale components are negated (matching Blender's Matrix.decompose()).
    """
    m = _as_mat4(m4)
    pos = [float(m[0, 3]), float(m[1, 3]), float(m[2, 3])]
    sub = m[:3, :3].copy()
    sx = float(np.linalg.norm(sub[:, 0]))
    sy = float(np.linalg.norm(sub[:, 1]))
    sz = float(np.linalg.norm(sub[:, 2]))

    r = np.eye(3, dtype=np.float64)
    if sx > 1e-12:
        r[:, 0] = sub[:, 0] / sx
    if sy > 1e-12:
        # Gram-Schmidt orthogonalize in case of slight numerical shear
        c1 = sub[:, 1]
        if sx > 1e-12:
            c1 = c1 - np.dot(c1, r[:, 0]) * r[:, 0]
        n1 = float(np.linalg.norm(c1))
        if n1 > 1e-12:
            r[:, 1] = c1 / n1
    if sz > 1e-12:
        c2 = sub[:, 2]
        if sx > 1e-12:
            c2 = c2 - np.dot(c2, r[:, 0]) * r[:, 0]
        if sy > 1e-12:
            c2 = c2 - np.dot(c2, r[:, 1]) * r[:, 1]
        n2 = float(np.linalg.norm(c2))
        if n2 > 1e-12:
            r[:, 2] = c2 / n2

    if np.linalg.det(r) < 0.0:
        r = -r
        sx, sy, sz = -sx, -sy, -sz

    rot = mat3_to_quat_xyzw(r)
    return pos, rot, [sx, sy, sz]


def compose_trs(pos3, rot_xyzw, scale3=(1.0, 1.0, 1.0)) -> np.ndarray:
    m = np.eye(4, dtype=np.float64)
    r3 = quat_xyzw_to_mat3(rot_xyzw)
    s = _as_vec3(scale3)
    m[:3, :3] = r3 * s[np.newaxis, :]
    p = _as_vec3(pos3)
    m[:3, 3] = p
    return m


def align_quat_continuity(q_xyzw: list, prev_q_xyzw: list | None) -> list:
    if prev_q_xyzw is None:
        return list(q_xyzw)
    dot = (
        float(q_xyzw[0]) * float(prev_q_xyzw[0])
        + float(q_xyzw[1]) * float(prev_q_xyzw[1])
        + float(q_xyzw[2]) * float(prev_q_xyzw[2])
        + float(q_xyzw[3]) * float(prev_q_xyzw[3])
    )
    if dot < 0.0:
        return [-float(v) for v in q_xyzw]
    return list(q_xyzw)


def mat_to_godot_cam(m_world) -> tuple:
    pos, rot, _ = decompose_trs(m_world)
    m_no_scale = compose_trs(pos, rot, (1.0, 1.0, 1.0))
    mg = C_B2G @ m_no_scale
    g_pos, g_rot, _ = decompose_trs(mg)
    return g_pos, g_rot


def mat_to_godot_obj(m_world) -> tuple:
    m = _as_mat4(m_world)
    if float(np.linalg.det(m[:3, :3])) < 0.0:
        pos, rot, scl = decompose_trs(m)
        m_pos_rot = compose_trs(pos, rot, (1.0, 1.0, 1.0))
        mg = C_B2G @ m_pos_rot @ C_G2B
        g_pos, g_rot, _ = decompose_trs(mg)
        return g_pos, g_rot, [scl[0], scl[2], scl[1]]
    mg = C_B2G @ m @ C_G2B
    return decompose_trs(mg)


def mat_to_godot_3x4(m_world) -> list:
    mg = C_B2G @ _as_mat4(m_world) @ C_G2B
    return [float(mg[r, c]) for r in range(3) for c in range(4)]


def mat_to_godot_3x4_yup_src(m_world) -> list:
    mg = C_B2G @ _as_mat4(m_world)
    return [float(mg[r, c]) for r in range(3) for c in range(4)]


def mat_to_godot_bone_child(m_rel) -> tuple:
    m = _as_mat4(m_rel)
    if float(np.linalg.det(m[:3, :3])) < 0.0:
        pos, rot, scl = decompose_trs(m)
        m_pos_rot = compose_trs(pos, rot, (1.0, 1.0, 1.0))
        mg = m_pos_rot @ C_G2B
        gp, gr, _ = decompose_trs(mg)
        return gp, gr, [scl[0], scl[2], scl[1]]
    mg = m @ C_G2B
    return decompose_trs(mg)


def compute_vfov_deg(
    lens: float,
    sensor_width: float,
    sensor_height: float,
    sensor_fit: str,
    aspect: float = 16.0 / 9.0,
) -> float:
    lens = max(float(lens), 1.0)
    sw = float(sensor_width)
    sh = float(sensor_height)
    if sensor_fit == "VERTICAL" or (sensor_fit == "AUTO" and aspect < 1.0):
        eff_h = sh
    else:
        eff_h = sw / aspect
    return math.degrees(2.0 * math.atan(eff_h / (2.0 * lens)))


def bbox_dims_and_pivot(corners_xyz) -> tuple:
    """Compute (dx, dy, dz, pivot_xyz, is_yup) from 8 object bounding-box corners."""
    pts = np.asarray(corners_xyz, dtype=np.float64)
    if pts.size == 0:
        return 0.0, 0.0, 0.0, [0.0, 0.0, 0.0], False
    mins = pts.min(axis=0)
    maxs = pts.max(axis=0)
    dims = maxs - mins
    dx, dy, dz = float(dims[0]), float(dims[1]), float(dims[2])
    ctr = pts.mean(axis=0)
    is_yup = dy > dz
    pivot = [float(ctr[0]), float(mins[1]), float(ctr[2])] if is_yup else [float(ctr[0]), float(ctr[1]), float(mins[2])]
    return dx, dy, dz, pivot, is_yup


def compute_crowd_pose_signature_and_norm(verts_xyz, corners_xyz=None) -> tuple:
    """Hash and normalize a posed crowd mesh (meter-scale or cm-scale).

    Returns (pose_key, pivot_xyz, norm_scale, is_cm, normalized_verts_xyz).
    """
    pts = np.asarray(verts_xyz, dtype=np.float64)
    if corners_xyz is not None and len(corners_xyz) > 0:
        dx, dy, dz, pivot, _ = bbox_dims_and_pivot(corners_xyz)
    elif pts.size > 0:
        mins = pts.min(axis=0)
        maxs = pts.max(axis=0)
        dx, dy, dz = float(maxs[0] - mins[0]), float(maxs[1] - mins[1]), float(maxs[2] - mins[2])
        ctr = 0.5 * (mins + maxs)
        is_yup = dy > dz
        pivot = [float(ctr[0]), float(mins[1]), float(ctr[2])] if is_yup else [float(ctr[0]), float(ctr[1]), float(mins[2])]
    else:
        dx = dy = dz = 0.0
        pivot = [0.0, 0.0, 0.0]

    max_dim = max(dx, dy, dz)
    is_cm = max_dim > 20.0
    norm_scale = (1.0 / max_dim) if (is_cm and max_dim > 1e-6) else 1.0
    p_arr = np.asarray(pivot, dtype=np.float64)

    if is_cm:
        norm_pts = (pts - p_arr) * norm_scale
        sig_bytes = b"".join(
            f"{norm_pts[i, 0]:.2f},{norm_pts[i, 1]:.2f},{norm_pts[i, 2]:.2f};".encode()
            for i in range(0, len(norm_pts), 8)
        )
    else:
        pivot = [0.0, 0.0, 0.0]
        norm_pts = pts.copy()
        sig_bytes = b"".join(
            f"{pts[i, 0]:.3f},{pts[i, 1]:.3f},{pts[i, 2]:.3f};".encode()
            for i in range(0, len(pts), 4)
        )
    sig = hashlib.md5(sig_bytes).hexdigest()[:8]
    return f"pose_{sig}", pivot, float(norm_scale), is_cm, norm_pts


def compute_crowd_world_matrix(
    m_world,
    pivot_xyz,
    norm_scale: float,
    is_mirrored: bool,
) -> np.ndarray:
    """Compute effective 4x4 Blender-space world matrix compensating pose pivot/scale/mirror."""
    mw = _as_mat4(m_world)
    inv_norm = 1.0 / max(float(norm_scale), 1e-9)
    px, py, pz = [float(v) for v in pivot_xyz]
    t_piv = np.array(
        [
            [1.0, 0.0, 0.0, px],
            [0.0, 1.0, 0.0, py],
            [0.0, 0.0, 1.0, pz],
            [0.0, 0.0, 0.0, 1.0],
        ],
        dtype=np.float64,
    )
    s_inv = np.diag([inv_norm, inv_norm, inv_norm, 1.0])
    mw_eff = mw @ t_piv @ s_inv
    if is_mirrored:
        mw_eff = mw_eff @ np.diag([-1.0, -1.0, -1.0, 1.0])
    return mw_eff


def normalize_posed_lod_vertices(verts_xyz, target_height_m: float = 1.57, yaw_deg: float = 0.0) -> tuple:
    """Normalize artist-posed crowd mesh vertices to Z-up, centered X/Y, feet at z=0, fixed height."""
    pts = np.asarray(verts_xyz, dtype=np.float64).copy()
    if pts.size == 0:
        raise ValueError("Empty vertex buffer")
    mins = pts.min(axis=0)
    maxs = pts.max(axis=0)
    dy = float(maxs[1] - mins[1])
    dz = float(maxs[2] - mins[2])
    is_yup_fbx = dy > dz

    if is_yup_fbx:
        # +90 deg around X: (x, y, z) -> (x, -z, y)
        y_old = pts[:, 1].copy()
        z_old = pts[:, 2].copy()
        pts[:, 1] = -z_old
        pts[:, 2] = y_old

    if abs(float(yaw_deg)) > 0.01:
        rad = math.radians(float(yaw_deg))
        c, s = math.cos(rad), math.sin(rad)
        x_old = pts[:, 0].copy()
        y_old = pts[:, 1].copy()
        pts[:, 0] = c * x_old - s * y_old
        pts[:, 1] = s * x_old + c * y_old

    mins = pts.min(axis=0)
    maxs = pts.max(axis=0)
    cx = 0.5 * float(mins[0] + maxs[0])
    cy = 0.5 * float(mins[1] + maxs[1])
    span_z = max(float(maxs[2] - mins[2]), 0.001)
    scale = float(target_height_m) / span_z
    offset = np.array([cx, cy, float(mins[2])], dtype=np.float64)
    pts = (pts - offset) * scale
    axis_tag = "Y-up->Z-up" if is_yup_fbx else "Z-up"
    return pts, axis_tag


def dedup_transform_samples(raw_samples: list, eps: float = 1e-4) -> list:
    """Drop redundant interior (t, pos, rot, scale) keys matching both neighbors within eps."""
    if len(raw_samples) <= 2:
        return list(raw_samples)

    def _max_diff(a, b) -> float:
        return max(abs(float(x) - float(y)) for x, y in zip(a, b))

    dedup = []
    n = len(raw_samples)
    for idx, s in enumerate(raw_samples):
        if idx == 0 or idx == n - 1:
            dedup.append(s)
            continue
        sp, sn = raw_samples[idx - 1], raw_samples[idx + 1]
        same_prev = (
            _max_diff(s[1], sp[1]) <= eps
            and _max_diff(s[2], sp[2]) <= eps
            and _max_diff(s[3], sp[3]) <= eps
        )
        same_next = (
            _max_diff(s[1], sn[1]) <= eps
            and _max_diff(s[2], sn[2]) <= eps
            and _max_diff(s[3], sn[3]) <= eps
        )
        if not (same_prev and same_next):
            dedup.append(s)
    return dedup


def dedup_scalar_track(samples: list, eps: float = 1e-4) -> list:
    """Simplify [t, v] samples via iterative Ramer-Douglas-Peucker with global error <= eps."""
    n = len(samples)
    if n <= 2:
        return list(samples)
    keep = [False] * n
    keep[0] = True
    keep[n - 1] = True
    stack = [(0, n - 1)]
    while stack:
        lo, hi = stack.pop()
        if hi - lo <= 1:
            continue
        t0, v0 = float(samples[lo][0]), float(samples[lo][1])
        t1, v1 = float(samples[hi][0]), float(samples[hi][1])
        dt = t1 - t0
        max_err = -1.0
        max_idx = -1
        for i in range(lo + 1, hi):
            ti, vi = float(samples[i][0]), float(samples[i][1])
            if abs(dt) > 1e-9:
                interp = v0 + (v1 - v0) * ((ti - t0) / dt)
            else:
                interp = v0
            err = abs(vi - interp)
            if err > max_err:
                max_err = err
                max_idx = i
        if max_err > eps and max_idx > lo:
            keep[max_idx] = True
            stack.append((lo, max_idx))
            stack.append((max_idx, hi))
    return [samples[i] for i in range(n) if keep[i]]


def parse_timeline_marker(name: str, frame: int, frame_start: int, fps: float) -> dict:
    """Parse a Blender timeline marker into a normalized Cutscene Event dict."""
    raw = str(name or "").strip()
    t = round(max(0.0, (float(frame) - float(frame_start)) / max(float(fps), 1.0)), 4)
    if not raw:
        return {"time": t, "name": "", "kind": "marker", "payload": {}}

    upper = raw.upper()
    if upper.startswith("SUBTITLE:"):
        body = raw[len("SUBTITLE:"):].strip()
        parts = [p.strip() for p in body.split("|")]
        speaker = ""
        text = ""
        dur = 2.5
        if len(parts) >= 3:
            speaker = parts[0]
            text = parts[1]
            try:
                dur = max(0.1, float(parts[2].rstrip("sS").strip()))
            except ValueError:
                dur = 2.5
        elif len(parts) == 2:
            try:
                dur = max(0.1, float(parts[1].rstrip("sS").strip()))
                text = parts[0]
            except ValueError:
                speaker = parts[0]
                text = parts[1]
        elif len(parts) == 1:
            text = parts[0]
        return {
            "time": t,
            "name": "subtitle",
            "kind": "subtitle",
            "payload": {"speaker": speaker, "text": text, "duration": round(dur, 4)},
        }

    if upper.startswith("SHAKE:"):
        body = raw[len("SHAKE:"):].strip()
        parts = [p.strip() for p in body.split("|") if p.strip()]
        intensity = 1.0
        dur = 0.45
        if len(parts) >= 1:
            try:
                intensity = min(5.0, max(0.0, float(parts[0])))
            except ValueError:
                intensity = 1.0
        if len(parts) >= 2:
            try:
                dur = min(10.0, max(0.05, float(parts[1].rstrip("sS").strip())))
            except ValueError:
                dur = 0.45
        return {
            "time": t,
            "name": "shake",
            "kind": "shake",
            "payload": {"intensity": round(intensity, 4), "duration": round(dur, 4)},
        }

    for pfx in ("EVENT:", "SIGNAL:"):
        if upper.startswith(pfx):
            body = raw[len(pfx):].strip()
            parts = [p.strip() for p in body.split("|") if p.strip()]
            ev_name = parts[0] if parts else "event"
            payload = {}
            for tok in parts[1:]:
                if "=" in tok:
                    k, v = tok.split("=", 1)
                    k = k.strip()
                    v = v.strip()
                    try:
                        payload[k] = float(v) if "." in v or "e" in v.lower() else int(v)
                    except ValueError:
                        if v.lower() in ("true", "false"):
                            payload[k] = (v.lower() == "true")
                        else:
                            payload[k] = v
                else:
                    payload["arg"] = tok
            return {"time": t, "name": ev_name, "kind": "signal", "payload": payload}

    return {"time": t, "name": raw, "kind": "marker", "payload": {}}


def _check_finite_nested(val, path: str) -> None:
    if isinstance(val, bool):
        return
    if isinstance(val, (int, float)):
        if not math.isfinite(float(val)):
            raise ValueError(f"Non-finite number at {path}: {val!r}")
    elif isinstance(val, list):
        for i, item in enumerate(val):
            _check_finite_nested(item, f"{path}[{i}]")
    elif isinstance(val, dict):
        for k, v in val.items():
            _check_finite_nested(v, f"{path}.{k}")


def validate_timeline_payload(payload: dict) -> None:
    """Validate exported timeline_<cid>.json schema before writing to staging."""
    if not isinstance(payload, dict):
        raise ValueError("Timeline payload must be a dict")
    missing = [k for k in TIMELINE_REQUIRED_KEYS if k not in payload]
    if missing:
        raise ValueError(f"Timeline missing required keys: {missing}")
    if float(payload["fps"]) <= 0.0 or float(payload["duration"]) <= 0.0:
        raise ValueError(f"Invalid timeline timing: fps={payload['fps']}, duration={payload['duration']}")
    cams = payload.get("cameras", {})
    if not isinstance(cams, dict) or not cams.get("cameras"):
        raise ValueError("Timeline must contain at least one sampled camera under cameras.cameras")
    if not cams.get("cuts"):
        raise ValueError("Timeline must contain at least one camera cut under cameras.cuts")
    _check_finite_nested(payload.get("cameras"), "cameras")
    _check_finite_nested(payload.get("actor_root_tracks"), "actor_root_tracks")
    _check_finite_nested(payload.get("crowd_animated"), "crowd_animated")
