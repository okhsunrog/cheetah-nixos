# BigOcean AV1 decoder (GS201): register layout from stock captures

Captured on 2026-12-22 from Android CP4A (slot A). `ioctl` was hooked in
`google.hardware.media.c2@1.0-service` while `c2.google.av1.decoder` decoded short clips. For every
frame we keep the register file before and after the job and each mapped buffer that changed.
Raw data, clips and scripts are local, in `reference/bigocean-av1/`.

## What was captured

| Set | Clips | Purpose |
|---|---|---|
| runs, runs3 | 24 + 78 | One feature per clip, 8/10 bit, 96x96 to 3840x2160, libaom and SVT-AV1 |
| runs5 | 36 | 16 libaom test vectors and 20 clips with rewritten header fields |
| runs_afbc, runs_surf | 78 + 4 | AFBC output, and linear output to a surface |
| runs_err | 6 | Damaged tile data and lost frames |

Linear output was compared with libaom, taking the row stride into account. All 102 clips of the first
two sets and 28 of runs5 are bit-exact. The other eight cannot be compared directly: six rewritten
clips that libaom rejects, and two spatial SVC clips where Codec2 returns both layers and libaom one.
The content of the AFBC frames has not been decoded or checked yet.

## Interface

- The register file is 0x550 bytes, passed whole by `BIGO_IOCX_PROCESS`.
- `BIGO_IOCX_MAP` is `0xc0144202` on CP4A: 20 bytes, one word more than in the published android14
  header. The fifth word was 0 in the first set; its meaning is unknown.
- Status (0x008) low 7 bits were 0x52 after every job, damaged tile data included. A damaged AV1
  stream is therefore not reported as an error, at least in these six cases.
- The hardware writes 000, 004, 010, 014, 018, 340, 34c, 358, 360, 364, 374 and 378 and userspace only
  echoes them back. 544, 548 and 54c read back all ones in the frame inspected.
- HDR: HLG and HDR10 clips give the same registers as the same video without the metadata, apart from
  0x384 and the read-back registers. Colour and mastering data are left to the display.

## Main registers

`docs/bigocean-av1-fields.csv` lists 176 fields with a single matching position. It was made by
comparing header fields (FFmpeg `trace_headers`, reference state tracked in a script) with register
bits over 973 frames. A field that starts near bit 31 continues in the next register. Some rows are
different names for one value (`d_mic` and `d_c8`, for example). `d_` marks derived values:
`d_rw/d_rh[i]` reference size, `d_sx/d_sy[i]` scale in 1/16384, `d_dist[i]` order hint distance.

Not in the table:

| What | Where |
|---|---|
| Superres luma step, x0 | 458[25+14], 45c[21+14] |
| Superres chroma step, x0 | 45c[7+14], 460[3+14] |
| AFBC output | 00c[18] cleared and 540[14] set; nothing else changes but the buffers |
| Data length (likely) | 384[2..] |

References 4 to 6 always had equal sizes, so their three positions (3d4/3d8/3dc for size, 3e0/3e4/3e8
for scale) are known only as a group; the order is presumably 4, 5, 6.

## Buffers

Low address word; the high word is in the register before it.

| Register | Content |
|---|---|
| 03c | Bitstream |
| 16c, 174 | Output: Y and interleaved UV (NV12 / P010) |
| 0bc, 0c4, 0e4 | Reconstructed frame in the internal compressed format, two header buffers |
| 074.., 1bc.. | The same three addresses for each reference |
| 11c / 114, 224, 22c, 234 | Motion vectors, current / references |
| 164 | Global motion, 32 bytes per reference: six s32 parameters, then four s16 (checked on 20 frames) |
| 134 | Tile sizes and positions |
| 1b4 | Descriptor of the reference decompressor |
| 21c | Film grain: scaling tables and noise blocks prepared by software |
| 0f4 / 0fc | Probability tables, in / out (inferred from size and direction) |
| 02c, 13c, 154, 184, 18c, 194, 19c, 1a4, 104, 10c | Fixed-size work and table buffers, roles to be read from the library |

## Stock clocks

