# Shaders, VFX & Lighting Parity (`GL Compatibility` / WebGL2)

## 1. Environment & Tone Mapping Alignment

- Set `WorldEnvironment` to `TONE_MAPPER_LINEAR` with `glow_enabled = false` to match Blender's `Standard` / `None` view transform.
- Note Blender directional sun irradiance vs Godot `gl_compatibility` PI-normalized diffuse (`energy_godot = (0.8 / pi) * energy_blender` in `export_cutscene.py`).

## 2. `cutscene_toon.gdshader` Linear vs sRGB Conversion

- Under `RENDERER_COMPATIBILITY`, `albedo_tex : source_color` delivers **sRGB** RGB values into `fragment()`, while `shadow_color` and `rim_color` extracted from Blender node inputs are **linear RGB** without `: source_color`.
- Convert `col` to linear (`pow(max(col, 0.0), 2.2)`), mix with `shadow_color.rgb` by `shadow_mix`, convert target shadow back to sRGB (`pow(..., 1.0 / 2.2)`), and raise the `v_shadow_mult` clamp ceiling (`>= 8.0`) so shadow colors lighter than albedo are never crushed black. Decode `rim_color.rgb` with `pow(..., 1.0 / 2.2)`.
- Support `unshaded_iris_mode` and `hyper_iris_mode` for anime sclera/pupil UV boxes, and keep `variant_atlas` indexing via `INSTANCE_CUSTOM.w` (`vertex()`).

## 3. Blender VFX & Procedural Textures (`cutscene_vfx_uber.gdshader`)

- **Compressed noise maps**: verify input noise histograms (e.g., Perlin textures compressed to `[0.36..0.68]` stay below dissolve thresholds and wash out `mix(color_a, color_b, n)`). Enable `noise_contrast = 1.0` to stretch `[0.36..0.68] -> [0..1]` and calibrate `dissolve_cutoff` tracks proportionally.
- **Direct `.blend` `Principled BSDF` emission**: extract `Emission Strength`, linear `Emission Color`, and non-toon `ColorRamp` stops in `export_cutscene.py`; mix linear ramp stops before multiplying by `Emission Strength` and gamma-encoding to sRGB (`use_blend_emission: true`).
- **Two-`Output Material` `.blend` graphs & `opacity_scale`**: when Fresnel multiplication stacks on animated `Mix Shader` fac tracks (`Sphere_Impact`), apply rule-level `opacity_scale` to match Blender's perceived rim brightness without saturating the alpha channel to white.
- **Premultiplied additive blending**: `cutscene_vfx_uber.gdshader` uses `blend_premul_alpha`: set `ALBEDO = col * emission_boost * alpha` and `ALPHA = alpha * (1.0 - additive_mix)` so additive beams/auras (`additive_mix = 1.0`) work identically on WebGL2 and OpenGL3.
- **Texture replacement**: check `audit_packed_textures.py` for unpacked (`packed=False, size=(0,0)`) `.blend` textures (alternate character forms, prop textures). Never synthesize dark box outlines around eyes; place artist PNGs 1:1 into `Cutscenes/Textures/`.
