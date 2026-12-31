/// What sampling does outside the frame.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum SampleMode {
    Clamp,
    Mirror,
    Wrap,
}

impl SampleMode {
    /// 0 = clamp, 1 = mirror, 2 = wrap.
    pub fn from_param(value: f32) -> Self {
        match value.round() as i32 {
            0 => Self::Clamp,
            2 => Self::Wrap,
            _ => Self::Mirror,
        }
    }
}

#[inline]
fn resolve(i: i32, n: i32, mode: SampleMode) -> usize {
    if (0..n).contains(&i) {
        return i as usize;
    }
    let inside = match mode {
        SampleMode::Clamp => i.clamp(0, n - 1),
        SampleMode::Wrap => i.rem_euclid(n),
        SampleMode::Mirror => {
            let m = i.rem_euclid(2 * n);
            if m < n {
                m
            } else {
                2 * n - 1 - m
            }
        }
    };
    inside as usize
}

fn catmull_rom(t: f32) -> [f32; 4] {
    let t2 = t * t;
    let t3 = t2 * t;
    [
        -0.5 * t3 + t2 - 0.5 * t,
        1.5 * t3 - 2.5 * t2 + 1.0,
        -1.5 * t3 + 2.0 * t2 + 0.5 * t,
        0.5 * t3 - 0.5 * t2,
    ]
}

/// Read-only view of a non-empty RGBA `f32` image.
/// Pixel centres sit on integer coordinates.
#[derive(Clone, Copy)]
pub struct View<'a> {
    pub data: &'a [f32],
    pub w: usize,
    pub h: usize,
}

impl View<'_> {
    #[inline]
    pub fn pixel(&self, x: i32, y: i32, mode: SampleMode) -> [f32; 4] {
        let at = (resolve(y, self.h as i32, mode) * self.w + resolve(x, self.w as i32, mode)) * 4;
        let p = &self.data[at..at + 4];
        [p[0], p[1], p[2], p[3]]
    }

    /// Offsets of the four neighbours and the blend fractions.
    #[inline]
    fn corners(&self, x: f32, y: f32, mode: SampleMode) -> ([usize; 4], f32, f32) {
        let x = x.clamp(-1.0e6, 1.0e6);
        let y = y.clamp(-1.0e6, 1.0e6);
        let (fx, fy) = (x.floor(), y.floor());
        let (ix, iy) = (fx as i32, fy as i32);
        let (w, h) = (self.w as i32, self.h as i32);
        let x0 = resolve(ix, w, mode);
        let x1 = resolve(ix + 1, w, mode);
        let y0 = resolve(iy, h, mode) * self.w;
        let y1 = resolve(iy + 1, h, mode) * self.w;
        (
            [(y0 + x0) * 4, (y0 + x1) * 4, (y1 + x0) * 4, (y1 + x1) * 4],
            x - fx,
            y - fy,
        )
    }

    #[inline]
    pub fn bilinear(&self, x: f32, y: f32, mode: SampleMode) -> [f32; 4] {
        let (at, tx, ty) = self.corners(x, y, mode);
        let a = &self.data[at[0]..at[0] + 4];
        let b = &self.data[at[1]..at[1] + 4];
        let c = &self.data[at[2]..at[2] + 4];
        let d = &self.data[at[3]..at[3] + 4];
        std::array::from_fn(|k| {
            let top = a[k] + (b[k] - a[k]) * tx;
            let bottom = c[k] + (d[k] - c[k]) * tx;
            top + (bottom - top) * ty
        })
    }

    /// Bilinear lookup of one channel.
    #[inline]
    pub fn channel(&self, x: f32, y: f32, k: usize, mode: SampleMode) -> f32 {
        let (at, tx, ty) = self.corners(x, y, mode);
        let a = self.data[at[0] + k];
        let b = self.data[at[1] + k];
        let c = self.data[at[2] + k];
        let d = self.data[at[3] + k];
        let top = a + (b - a) * tx;
        let bottom = c + (d - c) * tx;
        top + (bottom - top) * ty
    }

    /// Catmull-Rom lookup, with negative ringing clipped.
    pub fn bicubic(&self, x: f32, y: f32, mode: SampleMode) -> [f32; 4] {
        let x = x.clamp(-1.0e6, 1.0e6);
        let y = y.clamp(-1.0e6, 1.0e6);
        let (fx, fy) = (x.floor(), y.floor());
        let wx = catmull_rom(x - fx);
        let wy = catmull_rom(y - fy);
        let mut sum = [0.0f32; 4];
        for j in 0..4 {
            for i in 0..4 {
                let p = self.pixel(fx as i32 - 1 + i as i32, fy as i32 - 1 + j as i32, mode);
                for c in 0..4 {
                    sum[c] += p[c] * wx[i] * wy[j];
                }
            }
        }
        sum.map(|v| v.max(0.0))
    }
}
