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
