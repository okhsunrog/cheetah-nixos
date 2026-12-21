//! Register image of a frame, without the bus addresses.
use crate::regs::Regs;
use crate::stream::{Frame, RefFrame};
use cros_codecs::codec::av1::parser::*;

/// Where the frame goes and how; everything else comes from the bitstream.
#[derive(Clone, Copy, Default)]
pub struct Output {
    pub afbc: bool,
}

/// Size and scale of each reference: (register, bit) of the width (14 bits, the height's 13 follow)
/// and of the horizontal scale (16 bits, the vertical one follows).
const REF_SIZE: [(usize, u32); 7] = [(0x2c8, 4), (0x2c8, 31), (0x2cc, 26), (0x3d0, 17), (0x3d4, 12), (0x3d8, 7), (0x3dc, 2)];
const REF_SCALE: [(usize, u32); 7] = [(0x2d0, 22), (0x388, 15), (0x38c, 15), (0x3dc, 29), (0x3e0, 29), (0x3e4, 29), (0x3e8, 29)];
/// Set if the reference is shown after the frame. The first three never are in the captures; their
/// place comes from the vendor's library.
const REF_SIGN: [(usize, u32); 7] = [(0x2e4, 10), (0x2e4, 11), (0x2e4, 12), (0x3ec, 29), (0x3ec, 30), (0x3ec, 31), (0x3f0, 0)];
/// Loop filter level features, 7 bits for each of the 8 segments.
const SEG_LF: [(usize, u32); 4] = [(0x3fc, 29), (0x404, 21), (0x40c, 13), (0x414, 5)];

/// Bit `bit` counted from the start of register `reg`, which may be past its end.
fn at(reg: usize, bit: u32) -> (usize, u32) {
    (reg + bit as usize / 32 * 4, bit % 32)
}

/// The image being built, and the bits without effect in this frame. The vendor's software leaves
/// old values in those.
struct W(Regs, Regs);
impl W {
    fn unused(&mut self, reg: usize, bit: u32, width: u32) {
        for i in 0..width {
            let (r, b) = at(reg, bit + i);
            self.1.set(r, b, 1, 1);
        }
    }

    fn f(&mut self, reg: usize, bit: u32, width: u32, val: impl TryInto<i64>) {
        let (r, b) = at(reg, bit);
        self.0.set(r, b, width, val.try_into().ok().unwrap() as u32);
    }
}

/// `get_relative_dist()` of the AV1 specification.
pub fn dist(seq: &SequenceHeaderObu, a: u32, b: u32) -> i32 {
    if !seq.enable_order_hint { return 0; }
    let m = 1i32 << (seq.order_hint_bits - 1);
    let d = a as i32 - b as i32;
    (d & (m - 1)) - (d & m)
}

/// References whose motion vectors are projected, at most three, as indices from LAST = 0.
pub fn motion_field_refs(f: &Frame) -> Vec<usize> {
    let (s, h) = (&f.seq, &f.hdr);
    let mut v = vec![];
    if f.refs.is_empty() || !s.enable_order_hint { return v; }
    let mi = |x: u32| (x + 7) >> 3;
    let usable = |r: &RefFrame| !r.intra && mi(r.width) == mi(h.frame_width) && mi(r.height) == mi(h.frame_height);
    let mut left = 2;
    if f.refs[0].ref_hints[6] != f.refs[3].order_hint {
        if usable(&f.refs[0]) { v.push(0); }
    }
    for i in [4, 5, 6] {
        if (i < 6 || left > 0) && dist(s, f.refs[i].order_hint, h.order_hint) > 0 && usable(&f.refs[i]) {
            v.push(i);
            left -= 1;
        }
    }
    if left > 0 && usable(&f.refs[1]) { v.push(1); }
    v
}

