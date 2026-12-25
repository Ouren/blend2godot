"""Generate a self-contained HTML inspection report for compiled blend2godot cutscenes."""

import base64
import html
import json
import os
import sys

_PIPELINE_DIR = os.path.dirname(os.path.abspath(__file__))
if _PIPELINE_DIR not in sys.path:
    sys.path.insert(0, _PIPELINE_DIR)


def _file_size(path: str) -> int:
    try:
        return os.path.getsize(path) if os.path.isfile(path) else 0
    except OSError:
        return 0


def _bar_color(ratio: float) -> str:
    if ratio > 1.0:
        return "#dc2626"
    if ratio > 0.8:
        return "#d97706"
    return "#059669"


def _png_data_uri(path: str) -> str:
    try:
        with open(path, "rb") as f:
            b64 = base64.b64encode(f.read()).decode("ascii")
        return f"data:image/png;base64,{b64}"
    except OSError:
        return ""


def _collect_cutscene_summary(cid: str, repo_root: str, staging_root: str, mf: dict) -> dict:
    tscn_path = os.path.join(repo_root, "Cutscenes", "Scenes", f"{cid}.tscn")
    data_dir = os.path.join(repo_root, "Cutscenes", "Data")
    anim_bytes = _file_size(os.path.join(data_dir, f"{cid}_anim.res"))
    cam_anim_bytes = _file_size(os.path.join(data_dir, f"{cid}_cam_anim.res"))

    tl_path = os.path.join(staging_root, cid, f"timeline_{cid}.json")
    tl = {}
    if os.path.isfile(tl_path):
        try:
            with open(tl_path, "r", encoding="utf-8") as f:
                tl = json.load(f)
        except Exception:
            tl = {}

    imported_lib_bytes = 0
    for lib_p in (tl.get("anim_libs") or {}).values():
        imp_p = os.path.join(repo_root, str(lib_p).replace("res://", "").replace("/", os.sep)) + ".import"
        if os.path.isfile(imp_p):
            try:
                txt = open(imp_p, "r", encoding="utf-8", errors="ignore").read()
                for line in txt.splitlines():
                    if line.strip().startswith('path="res://'):
                        rel = line.split('"', 2)[1].replace("res://", "").replace("/", os.sep)
                        imported_lib_bytes += _file_size(os.path.join(repo_root, rel))
                        break
            except OSError:
                pass

    tscn_bytes = _file_size(tscn_path)
    total_anim_bytes = anim_bytes + cam_anim_bytes + imported_lib_bytes
    events = tl.get("events") or []
    missing_textures = tl.get("missing_textures") or []
    auto_actors = tl.get("auto_actors") or []
    actors = tl.get("actors") or {}
    cams_dict = (tl.get("cameras") or {}).get("cameras") or {}
    cuts = (tl.get("cameras") or {}).get("cuts") or []

    # Optional QA wipe pair (first matched reference + Godot frame)
    wipe_pair = None
    ref_dir = os.path.join(staging_root, "ref_frames", cid)
    gd_dir = os.path.join(staging_root, "godot_frames", cid)
    if os.path.isdir(ref_dir) and os.path.isdir(gd_dir):
        ref_idx_p = os.path.join(ref_dir, "index.json")
        if os.path.isfile(ref_idx_p):
            try:
                rows = json.load(open(ref_idx_p, "r", encoding="utf-8"))
                for row in rows:
                    fn = row.get("file", "")
                    rp = os.path.join(ref_dir, fn)
                    gp = os.path.join(gd_dir, fn)
                    if os.path.isfile(rp) and os.path.isfile(gp):
                        r_uri = _png_data_uri(rp)
                        g_uri = _png_data_uri(gp)
                        if r_uri and g_uri:
                            wipe_pair = {
                                "file": fn,
                                "time": row.get("time", 0.0),
                                "ref_uri": r_uri,
                                "godot_uri": g_uri,
                            }
                            break
            except Exception:
                wipe_pair = None

    return {
        "cid": cid,
        "built": tscn_bytes > 0,
        "blend": str((mf or {}).get("blend", "")),
        "duration": float(tl.get("duration", 0.0)),
        "fps": float(tl.get("fps", (mf or {}).get("fps", 30.0))),
        "tscn_bytes": tscn_bytes,
        "anim_bytes": anim_bytes,
        "cam_anim_bytes": cam_anim_bytes,
        "imported_lib_bytes": imported_lib_bytes,
        "total_anim_bytes": total_anim_bytes,
        "cameras": len(cams_dict),
        "cuts": len(cuts),
        "actors": len(actors),
        "auto_actors": [str(a.get("name", "")) for a in auto_actors if isinstance(a, dict)],
        "events": events,
        "missing_textures": missing_textures,
        "wipe_pair": wipe_pair,
    }


