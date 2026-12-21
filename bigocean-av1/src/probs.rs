//! Probability tables (registers 0x0f4 in, 0x0fc out).
use cros_codecs::codec::av1::parser::FrameHeaderObu;

pub const SIZE: usize = 0x2fe0;
/// Motion vector probabilities; intra frames have those of intra block copy there.
const MV: std::ops::Range<usize> = 0x890..0x91a;
static DEFAULT: &[u8] = include_bytes!("../tables/cdf.bin");
static NDVC: &[u8] = include_bytes!("../tables/ndvc.bin");

#[derive(Clone)]
pub struct Probs {
    main: Vec<u8>,
    ndvc: Vec<u8>,
}

impl Probs {
    pub fn default_for(base_q_idx: u32) -> Self {
        let i = match base_q_idx { 0..=20 => 0, 21..=60 => 1, 61..=120 => 2, _ => 3 };
        Probs { main: DEFAULT[i * SIZE..][..SIZE].to_vec(), ndvc: NDVC.to_vec() }
    }

    pub fn write(&self, h: &FrameHeaderObu, mem: &mut [u8]) {
        mem[..SIZE].copy_from_slice(&self.main);
        if h.frame_is_intra { mem[MV].copy_from_slice(&self.ndvc); }
    }

    /// Take over the adapted probabilities after the frame.
    pub fn read(&mut self, h: &FrameHeaderObu, mem: &[u8]) {
        if h.disable_frame_end_update_cdf { return; }
        let mv = self.main[MV].to_vec();
        self.main.copy_from_slice(&mem[..SIZE]);
        if h.frame_is_intra {
            self.main[MV].copy_from_slice(&mv);
            self.ndvc.copy_from_slice(&mem[MV]);
        }
    }
}
