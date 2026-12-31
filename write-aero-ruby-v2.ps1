# write-aero-ruby-v2.ps1
# Writes the Aero Ruby v2.0 workspace (ruby-dsp + 10 EffectCraft Wasm plug-ins).
#
#   powershell -ExecutionPolicy Bypass -File .\write-aero-ruby-v2.ps1
#
# Existing files with the same names are overwritten.
param(
    [string]$Root = 'C:\Users\jhenn\Aero-Ruby-v2'
)

$ErrorActionPreference = 'Stop'
$Root = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($Root)
$utf8 = New-Object System.Text.UTF8Encoding($false)

function Write-Source([string]$RelativePath, [string]$Content) {
    $path = Join-Path $Root $RelativePath
    New-Item -ItemType Directory -Force -Path (Split-Path -Parent $path) | Out-Null
    [System.IO.File]::WriteAllText($path, $Content.Replace("`r`n", "`n") + "`n", $utf8)
}

$plugins = @(
    'acc_cc_grade',
    'acc_halation',
    'acc_film_glow',
    'acc_lens_glint',
    'acc_edge_grunge',
    'aero_deep_glow',
    'aero_blur_mocurves',
    'aero_shake',
    'aero_vector_blur',
    'aero_chroma_warp'
)

# ---------------------------------------------------------------- workspace

Write-Source 'Cargo.toml' @'
[workspace]
members = [
    "crates/ruby-dsp",
    "crates/acc_cc_grade",
    "crates/acc_halation",
    "crates/acc_film_glow",
    "crates/acc_lens_glint",
    "crates/acc_edge_grunge",
    "crates/aero_deep_glow",
    "crates/aero_blur_mocurves",
    "crates/aero_shake",
    "crates/aero_vector_blur",
    "crates/aero_chroma_warp",
]
resolver = "2"

[profile.release]
opt-level = 3
lto = true
codegen-units = 1
panic = "abort"
'@

foreach ($name in $plugins) {
    Write-Source "crates\$name\Cargo.toml" (@'
[package]
name = "__NAME__"
version = "2.0.0"
edition = "2021"
publish = false

[lib]
crate-type = ["cdylib"]

[dependencies]
ruby-dsp = { path = "../ruby-dsp" }
'@.Replace('__NAME__', $name))
}

# ---------------------------------------------------------------- ruby-dsp

Write-Source 'crates\ruby-dsp\Cargo.toml' @'
[package]
name = "ruby-dsp"
version = "2.0.0"
edition = "2021"
publish = false

[dependencies]
'@

Write-Source 'crates\ruby-dsp\src\lib.rs' @'
//! Shared DSP and host glue for the Aero Ruby v2.0 plug-ins.
//!
//! Kernels see premultiplied RGBA `f32`. Two host interfaces adapt to it:
//! `render_frame` (straight-alpha RGBA8, the Aero Ruby contract) and
//! `ec_render` (EffectCraft plug-in API 1, which is what EffectCraft loads).
#![allow(clippy::needless_range_loop, clippy::too_many_arguments)]

mod abi;
mod blur;
mod color;
mod sample;
mod warp;

pub use abi::{
    host_alloc, manifest_json, raw_alloc, raw_dealloc, run_float, run_rgba8, Frame, ParamDef,
    PluginInfo, Spec, Static,
};
pub use blur::{blur_rgba, Layer};
pub use color::{
    aces, hash01, highlight, hsl_to_rgb, hsv_to_rgb, luma, mix, rgb_to_hsl, rgb_to_hsv,
    screen_add, smoothstep, unpremultiply, value_noise,
};
pub use sample::{SampleMode, View};
pub use warp::{blur_samples, center, warp_average, Camera};

/// Emits every export a plug-in needs from one parameter table.
///
/// Each row is `(name, min, max, default, decimals)`.
#[macro_export]
macro_rules! export_plugin {
    (
        id: $id:literal,
        name: $name:literal,
        category: $category:literal,
        description: $description:literal,
        params: [$(($pname:literal, $min:literal, $max:literal, $default:literal, $decimals:literal)),+ $(,)?],
        render: $render:path $(,)?
    ) => {
        const PARAM_COUNT: usize = [$($pname),+].len();

        const SPECS: [$crate::Spec; PARAM_COUNT] = [$($crate::Spec {
            name: $pname,
            min: $min,
            max: $max,
            default: $default,
            decimals: $decimals,
        }),+];

        static PARAMS: $crate::Static<[$crate::ParamDef; PARAM_COUNT]> =
            $crate::Static([$($crate::ParamDef::new($pname, $min, $max, $default)),+]);

        static INFO: $crate::Static<$crate::PluginInfo> = $crate::Static($crate::PluginInfo {
            name_ptr: $name.as_ptr(),
            name_len: $name.len(),
            category_ptr: $category.as_ptr(),
            category_len: $category.len(),
            params_ptr: PARAMS.0.as_ptr(),
            params_len: PARAM_COUNT,
        });

        fn manifest() -> &'static str {
            static MANIFEST: ::std::sync::OnceLock<::std::string::String> =
                ::std::sync::OnceLock::new();
            MANIFEST.get_or_init(|| {
                $crate::manifest_json($id, $name, $category, $description, &SPECS)
            })
        }

        // ---- Aero Ruby contract ----

        #[no_mangle]
        pub extern "C" fn get_plugin_info() -> *const $crate::PluginInfo {
            &INFO.0
        }

        #[no_mangle]
        pub extern "C" fn alloc(len: usize) -> *mut u8 {
            $crate::raw_alloc(len)
        }

        #[no_mangle]
        #[allow(clippy::not_unsafe_ptr_arg_deref)]
        pub extern "C" fn dealloc(ptr: *mut u8, len: usize) {
            // SAFETY: the host passes back a pointer and length from `alloc`.
            unsafe { $crate::raw_dealloc(ptr, len) }
        }

        #[no_mangle]
        #[allow(clippy::not_unsafe_ptr_arg_deref)]
        pub extern "C" fn render_frame(
            in_ptr: *const u8,
            out_ptr: *mut u8,
            width: u32,
            height: u32,
            time_sec: f32,
            params_ptr: *const f32,
            params_len: usize,
        ) {
            // SAFETY: the host sizes both images as width * height * 4 bytes.
            unsafe {
                $crate::run_rgba8(
                    in_ptr, out_ptr, width, height, time_sec, params_ptr, params_len, &PARAMS.0,
                    $render,
                )
            }
        }

        // ---- EffectCraft plug-in API 1 ----

        #[no_mangle]
        pub extern "C" fn ec_api_version() -> i32 {
            1
        }

        #[no_mangle]
        pub extern "C" fn ec_manifest_ptr() -> i32 {
            manifest().as_ptr() as i32
        }

        #[no_mangle]
        pub extern "C" fn ec_manifest_len() -> i32 {
            manifest().len() as i32
        }

        #[no_mangle]
        pub extern "C" fn ec_alloc(bytes: i32) -> i32 {
            $crate::host_alloc(bytes)
        }

        #[no_mangle]
        pub extern "C" fn ec_render(
            pixels: i32,
            width: i32,
            height: i32,
            params: i32,
            nparams: i32,
            time: f64,
            scale: f64,
        ) -> i32 {
            // SAFETY: the host fills the `ec_alloc` buffer to these sizes.
            unsafe {
                $crate::run_float(
                    pixels, width, height, params, nparams, time, scale, &PARAMS.0, $render,
                )
            }
        }
    };
}
'@

Write-Source 'crates\ruby-dsp\src\abi.rs' @'
use std::alloc::Layout;
use std::cell::RefCell;

use crate::sample::View;

/// One parameter in the Aero Ruby contract.
#[repr(C)]
pub struct ParamDef {
    pub name_ptr: *const u8,
    pub name_len: usize,
    pub min: f32,
    pub max: f32,
    pub default: f32,
}

