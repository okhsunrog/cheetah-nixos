//! The register image: 0x550 bytes, fields addressed as `reg[bit + width]`.

pub const SIZE: usize = 0x550;

/// Registers with the low half of a bus address; the high half is the register before.
pub const ADDR_FIRST: usize = 0x2c;
pub const ADDR_LAST: usize = 0x264;

#[derive(Clone, PartialEq, Eq)]
pub struct Regs(pub [u32; SIZE / 4]);

impl Default for Regs {
    fn default() -> Self {
        Regs([0; SIZE / 4])
    }
}

impl Regs {
    pub fn from_bytes(b: &[u8]) -> Self {
        assert_eq!(b.len(), SIZE);
        let mut r = Regs::default();
        for (w, c) in r.0.iter_mut().zip(b.chunks_exact(4)) {
            *w = u32::from_le_bytes(c.try_into().unwrap());
        }
        r
    }

    pub fn get(&self, reg: usize, bit: u32, width: u32) -> u32 {
        let lo = self.0[reg / 4] as u64;
        let hi = self.0.get(reg / 4 + 1).copied().unwrap_or(0) as u64;
        ((lo | hi << 32) >> bit & ((1 << width) - 1)) as u32
    }

    /// Set a field, which may continue in the next register. `val` is cut to `width` bits, so
    /// negative numbers can be passed as `v as u32`.
    pub fn set(&mut self, reg: usize, bit: u32, width: u32, val: u32) {
        let mask = ((1u64 << width) - 1) << bit;
        let v = ((val as u64) << bit) & mask;
        let i = reg / 4;
        self.0[i] = self.0[i] & !(mask as u32) | v as u32;
        if mask >> 32 != 0 {
            self.0[i + 1] = self.0[i + 1] & !((mask >> 32) as u32) | (v >> 32) as u32;
        }
    }

    pub fn addr_regs() -> impl Iterator<Item = usize> {
        (ADDR_FIRST..=ADDR_LAST).step_by(8)
    }
}
