//! A complete decoder on top of the bring-up driver.
use crate::dev::{Buffer, Device};
use crate::frame::{self, Modes, Output};
use crate::probs::{self, Probs};
use crate::stream::{Event, Frame, Stream};
use crate::{grain, pdec};
use anyhow::{Context, Result, anyhow, bail};
use cros_codecs::codec::av1::parser::BitDepth;
use std::collections::HashMap;
use std::rc::Rc;

/// Reference addresses: compressed data, then twice the header buffer, 8 bytes apart.
const REF: [usize; 7] = [0x74, 0x8c, 0xa4, 0x1bc, 0x1d4, 0x1ec, 0x204];
/// Motion vectors of the projected references.
const MOTION: [usize; 3] = [0x114, 0x224, 0x22c];

/// A decoded frame.
pub struct Picture {
    out: Buffer,
    data: Buffer,
    header: Buffer,
    motion: Buffer,
    modes: Modes,
    probs: Probs,
    pub width: u32,
    pub height: u32,
    pub hbd: bool,
    pub mono: bool,
    stride: usize,
}

impl Picture {
    /// Planar 4:2:0 as `aomdec --rawvideo --i420` writes it.
    pub fn i420(&self) -> Vec<u8> {
        let b = if self.hbd { 2 } else { 1 };
        let (w, h) = (self.width as usize, self.height as usize);
        let (cw, ch) = (w.div_ceil(2), h.div_ceil(2));
        let uv = self.stride * h.next_multiple_of(16);
        self.out.read(|m| {
            let mut o = Vec::with_capacity(b * (w * h + 2 * cw * ch));
            let mut put = |p: &[u8]| if b == 2 { o.extend_from_slice(&(u16::from_le_bytes([p[0], p[1]]) >> 6).to_le_bytes()) } else { o.push(p[0]) };
            for y in 0..h { m[y * self.stride..][..w * b].chunks_exact(b).for_each(&mut put); }
            for c in 0..2 {
                for y in 0..ch { m[uv + y * self.stride..][..2 * cw * b].chunks_exact(2 * b).for_each(|p| put(&p[c * b..])); }
            }
            o
        })
    }
}

/// Buffers with a size that does not depend on the frame.
struct Work {
    /// Column buffers of the engine
    main: Buffer,
    probs_in: Buffer,
    probs_out: Buffer,
    tiles: Buffer,
    motion: Buffer,
    descr: Buffer,
    grain: Buffer,
    /// Used with an output only
    post: Buffer,
    /// Registers and offsets of the ones only the hardware uses
    other: Vec<(Buffer, &'static [(usize, u32)])>,
}

pub struct Decoder {
    pub dev: Device,
    stream: Stream,
    slots: [Option<Rc<Picture>>; 8],
    work: Work,
    filter: Option<Buffer>,
    input: Option<Buffer>,
    free: HashMap<usize, Vec<Buffer>>,
    modes: Modes,
    pub hw_time: std::time::Duration,
}

impl Decoder {
    pub fn new() -> Result<Self> {
        Self::with(Device::open()?)
    }

