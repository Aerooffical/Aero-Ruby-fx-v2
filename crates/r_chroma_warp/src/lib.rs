//! Aero Chroma Warp: RGB prism split, barrel or pincushion warp, radial edge blur.
#![allow(clippy::needless_range_loop)]

use ruby_dsp::{center, Frame, SampleMode, View};

ruby_dsp::export_plugin! {
    id: "com.aero.ruby.r_chroma_warp",
    name: "R_Chroma Warp",
    category: "Aero Ruby VFX (R_)",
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
