//! Aero BlurMoCurves: zoom, rotate and pan with motion blur and edge tiling.
//!
//! The blur trail runs back toward the neutral transform, because the host
//! gives a plug-in no access to neighbouring keyframe values.

use ruby_dsp::{blur_samples, warp_average, Camera, Frame, SampleMode};

ruby_dsp::export_plugin! {
    id: "com.aero.ruby.r_zoom_blur",
    name: "R_ZoomBlur",
    category: "Aero Ruby VFX (R_)",
    description: "Z-zoom, rotation and pan warp with motion blur. Wrap: 0 clamp, 1 mirror, 2 wrap.",
    params: [
        ("Z_Zoom", 0.25, 4.0, 1.0, 3),
        ("Rotate_Deg", -180.0, 180.0, 0.0, 1),
        ("Shift_X", -1.0, 1.0, 0.0, 3),
        ("Shift_Y", -1.0, 1.0, 0.0, 3),
        ("Motion_Blur", 0.0, 1.0, 0.45, 2),
        ("Wrap_Mode", 0.0, 2.0, 1.0, 0),
    ],
    render: render,
}

fn render(frame: &mut Frame<'_>, p: &[f32; 6]) {
    let [zoom, rotate, shift_x, shift_y, blur, wrap] = *p;
    let (w, h) = (frame.w, frame.h);
    // t = 1 is the requested transform, t = 0 is neutral.
    let camera = |t: f32| {
        Camera::new(
            zoom.powf(t),
            rotate * t,
            shift_x * w as f32 * t,
            shift_y * h as f32 * t,
        )
    };
    let count = blur_samples(&camera(1.0 - blur), &camera(1.0), w, h);
    let cameras: Vec<Camera> = (0..count)
        .map(|k| {
            let back = if count > 1 {
                k as f32 / (count - 1) as f32
            } else {
                0.0
            };
            camera(1.0 - blur * back)
        })
        .collect();
    warp_average(frame, &cameras, SampleMode::from_param(wrap));
}
