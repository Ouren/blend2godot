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