impl ParamDef {
    pub const fn new(name: &'static str, min: f32, max: f32, default: f32) -> Self {
        Self {
            name_ptr: name.as_ptr(),
            name_len: name.len(),
            min,
            max,
            default,
        }
    }
}

/// Plug-in description in the Aero Ruby contract.
#[repr(C)]
pub struct PluginInfo {
    pub name_ptr: *const u8,
    pub name_len: usize,
    pub category_ptr: *const u8,
    pub category_len: usize,
    pub params_ptr: *const ParamDef,
    pub params_len: usize,
}

/// Lets pointer-holding metadata live in a `static`.
pub struct Static<T>(pub T);

// SAFETY: the wrapped values are immutable and only point at `'static` data.
unsafe impl<T> Sync for Static<T> {}

/// A parameter as listed in the EffectCraft manifest.
pub struct Spec {
    pub name: &'static str,
    pub min: f32,
    pub max: f32,
    pub default: f32,
    pub decimals: u8,
}

/// Builds the EffectCraft JSON manifest. Strings must not need JSON escaping.
pub fn manifest_json(
    id: &str,
    name: &str,
    category: &str,
    description: &str,
    params: &[Spec],
) -> String {
    let mut json = format!(
        "{{\"api\":1,\"id\":\"{id}\",\"name\":\"{name}\",\"category\":\"{category}\",\
         \"version\":\"2.0.0\",\"author\":\"Aero Ruby\",\"description\":\"{description}\",\
         \"params\":["
    );
    for (i, p) in params.iter().enumerate() {
        if i > 0 {
            json.push(',');
        }
        json.push_str(&format!(
            "{{\"id\":\"{0}\",\"name\":\"{0}\",\"type\":\"slider\",\
             \"min\":{1},\"max\":{2},\"default\":{3},\"decimals\":{4}}}",
            p.name, p.min, p.max, p.default, p.decimals
        ));
    }
    json.push_str("]}");
    json
}

/// A premultiplied RGBA `f32` frame borrowed for one render.
pub struct Frame<'a> {
    pub data: &'a mut [f32],
    pub w: usize,
    pub h: usize,
    /// Buffer pixels per layer pixel; multiply pixel distances by this.
    pub scale: f32,
    /// Layer time in seconds.
    pub time: f32,
}

impl Frame<'_> {
    pub fn view(&self) -> View<'_> {
        View {
            data: &*self.data,
            w: self.w,
            h: self.h,
        }
    }
}

/// 16-byte aligned allocation for the host. Never returns null.
pub fn raw_alloc(len: usize) -> *mut u8 {
    let Ok(layout) = Layout::from_size_align(len.max(1), 16) else {
        std::process::abort()
    };
    // SAFETY: the layout has a non-zero size.
    let ptr = unsafe { std::alloc::alloc(layout) };
    if ptr.is_null() {
        std::alloc::handle_alloc_error(layout)
    }
    ptr
}

/// Frees a buffer from [`raw_alloc`].
///
/// # Safety
/// `ptr` must be null, or come from `raw_alloc(len)` and not be freed yet.
pub unsafe fn raw_dealloc(ptr: *mut u8, len: usize) {
    if ptr.is_null() {
        return;
    }
    if let Ok(layout) = Layout::from_size_align(len.max(1), 16) {
        std::alloc::dealloc(ptr, layout);
    }
}

thread_local! {
    static HOST_BUFFER: RefCell<Vec<u64>> = const { RefCell::new(Vec::new()) };
}

/// The reusable, 8-byte aligned buffer behind `ec_alloc`.
pub fn host_alloc(bytes: i32) -> i32 {
    let words = (bytes.max(0) as usize).div_ceil(8).max(1);
    HOST_BUFFER.with(|cell| {
        let mut buffer = cell.borrow_mut();
        if buffer.len() < words {
            // Free the old block first to keep peak memory low.
            *buffer = Vec::new();
            buffer.resize(words, 0);
        }
        buffer.as_mut_ptr() as i32
    })
}

fn sanitize(value: Option<f32>, def: &ParamDef) -> f32 {
    match value {
        Some(v) if v.is_finite() => v.clamp(def.min, def.max),
        _ => def.default,
    }
}

fn to_u8(v: f32) -> u8 {
    (v.clamp(0.0, 1.0) * 255.0 + 0.5) as u8
}

/// `render_frame`: straight-alpha RGBA8 in and out.
///
/// # Safety
/// `in_ptr` and `out_ptr` must each cover `width * height * 4` bytes, and
/// `params_ptr` must be null or cover `params_len` floats.
pub unsafe fn run_rgba8<const N: usize>(
    in_ptr: *const u8,
    out_ptr: *mut u8,
    width: u32,
    height: u32,
    time_sec: f32,
    params_ptr: *const f32,
    params_len: usize,
    defs: &[ParamDef; N],
    render: fn(&mut Frame<'_>, &[f32; N]),
) {
    if in_ptr.is_null() || out_ptr.is_null() {
        return;
    }
    let (w, h) = (width as usize, height as usize);
    let Some(len) = w.checked_mul(h).and_then(|n| n.checked_mul(4)) else {
        return;
    };
    if len == 0 {
        return;
    }
    let given: &[f32] = if params_ptr.is_null() {
        &[]
    } else {
        std::slice::from_raw_parts(params_ptr, params_len)
    };
    let params: [f32; N] = std::array::from_fn(|i| sanitize(given.get(i).copied(), &defs[i]));

    let mut data = vec![0.0f32; len];
    {
        // Scoped so the input borrow ends before the output borrow starts.
        let input = std::slice::from_raw_parts(in_ptr, len);
        for (dst, src) in data.chunks_exact_mut(4).zip(input.chunks_exact(4)) {
            let a = f32::from(src[3]) / 255.0;
            for c in 0..3 {
                dst[c] = f32::from(src[c]) / 255.0 * a;
            }
            dst[3] = a;
        }
    }

    let time = if time_sec.is_finite() { time_sec } else { 0.0 };
    render(
        &mut Frame {
            data: &mut data,
            w,
            h,
            scale: 1.0,
            time,
        },
        &params,
    );

    let output = std::slice::from_raw_parts_mut(out_ptr, len);
    for (dst, src) in output.chunks_exact_mut(4).zip(data.chunks_exact(4)) {
        let a = src[3].clamp(0.0, 1.0);
        let inv = if a > 1.0e-6 { 1.0 / a } else { 0.0 };
        for c in 0..3 {
            dst[c] = to_u8(src[c] * inv);
        }
        dst[3] = to_u8(a);
    }
}

/// `ec_render`: premultiplied RGBA `f32`, processed in place. 0 means success.
///
/// # Safety
/// `pixels` must address `width * height * 4` floats and `params` must address
/// `nparams` doubles, both inside this module's memory.
pub unsafe fn run_float<const N: usize>(
    pixels: i32,
    width: i32,
    height: i32,
    params: i32,
    nparams: i32,
    time: f64,
    scale: f64,
    defs: &[ParamDef; N],
    render: fn(&mut Frame<'_>, &[f32; N]),
) -> i32 {
    if pixels == 0 || width <= 0 || height <= 0 {
        return 1;
    }
    let (w, h) = (width as usize, height as usize);
    let Some(len) = w.checked_mul(h).and_then(|n| n.checked_mul(4)) else {
        return 1;
    };
    let given: &[f64] = if params == 0 || nparams <= 0 {
        &[]
    } else {
        std::slice::from_raw_parts(params as u32 as usize as *const f64, nparams as usize)
    };
    let values: [f32; N] =
        std::array::from_fn(|i| sanitize(given.get(i).map(|&v| v as f32), &defs[i]));
    let data = std::slice::from_raw_parts_mut(pixels as u32 as usize as *mut f32, len);
    let scale = if scale.is_finite() && scale > 0.0 {
        scale as f32
    } else {
        1.0
    };
    let time = if time.is_finite() { time as f32 } else { 0.0 };
    render(
        &mut Frame {
            data,
            w,
            h,
            scale,
            time,
        },
        &values,
    );
    0
}
'@

Write-Source 'crates\ruby-dsp\src\sample.rs' @'
/// What sampling does outside the frame.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum SampleMode {
    Clamp,
    Mirror,
    Wrap,
}

impl SampleMode {
    /// 0 = clamp, 1 = mirror, 2 = wrap.
    pub fn from_param(value: f32) -> Self {
        match value.round() as i32 {
            0 => Self::Clamp,
            2 => Self::Wrap,
            _ => Self::Mirror,
        }
    }
}

#[inline]
fn resolve(i: i32, n: i32, mode: SampleMode) -> usize {
    if (0..n).contains(&i) {
        return i as usize;
    }
    let inside = match mode {
        SampleMode::Clamp => i.clamp(0, n - 1),
        SampleMode::Wrap => i.rem_euclid(n),
        SampleMode::Mirror => {
            let m = i.rem_euclid(2 * n);
            if m < n {
                m
            } else {
                2 * n - 1 - m
            }
        }
    };
    inside as usize
}

fn catmull_rom(t: f32) -> [f32; 4] {
    let t2 = t * t;
    let t3 = t2 * t;
    [
        -0.5 * t3 + t2 - 0.5 * t,
        1.5 * t3 - 2.5 * t2 + 1.0,
        -1.5 * t3 + 2.0 * t2 + 0.5 * t,
        0.5 * t3 - 0.5 * t2,
    ]
}

/// Read-only view of a non-empty RGBA `f32` image.
/// Pixel centres sit on integer coordinates.
#[derive(Clone, Copy)]
pub struct View<'a> {
    pub data: &'a [f32],
    pub w: usize,
    pub h: usize,
}

