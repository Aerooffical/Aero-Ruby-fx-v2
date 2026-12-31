# Aero Ruby v2.0 (ACC + Viral VFX Pack) — EffectCraft WebAssembly Plug-in Suite

## Workspace & Build Target
Create a Cargo workspace at `C:\Users\jhenn\Aero-Ruby-v2` targeting `wasm32-unknown-unknown` (`crate-type = ["cdylib"]`) with zero external dependencies (`std` only) and `[profile.release] opt-level = 3`, `lto = true`, `codegen-units = 1`, `panic = "abort"`.

## Exact EffectCraft Wasm ABI Contract (CRITICAL — Match Exactly)
Every plug-in crate in `crates/` MUST export these exact `#[no_mangle] pub extern "C"` functions and `#[repr(C)]` structs:

```rust
#[repr(C)]
pub struct ParamDef {
    pub name_ptr: *const u8,
    pub name_len: usize,
    pub min: f32,
    pub max: f32,
    pub default: f32,
}

#[repr(C)]
pub struct PluginInfo {
    pub name_ptr: *const u8,
    pub name_len: usize,
    pub category_ptr: *const u8,
    pub category_len: usize,
    pub params_ptr: *const ParamDef,
    pub params_len: usize,
}
```
- `#[no_mangle] pub extern "C" fn get_plugin_info() -> *const PluginInfo`
- `#[no_mangle] pub extern "C" fn alloc(len: usize) -> *mut u8` (allocates `len` bytes with alignment 16, returns non-null pointer)
- `#[no_mangle] pub extern "C" fn dealloc(ptr: *mut u8, len: usize)`
- `#[no_mangle] pub extern "C" fn render_frame(in_ptr: *const u8, out_ptr: *mut u8, width: u32, height: u32, time_sec: f32, params_ptr: *const f32, params_len: usize)`
- Pixel layout: `RGBA8` (`width * height * 4` bytes, row-major, straight alpha, clamp channels `0..=255`).
- All static `PluginInfo` and `ParamDef` arrays must live in `'static` memory (`Sync` wrapper) so `get_plugin_info()` never returns a dangling pointer.

## Shared DSP Crate (`crates/ruby-dsp`)
Build a fast, safe internal helper library `ruby-dsp` used by all 10 plug-ins:
- Bilinear & bicubic clamped/mirrored/wrapped subpixel sampling (`SampleMode::Clamp`, `Mirror`, `Wrap`) so zoom/shake/warp plug-ins never show black borders.
- Separable multi-pass box/Gaussian blur (`blur_rgba`) with scratch buffers.
- Rec.709 luminance (`0.2126 R + 0.7152 G + 0.0722 B`), RGB ? HSL/HSV conversion, ACES filmic tone curve, and deterministic per-pixel/per-frame hash noise.

## 10 Plug-in Crates to Generate (`crates/<name>`)

### Part A — ACC Color & Film Suite (Category: `"ACC Color"`)
1. `acc_cc_grade` (**"ACC CC Grade"**): Viral TikTok Color Correction node.
   - Params: `Exposure` (`-2.0..=2.0`, `0.0`), `Contrast` (`0.5..=2.0`, `1.15`), `Saturation` (`0.0..=2.0`, `1.10`), `Warmth` (`-1.0..=1.0`, `0.05`), `Shadow_Crush` (`0.0..=1.0`, `0.12`), `Highlight_Rolloff` (`0.0..=1.0`, `0.25`), `Split_Tint` (`0.0..=1.0`, `0.15`).
2. `acc_halation` (**"ACC Film Halation"**): Red-orange analog film halation glow around high-contrast bright edges.
   - Params: `Threshold` (`0.3..=1.0`, `0.72`), `Radius` (`1.0..=40.0`, `14.0`), `Intensity` (`0.0..=2.5`, `0.85`), `Red_Orange_Shift` (`0.0..=1.0`, `0.75`).
3. `acc_film_glow` (**"ACC Fast Film Glow"**): Soft highlight bloom with warm/cool color tinting.
   - Params: `Threshold` (`0.2..=1.0`, `0.65`), `Radius` (`2.0..=50.0`, `18.0`), `Intensity` (`0.0..=2.0`, `0.70`), `Warmth` (`-1.0..=1.0`, `0.20`).