/// Returns the registers and the mask of unused bits.
pub fn build(f: &Frame, out: Output) -> (Regs, Regs) {
    let (s, h) = (&f.seq, &f.hdr);
    let mut w = W(Regs::default(), Regs::default());
    let hbd = s.bit_depth != BitDepth::Depth8;
    let (cw, uw, fh) = (h.frame_width, h.upscaled_width, h.frame_height);
    let (w8, h8) = ((cw + 7) >> 3, (fh + 7) >> 3);
    let inter = !h.frame_is_intra;
    let output = h.show_frame || h.showable_frame;
    // The loop filters are off in lossless frames and with intra block copy.
    let filters = !h.coded_lossless && !h.allow_intrabc;

    // Segment map of the primary reference frame, usable only with the same size.
    let prev = f.refs.get(h.primary_ref_frame as usize);
    let differs = |w: u32, h: u32| ((w + 7) >> 3, (h + 7) >> 3) != (w8, h8);
    let other_size = match prev {
        Some(r) => differs(r.width, r.height),
        // The bit has no effect then: there is no segment map to take over.
        None => false,
    };
    if prev.is_none() { w.unused(0x394, 1, 1); }

    // Constant in every capture; the meaning is not known.
    for (r, v) in [(0x008, 0x0024_3802), (0x01c, 0x3e0), (0x26c, 0x6c00_0000), (0x270, 0x25f), (0x370, 0x1_0000), (0x394, 4),
                   (0x374, 1), (0x3a0, 0xf00), (0x3cc, 0x18_0000), (0x53c, 0x8_3000), (0x540, 8)] {
        w.0.0[r / 4] = v;
    }

    // Output
    w.f(0x00c, 16, 1, output);
    w.f(0x00c, 17, 1, output && hbd);
    w.f(0x00c, 18, 2, !out.afbc);
    w.f(0x540, 14, 1, output && out.afbc);
    if !output {
        w.unused(0x00c, 17, 1);
        w.unused(0x540, 14, 1);
    }
    w.f(0x388, 7, 1, hbd);
    w.f(0x3c8, 23, 1, s.color_config.mono_chrome);

    // Size
    w.f(0x274, 19, 11, w8);
    w.f(0x278, 1, 10, h8);
    w.f(0x3b0, 22, 10, h8);
    w.f(0x3b4, 5, 10, w8);
    w.f(0x3b4, 18, 10, h8);
    w.f(0x370, 5, 3, cw.wrapping_neg() & 7);
    w.f(0x370, 8, 3, fh.wrapping_neg() & 7);

    // Superres
    let sr = |uw: u32, cw: u32| {
        let step = ((cw << 14) + uw / 2) / uw;
        let err = (uw * step) as i32 - (cw << 14) as i32;
        let x0 = (-(((uw - cw) << 13) as i32) + (uw / 2) as i32) / uw as i32 + 128 - err / 2;
        (step, x0 & 0x3fff)
    };
    w.f(0x458, 7, 1, h.use_superres);
    w.f(0x458, 11, 14, uw);
    let ((sy, xy), (sc, xc)) = if h.use_superres { (sr(uw, cw), sr(uw.div_ceil(2), cw.div_ceil(2))) } else { ((14, 0), (14, 0)) };
    if h.use_superres { w.f(0x458, 8, 3, h.superres_denom - 9); }
    w.f(0x458, 25, 14, sy);
    w.f(0x45c, 7, 14, sc);
    w.f(0x45c, 21, 14, xy);
    w.f(0x460, 3, 14, xc);

    // Tools
    w.f(0x294, 18, 1, inter);
    w.f(0x2e4, 15, 3, match h.tx_mode { TxMode::Only4x4 => 0, TxMode::Largest => 3, TxMode::Select => 4 });
    w.f(0x2e4, 18, 1, h.coded_lossless);
    w.f(0x394, 1, 1, h.error_resilient_mode || other_size);
    w.f(0x3a0, 14, 1, h.reduced_tx_set);
    w.f(0x3a0, 15, 1, h.allow_screen_content_tools != 0);
    w.f(0x3a0, 16, 1, h.allow_intrabc);
    w.f(0x3a0, 17, 1, inter && h.force_integer_mv != 0);
    w.f(0x3f8, 17, 1, h.show_frame);
    w.f(0x3f8, 20, 1, s.enable_cdef);
    w.f(0x3f8, 18, 1, s.enable_dual_filter);
    w.f(0x3f8, 19, 1, s.enable_jnt_comp);
    w.f(0x3fc, 3, 1, s.enable_intra_edge_filter);
    w.f(0x3fc, 4, 1, s.enable_filter_intra);
    w.f(0x3d0, 1, 1, s.enable_interintra_compound);
    w.f(0x3d0, 2, 1, s.enable_masked_compound);
    w.f(0x46c, 19, 1, h.disable_cdf_update);
    w.f(0x46c, 24, 1, s.use_128x128_superblock);
    if inter {
        w.f(0x2e0, 31, 1, h.reference_select);
        w.f(0x2e4, 13, 1, h.allow_high_precision_mv);
        w.f(0x2e4, 14, 1, h.use_ref_frame_mvs);
        w.f(0x2e4, 19, 3, h.interpolation_filter as u32);
        w.f(0x41c, 9, 1, h.is_motion_mode_switchable);
        w.f(0x46c, 10, 1, h.skip_mode_present);
        if h.skip_mode_present {
            w.f(0x46c, 11, 4, h.skip_mode_frame[0]);
            w.f(0x46c, 15, 4, h.skip_mode_frame[1]);
        } else {
            w.unused(0x46c, 11, 8);
        }
        w.f(0x46c, 25, 1, h.allow_warped_motion);
    }

    // Quantisation
    let q = &h.quantization_params;
    w.f(0x3a0, 23, 8, q.base_q_idx);
    w.f(0x2a8, 13, 7, q.delta_q_y_dc);
    w.f(0x2a8, 20, 7, q.delta_q_u_dc);
    w.f(0x2a8, 27, 7, q.delta_q_u_ac);
    w.f(0x3f8, 21, 7, q.delta_q_v_dc);
    w.f(0x3f8, 28, 7, q.delta_q_v_ac);
    for (bit, l) in [(10, q.qm_y), (14, q.qm_u), (18, q.qm_v)] {
        w.f(0x3c8, bit, 4, if q.using_qmatrix { l } else { 15 });
    }
    w.f(0x3cc, 30, 1, q.delta_q_present);
    if q.delta_q_present { w.f(0x3cc, 31, 2, q.delta_q_res); } else { w.unused(0x3cc, 31, 2); }

    // Segmentation
    let g = &h.segmentation_params;
    if g.segmentation_enabled {
        w.f(0x008, 14, 1, 1);
        w.f(0x008, 15, 1, g.segmentation_update_map);
        w.f(0x008, 16, 1, g.segmentation_temporal_update);
        // The segment map of the primary reference frame
        w.f(0x41c, 13, 1, prev.is_some() && !other_size && !h.error_resilient_mode);
        w.f(0x46c, 20, 1, g.seg_id_pre_skip);
        w.f(0x46c, 21, 3, g.last_active_seg_id);
        for i in 0..8 {
            let v = |k: usize| if g.feature_enabled[i][k] { g.feature_data[i][k] as i32 } else { 0 };
            let n = i as u32;
            w.f(0x2ac, 2 + 8 * n, 8, v(0).abs());
            w.f(0x3cc, 21 + n, 1, v(0) < 0);
            for (k, &(r, b)) in SEG_LF.iter().enumerate() { w.f(r, b + 7 * n, 7, v(k + 1)); }
            if g.feature_enabled[i][5] && inter { w.f(0x37c, 26 + 4 * n, 4, v(5) + 1); }
            w.f(0x380, 26 + n, 1, g.feature_enabled[i][6]);
            w.f(0x418, 29 + n, 1, g.feature_enabled[i][7]);
        }
    }

    // Loop filter
    let l = &h.loop_filter_params;
    let lv = l.loop_filter_level;
    w.f(0x2c0, 19, 1, lv[0] >= 32);
    w.f(0x2c8, 0, 1, lv[0] == 0 && lv[1] == 0);
    w.f(0x2c8, 1, 3, l.loop_filter_sharpness);
    for (i, v) in lv.iter().enumerate() { w.f(0x3fc, 5 + 6 * i as u32, 6, *v); }
    if lv[0] == 0 && lv[1] == 0 { w.unused(0x3fc, 17, 12); }
    if l.loop_filter_delta_enabled && filters {
        for i in 0..2 { w.f(0x2c0, 20 + 7 * i, 7, l.loop_filter_mode_deltas[i as usize]); }
        for i in 0..4 { w.f(0x2c4, 2 + 7 * i, 7, l.loop_filter_ref_deltas[i as usize]); }
        for i in 0..4 { w.f(0x448, 7 + 7 * i, 7, l.loop_filter_ref_deltas[4 + i as usize]); }
    }
    w.f(0x41c, 5, 1, l.delta_lf_present);
    w.f(0x41c, 6, 1, l.delta_lf_multi);
    w.f(0x41c, 7, 2, l.delta_lf_res);

    // CDEF
    let c = &h.cdef_params;
    if s.enable_cdef && filters {
        w.f(0x44c, 3, 2, c.cdef_damping - 3);
        w.f(0x44c, 5, 2, c.cdef_bits);
        for i in 0..1 << c.cdef_bits {
            let sec = |v: u32| if v == 4 { 3 } else { v };
            let n = i as u32;
            w.f(0x44c, 7 + 4 * n, 4, c.cdef_y_pri_strength[i]);
            w.f(0x450, 7 + 2 * n, 2, sec(c.cdef_y_sec_strength[i]));
            w.f(0x450, 23 + 4 * n, 4, c.cdef_uv_pri_strength[i]);
            w.f(0x454, 23 + 2 * n, 2, sec(c.cdef_uv_sec_strength[i]));
        }
    }

    // Loop restoration
    let r = &h.loop_restoration_params;
    for p in 0..3 {
        let on = r.uses_lr;
        w.f(0x460, 17 + 2 * p, 2, if on { r.frame_restoration_type[p as usize] as u32 } else { 0 });
        w.f(0x460, 23 + 2 * p, 2, if on { r.loop_restoration_size[p as usize].trailing_zeros() as i64 - 5 } else { 3 });
    }

    // Film grain; the tables themselves are in memory
    let n = &h.film_grain_params;
    if s.film_grain_params_present && n.apply_grain && (h.show_frame || h.showable_frame) {
        w.f(0x460, 29, 1, 1);
        w.f(0x460, 30, 1, n.num_y_points > 0);
        w.f(0x460, 31, 1, n.num_cb_points > 0);
        w.f(0x464, 0, 1, n.num_cr_points > 0);
        w.f(0x464, 1, 4, n.grain_scaling_minus_8 + 8);
        let chroma = |mult: u8, luma: u8, offset: u16| if n.chroma_scaling_from_luma { (0, 64, 0) } else { (mult ^ 128, luma ^ 128, offset ^ 256) };
        let (m, l, o) = chroma(n.cb_mult, n.cb_luma_mult, n.cb_offset);
        w.f(0x464, 5, 8, m);
        w.f(0x464, 13, 8, l);
        w.f(0x464, 21, 9, o);
        let (m, l, o) = chroma(n.cr_mult, n.cr_luma_mult, n.cr_offset);
        w.f(0x464, 30, 8, m);
        w.f(0x468, 6, 8, l);
        w.f(0x468, 14, 9, o);
        w.f(0x468, 23, 1, n.overlap_flag);
        w.f(0x468, 24, 1, n.clip_to_restricted_range);
        w.f(0x468, 25, 1, n.chroma_scaling_from_luma);
        w.f(0x468, 26, 16, n.grain_seed);
    } else {
        w.unused(0x460, 30, 76);
    }

    // Tiles
    let t = &h.tile_info;
    w.f(0x388, 8, 3, t.tile_cols_log2);
    w.f(0x388, 14, 1, t.tile_cols_log2 > 0 || t.tile_rows_log2 > 0);
    w.f(0x3c8, 24, 7, t.tile_cols);
    w.f(0x3c8, 31, 7, t.tile_rows);
    w.f(0x3cc, 6, 12, t.context_update_tile_id);
    w.f(0x26c, 21, 1, t.context_update_tile_id % t.tile_cols == 0);
    w.f(0x3a0, 12, 2, if t.tile_cols * t.tile_rows > 1 { t.tile_size_bytes - 1 } else { 3 });

    // References
    for (i, r) in f.refs.iter().enumerate() {
        let (a, b) = REF_SIZE[i];
        w.f(a, b, 14, r.upscaled_width);
        w.f(a, b + 14, 13, r.height);
        let (sx, sy) = scales(f, r);
        let (a, b) = REF_SCALE[i];
        w.f(a, b, 16, sx);
        w.f(a, b + 16, 16, sy);
        let (a, b) = REF_SIGN[i];
        w.f(a, b, 1, dist(s, r.order_hint, h.order_hint) > 0);
        w.f(0x3d0, 3 + 2 * i as u32, 2, h.global_motion_params.gm_type[i + 1] as u32);
        let d = dist(s, h.order_hint, r.order_hint);
        w.f(0x41c, 14 + 9 * i as u32, 9, d);
        w.f(0x424, 13 + 9 * i as u32, 9, -d);
    }
    w.f(0x2d0, 21, 1, (0..f.refs.len()).any(|i| scaled(f, i)));

    if f.refs.is_empty() {
        for i in 0..7 {
            let ((a, b), (c, d)) = (REF_SIZE[i], REF_SCALE[i]);
            if h.allow_intrabc {
                // The frame refers to itself.
                w.f(a, b, 14, cw);
                w.f(a, b + 14, 13, fh);
                w.f(c, d, 16, 1 << 14);
                w.f(c, d + 16, 16, 1 << 14);
            } else {
                w.unused(a, b, 27);
                w.unused(c, d, 32);
            }
        }
        w.unused(0x2d0, 21, 1);
        w.unused(0x2e0, 31, 1);
        w.unused(0x3d0, 3, 14);
        for (a, b) in REF_SIGN { w.unused(a, b, 1); }
        w.unused(0x41c, 9, 1);
        w.unused(0x41c, 14, 126);
        w.unused(0x46c, 10, 9);
    }

    // Motion field projection
    if !inter { w.unused(0x41c, 10, 3); }
    let mv = motion_field_refs(f);
    for k in 0..3 {
        let on = h.use_ref_frame_mvs && mv.get(k).is_some_and(|&i| dist(s, h.order_hint, f.refs[i].order_hint).abs() <= 31);
        if !on {
            w.unused(0x42c, 12 + 3 * k as u32, 3);
            w.unused(0x42c, 21 + 63 * k as u32, 63);
            continue;
        }
        let i = mv[k];
        w.f(0x42c, 12 + 3 * k as u32, 3, i + 1);
        let r = &f.refs[i];
        w.f(0x41c, 10 + k as u32, 1, 1);
        for (j, &o) in r.ref_hints.iter().enumerate() {
            w.f(0x42c, 21 + 63 * k as u32 + 9 * j as u32, 9, dist(s, r.order_hint, o));
        }
    }
    (w.0, w.1)
}