impl View<'_> {
    #[inline]
    pub fn pixel(&self, x: i32, y: i32, mode: SampleMode) -> [f32; 4] {
        let at = (resolve(y, self.h as i32, mode) * self.w + resolve(x, self.w as i32, mode)) * 4;
        let p = &self.data[at..at + 4];
        [p[0], p[1], p[2], p[3]]
    }

    /// Offsets of the four neighbours and the blend fractions.
    #[inline]
    fn corners(&self, x: f32, y: f32, mode: SampleMode) -> ([usize; 4], f32, f32) {
        let x = x.clamp(-1.0e6, 1.0e6);
        let y = y.clamp(-1.0e6, 1.0e6);
        let (fx, fy) = (x.floor(), y.floor());
        let (ix, iy) = (fx as i32, fy as i32);
        let (w, h) = (self.w as i32, self.h as i32);
        let x0 = resolve(ix, w, mode);
        let x1 = resolve(ix + 1, w, mode);
        let y0 = resolve(iy, h, mode) * self.w;
        let y1 = resolve(iy + 1, h, mode) * self.w;
        (
            [(y0 + x0) * 4, (y0 + x1) * 4, (y1 + x0) * 4, (y1 + x1) * 4],
            x - fx,
            y - fy,
        )
    }

    #[inline]
    pub fn bilinear(&self, x: f32, y: f32, mode: SampleMode) -> [f32; 4] {
        let (at, tx, ty) = self.corners(x, y, mode);
        let a = &self.data[at[0]..at[0] + 4];
        let b = &self.data[at[1]..at[1] + 4];
        let c = &self.data[at[2]..at[2] + 4];
        let d = &self.data[at[3]..at[3] + 4];
        std::array::from_fn(|k| {
            let top = a[k] + (b[k] - a[k]) * tx;
            let bottom = c[k] + (d[k] - c[k]) * tx;
            top + (bottom - top) * ty
        })
    }

    /// Bilinear lookup of one channel.
    #[inline]
    pub fn channel(&self, x: f32, y: f32, k: usize, mode: SampleMode) -> f32 {
        let (at, tx, ty) = self.corners(x, y, mode);
        let a = self.data[at[0] + k];
        let b = self.data[at[1] + k];
        let c = self.data[at[2] + k];
        let d = self.data[at[3] + k];
        let top = a + (b - a) * tx;
        let bottom = c + (d - c) * tx;
        top + (bottom - top) * ty
    }

    /// Catmull-Rom lookup, with negative ringing clipped.
    pub fn bicubic(&self, x: f32, y: f32, mode: SampleMode) -> [f32; 4] {
        let x = x.clamp(-1.0e6, 1.0e6);
        let y = y.clamp(-1.0e6, 1.0e6);
        let (fx, fy) = (x.floor(), y.floor());
        let wx = catmull_rom(x - fx);
        let wy = catmull_rom(y - fy);
        let mut sum = [0.0f32; 4];
        for j in 0..4 {
            for i in 0..4 {
                let p = self.pixel(fx as i32 - 1 + i as i32, fy as i32 - 1 + j as i32, mode);
                for c in 0..4 {
                    sum[c] += p[c] * wx[i] * wy[j];
                }
            }
        }
        sum.map(|v| v.max(0.0))
    }
}
'@

Write-Source 'crates\ruby-dsp\src\blur.rs' @'
use crate::sample::{SampleMode, View};

/// Separable box blur. Three passes are close to a Gaussian.
/// Cost per pixel does not grow with the radius.
pub fn blur_rgba(
    data: &mut [f32],
    scratch: &mut Vec<f32>,
    w: usize,
    h: usize,
    radius: usize,
    passes: u32,
) {
    let radius = radius.min(w.max(h));
    if radius == 0 || w == 0 || h == 0 {
        return;
    }
    scratch.clear();
    scratch.resize(data.len(), 0.0);
    for _ in 0..passes {
        box_rows(data, scratch, w, radius);
        box_columns(scratch, data, w, h, radius);
    }
}

fn box_rows(src: &[f32], dst: &mut [f32], w: usize, r: usize) {
    let inv = 1.0 / (2 * r + 1) as f32;
    for (row, out) in src.chunks_exact(w * 4).zip(dst.chunks_exact_mut(w * 4)) {
        let mut sum = [0.0f32; 4];
        for k in 0..=2 * r {
            let x = k.saturating_sub(r).min(w - 1) * 4;
            for c in 0..4 {
                sum[c] += row[x + c];
            }
        }
        for x in 0..w {
            let add = (x + r + 1).min(w - 1) * 4;
            let sub = x.saturating_sub(r) * 4;
            for c in 0..4 {
                out[x * 4 + c] = sum[c] * inv;
                sum[c] += row[add + c] - row[sub + c];
            }
        }
    }
}

fn row(src: &[f32], y: usize, stride: usize) -> &[f32] {
    &src[y * stride..(y + 1) * stride]
}

fn box_columns(src: &[f32], dst: &mut [f32], w: usize, h: usize, r: usize) {
    let inv = 1.0 / (2 * r + 1) as f32;
    let stride = w * 4;
    let mut sum = vec![0.0f32; stride];
    for k in 0..=2 * r {
        let y = k.saturating_sub(r).min(h - 1);
        for (s, v) in sum.iter_mut().zip(row(src, y, stride)) {
            *s += *v;
        }
    }
    for y in 0..h {
        for (o, s) in dst[y * stride..(y + 1) * stride].iter_mut().zip(&sum) {
            *o = *s * inv;
        }
        let add = row(src, (y + r + 1).min(h - 1), stride);
        let sub = row(src, y.saturating_sub(r), stride);
        for ((s, a), b) in sum.iter_mut().zip(add).zip(sub) {
            *s += *a - *b;
        }
    }
}

