//! Aero Directional Motion Blur: centred streak blur that can keep hard edges.
#![allow(clippy::needless_range_loop)]

use ruby_dsp::{luma, mix, smoothstep, Frame, SampleMode, View};

ruby_dsp::export_plugin! {
    id: "com.aero.ruby.r_vector_blur",
    name: "R_Directional Motion Blur",
    category: "Aero Ruby VFX (R_)",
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
