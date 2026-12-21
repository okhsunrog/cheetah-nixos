//! AV1 frames of an IVF file, with the reference state the decoder needs.
use anyhow::{Result, anyhow, bail};
use cros_codecs::codec::av1::parser::*;
use std::rc::Rc;

/// What later frames need to know about a decoded one.
#[derive(Clone, Default, Debug)]
pub struct RefFrame {
    pub order_hint: u32,
    /// Order hints of the frame's own references, LAST to ALTREF.
    pub ref_hints: [u32; 7],
    pub upscaled_width: u32,
    pub width: u32,
    pub height: u32,
    pub intra: bool,
}

pub struct Frame {
    pub seq: Rc<SequenceHeaderObu>,
    pub hdr: FrameHeaderObu,
    /// References LAST to ALTREF; empty for intra frames.
    pub refs: Vec<RefFrame>,
    /// Tile data: offset in the temporal unit and size, by tile number.
    pub tiles: Vec<(usize, usize)>,
}

/// What to do for a part of a temporal unit, in order.
pub enum Event {
    Decode(Box<Frame>),
    /// Show the frame in a slot again; with `true` it is a key frame and fills all slots.
    Show(usize, bool),
}

/// Temporal units of an IVF file.
pub fn ivf(data: &[u8]) -> Result<Vec<&[u8]>> {
    if data.get(..4) != Some(b"DKIF") { bail!("not an IVF file"); }
    let (mut v, mut p) = (vec![], 32);
    while p + 12 <= data.len() {
        let n = u32::from_le_bytes(data[p..p + 4].try_into()?) as usize;
        v.push(data.get(p + 12..p + 12 + n).ok_or_else(|| anyhow!("truncated IVF"))?);
        p += 12 + n;
    }
    Ok(v)
}

#[derive(Default)]
pub struct Stream {
    parser: Parser,
    seq: Option<Rc<SequenceHeaderObu>>,
    dpb: [Option<RefFrame>; 8],
}

impl Stream {
    pub fn unit(&mut self, tu: &[u8]) -> Result<Vec<Event>> {
        let (mut out, mut cur, mut pos): (Vec<Event>, Option<Frame>, usize) = (vec![], None, 0);
        while pos < tu.len() {
            let obu = match self.parser.read_obu(&tu[pos..]).map_err(|e| anyhow!(e))? {
                ObuAction::Process(o) => o,
                ObuAction::Drop(n) => { pos += n as usize; continue; }
            };
            let used = obu.bytes_used;
            // The parser's tile offsets count from the tile group, which ends with the OBU.
            let end = pos + used;
            match self.parser.parse_obu(obu).map_err(|e| anyhow!(e))? {
                ParsedObu::SequenceHeader(s) => self.seq = Some(s),
                ParsedObu::FrameHeader(h) => {
                    if h.show_existing_frame { out.push(Event::Show(h.frame_to_show_map_idx as usize, h.frame_type == FrameType::KeyFrame)); }
                    cur = self.begin(h)?;
                }
                ParsedObu::Frame(f) => {
                    cur = self.begin(f.header)?;
                    self.tiles(&mut cur, &f.tile_group, end)?;
                }
                ParsedObu::TileGroup(g) => self.tiles(&mut cur, &g, end)?,
                _ => {}
            }
            if cur.as_ref().is_some_and(|f| f.tiles.len() as u32 == f.hdr.tile_info.tile_cols * f.hdr.tile_info.tile_rows) {
                let f = cur.take().unwrap();
                self.finish(&f.hdr, &f.refs)?;
                out.push(Event::Decode(Box::new(f)));
            }
            pos += used;
        }
        Ok(out)
    }

    fn begin(&mut self, hdr: FrameHeaderObu) -> Result<Option<Frame>> {
        if hdr.show_existing_frame {
            self.parser.ref_frame_update(&hdr).map_err(|e| anyhow!(e))?;
            if hdr.frame_type == FrameType::KeyFrame {
                let f = self.dpb[hdr.frame_to_show_map_idx as usize].clone();
                self.dpb = std::array::from_fn(|_| f.clone());
            }
            return Ok(None);
        }
        let refs = if hdr.frame_is_intra { vec![] } else {
            hdr.ref_frame_idx.iter().map(|&i| self.dpb[i as usize].clone().ok_or_else(|| anyhow!("missing reference"))).collect::<Result<_>>()?
        };
        Ok(Some(Frame { seq: self.seq.clone().ok_or_else(|| anyhow!("no sequence header"))?, hdr, refs, tiles: vec![] }))
    }

    fn tiles(&self, cur: &mut Option<Frame>, g: &TileGroupObu, end: usize) -> Result<()> {
        let start = end - g.obu.as_ref().len();
        let f = cur.as_mut().ok_or_else(|| anyhow!("tile group without a frame"))?;
        f.tiles.extend(g.tiles.iter().map(|t| (start + t.tile_offset as usize, t.tile_size as usize)));
        Ok(())
    }

    fn finish(&mut self, h: &FrameHeaderObu, refs: &[RefFrame]) -> Result<()> {
        self.parser.ref_frame_update(h).map_err(|e| anyhow!(e))?;
        let f = RefFrame {
            order_hint: h.order_hint,
            ref_hints: std::array::from_fn(|i| refs.get(i).map_or(0, |r| r.order_hint)),
            upscaled_width: h.upscaled_width, width: h.frame_width, height: h.frame_height, intra: h.frame_is_intra,
        };
        for (i, d) in self.dpb.iter_mut().enumerate() {
            if h.refresh_frame_flags >> i & 1 != 0 { *d = Some(f.clone()); }
        }
        Ok(())
    }
}