/// An owned working image, usually half resolution.
#[derive(Clone)]
pub struct Layer {
    pub data: Vec<f32>,
    pub w: usize,
    pub h: usize,
}

impl Layer {
    /// Applies `map` to every source pixel, then averages 2x2 blocks.
    pub fn half(src: View<'_>, map: impl Fn([f32; 4]) -> [f32; 4]) -> Self {
        let (w, h) = (src.w.div_ceil(2), src.h.div_ceil(2));
        let mut data = vec![0.0f32; w * h * 4];
        for (i, out) in data.chunks_exact_mut(4).enumerate() {
            let (x, y) = ((i % w) * 2, (i / w) * 2);
            for (dx, dy) in [(0, 0), (1, 0), (0, 1), (1, 1)] {
                let p = map(src.pixel((x + dx) as i32, (y + dy) as i32, SampleMode::Clamp));
                for c in 0..4 {
                    out[c] += p[c] * 0.25;
                }
            }
        }
        Self { data, w, h }
    }

    pub fn view(&self) -> View<'_> {
        View {
            data: &self.data,
            w: self.w,
            h: self.h,
        }
    }

    pub fn blur(&mut self, radius: usize, passes: u32) {
        let mut scratch = Vec::new();
        blur_rgba(&mut self.data, &mut scratch, self.w, self.h, radius, passes);
    }

    /// Looks up a half layer at a full-resolution pixel position.
    #[inline]
    pub fn at_full(&self, x: f32, y: f32) -> [f32; 4] {
        self.view()
            .bilinear((x - 0.5) * 0.5, (y - 0.5) * 0.5, SampleMode::Clamp)
    }

    #[inline]
    pub fn channel_at_full(&self, x: f32, y: f32, k: usize) -> f32 {
        self.view()
            .channel((x - 0.5) * 0.5, (y - 0.5) * 0.5, k, SampleMode::Clamp)
    }
}
'@

Write-Source 'crates\ruby-dsp\src\color.rs' @'
/// Rec.709 luminance.
#[inline]
pub fn luma(r: f32, g: f32, b: f32) -> f32 {
    0.2126 * r + 0.7152 * g + 0.0722 * b
}

#[inline]
pub fn mix(a: f32, b: f32, t: f32) -> f32 {
    a + (b - a) * t
}

#[inline]
pub fn smoothstep(lo: f32, hi: f32, x: f32) -> f32 {
    let t = ((x - lo) / (hi - lo).max(1.0e-6)).clamp(0.0, 1.0);
    t * t * (3.0 - 2.0 * t)
}

/// ACES filmic tone curve (Narkowicz fit).
#[inline]
pub fn aces(x: f32) -> f32 {
    let x = x.max(0.0);
    ((x * (2.51 * x + 0.03)) / (x * (2.43 * x + 0.59) + 0.14)).clamp(0.0, 1.0)
}

/// Straight colour of a premultiplied pixel.
#[inline]
pub fn unpremultiply(p: [f32; 4]) -> [f32; 3] {
    if p[3] > 1.0e-6 {
        [p[0] / p[3], p[1] / p[3], p[2] / p[3]]
    } else {
        [0.0; 3]
    }
}

/// Keeps the part of a premultiplied pixel brighter than `threshold`.
#[inline]
pub fn highlight(p: [f32; 4], threshold: f32, knee: f32) -> [f32; 4] {
    let [r, g, b] = unpremultiply(p);
    let weight = smoothstep(threshold - knee, threshold + knee, luma(r, g, b));
    p.map(|v| v * weight)
}

/// Screens `glow` over a premultiplied pixel and grows alpha to cover it.
#[inline]
pub fn screen_add(pixel: &mut [f32], glow: [f32; 3]) {
    let mut peak = 0.0f32;
    for c in 0..3 {
        let g = glow[c].clamp(0.0, 1.0);
        pixel[c] += g * (1.0 - pixel[c]).max(0.0);
        peak = peak.max(g);
    }
    pixel[3] += peak * (1.0 - pixel[3]).max(0.0);
}

fn hue([r, g, b]: [f32; 3], max: f32, spread: f32) -> f32 {
    if spread <= 0.0 {
        0.0
    } else if max == r {
        ((g - b) / spread).rem_euclid(6.0) / 6.0
    } else if max == g {
        ((b - r) / spread + 2.0) / 6.0
    } else {
        ((r - g) / spread + 4.0) / 6.0
    }
}

/// RGB to HSV, all components 0..1.
pub fn rgb_to_hsv([r, g, b]: [f32; 3]) -> [f32; 3] {
    let max = r.max(g).max(b);
    let spread = max - r.min(g).min(b);
    let sat = if max > 0.0 { spread / max } else { 0.0 };
    [hue([r, g, b], max, spread), sat, max]
}

pub fn hsv_to_rgb([h, s, v]: [f32; 3]) -> [f32; 3] {
    let channel = |n: f32| {
        let k = (n + h * 6.0).rem_euclid(6.0);
        v - v * s * k.min(4.0 - k).clamp(0.0, 1.0)
    };
    [channel(5.0), channel(3.0), channel(1.0)]
}

/// RGB to HSL, all components 0..1.
pub fn rgb_to_hsl([r, g, b]: [f32; 3]) -> [f32; 3] {
    let max = r.max(g).max(b);
    let min = r.min(g).min(b);
    let light = (max + min) * 0.5;
    let spread = max - min;
    let room = 1.0 - (2.0 * light - 1.0).abs();
    let sat = if room > 1.0e-6 { spread / room } else { 0.0 };
    [hue([r, g, b], max, spread), sat, light]
}

pub fn hsl_to_rgb([h, s, l]: [f32; 3]) -> [f32; 3] {
    let a = s * l.min(1.0 - l);
    let channel = |n: f32| {
        let k = (n + h * 12.0).rem_euclid(12.0);
        l - a * (k - 3.0).min(9.0 - k).clamp(-1.0, 1.0)
    };
    [channel(0.0), channel(8.0), channel(4.0)]
}

/// Deterministic noise in 0..1 from three integers.
#[inline]
pub fn hash01(x: u32, y: u32, z: u32) -> f32 {
    let mut h = x.wrapping_mul(0x8DA6_B343)
        ^ y.wrapping_mul(0xD816_3841)
        ^ z.wrapping_mul(0xCB1A_B31F);
    h ^= h >> 16;
    h = h.wrapping_mul(0x7FEB_352D);
    h ^= h >> 15;
    h = h.wrapping_mul(0x846C_A68B);
    h ^= h >> 16;
    (h >> 8) as f32 / 16_777_216.0
}

/// Smooth 1D value noise in -1..1.
pub fn value_noise(t: f32, seed: u32) -> f32 {
    let cell = t.floor();
    let f = t - cell;
    let i = cell as i32 as u32;
    let a = hash01(i, seed, 0);
    let b = hash01(i.wrapping_add(1), seed, 0);
    mix(a, b, f * f * (3.0 - 2.0 * f)) * 2.0 - 1.0
}
'@

Write-Source 'crates\ruby-dsp\src\warp.rs' @'
use crate::abi::Frame;
use crate::sample::{SampleMode, View};

/// Most motion-blur taps per pixel, to stay inside the host's fuel budget.
const MAX_TAPS: usize = 24;

/// Centre of a frame in pixel coordinates.
pub fn center(w: usize, h: usize) -> (f32, f32) {
    (
        w.saturating_sub(1) as f32 * 0.5,
        h.saturating_sub(1) as f32 * 0.5,
    )
}

/// Inverse camera transform: maps an output pixel to a source position.
#[derive(Clone, Copy)]
pub struct Camera {
    cos: f32,
    sin: f32,
    inv_zoom: f32,
    tx: f32,
    ty: f32,
}