Without the hook, decoding to a surface: 1080p60 180 frames in 1.7 s with BO at 222 MHz, 2160p 10 bit
60 frames in 1.24 s at 400 MHz. Both include start-up, so they are lower bounds. The BO domain runs at
95 to 620 MHz and suspends when idle.

## On mainline (2026-12-22)

- The bootloader leaves the BO power domain on (PMU 0x18062884 reads 1, as for the MFC). genpd turns it
  off while the decoder is idle.
- Kernel branch `bigocean`: a bring-up driver with the vendor's interface. The nodes are the decoder
  (0x1cb00000, SPI 144, ACPM clock `GS201_CLK_ACPM_DVFS_BO`) and its System MMU (0x1ca40000, SPI 147,
  `google,gs201-sysmmu`). Both were added to the running system by a test module.
- `bigocean-av1/` (Rust): `replay` runs captured jobs with relocated addresses. For all 102 clips of the
  first two sets every buffer written by the hardware is identical to stock. The five clips the tool
  still flags differ only in a 5 byte `show_existing_frame` unit, which no job reads.
- `regcheck` builds the registers, the tile buffer and the global motion buffer from the bitstream and
  compares them with the captures: 1400 of 1400 frames match, AFBC included. Not compared: bus
  addresses, 0x384, read-back registers, and fields without effect in a frame, where the vendor's
  software leaves old values (`unused()` in `src/frame.rs`).
- Not tested: system sleep with the driver loaded, and the AFBC content.

`src/frame.rs` is the reference for the register layout; the CSV is only the raw correlation.

cros-codecs 0.0.6 has three bugs in the global motion parameters: ALTREF and the last parameter miss their
defaults (exclusive ranges), and `decode_subexp()` drops `mk` in its last branch. Fixed in
`bigocean-av1/vendor/`.

## Descriptor and tile buffer

- 0x1b4, `PdecSwRegs`, 496 bytes: ten constant bits first, 42 addresses of 64 bits (high word first)
  whose low words start at bit 60 + 64 i: 7 references for each of 3 stream and 3 header planes.
- 0x134: one byte pair per tile, columns and rows in superblocks; from 0x100 start and end of the data.
- 0x384: [2+5] is the start of the data modulo 32, [7..] the length from the aligned address in 0x3c.

## Memory formats

- Probabilities (0x0f4 in, 0x0fc out): 0x2fe0 bytes, the same layout as `struct av1cdfs` of the kernel's
  Rockchip VPU981 driver, defaults included. Intra frames have the intra block copy vectors' tables at
  0x890 (0x8a bytes).
- Film grain (0x21c): also as in that driver, except that the two 32x32 chroma blocks follow each other
  instead of being interleaved.
- Compression modes: 16 fields of 3 bits from 0x330[21], 8 for luma and 8 for chroma, most frequent
  symbol first. The hardware returns 16 counters of 24 bits from 0x338[5]; sorting them gives the modes
  of the next frame. A reference keeps the modes it was written with, in the descriptor.
- Sizes, with n the number of 64x64 blocks: compressed frame 0x2400 n, header 32 bytes per 8x8 column
  of a block row (rounded to 64 columns), motion vectors 0x400 n, tile columns 0xa0 per 4 rows. Work
  buffers have fixed sizes, see `src/decoder.rs`.
- 0x374[0] is always 1 and has to be set by software; the other bits are read back.

## Standalone decoder

`bigocean-av1/src/bin/decode.rs` decodes IVF files with nothing taken from stock. 130 of 130 comparable
test clips match libaom. `mockcheck` runs the same decoder on the laptop against the captures and compares
registers, tables, descriptor, stream and the set of addresses of each frame. Use it before every run
on the phone: the first attempt reset the SoC. Two errors were fixed after it, 0x374[0] being 0 and
the stream address pointing at the frame header; which of them caused the reset was not tested.

## V4L2 driver

Kernel branch `bigocean`: `drivers/media/platform/google/bigocean`, a V4L2 stateless decoder. The register
interface for the Rust tools (`decode`, `replay`) is only in the first commit of the branch.

