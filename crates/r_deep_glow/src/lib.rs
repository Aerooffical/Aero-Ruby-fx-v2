//! Aero Deep Glow: four-octave glow with near inverse-square falloff.
#![allow(clippy::needless_range_loop)]

use ruby_dsp::{aces, center, highlight, mix, screen_add, Frame, Layer};

ruby_dsp::export_plugin! {
    id: "com.aero.ruby.r_deep_glow",
    name: "R_Deep Glow",
    category: "Aero Ruby VFX (R_)",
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