impl Camera {
    /// `zoom` above 1 magnifies, `degrees` turns clockwise, `tx`/`ty` pan in pixels.
    pub fn new(zoom: f32, degrees: f32, tx: f32, ty: f32) -> Self {
        let (sin, cos) = degrees.to_radians().sin_cos();
        Self {
            cos,
            sin,
            inv_zoom: 1.0 / zoom.max(0.01),
            tx,
            ty,
        }
    }

    #[inline]
    pub fn map(&self, x: f32, y: f32, cx: f32, cy: f32) -> (f32, f32) {
        let (dx, dy) = (x - cx - self.tx, y - cy - self.ty);
        (
            (dx * self.cos + dy * self.sin) * self.inv_zoom + cx,
            (dy * self.cos - dx * self.sin) * self.inv_zoom + cy,
        )
    }
}

/// Taps needed to keep blur samples about 2 px apart between two cameras.
pub fn blur_samples(a: &Camera, b: &Camera, w: usize, h: usize) -> usize {
    let (cx, cy) = center(w, h);
    let corners = [
        (0.0, 0.0),
        (2.0 * cx, 0.0),
        (0.0, 2.0 * cy),
        (2.0 * cx, 2.0 * cy),
    ];
    let mut travel = 0.0f32;
    for (x, y) in corners {
        let p = a.map(x, y, cx, cy);
        let q = b.map(x, y, cx, cy);
        travel = travel.max((p.0 - q.0).hypot(p.1 - q.1));
    }
    if travel < 0.5 {
        1
    } else {
        ((travel / 2.0).ceil() as usize + 1).min(MAX_TAPS)
    }
}

/// Replaces the frame with the average of the source seen through each camera.
/// A single camera uses bicubic sampling to stay sharp.
pub fn warp_average(frame: &mut Frame<'_>, cameras: &[Camera], mode: SampleMode) {
    if cameras.is_empty() {
        return;
    }
    let source = frame.data.to_vec();
    let (w, h) = (frame.w, frame.h);
    let view = View {
        data: &source,
        w,
        h,
    };
    let (cx, cy) = center(w, h);
    let weight = 1.0 / cameras.len() as f32;
    for (i, pixel) in frame.data.chunks_exact_mut(4).enumerate() {
        let (x, y) = ((i % w) as f32, (i / w) as f32);
        if let [only] = cameras {
            let (sx, sy) = only.map(x, y, cx, cy);
            pixel.copy_from_slice(&view.bicubic(sx, sy, mode));
        } else {
            let mut sum = [0.0f32; 4];
            for camera in cameras {
                let (sx, sy) = camera.map(x, y, cx, cy);
                let p = view.bilinear(sx, sy, mode);
                for c in 0..4 {
                    sum[c] += p[c];
                }
            }
            for c in 0..4 {
                pixel[c] = sum[c] * weight;
            }
        }
    }
}
'@

# ---------------------------------------------------------------- ACC Color

Write-Source 'crates\acc_cc_grade\src\lib.rs' @'
//! ACC CC Grade: exposure, contrast, saturation, warmth, toe, shoulder, split tone.
#![allow(clippy::needless_range_loop)]

use ruby_dsp::{luma, Frame};

ruby_dsp::export_plugin! {
    id: "com.aero.ruby.acc_cc_grade",
    name: "ACC CC Grade",
    category: "ACC Color",
    description: "Short-form colour grade with crushed shadows, soft highlights and split toning.",
    params: [
        ("Exposure", -2.0, 2.0, 0.0, 2),
        ("Contrast", 0.5, 2.0, 1.15, 2),
        ("Saturation", 0.0, 2.0, 1.10, 2),
        ("Warmth", -1.0, 1.0, 0.05, 2),
        ("Shadow_Crush", 0.0, 1.0, 0.12, 2),
        ("Highlight_Rolloff", 0.0, 1.0, 0.25, 2),
        ("Split_Tint", 0.0, 1.0, 0.15, 2),
    ],
    render: render,
}

fn render(frame: &mut Frame<'_>, p: &[f32; 7]) {
    let [exposure, contrast, saturation, warmth, crush, rolloff, split] = *p;
    let gain = exposure.exp2();
    let black = crush * 0.15;
    let knee = 1.0 - rolloff * 0.5;
    let shoulder = 1.0 - knee;
    let balance = [1.0 + warmth * 0.12, 1.0, 1.0 - warmth * 0.12];
    let teal = [-0.5, 0.15, 0.5];
    let orange = [0.5, 0.15, -0.5];

    for pixel in frame.data.chunks_exact_mut(4) {
        let a = pixel[3];
        if a <= 1.0e-6 {
            continue;
        }
        let mut c = [0.0f32; 3];
        for k in 0..3 {
            let v = pixel[k] / a * gain * balance[k];
            let v = (v - 0.5) * contrast + 0.5;
            c[k] = ((v - black) / (1.0 - black)).max(0.0);
        }
        let grey = luma(c[0], c[1], c[2]);
        for v in &mut c {
            *v = (grey + (*v - grey) * saturation).max(0.0);
        }
        let l = luma(c[0], c[1], c[2]).clamp(0.0, 1.0);
        let shadow = (1.0 - l) * (1.0 - l);
        let light = l * l;
        for k in 0..3 {
            let tint = shadow * teal[k] + light * orange[k];
            let mut v = (c[k] + split * 0.12 * tint).max(0.0);
            if shoulder > 1.0e-4 && v > knee {
                v = knee + shoulder * (1.0 - (-(v - knee) / shoulder).exp());
            }
            pixel[k] = v * a;
        }
    }
}
'@

Write-Source 'crates\acc_halation\src\lib.rs' @'
//! ACC Film Halation: red-orange glow that bleeds out of hard bright edges.

use ruby_dsp::{highlight, luma, mix, screen_add, Frame, Layer};

ruby_dsp::export_plugin! {
    id: "com.aero.ruby.acc_halation",
    name: "ACC Film Halation",
    category: "ACC Color",
    description: "Analog film halation around high-contrast bright edges.",
    params: [
        ("Threshold", 0.3, 1.0, 0.72, 2),
        ("Radius", 1.0, 40.0, 14.0, 1),
        ("Intensity", 0.0, 2.5, 0.85, 2),
        ("Red_Orange_Shift", 0.0, 1.0, 0.75, 2),
    ],
    render: render,
}

fn render(frame: &mut Frame<'_>, p: &[f32; 4]) {
    let [threshold, radius, intensity, shift] = *p;
    let mask = Layer::half(frame.view(), |px| {
        let bright = highlight(px, threshold, 0.08);
        [luma(bright[0], bright[1], bright[2]); 4]
    });
    let mut spread = mask.clone();
    spread.blur(((radius * frame.scale * 0.25).round() as usize).max(1), 3);

    // 0 is amber-orange, 1 is deep red.
    let tint = [1.0, mix(0.55, 0.15, shift), mix(0.12, 0.04, shift)];
    let w = frame.w;
    for (i, pixel) in frame.data.chunks_exact_mut(4).enumerate() {
        let (x, y) = ((i % w) as f32, (i / w) as f32);
        // Subtracting the source leaves the halo outside the highlight.
        let halo = (spread.channel_at_full(x, y, 0) - mask.channel_at_full(x, y, 0) * 0.9).max(0.0);
        let amount = halo * intensity * 1.8;
        screen_add(pixel, tint.map(|t| t * amount));
    }
}
'@

Write-Source 'crates\acc_film_glow\src\lib.rs' @'
//! ACC Fast Film Glow: half-resolution highlight bloom with warm or cool tint.

use ruby_dsp::{highlight, screen_add, Frame, Layer};