def generate_html_report(
    cids: list,
    repo_root: str,
    staging_root: str,
    manifests: dict,
    out_path: str,
    max_tscn_bytes: int = 102400,
    max_anim_bytes: int = 1258291,
) -> str:
    """Write a self-contained HTML summary report covering budgets, actors, events, and QA wipe."""
    rows = [_collect_cutscene_summary(cid, repo_root, staging_root, (manifests or {}).get(cid, {})) for cid in cids]
    cards = []
    for idx, r in enumerate(rows):
        cid_esc = html.escape(r["cid"])
        tscn_kb = r["tscn_bytes"] / 1024.0
        anim_kb = r["total_anim_bytes"] / 1024.0
        tscn_ratio = r["tscn_bytes"] / max(max_tscn_bytes, 1)
        anim_ratio = r["total_anim_bytes"] / max(max_anim_bytes, 1)
        status_label = "Built" if r["built"] else "Not built"
        status_cls = "status-ok" if r["built"] else "status-missing"

        missing_html = ""
        if r["missing_textures"]:
            miss_rows = []
            for mt in r["missing_textures"][:24]:
                m_name = html.escape(str(mt.get("name", "")))
                m_fp = html.escape(str(mt.get("filepath", "")))
                miss_rows.append(f"<tr><td class='mono'>{m_name}</td><td class='mono'>{m_fp}</td></tr>")
            missing_html = (
                "<div class='block warn-block'>"
                f"<div class='block-title warn-title'>Missing external textures ({len(r['missing_textures'])})</div>"
                "<table><thead><tr><th>Image</th><th>Unresolved Path</th></tr></thead>"
                f"<tbody>{''.join(miss_rows)}</tbody></table></div>"
            )

        events_html = ""
        if r["events"]:
            timeline_bar = ""
            if r["duration"] > 0.0:
                ticks = []
                for ev in r["events"][:64]:
                    ev_t = max(0.0, min(r["duration"], float(ev.get("time", 0.0))))
                    pct = (ev_t / r["duration"]) * 100.0
                    ek = html.escape(str(ev.get("kind", "marker")))
                    en = html.escape(str(ev.get("name", "")))
                    t_cls = "tick-sub" if ek == "subtitle" else ("tick-shake" if ek == "shake" else "tick-ev")
                    ticks.append(f"<span class='tick {t_cls}' style='left:{pct:.2f}%' title='{ev_t:.2f}s {ek}: {en}'></span>")
                timeline_bar = f"<div class='tl-bar'>{''.join(ticks)}</div>"
            ev_items = []
            for ev in r["events"][:24]:
                ev_t = float(ev.get("time", 0.0))
                ev_kind = html.escape(str(ev.get("kind", "marker")))
                ev_name = html.escape(str(ev.get("name", "")))
                ev_payload = ev.get("payload") or {}
                detail = ""
                if ev_kind == "subtitle":
                    sp = html.escape(str(ev_payload.get("speaker", "")))
                    tx = html.escape(str(ev_payload.get("text", "")))
                    detail = f"{sp}: {tx}" if sp else tx
                elif ev_payload:
                    detail = html.escape(json.dumps(ev_payload, ensure_ascii=True))
                ev_items.append(
                    f"<tr><td class='mono'>{ev_t:.2f}s</td><td>{ev_kind}</td>"
                    f"<td class='mono'>{ev_name}</td><td>{detail}</td></tr>"
                )
            events_html = (
                "<div class='block'>"
                "<div class='block-title'>Events</div>"
                f"{timeline_bar}"
                "<table><thead><tr><th>Time</th><th>Kind</th><th>Name</th><th>Detail</th></tr></thead>"
                f"<tbody>{''.join(ev_items)}</tbody></table></div>"
            )

        auto_html = ""
        if r["auto_actors"]:
            names = ", ".join(html.escape(n) for n in r["auto_actors"])
            auto_html = f"<div class='meta-line'>Auto-actors: <span class='mono'>{names}</span></div>"

        wipe_html = ""
        if r["wipe_pair"]:
            wp = r["wipe_pair"]
            wipe_html = (
                "<div class='block'>"
                f"<div class='block-title'>Visual QA Wipe ({html.escape(wp['file'])}, t={float(wp['time']):.2f}s)</div>"
                f"<div class='wipe-wrap' id='wipe-{idx}'>"
                f"<img class='wipe-base' src='{wp['ref_uri']}' alt='Reference frame'>"
                f"<div class='wipe-top' style='width:50%'><img src='{wp['godot_uri']}' alt='Godot frame'></div>"
                f"<input class='wipe-range' type='range' min='0' max='100' value='50' aria-label='Compare reference and Godot' oninput=\"document.querySelector('#wipe-{idx} .wipe-top').style.width=this.value+'%'\">"
                "</div>"
                "</div>"
            )

        cards.append(f"""
        <section class="card">
          <div class="card-head">
            <div>
              <h2>{cid_esc}</h2>
              <div class="meta-line">{html.escape(r['blend'])} · {r['duration']:.2f}s @ {r['fps']:g} fps · {r['cameras']} cams / {r['cuts']} cuts · {r['actors']} actors · {len(r['auto_actors'])} auto-actors · {len(r['events'])} events</div>
              {auto_html}
            </div>
            <span class="status {status_cls}">{status_label}</span>
          </div>
          <div class="budgets">
            <div class="budget">
              <div class="budget-row"><span>Scene .tscn</span><span class="mono">{tscn_kb:.1f} / {max_tscn_bytes/1024:.0f} KB</span></div>
              <div class="track"><div class="fill" style="width:{min(100, tscn_ratio*100):.1f}%;background:{_bar_color(tscn_ratio)}"></div></div>
            </div>
            <div class="budget">
              <div class="budget-row"><span>Animations total</span><span class="mono">{anim_kb:.1f} / {max_anim_bytes/1024:.0f} KB</span></div>
              <div class="track"><div class="fill" style="width:{min(100, anim_ratio*100):.1f}%;background:{_bar_color(anim_ratio)}"></div></div>
            </div>
          </div>
          {missing_html}
          {events_html}
          {wipe_html}
        </section>
        """)

    doc = f"""<!doctype html>
<html lang="en">
<head>
  <meta charset="utf-8">
  <meta name="viewport" content="width=device-width, initial-scale=1">
  <title>blend2godot Cutscene Report</title>
  <style>
    * {{ box-sizing: border-box; }}
    body {{ margin: 0; font-family: -apple-system, BlinkMacSystemFont, "Segoe UI", Roboto, sans-serif; background: #f8fafc; color: #0f172a; line-height: 1.45; }}
    main {{ max-width: 980px; margin: 0 auto; padding: 32px 20px 48px; }}
    header {{ border-bottom: 1px solid #cbd5e1; padding-bottom: 16px; margin-bottom: 24px; display: flex; justify-content: space-between; align-items: baseline; }}
    h1 {{ margin: 0; font-size: 24px; font-weight: 600; }}
    .sub {{ font-size: 13px; color: #475569; }}
    .card {{ background: #ffffff; border: 1px solid #e2e8f0; border-radius: 8px; padding: 20px; margin-bottom: 18px; }}
    .card-head {{ display: flex; justify-content: space-between; align-items: flex-start; gap: 16px; margin-bottom: 16px; }}
    h2 {{ margin: 0 0 4px; font-size: 18px; font-weight: 600; }}
    .meta-line {{ font-size: 13px; color: #475569; }}
    .mono {{ font-family: ui-monospace, SFMono-Regular, Menlo, Consolas, monospace; font-size: 12px; }}
    .status {{ font-size: 12px; font-weight: 600; padding: 3px 8px; border-radius: 4px; border: 1px solid; }}
    .status-ok {{ color: #065f46; background: #ecfdf5; border-color: #a7f3d0; }}
    .status-missing {{ color: #475569; background: #f1f5f9; border-color: #cbd5e1; }}
    .budgets {{ display: grid; grid-template-columns: repeat(auto-fit, minmax(260px, 1fr)); gap: 14px; }}
    .budget-row {{ display: flex; justify-content: space-between; font-size: 13px; margin-bottom: 6px; color: #334155; }}
    .track {{ height: 8px; background: #e2e8f0; border-radius: 4px; overflow: hidden; }}
    .fill {{ height: 100%; border-radius: 4px; }}
    .block {{ margin-top: 16px; padding-top: 14px; border-top: 1px solid #e2e8f0; }}
    .block-title {{ font-size: 13px; font-weight: 600; margin-bottom: 8px; color: #1e293b; }}
    .warn-block {{ background: #fffbeb; border: 1px solid #fcd34d; border-radius: 6px; padding: 12px; }}
    .warn-title {{ color: #92400e; }}
    .tl-bar {{ position: relative; height: 10px; background: #e2e8f0; border-radius: 4px; margin-bottom: 10px; overflow: hidden; }}
    .tick {{ position: absolute; top: 0; bottom: 0; width: 3px; transform: translateX(-1px); }}
    .tick-sub {{ background: #0284c7; }}
    .tick-shake {{ background: #d97706; }}
    .tick-ev {{ background: #059669; }}
    table {{ width: 100%; border-collapse: collapse; font-size: 13px; }}
    th, td {{ text-align: left; padding: 6px 8px; border-bottom: 1px solid #f1f5f9; }}
    th {{ color: #475569; font-weight: 600; font-size: 12px; }}
    .wipe-wrap {{ position: relative; max-width: 720px; border: 1px solid #cbd5e1; border-radius: 6px; overflow: hidden; background: #0f172a; }}
    .wipe-base {{ display: block; width: 100%; height: auto; }}
    .wipe-top {{ position: absolute; inset: 0; overflow: hidden; border-right: 2px solid #ffffff; }}
    .wipe-top img {{ display: block; width: 720px; max-width: none; height: auto; }}
    .wipe-range {{ position: absolute; left: 0; right: 0; bottom: 8px; width: calc(100% - 24px); margin: 0 12px; }}
  </style>
</head>
<body>
  <main>
    <header>
      <h1>blend2godot Cutscene Report</h1>
      <span class="sub">{len(rows)} cutscene(s)</span>
    </header>
    {''.join(cards) if cards else '<section class="card"><div class="meta-line">No cutscenes configured.</div></section>'}
  </main>
</body>
</html>
"""
    out_abs = os.path.abspath(out_path)
    os.makedirs(os.path.dirname(out_abs), exist_ok=True)
    with open(out_abs, "w", encoding="utf-8") as f:
        f.write(doc)
    return out_abs
