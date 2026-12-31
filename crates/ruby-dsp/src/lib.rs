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