/// Global motion buffer (register 0x164): 32 bytes for each reference.
pub fn global_motion(f: &Frame) -> [u8; 224] {
    let mut o = [0; 224];
    for (i, (r, p)) in o.chunks_exact_mut(32).zip(&f.hdr.global_motion_params.gm_params[1..]).enumerate() {
        for (d, v) in r.chunks_exact_mut(4).zip(p) { d.copy_from_slice(&v.to_le_bytes()); }
        for (d, v) in r[24..].chunks_exact_mut(2).zip(if scaled(f, i) { [i16::MIN; 4] } else { shear(p) }) { d.copy_from_slice(&v.to_le_bytes()); }
    }
    o
}

fn scales(f: &Frame, r: &RefFrame) -> (u32, u32) {
    let (w, h) = (f.hdr.frame_width, f.hdr.frame_height);
    (((r.upscaled_width << 14) + w / 2) / w, ((r.height << 14) + h / 2) / h)
}

/// Warped motion is not possible with a scaled reference.
fn scaled(f: &Frame, i: usize) -> bool {
    f.refs.get(i).is_some_and(|r| scales(f, r) != (1 << 14, 1 << 14))
}

/// alpha, beta, gamma and delta of `setupShear()` in the AV1 specification.
pub fn shear(p: &[i32; 6]) -> [i16; 4] {
    let round = |x: i64, n: u32| if n == 0 { x } else if x < 0 { -((-x + (1 << (n - 1))) >> n) } else { (x + (1 << (n - 1))) >> n };
    if p[2] <= 0 { return [0; 4]; }
    let clamp = |x: i64| x.clamp(-32768, 32767);
    // resolve_divisor()
    let n = 31 - (p[2] as u32).leading_zeros();
    let e = p[2] as i64 - (1 << n);
    let i = if n > 8 { round(e, n - 8) } else { e << (8 - n) };
    let (div, sh) = ((((1u32 << 22) + (256 + i as u32) / 2) / (256 + i as u32)) as i64, n + 14);
    let v = (p[4] as i64) << 16;
    let gamma = clamp(round(v * div, sh));
    let w = p[3] as i64 * p[4] as i64;
    let delta = clamp(p[5] as i64 - round(w * div, sh) - 65536);
    [clamp(p[2] as i64 - 65536), clamp(p[3] as i64), gamma, delta].map(|x| (round(x, 6) << 6) as i16)
}

