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
