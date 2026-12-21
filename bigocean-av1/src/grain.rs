//! Film grain buffer (register 0x21c): three scaling tables, then the noise blocks of the
//! three planes. After section 7.18.3 of the AV1 specification.
use cros_codecs::codec::av1::parser::FilmGrainParams;

pub const SIZE: usize = 768 + 2 * (64 * 64 + 32 * 64);
static GAUSSIAN: &[u8] = include_bytes!("../tables/gaussian.bin");

fn round(v: i32, n: i32) -> i32 {
    if n == 0 { v } else { (v + (1 << (n - 1))) >> n }
}

struct Random(u16);
impl Random {
    fn gaussian(&mut self, shift: i32) -> i32 {
        let r = self.0;
        let bit = (r ^ r >> 1 ^ r >> 3 ^ r >> 12) & 1;
        self.0 = r >> 1 | bit << 15;
        let i = (self.0 >> 5) as usize & 2047;
        round(i16::from_le_bytes([GAUSSIAN[2 * i], GAUSSIAN[2 * i + 1]]) as i32, shift)
    }
}

fn scaling(values: &[u8], scale: &[u8], lut: &mut [u8]) {
    let Some(n) = values.len().checked_sub(1) else { return lut.fill(0) };
    lut[..values[0] as usize].fill(scale[0]);
    for p in 0..n {
        let (dx, dy) = (values[p + 1] as i32 - values[p] as i32, scale[p + 1] as i32 - scale[p] as i32);
        let delta = if dx != 0 { dy * ((65536 + (dx >> 1)) / dx) } else { 0 };
        for x in 0..dx { lut[(values[p] as i32 + x) as usize] = (scale[p] as i32 + ((x * delta + 32768) >> 16)) as u8; }
    }
    lut[values[n] as usize..].fill(scale[n]);
}

pub fn write(g: &FilmGrainParams, bit_depth: i32, mem: &mut [u8]) {
    let (ny, ncb, ncr) = (g.num_y_points as usize, g.num_cb_points as usize, g.num_cr_points as usize);
    let (luts, noise) = mem[..SIZE].split_at_mut(768);
    let (y, c) = luts.split_at_mut(256);
    let (cb, cr) = c.split_at_mut(256);
    scaling(&g.point_y_value[..ny], &g.point_y_scaling[..ny], y);
    if g.chroma_scaling_from_luma {
        cb.copy_from_slice(y);
        cr.copy_from_slice(y);
    } else {
        scaling(&g.point_cb_value[..ncb], &g.point_cb_scaling[..ncb], cb);
        scaling(&g.point_cr_value[..ncr], &g.point_cr_scaling[..ncr], cr);
    }

    let shift = 12 - bit_depth + g.grain_scale_shift as i32;
    let (lag, ar_shift) = (g.ar_coeff_lag as i32, g.ar_coeff_shift_minus_6 as i32 + 6);
    let center = 128 << (bit_depth - 8);
    let clamp = |v: i32| v.clamp(-center, center - 1);
    let taps: Vec<(i32, i32)> = (-lag..=0).flat_map(|r| (-lag..=lag).map(move |c| (r, c))).take_while(|&t| t != (0, 0)).collect();
    let co = |v: u8| v as i32 - 128;

    let mut l = vec![[0i32; 82]; 73];
    if ny > 0 {
        let mut r = Random(g.grain_seed);
        for v in l.iter_mut().flatten() { *v = r.gaussian(shift); }
        for i in 3..73usize {
            for j in 3..79usize {
                let s: i32 = taps.iter().enumerate().map(|(k, &(r, c))| co(g.ar_coeffs_y_plus_128[k]) * l[(i as i32 + r) as usize][(j as i32 + c) as usize]).sum();
                l[i][j] = clamp(l[i][j] + round(s, ar_shift));
            }
        }
    }
    let chroma = |points: usize, plane: u16, coeffs: &[u8]| {
        let mut b = vec![[0i32; 44]; 38];
        if points == 0 && !g.chroma_scaling_from_luma { return b; }
        let mut r = Random(g.grain_seed ^ ((plane * 37 + 178) & 255) << 8 ^ ((plane * 173 + 105) & 255));
        for v in b.iter_mut().flatten() { *v = r.gaussian(shift); }
        for i in 3..38usize {
            for j in 3..41usize {
                let mut s: i32 = taps.iter().enumerate().map(|(k, &(r, c))| co(coeffs[k]) * b[(i as i32 + r) as usize][(j as i32 + c) as usize]).sum();
                if ny > 0 {
                    let (y, x) = (2 * i - 3, 2 * j - 3);
                    s += co(coeffs[taps.len()]) * round(l[y][x] + l[y][x + 1] + l[y + 1][x] + l[y + 1][x + 1], 2);
                }
                b[i][j] = clamp(b[i][j] + round(s, ar_shift));
            }
        }
        b
    };
    let cb = chroma(ncb, 7, &g.ar_coeffs_cb_plus_128);
    let cr = chroma(ncr, 11, &g.ar_coeffs_cr_plus_128);

    let mut out = noise.chunks_exact_mut(2);
    let mut put = |v: i32| out.next().unwrap().copy_from_slice(&(v as i16).to_le_bytes());
    for r in &l[9..73] { r[9..73].iter().for_each(|&v| put(v)); }
    for c in [cb, cr] { for r in &c[6..38] { r[6..38].iter().for_each(|&v| put(v)); } }
}