    pub fn with(dev: Device) -> Result<Self> {
        let other: [(usize, &'static [(usize, u32)]); 4] = [
            (0x3300, &[(0x18c, 0), (0x194, 0x1100)]), (0x8800, &[(0x19c, 0)]), (0x2000, &[(0x1a4, 0)]),
            (0x66000, &[(0x154, 0)]), 
        ];
        let work = Work {
            main: dev.alloc(0x50c000)?, probs_in: dev.alloc(probs::SIZE)?, probs_out: dev.alloc(probs::SIZE)?,
            tiles: dev.alloc(0x1000)?, motion: dev.alloc(0x1000)?, descr: dev.alloc(0x1000)?, grain: dev.alloc(grain::SIZE)?, post: dev.alloc(0x44000)?,
            other: other.into_iter().map(|(n, r)| Ok((dev.alloc(n)?, r))).collect::<Result<_>>()?,
        };
        Ok(Decoder { dev, stream: Stream::default(), slots: Default::default(), work, filter: None, input: None, free: HashMap::new(), modes: Modes::default(), hw_time: Default::default() })
    }

    fn take(&mut self, len: usize) -> Result<Buffer> {
        let len = len.next_multiple_of(4096);
        match self.free.get_mut(&len).and_then(Vec::pop) { Some(b) => Ok(b), None => self.dev.alloc(len) }
    }

    fn release(&mut self, p: Rc<Picture>) {
        if let Ok(p) = Rc::try_unwrap(p) {
            for b in [p.out, p.data, p.header, p.motion] { self.free.entry(b.len).or_default().push(b); }
        }
    }

    fn store(&mut self, mask: u32, p: &Rc<Picture>) {
        for i in 0..8 {
            if mask >> i & 1 != 0 {
                if let Some(old) = self.slots[i].replace(p.clone()) { self.release(old); }
            }
        }
    }

    /// Decode a temporal unit; `show` gets the frames to display.
    pub fn unit(&mut self, tu: &[u8], mut show: impl FnMut(&Picture)) -> Result<()> {
        let events = self.stream.unit(tu)?;
        if self.input.as_ref().is_none_or(|b| b.len < tu.len() + 64) {
            if let Some(b) = self.input.take() { self.dev.free(b)?; }
            self.input = Some(self.dev.alloc((tu.len() + 64) * 3 / 2)?);
        }
        self.input.as_mut().unwrap().write(|m| m[..tu.len()].copy_from_slice(tu));
        for e in events {
            match e {
                Event::Show(i, key) => {
                    let p = self.slots[i].clone().ok_or_else(|| anyhow!("no frame to show"))?;
                    show(&p);
                    if key { self.store(0xff, &p); }
                    self.release(p);
                }
                Event::Decode(f) => {
                    let p = Rc::new(self.frame(&f)?);
                    if f.hdr.show_frame { show(&p); }
                    self.store(f.hdr.refresh_frame_flags, &p);
                    self.release(p);
                }
            }
        }
        Ok(())
    }

    fn frame(&mut self, f: &Frame) -> Result<Picture> {
        let h = &f.hdr;
        let (w, ht, hbd) = (h.upscaled_width, h.frame_height, f.seq.bit_depth != BitDepth::Depth8);
        let (w64, h64) = (w.div_ceil(64) as usize, ht.div_ceil(64) as usize);
        let stride = (64 * w64) << hbd as usize;
        let luma = stride * ht.next_multiple_of(16) as usize;
        let refs: Vec<Rc<Picture>> = if h.frame_is_intra { vec![] } else {
            h.ref_frame_idx.iter().map(|&i| self.slots[i as usize].clone().context("missing reference")).collect::<Result<_>>()?
        };
        let prev = refs.get(h.primary_ref_frame as usize);
        let mut pic = Picture {
            out: self.take(luma * 3 / 2)?,
            data: self.take(w64 * h64 * 0x2400)?,
            header: self.take((w64 * 8).next_multiple_of(64) * h64 * 32)?,
            motion: self.take(w64 * h64 * 0x400)?,
            modes: self.modes,
            probs: prev.map_or_else(|| Probs::default_for(h.quantization_params.base_q_idx), |p| p.probs.clone()),
            width: w, height: ht, hbd, mono: f.seq.color_config.mono_chrome, stride,
        };
        if h.frame_is_intra { pic.motion.write(|m| m.fill(0)); }

        let (mut r, unused) = frame::build(f, Output::default());
        self.modes.write(&mut r);
        let use_motion = r.get(0x41c, 10, 3);
        let use_segment_map = r.get(0x41c, 13, 1) != 0;
        let mut a = |reg: usize, v: u32| r.0[reg / 4] = v;

        // Input
        let input = self.input.as_ref().unwrap().iova + f.tiles[0].0 as u32;
        let end = f.tiles.iter().map(|t| t.0 + t.1).max().unwrap() - f.tiles[0].0;
        a(0x3c, input & !31);
        a(0x384, (input & 31) << 2 | (end as u32 + (input & 31)) << 7);
        let t = frame::tiles(f);
        self.work.tiles.write(|m| { let n = t.len().min(m.len()); m[..n].copy_from_slice(&t[..n]) });
        a(0x134, self.work.tiles.iova);
        pic.probs.write_to(&mut self.work.probs_in, h);
        a(0xf4, self.work.probs_in.iova);
        a(0xfc, self.work.probs_out.iova);
        self.work.motion.write(|m| m[..224].copy_from_slice(&frame::global_motion(f)));
        a(0x164, self.work.motion.iova);

        // Output
        a(0xbc, pic.data.iova);
        a(0xc4, pic.header.iova);
        a(0xe4, pic.header.iova);
        a(0x11c, pic.motion.iova);
        let output = h.show_frame || h.showable_frame;
        if output {
            a(0x16c, pic.out.iova);
            a(0x174, pic.out.iova + luma as u32);
            a(0x17c, pic.out.iova + (luma + luma / 4) as u32);
            a(0x184, self.work.post.iova);
        }

        // Work buffers
        a(0x13c, self.work.main.iova);
        a(0x2c, self.work.main.iova + 0x66000);
        for (b, regs) in &self.work.other { for &(reg, off) in *regs { a(reg, b.iova + off); } }
        if h.tile_info.tile_cols_log2 > 0 {
            let n = ((ht as usize + 63) >> 2 & !15) * 0xa0;
            if self.filter.as_ref().is_none_or(|b| b.len < n) {
                if let Some(b) = self.filter.take() { self.dev.free(b)?; }
                self.filter = Some(self.dev.alloc(n)?);
            }
            let v = self.filter.as_ref().unwrap().iova;
            a(0x104, v);
            a(0x10c, v);
        }

        // References
        if !refs.is_empty() || h.allow_intrabc {
            let d: [pdec::Ref; 7] = std::array::from_fn(|i| {
                let p = refs.get(i).map_or(&pic, |p| p);
                for (k, v) in [p.data.iova, p.header.iova, p.header.iova].into_iter().enumerate() { a(REF[i] + 8 * k, v); }
                pdec::Ref { data: p.data.iova, header: p.header.iova, width: p.width, height: p.height, modes: p.modes }
            });
            self.work.descr.write(|m| m[..pdec::SIZE].copy_from_slice(&pdec::build(&d, hbd, h.allow_intrabc)));
            a(0x1b4, self.work.descr.iova);
            a(MOTION[0], refs.first().map_or(pic.motion.iova, |p| p.motion.iova));
        }
        for (k, &i) in frame::motion_field_refs(f).iter().enumerate() {
            if use_motion >> k & 1 != 0 { a(MOTION[k], refs[i].motion.iova); }
        }
        // The segment map is stored with the motion vectors.
        if let Some(p) = prev.filter(|_| use_segment_map) { a(0x234, p.motion.iova); }

        let g = &h.film_grain_params;
        if f.seq.film_grain_params_present && g.apply_grain && output {
            self.work.grain.write(|m| grain::write(g, if hbd { 10 } else { 8 }, m));
            a(0x21c, self.work.grain.iova);
        }

        let t = std::time::Instant::now();
        self.dev.run(&mut r, &unused).with_context(|| format!("decode, status {:#x}", r.0[2]))?;
        self.hw_time += t.elapsed();
        if r.0[2] & 0x2c != 0 { bail!("decode error, status {:#x}", r.0[2]); }
        self.modes = Modes::update(&r);
        self.work.probs_out.read(|m| pic.probs.read(h, m));
        Ok(pic)
    }
}

impl Probs {
    fn write_to(&self, b: &mut Buffer, h: &cros_codecs::codec::av1::parser::FrameHeaderObu) {
        b.write(|m| self.write(h, m));
    }
}
