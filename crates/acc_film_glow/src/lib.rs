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
