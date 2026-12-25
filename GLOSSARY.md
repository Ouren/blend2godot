# blend2godot

Pipeline and runtime toolkit that converts Blender cutscene files into validated, Web-budgeted Godot 4 cutscene scenes.

## Language

**Cutscene Scene Compiler**:
The Godot-side module that compiles a single **Cutscene Timeline** with its exported props and project rules into a validated, Web-budgeted **Cutscene Scene**.
_Avoid_: scene builder, build script

**Cutscene Timeline**:
The structured payload emitted by Blender export describing cameras, cuts, actors, props, lights, visibility, fades, crowds, GeoNodes, audio cues, and material metadata for one cutscene.
_Avoid_: timeline JSON, manifest

**Cutscene Scene**:
The compiled Godot `.tscn` and its companion external `.res` resources ready for runtime playback.
_Avoid_: output tscn, packed scene

**Cutscene Event**:
A timed cue authored as a Blender timeline marker and compiled into a **Cutscene Scene** to emit gameplay signals, camera shake, or subtitles during playback.
_Avoid_: cue dict, marker tag

**Auto-Actor**:
A rigged Blender armature exported and compiled automatically as a self-contained PBR actor without a pre-authored rig catalog entry.
_Avoid_: fallback rig, unmapped actor

**Godot Editor Plugin**:
The optional bottom-panel dock under `addons/blend2godot/` that lists cutscenes, runs the CLI asynchronously, and live-reloads open scenes.
_Avoid_: editor hack, importer script

**Blender Bridge Add-on**:
The Blender 4.3–5.1+ sidebar extension under `blender_addon/` for authoring `SUBTITLE:`, `SHAKE:`, and `EVENT:` timeline markers, checking scene preflight health, and exporting to Godot.
_Avoid_: exporter plugin, blender helper