ruby_dsp::export_plugin! {
    id: "com.aero.ruby.acc_film_glow",
    name: "ACC Fast Film Glow",
    category: "ACC Color",
    description: "Soft highlight bloom with warm or cool tinting.",
    params: [
        ("Threshold", 0.2, 1.0, 0.65, 2),
        ("Radius", 2.0, 50.0, 18.0, 1),
        ("Intensity", 0.0, 2.0, 0.70, 2),
        ("Warmth", -1.0, 1.0, 0.20, 2),
    ],
    render: render,
}

fn render(frame: &mut Frame<'_>, p: &[f32; 4]) {
    let [threshold, radius, intensity, warmth] = *p;
    let mut glow = Layer::half(frame.view(), |px| highlight(px, threshold, 0.12));
    glow.blur(((radius * frame.scale * 0.25).round() as usize).max(1), 3);

    let tint = [
        1.0 + warmth.min(0.0) * 0.35,
        1.0 - warmth.abs() * 0.1,
        1.0 - warmth.max(0.0) * 0.35,
    ];
    let w = frame.w;
    for (i, pixel) in frame.data.chunks_exact_mut(4).enumerate() {
        let g = glow.at_full((i % w) as f32, (i / w) as f32);
        screen_add(
            pixel,
            std::array::from_fn(|c| g[c] * tint[c] * intensity * 1.5),
        );
    }
}
'@

Write-Source 'crates\acc_lens_glint\src\lib.rs' @'
//! ACC Lens Glint: 4- or 6-point star streaks with chromatic split.

use ruby_dsp::{highlight, screen_add, Frame, Layer, SampleMode};

ruby_dsp::export_plugin! {
    id: "com.aero.ruby.acc_lens_glint",
    name: "ACC Lens Glint",
    category: "ACC Color",
    description: "Directional star streaks on bright highlights.",
    params: [
        ("Threshold", 0.5, 1.0, 0.82, 2),
        ("Length", 4.0, 80.0, 28.0, 1),
        ("Intensity", 0.0, 2.0, 0.90, 2),
        ("Angle_Deg", 0.0, 180.0, 25.0, 1),
        ("Chroma_Split", 0.0, 1.0, 0.35, 2),
        ("Points", 4.0, 6.0, 4.0, 0),
    ],
    render: render,
}

fn render(frame: &mut Frame<'_>, p: &[f32; 6]) {
    let [threshold, length, intensity, angle, split, points] = *p;
    let mut bright = Layer::half(frame.view(), |px| highlight(px, threshold, 0.05));
    bright.blur(1, 2);

    // Points below 5 give a 4-point star, otherwise 6.
    let arms: usize = if points >= 5.0 { 6 } else { 4 };
    let directions: Vec<(f32, f32)> = (0..arms)
        .map(|k| {
            let degrees = angle + k as f32 * 360.0 / arms as f32;
            let (sin, cos) = degrees.to_radians().sin_cos();
            (cos, -sin)
        })
        .collect();

    // Distances are in half-resolution pixels.
    let reach = (length * frame.scale * 0.5).max(1.0);
    // Capped so a 6-point star stays well inside the host's fuel budget.
    let taps = (reach.ceil() as usize).clamp(4, 16);
    let spacing = reach / taps as f32;
    let weights: Vec<f32> = (0..taps)
        .map(|t| {
            let fall = 1.0 - t as f32 / taps as f32;
            fall * fall
        })
        .collect();
    let gain = intensity * 3.0 / weights.iter().sum::<f32>();
    let stretch = [1.0 + split * 0.3, 1.0, 1.0 - split * 0.3];

    let mut streak = Layer {
        data: vec![0.0; bright.data.len()],
        w: bright.w,
        h: bright.h,
    };
    let source = bright.view();
    for (i, out) in streak.data.chunks_exact_mut(4).enumerate() {
        let (x, y) = ((i % source.w) as f32, (i / source.w) as f32);
        for &(dx, dy) in &directions {
            for (t, &weight) in weights.iter().enumerate() {
                let distance = (t + 1) as f32 * spacing;
                for (c, &factor) in stretch.iter().enumerate() {
                    let d = distance * factor;
                    let v = source.channel(x + dx * d, y + dy * d, c, SampleMode::Clamp);
                    out[c] += weight * gain * v;
                }
            }
        }
    }

    let w = frame.w;
    for (i, pixel) in frame.data.chunks_exact_mut(4).enumerate() {
        let g = streak.at_full((i % w) as f32, (i / w) as f32);
        screen_add(pixel, [g[0], g[1], g[2]]);
    }
}
'@

Write-Source 'crates\acc_edge_grunge\src\lib.rs' @'
//! ACC Edge Grunge & Grain: edge blur, vignette, film grain, dust and scratches.
#![allow(clippy::needless_range_loop)]

use ruby_dsp::{blur_rgba, center, hash01, luma, mix, smoothstep, Frame};

ruby_dsp::export_plugin! {
    id: "com.aero.ruby.acc_edge_grunge",
    name: "ACC Edge Grunge & Grain",
    category: "ACC Color",
    description: "Vignette, soft edges, 35mm grain, lens dust and scratches.",
    params: [
        ("Vignette", 0.0, 1.0, 0.35, 2),
        ("Vignette_Softness", 0.1, 1.0, 0.55, 2),
        ("Film_Grain", 0.0, 1.0, 0.18, 2),
        ("Edge_Blur", 0.0, 1.0, 0.20, 2),
    ],
    render: render,
}

fn render(frame: &mut Frame<'_>, p: &[f32; 4]) {
    let [vignette, softness, grain, edge_blur] = *p;
    let (w, h, scale) = (frame.w, frame.h, frame.scale);
    let (cx, cy) = center(w, h);
    let corner = (cx * cx + cy * cy).sqrt().max(1.0);
    // Distance from the centre, 1.0 at the corners.
    let radial = |i: usize| {
        let (dx, dy) = ((i % w) as f32 - cx, (i / w) as f32 - cy);
        (dx * dx + dy * dy).sqrt() / corner
    };

    let soft_radius = (edge_blur * 14.0 * scale).round() as usize;
    if soft_radius > 0 {
        let mut soft = frame.data.to_vec();
        let mut scratch = Vec::new();
        blur_rgba(&mut soft, &mut scratch, w, h, soft_radius, 2);
        let pairs = frame.data.chunks_exact_mut(4).zip(soft.chunks_exact(4));
        for (i, (pixel, blurred)) in pairs.enumerate() {
            let t = smoothstep(0.35, 0.95, radial(i));
            for c in 0..4 {
                pixel[c] = mix(pixel[c], blurred[c], t);
            }
        }
    }

    let film_frame = (frame.time.max(0.0) * 24.0) as u32;
    let cell = (1.5 * scale).max(1.0);
    for (i, pixel) in frame.data.chunks_exact_mut(4).enumerate() {
        let shade = 1.0 - vignette * smoothstep(1.0 - softness, 1.05, radial(i));
        for c in 0..3 {
            pixel[c] *= shade;
        }
        let a = pixel[3];
        if grain > 0.0 && a > 1.0e-6 {
            let gx = ((i % w) as f32 / cell) as u32;
            let gy = ((i / w) as f32 / cell) as u32;
            let noise = hash01(gx, gy, film_frame)
                + hash01(gx, gy, film_frame.wrapping_add(0x5EED_0000))
                - 1.0;
            let tone = (luma(pixel[0], pixel[1], pixel[2]) / a).clamp(0.0, 1.0);
            let amount = noise * grain * 0.16 * (1.0 - (tone - 0.5).abs()) * a;
            for c in 0..3 {
                pixel[c] = (pixel[c] + amount).max(0.0);
            }
        }
    }

    if grain > 0.0 {
        dust_and_scratches(frame, grain, film_frame);
    }
}

fn blend(pixel: &mut [f32], tone: f32, cover: f32) {
    let target = tone * pixel[3];
    for v in &mut pixel[..3] {
        *v = mix(*v, target, cover);
    }
}

