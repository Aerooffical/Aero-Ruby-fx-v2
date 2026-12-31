/// Rec.709 luminance.
#[inline]
pub fn luma(r: f32, g: f32, b: f32) -> f32 {
    0.2126 * r + 0.7152 * g + 0.0722 * b
}

#[inline]
pub fn mix(a: f32, b: f32, t: f32) -> f32 {
    a + (b - a) * t
}

#[inline]
pub fn smoothstep(lo: f32, hi: f32, x: f32) -> f32 {
    let t = ((x - lo) / (hi - lo).max(1.0e-6)).clamp(0.0, 1.0);
    t * t * (3.0 - 2.0 * t)
}

/// ACES filmic tone curve (Narkowicz fit).
#[inline]
pub fn aces(x: f32) -> f32 {
    let x = x.max(0.0);
    ((x * (2.51 * x + 0.03)) / (x * (2.43 * x + 0.59) + 0.14)).clamp(0.0, 1.0)
}

/// Straight colour of a premultiplied pixel.
#[inline]
pub fn unpremultiply(p: [f32; 4]) -> [f32; 3] {
    if p[3] > 1.0e-6 {
        [p[0] / p[3], p[1] / p[3], p[2] / p[3]]
    } else {
        [0.0; 3]
    }
}

/// Keeps the part of a premultiplied pixel brighter than `threshold`.
#[inline]
pub fn highlight(p: [f32; 4], threshold: f32, knee: f32) -> [f32; 4] {
    let [r, g, b] = unpremultiply(p);
    let weight = smoothstep(threshold - knee, threshold + knee, luma(r, g, b));
    p.map(|v| v * weight)
}

/// Screens `glow` over a premultiplied pixel and grows alpha to cover it.
#[inline]
pub fn screen_add(pixel: &mut [f32], glow: [f32; 3]) {
    let mut peak = 0.0f32;
    for c in 0..3 {
        let g = glow[c].clamp(0.0, 1.0);
        pixel[c] += g * (1.0 - pixel[c]).max(0.0);
        peak = peak.max(g);
    }
    pixel[3] += peak * (1.0 - pixel[3]).max(0.0);
}

fn hue([r, g, b]: [f32; 3], max: f32, spread: f32) -> f32 {
    if spread <= 0.0 {
        0.0
    } else if max == r {
        ((g - b) / spread).rem_euclid(6.0) / 6.0
    } else if max == g {
        ((b - r) / spread + 2.0) / 6.0
    } else {
        ((r - g) / spread + 4.0) / 6.0
    }
}

/// RGB to HSV, all components 0..1.
pub fn rgb_to_hsv([r, g, b]: [f32; 3]) -> [f32; 3] {
    let max = r.max(g).max(b);
    let spread = max - r.min(g).min(b);
    let sat = if max > 0.0 { spread / max } else { 0.0 };
    [hue([r, g, b], max, spread), sat, max]
}

pub fn hsv_to_rgb([h, s, v]: [f32; 3]) -> [f32; 3] {
    let channel = |n: f32| {
        let k = (n + h * 6.0).rem_euclid(6.0);
        v - v * s * k.min(4.0 - k).clamp(0.0, 1.0)
    };
    [channel(5.0), channel(3.0), channel(1.0)]
}

/// RGB to HSL, all components 0..1.
pub fn rgb_to_hsl([r, g, b]: [f32; 3]) -> [f32; 3] {
    let max = r.max(g).max(b);
    let min = r.min(g).min(b);
    let light = (max + min) * 0.5;
    let spread = max - min;
    let room = 1.0 - (2.0 * light - 1.0).abs();
    let sat = if room > 1.0e-6 { spread / room } else { 0.0 };
    [hue([r, g, b], max, spread), sat, light]
}

pub fn hsl_to_rgb([h, s, l]: [f32; 3]) -> [f32; 3] {
    let a = s * l.min(1.0 - l);
    let channel = |n: f32| {
        let k = (n + h * 12.0).rem_euclid(12.0);
        l - a * (k - 3.0).min(9.0 - k).clamp(-1.0, 1.0)
    };
    [channel(0.0), channel(8.0), channel(4.0)]
}

/// Deterministic noise in 0..1 from three integers.
#[inline]
pub fn hash01(x: u32, y: u32, z: u32) -> f32 {
    let mut h = x.wrapping_mul(0x8DA6_B343)
        ^ y.wrapping_mul(0xD816_3841)
        ^ z.wrapping_mul(0xCB1A_B31F);
    h ^= h >> 16;
    h = h.wrapping_mul(0x7FEB_352D);
    h ^= h >> 15;
    h = h.wrapping_mul(0x846C_A68B);
    h ^= h >> 16;
    (h >> 8) as f32 / 16_777_216.0
}

/// Smooth 1D value noise in -1..1.
pub fn value_noise(t: f32, seed: u32) -> f32 {
    let cell = t.floor();
    let f = t - cell;
    let i = cell as i32 as u32;
    let a = hash01(i, seed, 0);
    let b = hash01(i.wrapping_add(1), seed, 0);
    mix(a, b, f * f * (3.0 - 2.0 * f)) * 2.0 - 1.0
}
