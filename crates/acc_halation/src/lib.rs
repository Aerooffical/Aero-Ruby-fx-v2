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