fn speck(frame: &mut Frame<'_>, x: f32, y: f32, size: f32, tone: f32, opacity: f32) {
    let x0 = (x - size).max(0.0) as usize;
    let x1 = ((x + size).ceil() as usize).min(frame.w.saturating_sub(1));
    let y0 = (y - size).max(0.0) as usize;
    let y1 = ((y + size).ceil() as usize).min(frame.h.saturating_sub(1));
    for py in y0..=y1 {
        for px in x0..=x1 {
            let (dx, dy) = (px as f32 - x, py as f32 - y);
            let cover = (1.0 - (dx * dx + dy * dy).sqrt() / size).max(0.0) * opacity;
            let at = (py * frame.w + px) * 4;
            blend(&mut frame.data[at..at + 4], tone, cover);
        }
    }
}

/// Film damage that changes every frame and scales with the grain amount.
fn dust_and_scratches(frame: &mut Frame<'_>, amount: f32, film_frame: u32) {
    let (w, h) = (frame.w, frame.h);
    for k in 0..(amount * 40.0) as u32 {
        let roll = |n: u32| hash01(k, film_frame, n);
        let (x, y) = (roll(1) * w as f32, roll(2) * h as f32);
        let size = (0.8 + 2.2 * roll(3)) * frame.scale.max(0.25);
        let tone = if roll(4) > 0.65 { 1.0 } else { 0.0 };
        speck(frame, x, y, size, tone, 0.35 + 0.35 * roll(5));
    }
    for k in 0..2_u32 {
        let roll = |n: u32| hash01(k, film_frame, n);
        if roll(6) < amount {
            let x = ((roll(7) * w as f32) as usize).min(w.saturating_sub(1));
            let strength = 0.1 + 0.25 * roll(8);
            for y in 0..h {
                let at = (y * w + x) * 4;
                blend(&mut frame.data[at..at + 4], 1.0, strength);
            }
        }
    }
}
'@

# ---------------------------------------------------------------- Aero Ruby VFX

Write-Source 'crates\aero_deep_glow\src\lib.rs' @'
//! Aero Deep Glow: four-octave glow with near inverse-square falloff.
#![allow(clippy::needless_range_loop)]

use ruby_dsp::{aces, center, highlight, mix, screen_add, Frame, Layer};

ruby_dsp::export_plugin! {
    id: "com.aero.ruby.aero_deep_glow",
    name: "Aero Deep Glow",
    category: "Aero Ruby VFX",
    description: "Multi-octave HDR glow with ACES core and chromatic fringe.",
    params: [
        ("Threshold", 0.1, 1.0, 0.60, 2),
        ("Radius", 2.0, 60.0, 22.0, 1),
        ("Exposure", 0.0, 3.0, 1.10, 2),
        ("Chroma_Shift", 0.0, 1.0, 0.25, 2),
        ("Core_Preserve", 0.0, 1.0, 0.80, 2),
    ],
    render: render,
}

fn render(frame: &mut Frame<'_>, p: &[f32; 5]) {
    let [threshold, radius, exposure, chroma, preserve] = *p;
    let mut level = Layer::half(frame.view(), |px| highlight(px, threshold, 0.1));
    let mut glow = Layer {
        data: vec![0.0; level.data.len()],
        w: level.w,
        h: level.h,
    };
    // Each octave doubles the width and keeps equal energy.
    let base = radius * frame.scale * 0.25;
    for octave in [0.125_f32, 0.25, 0.5, 1.0] {
        level.blur(((base * octave).round() as usize).max(1), 3);
        for (sum, v) in glow.data.iter_mut().zip(&level.data) {
            *sum += *v * 0.25;
        }
    }

    let (w, h) = (frame.w, frame.h);
    let (cx, cy) = center(w, h);
    let fringe = chroma * 0.03;
    let zoom = [1.0 - fringe, 1.0, 1.0 + fringe];
    let gain = exposure * 2.0;
    for (i, pixel) in frame.data.chunks_exact_mut(4).enumerate() {
        let (x, y) = ((i % w) as f32, (i / w) as f32);
        let hdr: [f32; 3] = std::array::from_fn(|c| {
            glow.channel_at_full(cx + (x - cx) * zoom[c], cy + (y - cy) * zoom[c], c) * gain
        });
        let mut kept = [pixel[0], pixel[1], pixel[2], pixel[3]];
        screen_add(&mut kept, hdr.map(aces));
        // Tone-map only where there is glow, so dark areas stay untouched.
        let core = (1.0 - preserve) * hdr[0].max(hdr[1]).max(hdr[2]).min(1.0);
        for c in 0..3 {
            pixel[c] = mix(kept[c], aces(pixel[c] + hdr[c]), core);
        }
        pixel[3] = kept[3];
    }
}
'@

Write-Source 'crates\aero_blur_mocurves\src\lib.rs' @'
//! Aero BlurMoCurves: zoom, rotate and pan with motion blur and edge tiling.
//!
//! The blur trail runs back toward the neutral transform, because the host
//! gives a plug-in no access to neighbouring keyframe values.

use ruby_dsp::{blur_samples, warp_average, Camera, Frame, SampleMode};

ruby_dsp::export_plugin! {
    id: "com.aero.ruby.aero_blur_mocurves",
    name: "Aero BlurMoCurves",
    category: "Aero Ruby VFX",
    description: "Z-zoom, rotation and pan warp with motion blur. Wrap: 0 clamp, 1 mirror, 2 wrap.",
    params: [
        ("Z_Zoom", 0.25, 4.0, 1.0, 3),
        ("Rotate_Deg", -180.0, 180.0, 0.0, 1),
        ("Shift_X", -1.0, 1.0, 0.0, 3),
        ("Shift_Y", -1.0, 1.0, 0.0, 3),
        ("Motion_Blur", 0.0, 1.0, 0.45, 2),
        ("Wrap_Mode", 0.0, 2.0, 1.0, 0),
    ],
    render: render,
}

fn render(frame: &mut Frame<'_>, p: &[f32; 6]) {
    let [zoom, rotate, shift_x, shift_y, blur, wrap] = *p;
    let (w, h) = (frame.w, frame.h);
    // t = 1 is the requested transform, t = 0 is neutral.
    let camera = |t: f32| {
        Camera::new(
            zoom.powf(t),
            rotate * t,
            shift_x * w as f32 * t,
            shift_y * h as f32 * t,
        )
    };
    let count = blur_samples(&camera(1.0 - blur), &camera(1.0), w, h);
    let cameras: Vec<Camera> = (0..count)
        .map(|k| {
            let back = if count > 1 {
                k as f32 / (count - 1) as f32
            } else {
                0.0
            };
            camera(1.0 - blur * back)
        })
        .collect();
    warp_average(frame, &cameras, SampleMode::from_param(wrap));
}
'@

Write-Source 'crates\aero_shake\src\lib.rs' @'
//! Aero Beat Shake: procedural camera shake with true shutter motion blur.

use ruby_dsp::{blur_samples, value_noise, warp_average, Camera, Frame, SampleMode};

ruby_dsp::export_plugin! {
    id: "com.aero.ruby.aero_shake",
    name: "Aero Beat Shake",
    category: "Aero Ruby VFX",
    description: "X/Y/Z/tilt shake with a punch every fourth shake cycle.",
    params: [
        ("Amplitude", 0.0, 1.0, 0.25, 2),
        ("Frequency", 0.5, 25.0, 8.0, 2),
        ("Z_Punch", 0.0, 0.5, 0.08, 3),
        ("Tilt_Deg", 0.0, 25.0, 4.0, 1),
        ("Motion_Blur", 0.0, 1.0, 0.50, 2),
    ],
    render: render,
}