/// Tile buffer (register 0x134): sizes in superblocks, then start and end of the data of each
/// tile, from the first tile's data on.
pub fn tiles(f: &Frame) -> Vec<u8> {
    let origin = f.tiles[0].0;
    let t = &f.hdr.tile_info;
    let sb = if f.seq.use_128x128_superblock { 5 } else { 4 };
    let size = |s: &[u32], i: usize, end: u32| (((s[i + 1].min(end)).div_ceil(1 << sb)) - (s[i] >> sb)) as u8;
    let mut o = vec![0; 0x100 + 8 * f.tiles.len()];
    for (i, &(at, len)) in f.tiles.iter().enumerate() {
        let (r, c) = (i / t.tile_cols as usize, i % t.tile_cols as usize);
        if 2 * i + 1 < 0x100 {
            o[2 * i] = size(&t.mi_col_starts, c, f.hdr.mi_cols);
            o[2 * i + 1] = size(&t.mi_row_starts, r, f.hdr.mi_rows);
        }
        o[0x100 + 8 * i..][..4].copy_from_slice(&((at - origin) as u32).to_le_bytes());
        o[0x104 + 8 * i..][..4].copy_from_slice(&((at - origin + len) as u32).to_le_bytes());
    }
    o
}

/// Entropy modes of the reference compression, most frequent first: 8 for luma, 8 for chroma.
#[derive(Clone, Copy, PartialEq, Eq, Debug)]
pub struct Modes(pub [u8; 16]);

impl Default for Modes {
    fn default() -> Self {
        Modes([2, 3, 4, 1, 0, 5, 6, 7, 1, 2, 0, 3, 4, 5, 6, 7])
    }
}

impl Modes {
    pub fn write(&self, r: &mut Regs) {
        for (i, &m) in self.0.iter().enumerate() {
            let (a, b) = at(0x330, 21 + 3 * i as u32);
            r.set(a, b, 3, m as u32);
        }
    }

    pub fn read(r: &Regs) -> Self {
        Modes(std::array::from_fn(|i| { let (a, b) = at(0x330, 21 + 3 * i as u32); r.get(a, b, 3) as u8 }))
    }

    /// The order for the next frame, from the counters of the last one.
    pub fn update(r: &Regs) -> Self {
        let n = |i: usize| { let (a, b) = at(0x338, 5 + 24 * i as u32); r.get(a, b, 24) };
        let mut o = [0; 16];
        for (g, o) in o.chunks_exact_mut(8).enumerate() {
            let mut v: Vec<usize> = (0..8).collect();
            v.sort_by_key(|&i| std::cmp::Reverse(n(8 * g + i)));
            for (d, m) in o.iter_mut().zip(v) { *d = m as u8; }
        }
        Modes(o)
    }
}
