use crate::sample::{SampleMode, View};

/// Separable box blur. Three passes are close to a Gaussian.
/// Cost per pixel does not grow with the radius.
pub fn blur_rgba(
    data: &mut [f32],
    scratch: &mut Vec<f32>,
    w: usize,
    h: usize,
    radius: usize,
    passes: u32,
) {
    let radius = radius.min(w.max(h));
    if radius == 0 || w == 0 || h == 0 {
        return;
    }
    scratch.clear();
    scratch.resize(data.len(), 0.0);
    for _ in 0..passes {
        box_rows(data, scratch, w, radius);
        box_columns(scratch, data, w, h, radius);
    }
}

fn box_rows(src: &[f32], dst: &mut [f32], w: usize, r: usize) {
    let inv = 1.0 / (2 * r + 1) as f32;
    for (row, out) in src.chunks_exact(w * 4).zip(dst.chunks_exact_mut(w * 4)) {
        let mut sum = [0.0f32; 4];
        for k in 0..=2 * r {
            let x = k.saturating_sub(r).min(w - 1) * 4;
            for c in 0..4 {
                sum[c] += row[x + c];
            }
        }
        for x in 0..w {
            let add = (x + r + 1).min(w - 1) * 4;
            let sub = x.saturating_sub(r) * 4;
            for c in 0..4 {
                out[x * 4 + c] = sum[c] * inv;
                sum[c] += row[add + c] - row[sub + c];
            }
        }
    }
}

fn row(src: &[f32], y: usize, stride: usize) -> &[f32] {
    &src[y * stride..(y + 1) * stride]
}

fn box_columns(src: &[f32], dst: &mut [f32], w: usize, h: usize, r: usize) {
    let inv = 1.0 / (2 * r + 1) as f32;
    let stride = w * 4;
    let mut sum = vec![0.0f32; stride];
    for k in 0..=2 * r {
        let y = k.saturating_sub(r).min(h - 1);
        for (s, v) in sum.iter_mut().zip(row(src, y, stride)) {
            *s += *v;
        }
    }
    for y in 0..h {
        for (o, s) in dst[y * stride..(y + 1) * stride].iter_mut().zip(&sum) {
            *o = *s * inv;
        }
        let add = row(src, (y + r + 1).min(h - 1), stride);
        let sub = row(src, y.saturating_sub(r), stride);
        for ((s, a), b) in sum.iter_mut().zip(add).zip(sub) {
            *s += *a - *b;
        }
    }
}

/// An owned working image, usually half resolution.
#[derive(Clone)]
pub struct Layer {
    pub data: Vec<f32>,
    pub w: usize,
    pub h: usize,
}

impl Layer {
    /// Applies `map` to every source pixel, then averages 2x2 blocks.
    pub fn half(src: View<'_>, map: impl Fn([f32; 4]) -> [f32; 4]) -> Self {
        let (w, h) = (src.w.div_ceil(2), src.h.div_ceil(2));
        let mut data = vec![0.0f32; w * h * 4];
        for (i, out) in data.chunks_exact_mut(4).enumerate() {
            let (x, y) = ((i % w) * 2, (i / w) * 2);
            for (dx, dy) in [(0, 0), (1, 0), (0, 1), (1, 1)] {
                let p = map(src.pixel((x + dx) as i32, (y + dy) as i32, SampleMode::Clamp));
                for c in 0..4 {
                    out[c] += p[c] * 0.25;
                }
            }
        }
        Self { data, w, h }
    }

    pub fn view(&self) -> View<'_> {
        View {
            data: &self.data,
            w: self.w,
            h: self.h,
        }
    }

    pub fn blur(&mut self, radius: usize, passes: u32) {
        let mut scratch = Vec::new();
        blur_rgba(&mut self.data, &mut scratch, self.w, self.h, radius, passes);
    }

    /// Looks up a half layer at a full-resolution pixel position.
    #[inline]
    pub fn at_full(&self, x: f32, y: f32) -> [f32; 4] {
        self.view()
            .bilinear((x - 0.5) * 0.5, (y - 0.5) * 0.5, SampleMode::Clamp)
    }

    #[inline]
    pub fn channel_at_full(&self, x: f32, y: f32, k: usize) -> f32 {
        self.view()
            .channel((x - 0.5) * 0.5, (y - 0.5) * 0.5, k, SampleMode::Clamp)
    }
}
