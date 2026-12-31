//! Aero Beat Shake: procedural camera shake with true shutter motion blur.

use ruby_dsp::{blur_samples, value_noise, warp_average, Camera, Frame, SampleMode};

ruby_dsp::export_plugin! {
    id: "com.aero.ruby.r_shake",
    name: "R_Beat Shake",
    category: "Aero Ruby VFX (R_)",
    description: "X/Y/Z/tilt shake with a punch every fourth shake cycle.",
    params: [
        ("Amplitude", 0.0, 1.0, 0.25, 2),
        ("Frequency", 0.5, 25.0, 8.0, 2),
        ("Z_Punch", 0.0, 0.5, 0.08, 3),
        ("Tilt_Deg", 0.0, 25.0, 4.0, 1),
        ("Motion_Blur", 0.0, 1.0, 0.50, 2),
    ],
    render: render,
}

fn render(frame: &mut Frame<'_>, p: &[f32; 5]) {
    let [amplitude, frequency, punch, tilt, blur] = *p;
    let (w, h, time) = (frame.w, frame.h, frame.time);
    let reach = amplitude * 0.12 * w.min(h) as f32;
    let camera = |at: f32| {
        let phase = at * frequency;
        // At the default 8 Hz this punches twice a second (120 BPM).
        let beat = (1.0 - (phase * 0.25).rem_euclid(1.0)).powi(3);
        Camera::new(
            1.0 + punch * beat,
            tilt * value_noise(phase, 31),
            reach * value_noise(phase, 11),
            reach * value_noise(phase, 23),
        )
    };
    let shutter = blur / 24.0;
    let first = camera(time - shutter * 0.5);
    let middle = camera(time);
    let last = camera(time + shutter * 0.5);
    let count = (blur_samples(&first, &middle, w, h) + blur_samples(&middle, &last, w, h) - 1).min(24);
    let cameras: Vec<Camera> = (0..count)
        .map(|k| {
            let offset = if count > 1 {
                k as f32 / (count - 1) as f32 - 0.5
            } else {
                0.0
            };
            camera(time + shutter * offset)
        })
        .collect();
    warp_average(frame, &cameras, SampleMode::Mirror);
}