fn render(frame: &mut Frame<'_>, p: &[f32; 5]) {
    let [amplitude, frequency, punch, tilt, blur] = *p;
    let (w, h, time) = (frame.w, frame.h, frame.time);
    let reach = amplitude * 0.12 * w.min(h) as f32;
    let camera = |at: f32| {
        let phase = at * frequency;
        // At the default 8 Hz this punches twice a second (120 BPM).
        let beat = (1.0 - (phase * 0.25).rem_euclid(1.0)).powi(3);
        Camera::new(
            1.0 + punch * beat,
            tilt * value_noise(phase, 31),
            reach * value_noise(phase, 11),
            reach * value_noise(phase, 23),
        )
    };
    let shutter = blur / 24.0;
    let first = camera(time - shutter * 0.5);
    let middle = camera(time);
    let last = camera(time + shutter * 0.5);
    let count = (blur_samples(&first, &middle, w, h) + blur_samples(&middle, &last, w, h) - 1).min(24);
    let cameras: Vec<Camera> = (0..count)
        .map(|k| {
            let offset = if count > 1 {
                k as f32 / (count - 1) as f32 - 0.5
            } else {
                0.0
            };
            camera(time + shutter * offset)
        })
        .collect();
    warp_average(frame, &cameras, SampleMode::Mirror);
}
'@

Write-Source 'crates\aero_vector_blur\src\lib.rs' @'
//! Aero Directional Motion Blur: centred streak blur that can keep hard edges.
#![allow(clippy::needless_range_loop)]

use ruby_dsp::{luma, mix, smoothstep, Frame, SampleMode, View};

ruby_dsp::export_plugin! {
    id: "com.aero.ruby.aero_vector_blur",
    name: "Aero Directional Motion Blur",
    category: "Aero Ruby VFX",
    description: "High-sample directional streak blur with edge protection.",
    params: [
        ("Angle_Deg", 0.0, 360.0, 0.0, 1),
        ("Length", 0.0, 80.0, 18.0, 1),
        ("Samples", 4.0, 32.0, 16.0, 0),
        ("Edge_Protect", 0.0, 1.0, 0.30, 2),
    ],
    render: render,
}

fn edge_strength(view: &View<'_>, x: i32, y: i32) -> f32 {
    let at = |dx: i32, dy: i32| {
        let p = view.pixel(x + dx, y + dy, SampleMode::Clamp);
        luma(p[0], p[1], p[2])
    };
    (at(1, 0) - at(-1, 0)).abs() + (at(0, 1) - at(0, -1)).abs()
}

fn render(frame: &mut Frame<'_>, p: &[f32; 4]) {
    let [angle, length, samples, protect] = *p;
    let reach = length * frame.scale;
    if reach < 0.5 {
        return;
    }
    let count = (samples.round() as usize).max(2);
    let (sin, cos) = angle.to_radians().sin_cos();
    let (dx, dy) = (cos * reach, -sin * reach);
    let (w, h) = (frame.w, frame.h);
    let source = frame.data.to_vec();
    let view = View {
        data: &source,
        w,
        h,
    };
    for (i, pixel) in frame.data.chunks_exact_mut(4).enumerate() {
        let (x, y) = ((i % w) as f32, (i / w) as f32);
        let mut sum = [0.0f32; 4];
        for k in 0..count {
            let t = k as f32 / (count - 1) as f32 - 0.5;
            let s = view.bilinear(x + dx * t, y + dy * t, SampleMode::Mirror);
            for c in 0..4 {
                sum[c] += s[c];
            }
        }
        let keep = if protect > 0.0 {
            let edge = edge_strength(&view, (i % w) as i32, (i / w) as i32);
            protect * smoothstep(0.15, 0.6, edge)
        } else {
            0.0
        };
        for c in 0..4 {
            pixel[c] = mix(sum[c] / count as f32, pixel[c], keep);
        }
    }
}
'@

Write-Source 'crates\aero_chroma_warp\src\lib.rs' @'
//! Aero Chroma Warp: RGB prism split, barrel or pincushion warp, radial edge blur.
#![allow(clippy::needless_range_loop)]

use ruby_dsp::{center, Frame, SampleMode, View};

ruby_dsp::export_plugin! {
    id: "com.aero.ruby.aero_chroma_warp",
    name: "Aero Chroma Warp",
    category: "Aero Ruby VFX",
    description: "Radial RGB separation and lens warp for impact hits.",
    params: [
        ("RGB_Split", 0.0, 1.0, 0.25, 2),
        ("Lens_Warp", -1.0, 1.0, 0.15, 2),
        ("Edge_Blur", 0.0, 1.0, 0.30, 2),
        ("Zoom_Compensate", 0.5, 1.5, 1.05, 2),
    ],
    render: render,
}

fn render(frame: &mut Frame<'_>, p: &[f32; 4]) {
    let [split, warp, edge_blur, zoom] = *p;
    let (w, h) = (frame.w, frame.h);
    let (cx, cy) = center(w, h);
    let half_diagonal = (cx * cx + cy * cy).sqrt().max(1.0);
    let source = frame.data.to_vec();
    let view = View {
        data: &source,
        w,
        h,
    };
    let taps: usize = if edge_blur > 0.0 { 10 } else { 1 };
    // Per-channel scale: red, green, blue, alpha.
    let spread = [1.0 + split * 0.04, 1.0, 1.0 - split * 0.04, 1.0];
    for (i, pixel) in frame.data.chunks_exact_mut(4).enumerate() {
        let ux = ((i % w) as f32 - cx) / half_diagonal;
        let uy = ((i / w) as f32 - cy) / half_diagonal;
        let r2 = ux * ux + uy * uy;
        let bend = (1.0 + warp * 0.35 * r2) / zoom * half_diagonal;
        let mut sum = [0.0f32; 4];
        for k in 0..taps {
            let t = if taps > 1 {
                k as f32 / (taps - 1) as f32 - 0.5
            } else {
                0.0
            };
            let reach = bend * (1.0 + edge_blur * 0.08 * r2 * t);
            for c in 0..4 {
                let m = reach * spread[c];
                sum[c] += view.channel(cx + ux * m, cy + uy * m, c, SampleMode::Mirror);
            }
        }
        for c in 0..4 {
            pixel[c] = sum[c] / taps as f32;
        }
    }
}
'@

# ---------------------------------------------------------------- build helper

Write-Source 'build-all.ps1' @'
# Builds all ten plug-ins and copies the .wasm files to dist\Aero-Ruby-v2.
$ErrorActionPreference = 'Stop'

$plugins = @(
    'acc_cc_grade',
    'acc_halation',
    'acc_film_glow',
    'acc_lens_glint',
    'acc_edge_grunge',
    'aero_deep_glow',
    'aero_blur_mocurves',
    'aero_shake',
    'aero_vector_blur',
    'aero_chroma_warp'
)

Push-Location $PSScriptRoot
try {
    cargo build --target wasm32-unknown-unknown --release
    if ($LASTEXITCODE -ne 0) {
        throw "cargo build failed (exit $LASTEXITCODE). If the target is missing: rustup target add wasm32-unknown-unknown"
    }

    $target = if ($env:CARGO_TARGET_DIR) { $env:CARGO_TARGET_DIR } else { Join-Path $PSScriptRoot 'target' }
    $release = Join-Path $target 'wasm32-unknown-unknown\release'
    $dist = Join-Path $PSScriptRoot 'dist\Aero-Ruby-v2'
    New-Item -ItemType Directory -Force -Path $dist | Out-Null

    foreach ($name in $plugins) {
        Copy-Item -LiteralPath (Join-Path $release "$name.wasm") -Destination $dist -Force
    }
    Write-Host "Copied $($plugins.Count) plug-ins to $dist"
}
finally {
    Pop-Location
}
'@

Write-Host "Aero Ruby v2.0 workspace written to $Root"
Write-Host "Next: cd `"$Root`"; powershell -ExecutionPolicy Bypass -File .\build-all.ps1"
