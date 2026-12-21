//! `PdecSwRegs`: the reference decompressor's bit-packed descriptor in memory (register 0x1b4).

pub const SIZE: usize = 496;
/// 64-bit addresses: 7 references for each of the 3 stream planes, then for each of the 3 header
/// planes.
pub const ADDRS: usize = 42;

/// Position of the low 32 bits; the high ones are the 32 bits before.
pub fn addr_bit(i: usize) -> usize {
    60 + 64 * i
}

pub fn get(d: &[u8], bit: usize, width: usize) -> u32 {
    (0..width).fold(0, |v, i| v | ((d[(bit + i) / 8] >> ((bit + i) % 8) & 1) as u32) << i)
}

pub fn set(d: &mut [u8], bit: usize, width: usize, val: u32) {
    for i in 0..width {
        let m = 1 << ((bit + i) % 8);
        let b = &mut d[(bit + i) / 8];
        *b = if val >> i & 1 != 0 { *b | m } else { *b & !m };
    }
}

/// A reference as the decompressor sees it.
#[derive(Clone, Copy, Default)]
pub struct Ref {
    pub data: u32,
    pub header: u32,
    pub width: u32,
    pub height: u32,
    pub modes: crate::frame::Modes,
}

/// Bytes of the luma and of one chroma plane of a compressed frame.
pub fn plane_sizes(width: u32, height: u32) -> (u32, u32) {
    let (w, h) = (width.next_multiple_of(8), height.next_multiple_of(8));
    (w.div_ceil(64) * (h / 4) * 384, (w / 2).div_ceil(32) * (h / 2).div_ceil(4) * 192)
}

pub fn build(refs: &[Ref; 7], hbd: bool, intrabc: bool) -> [u8; SIZE] {
    let mut d = [0; SIZE];
    // Constant in every capture: enable, ids and modes of the block.
    for (b, w, v) in [(0, 10, 938), (10, 1, 1), (15, 5, 6), (20, 5, 2), (25, 1, 1), (26, 2, 1)] { set(&mut d, b, w, v); }
    for (i, r) in refs.iter().enumerate() {
        let (y, c) = plane_sizes(r.width, r.height);
        for (p, a) in [r.data, r.data + y, r.data + y + c, r.header, r.header, r.header].into_iter().enumerate() {
            set(&mut d, addr_bit(7 * p + i), 32, a);
        }
        let (w, h) = (r.width.next_multiple_of(8), r.height.next_multiple_of(8));
        set(&mut d, 2716 + 28 * i, 14, w);
        set(&mut d, 2730 + 28 * i, 14, h);
        for p in 0..2 {
            set(&mut d, 2912 + 182 * p + 26 * i, 13, w / 2);
            set(&mut d, 2925 + 182 * p + 26 * i, 13, h / 2);
        }
        for m in 0..8 {
            set(&mut d, 3276 + 72 * i + 3 * m, 3, r.modes.0[m] as u32);
            for p in 1..3 { set(&mut d, 3276 + 72 * i + 24 * p + 3 * m, 3, r.modes.0[8 + m] as u32); }
        }
    }
    // Constant again
    for b in [3785, 3788, 3861] { set(&mut d, b, 1, 1); }
    set(&mut d, 3858, 1, hbd as u32);
    set(&mut d, 3879, 1, intrabc as u32);
    d
}