4. `acc_lens_glint` (**"ACC Lens Glint"**): Directional 4-point / 6-point star specular streaks on bright highlights (eyes, chrome, neon).
   - Params: `Threshold` (`0.5..=1.0`, `0.82`), `Length` (`4.0..=80.0`, `28.0`), `Intensity` (`0.0..=2.0`, `0.90`), `Angle_Deg` (`0.0..=180.0`, `25.0`), `Chroma_Split` (`0.0..=1.0`, `0.35`).
5. `acc_edge_grunge` (**"ACC Edge Grunge & Grain"**): Cinematic vignette, lens dust/scratches, and 35mm film grain.
   - Params: `Vignette` (`0.0..=1.0`, `0.35`), `Vignette_Softness` (`0.1..=1.0`, `0.55`), `Film_Grain` (`0.0..=1.0`, `0.18`), `Edge_Blur` (`0.0..=1.0`, `0.20`).

### Part B — Viral Motion, Glow & Transition Suite (Category: `"Aero Ruby VFX"`)
6. `aero_deep_glow` (**"Aero Deep Glow"**): Multi-octave HDR inverse-square falloff glow with ACES tone-mapped core and chromatic fringe.
   - Params: `Threshold` (`0.1..=1.0`, `0.60`), `Radius` (`2.0..=60.0`, `22.0`), `Exposure` (`0.0..=3.0`, `1.10`), `Chroma_Shift` (`0.0..=1.0`, `0.25`), `Core_Preserve` (`0.0..=1.0`, `0.80`).
7. `aero_blur_mocurves` (**"Aero BlurMoCurves"**): Smooth Z-zoom, rotation, and X/Y pan warp with multi-sample radial/rotational motion blur and mirrored tiling (Sapphire `S_BlurMoCurves` style).
   - Params: `Z_Zoom` (`0.25..=4.0`, `1.0`), `Rotate_Deg` (`-180.0..=180.0`, `0.0`), `Shift_X` (`-1.0..=1.0`, `0.0`), `Shift_Y` (`-1.0..=1.0`, `0.0`), `Motion_Blur` (`0.0..=1.0`, `0.45`), `Wrap_Mode` (`0.0..=2.0`, `1.0`).
8. `aero_shake` (**"Aero Beat Shake"**): Procedural X/Y/Z/Tilt camera shake with directional motion blur and mirror edge tiling (`S_Shake` style).
   - Params: `Amplitude` (`0.0..=1.0`, `0.25`), `Frequency` (`0.5..=25.0`, `8.0`), `Z_Punch` (`0.0..=0.5`, `0.08`), `Tilt_Deg` (`0.0..=25.0`, `4.0`), `Motion_Blur` (`0.0..=1.0`, `0.50`).
9. `aero_vector_blur` (**"Aero Directional Motion Blur"**): High-sample directional & velocity streak motion blur (`RSMB` / directional blur style).
   - Params: `Angle_Deg` (`0.0..=360.0`, `0.0`), `Length` (`0.0..=80.0`, `18.0`), `Samples` (`4.0..=32.0`, `16.0`), `Edge_Protect` (`0.0..=1.0`, `0.30`).
10. `aero_chroma_warp` (**"Aero Chroma Warp"**): Radial RGB prism separation + barrel/pincushion lens warp for bass-drop impacts.
   - Params: `RGB_Split` (`0.0..=1.0`, `0.25`), `Lens_Warp` (`-1.0..=1.0`, `0.15`), `Edge_Blur` (`0.0..=1.0`, `0.30`), `Zoom_Compensate` (`0.5..=1.5`, `1.05`).

## Deliverable Requirement
Output a single PowerShell script (`write-aero-ruby-v2.ps1`) that writes `Cargo.toml`, `crates/ruby-dsp`, all 10 plug-in crates (`Cargo.toml` + `src/lib.rs`), and a `build-all.ps1` helper that runs `cargo build --target wasm32-unknown-unknown --release` and copies all 10 `.wasm` binaries into `dist/Aero-Ruby-v2/`.