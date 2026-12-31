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
