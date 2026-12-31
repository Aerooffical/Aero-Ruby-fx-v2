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