| Client | Streams like libaom | The rest |
|---|---|---|
| GStreamer 1.28.9, `v4l2slav1dec` | 126 of 132 | Frame size changes without a key frame, or a render size larger than the frame (GStreamer reads past the buffer) |
| FFmpeg 9.0.2, V4L2 request patches from LibreELEC | 121 of 132 | The same, and monochrome, for which FFmpeg offers no hardware decoder |

mpv plays through it without a copy (`hwdec=v4l2request`, `vo=dmabuf-wayland`; 8 and 10 bits, 4K), with the
patch of its PR 14690: mpv has no output for FFmpeg's `v4l2request` device type yet.

FFmpeg needs `nix/patches/ffmpeg-v4l2/0004-*`: it moves the tiles of earlier tile groups, and gives
`mi_col_starts` in superblocks. The nix package does not have the request patches yet.

`bigocean-av1/kernel/dump-jobs.patch` makes the driver keep the registers and tables of each job, with a
dry run mode; `mockcheck -k` compares them with the Rust decoder's. Do that before running a changed
register setup on the phone.

## Clocks and power (2026-12-22)

The decoder runs from the ACPM domain BO (95, 222, 310, 400, 465, 533 and 620 MHz) and appears to be
supplied by VDD_INT: that is the rail whose power follows its clock.
Stock picks 95 MHz for 1080p30, 222 for 1080p60, 400 for 2160p30 and 620 for 2160p60. The driver does
not know the frame rate, so it takes the 60 Hz values by frame size, and drops the clocks 100 ms after
the last frame. The memory interface needs a floor: at its lowest rate, 421 MHz, 2160p only reaches 48
frames per second.

FFmpeg without display, 10 bits, frames per second:

| | BO 95 | 222 | 400 | 620 |
|---|---|---|---|---|
| 1080p, MIF 421 | 70 | 136 | 158 | 176 |
| 2160p, MIF 1014 | | | 70 | 97 |

Decoding at 60 frames per second without showing the frames, ODPM over 7 s, mW above idle (all rails
but display and radios):

| | Hardware | dav1d |
|---|---|---|
| 1080p60 | 126 at 222 MHz, 149 at 400, 220 at 620 | 641 |
| 2160p60 | 463 at 400 MHz, 484 at 620 | 2617 |

### Power domain

The bootloader leaves BLK_BO on and nothing uses it, so it costs power after every boot. VDD_INT with
the phone otherwise idle, BO at its lowest rate, windows of 8 to 9 s:

| State | mW |
|---|---|
| After boot or a power cycle, decoder never started | 67 to 69 |
| After the first decoded frame | 38 |
| Domain off | 30 to 32 |

The first job probably enables the clock gating inside the block; which register does it is not known.

The kernel does this since the end of December 2026, see [gs201-power-domains.md](gs201-power-domains.md).
How it was found: a test module switched the domain with the vendor's sequence. Off takes 0.30 ms, on 0.25 ms, and the
decoder gave the same frames after 20 cycles.

1. Off: save 16 registers of CMU_BO (0x1ca00000: 1800, 0600, 3014 to 3044, 0800) and 104, 108 of
   SYSREG_BO (0x1ca20000), SMC 0x82000410 (0, 0x1ca10204, 2), clear bit 24 of CMU 0800, write 0 to PMU 2880,
   wait for 2884.
2. On: write 1 to PMU 2880, wait, SMC 0x82000410 (1, 0x1ca10204, 2), restore the registers, write 0 to
   S2MPU_BO CTRL0 (0x1ca60000).

The last step matters: the S2MPU comes up as 1, blocking all DMA. Three CMU registers lose their value.
The System MMU has to be set up again, which its driver does on runtime resume.

## Open

- AFBC output on the GPU.
- Frames straight to a display plane: the shell tries it with a 4K frame, `vb2` cannot map it for DECON, which
  has no System MMU ("failed to map scatterlist"), and the GPU composes the frame instead.
- Chromium 159 decodes AV1 in software: `chrome://gpu` lists the MFC's codecs but not this decoder. The V4L2
  code for it is there, but behind the GN argument `use_av1_hw_decoder`, off on Linux without VA-API.
  nixpkgs sets only `use_v4l2_codec` on aarch64. Not tried: it means building Chromium. Firefox needs hwaccel support for
  the V4L2 Request API. The codec filter for YouTube stays.
