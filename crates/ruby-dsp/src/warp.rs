use crate::abi::Frame;
use crate::sample::{SampleMode, View};

/// Most motion-blur taps per pixel, to stay inside the host's fuel budget.
const MAX_TAPS: usize = 24;

/// Centre of a frame in pixel coordinates.
pub fn center(w: usize, h: usize) -> (f32, f32) {
    (
        w.saturating_sub(1) as f32 * 0.5,
        h.saturating_sub(1) as f32 * 0.5,
    )
}

/// Inverse camera transform: maps an output pixel to a source position.
#[derive(Clone, Copy)]
pub struct Camera {
    cos: f32,
    sin: f32,
    inv_zoom: f32,
    tx: f32,
    ty: f32,
}

impl Camera {
    /// `zoom` above 1 magnifies, `degrees` turns clockwise, `tx`/`ty` pan in pixels.
    pub fn new(zoom: f32, degrees: f32, tx: f32, ty: f32) -> Self {
        let (sin, cos) = degrees.to_radians().sin_cos();
        Self {
            cos,
            sin,
            inv_zoom: 1.0 / zoom.max(0.01),
            tx,
            ty,
        }
    }

    #[inline]
    pub fn map(&self, x: f32, y: f32, cx: f32, cy: f32) -> (f32, f32) {
        let (dx, dy) = (x - cx - self.tx, y - cy - self.ty);
        (
            (dx * self.cos + dy * self.sin) * self.inv_zoom + cx,
            (dy * self.cos - dx * self.sin) * self.inv_zoom + cy,
        )
    }
}

/// Taps needed to keep blur samples about 2 px apart between two cameras.
pub fn blur_samples(a: &Camera, b: &Camera, w: usize, h: usize) -> usize {
    let (cx, cy) = center(w, h);
    let corners = [
        (0.0, 0.0),
        (2.0 * cx, 0.0),
        (0.0, 2.0 * cy),
        (2.0 * cx, 2.0 * cy),
    ];
    let mut travel = 0.0f32;
    for (x, y) in corners {
        let p = a.map(x, y, cx, cy);
        let q = b.map(x, y, cx, cy);
        travel = travel.max((p.0 - q.0).hypot(p.1 - q.1));
    }
    if travel < 0.5 {
        1
    } else {
        ((travel / 2.0).ceil() as usize + 1).min(MAX_TAPS)
    }
}

/// Replaces the frame with the average of the source seen through each camera.
/// A single camera uses bicubic sampling to stay sharp.
pub fn warp_average(frame: &mut Frame<'_>, cameras: &[Camera], mode: SampleMode) {
    if cameras.is_empty() {
        return;
    }
    let source = frame.data.to_vec();
    let (w, h) = (frame.w, frame.h);
    let view = View {
        data: &source,
        w,
        h,
    };
    let (cx, cy) = center(w, h);
    let weight = 1.0 / cameras.len() as f32;
    for (i, pixel) in frame.data.chunks_exact_mut(4).enumerate() {
        let (x, y) = ((i % w) as f32, (i / w) as f32);
        if let [only] = cameras {
            let (sx, sy) = only.map(x, y, cx, cy);
            pixel.copy_from_slice(&view.bicubic(sx, sy, mode));
        } else {
            let mut sum = [0.0f32; 4];
            for camera in cameras {
                let (sx, sy) = camera.map(x, y, cx, cy);
                let p = view.bilinear(sx, sy, mode);
                for c in 0..4 {
                    sum[c] += p[c];
                }
            }
            for c in 0..4 {
                pixel[c] = sum[c] * weight;
            }
        }
    }
}
