# Color management on cheetah (Pixel 7 Pro): hardware, calibration data, upstream state, design

Date: 2026-12-12. Kernel tree: `~/cheetah_dev/kernel/src-7.3.8` (branch cheetah-7.3.8, HEAD 6a1120af7d).

**Deployed follow-up, generation 57** — Pocketboot now starts NixOS with
the packaged GS201 modules (`dqe=3`) and Cheetah Shell display controls.
The SDR Natural and Adaptive profiles come from paired HWC DMA buffers
on this phone and are stored privately in `/var/lib/cheetah-color`.
See [capture instructions](../cheetah-color/README.md) and
[panel recovery](../cheetah-color/measurements.md#intermittent-crushed-shadows-on-s6e3hc4).
The dark state survived DQE bypass and disappeared after resetting the
S6E3HC4. Kernel e95841367c resets the inherited panel on the first blank.
The event that causes the bad state remains unknown. Linux HDR composition
and wide-gamut client handling remain future work.

**Hardware follow-up, 2026-12-12** — [Measurements and limitations](../cheetah-color/measurements.md)
and [capture and test commands](../cheetah-color/README.md). The original
analysis below describes the pre-change kernel. Commits 4cb55f0b4f,
695d3ef7ed and a60fbbb070 add the GS201 DT resources and opt-in DQE0
support. The module remains gs-decon, with gs-decon-main.c and gs-dqe.c.

- XR30 and AR30 use DMA value **16** on this device. Value 19 gave false
  colors. Identity LUTs on XR24 need 10-bit internal processing and
  display dither. Both observations were checked on the physical panel
  with a second camera.
- Android's Enhanced HDR brightness preview kept SDR white fixed while
  the display target followed a quadratic curve from 296.88 to 599.08
  nits. At zero intensity HDR was still detected. With the switch off
  it was absent in this scene.
- The factory grey-tracking regamma matched all 195 samples in three SDR
  captures. Live CGC reads proved unreliable. The post-Linux handover
  showed DQE bypassed. A cold bootloader sample remains outstanding.

Provenance tags used below:
- **[phone]**: verified on the running phone, read only.
- **[backup]**: read from the read-only Android backup `backup/2026-12-09-android-cp4a` or the stock factory image CP4A.261205.008.B2.
- **[code]**: read in source. Downstream sources are cloned (shallow) under `upstream/google-display-src/`:
  - `display-samsung-6.1` = kernel/google-modules/display/samsung, android-gs-pantah-6.1-android16 @ 5a7677a0
  - `display-common-6.1` @ ef3e3024
  - `display-5.10` = android-gs-pantah-5.10-android15-qpr1 @ 01372411 (same DQE regs and hc4 values)
  - `devices-gs201` @ 606d4345, `devices-pantah` @ f72c062f
  - `hwc-common` @ 562ede8d, `hwc-gs101` @ da05cbde, `hwc-gs201` @ bd329a3d (platform/hardware/google/graphics/*, main)
  - `device-gs201` / `device-pantah` (android15-release)
- **[inferred]**: my interpretation, not confirmed.

---

## 0. Summary

- The gs201 DQE (per-CRTC, post-blend) is a complete SDR color-management engine, in this order:
  1. gamma-space 3x3 matrix
  2. 65-point degamma LUT
  3. linear 3x3 matrix + offsets
  4. 17^3 3D LUT (CGC)
  5. 65-point per-channel regamma
  6. CGC dither, then display dither to 8 bpc
- Every DPP plane (L0-L5) also has an HDR block: 129-point EOTF, 3x3 gamut matrix S2.16, 33-point OETF. L1/L3/L5 add a 33-point tone-mapping curve.
- Our driver touches none of this. DQE0 sits at **0x1c2a0000** (size 0xf000), which is not in our DT. The CGC DMA engine is at 0x1c0be000.
- Every unit has a factory calibration file, `persist:/display/factory_cal0.pb`. It holds:
  - measured native primaries and white (pre- and post-calibration, nominal and HBM)
  - per-unit 17^3 P3→native 3D LUTs
  - 65-point regamma / grey-tracking LUTs
  - DQE dither settings

  I recovered the protobuf schema from descriptors embedded in the stock `libdisplaycolor.so` (§2.3).
- Panel native gamut is wider than DCI-P3:
  - R (0.684, 0.316), G (0.235, 0.717), B (0.136, 0.056)
  - native white (0.311, 0.328), close to D65
  - native tone response ≈ pure gamma 2.2
  - full-white about 505 nits at DBV 1706, about 1000 nits in HBM

  The S6E3HC4 driver sends no gamut commands. All color work is done in the SoC.
- Upstream 7.3.8 has the plane-level drm_colorop pipeline (1D curve, 1D LUT, 3x4 CTM, multiplier, 3D LUT). Drivers: amdgpu, i915, vkms. **There is no CRTC (post-blend) colorop pipeline upstream**; post-blend is still the legacy DEGAMMA_LUT / CTM / GAMMA_LUT.

---

## 1. gs201 DQE and DPP color hardware

### 1.1 DQE pipeline (per DECON, after blending) [code]

Order, from the comment in `display-5.10/samsung/cal_9845/regs-dqe.h:22-26`:

```
[SecureROI] -> [ATC] -> [HSC] -> [GammaMatrix 3x3] -> [DeGamma 1D] -> (bpp+2 internal)
  -> [LinearMatrix 3x3+offs] -> [CGC 3D LUT 17^3] -> [ReGamma 1D RGB] -> [CGC Dither]
  -> (bpp) [Display Dither] -> DSC -> DSIM
Histogram tap: pre- or post-DQE (HIST POS_SEL)
```

- ATC (ambient tone control / sunlight readability) and HSC (hue/sat/contrast) are enhancement blocks.
  - The downstream kernel never programs HSC.
  - ATC is driven only through `/sys/class/dqe0/atc/*` sysfs.
- The **gamma matrix runs before degamma**, in encoded space. Android uses it for things like grayscale/inversion accessibility transforms.
- The **linear matrix** is the gamut/CTM stage. It runs in linear light, with 2 extra bits of internal precision.

**Base addresses** [code: `devices-gs201/dts/gs201-drm-dpu.dtsi:263-275`; backup: stock `reference/stock-cp4a/live.dtb`]:

| Block | Address |
|---|---|
| DQE0 | 0x1c2a0000, size 0xf000 |
| DQE1 | 0x1c2b0000 |
| CGC DMA0 | 0x1c0be000, `cgc-dma,id=<9>`, own interrupt SPI 0x104 = 260 |

- The stock decon0 node has reg-names `"main","win","sub","wincon","dqe","cgc-dma"`.
- Our `gs201.dtsi` maps only `main` (0x1c240000, 0x6000) and `dma` (0x1c0b0000, 0x1000).
- Version: `DQE_V3`. Effective offsets = `cal_9845/regs-dqe.h` offset + the `regs_dqe_offset[DQE_V3]` adjustment (`cal_common/dqe_cal.h:85-99`). The resulting gs201 values are confirmed by comments in `cal_9855/regs-dqe.h`.

| Stage | gs201 offset (from DQE0 base) | Format |
|---|---|---|
| TOP: IMG_SIZE / FRM_SIZE / FRM_PXL_NUM | 0x004 / 0x008 / 0x00c | VSIZE<<16 \| HSIZE (14-bit). Must be initialised once (`dqe_reg_init`) |
| ATC | 0x400-0x43c | |
| GAMMA_MATRIX | CON 0x1400 (bit0 EN), COEFF0-4 0x1404-0x1414, OFFSET0-1 0x1418/0x141c | 9 coefs in 5 regs (2 per reg, 14-bit fields); offsets 12-bit |
| DEGAMMA | CON 0x1800, LUT 0x1804-0x1884 | **65 entries, one curve for all channels** (only `.red` is used), 13-bit, 2 per reg |
| LINEAR_MATRIX | CON 0x1c00, COEFF 0x1c04-0x1c14, OFFSET 0x1c18/0x1c1c | coefs 16-bit, offsets 14-bit |
| CGC | CON 0x2000 (bit0 EN, bit2 LUT_READ_SHADOW, bit4 COEF_DMA_REQ), MC_R0-2 0x2004-0x200c | |
| CGC LUT SRAM (direct path) | R 0x4000-0x6660, G 0x8000-0xa660, B 0xc000-0xe660 | 17^3 = 4913 nodes per channel, 13-bit, 2 per reg (2457 regs) |
| REGAMMA | CON 0x2400; R 0x2404, G 0x2488, B 0x250c (33 regs each) | **65 entries per channel**, 13-bit |
| CGC_DITHER / DISP_DITHER | 0x2800 / 0x2c00 | bit0 EN, bit1 MODE, bit2 FRAME_CON (temporal), bits 3-4 FRAME_OFFSET, bits 5-7 TABLE_SEL_R/G/B |
| HIST | 0x3400 ff., BINS 0x3800-0x39fc (256 x u16) | |
| RCD / SECURE_ROI | 0x3000 / 0x3c00 | |

**Unknowns** [code]:
- The fixed-point format and identity value of the DQE gamma/linear matrix coefficients are not in any open source. The kernel writes raw u16s from `struct exynos_matrix {u16 coeffs[9]; u16 offsets[3];}`; HWC passes through what the closed libdisplaycolor computes.
- The DPP GM matrix, by contrast, is documented as S2.16.
- This has to be settled by experiment (program diag(k), observe a test pattern) or by dumping a stock register set (exynos debugfs `exynos_drm_debug.c:1074` dumps the GAMMA_MATRIX / LINEAR_MATRIX types).

**LUT scale** [code + backup]:
- The degamma, regamma and CGC fields are 13 bits wide. The calibration data (§2) uses 0..4096 as 0..1.0, and HWC's header comment says "10 bit: 0~4096". I infer that the full 13-bit field (0..8191) gives about 2x headroom.
- CGC 3D LUT index order:
  - In the calibration data, blue is the innermost index: index = r·289 + g·17 + b [backup, inferred from data].
  - The drm_colorop 3D_LUT uapi puts red innermost: index = R + n·(G + n·B) (`include/uapi/drm/drm_mode.h`).
  - So the driver must transpose.

**Programming sequence (downstream)** [code: `display-samsung-6.1/exynos_drm_decon.c:1162-1203`, `exynos_drm_dqe.c:1029-1111`]:
1. `decon_atomic_flush` calls `exynos_dqe_update` when color state changed, DQE isn't initialised yet, or ATC is dirty.
2. Enable the DQE path: DECON DATA_PATH_CON_0 (0x200), ENHANCE_PATH bits [14:12]: 1 = DITHER, 2 = DQE_ON, 4 = RCD.
3. Write the size registers once.
4. Write the stages: ATC, gamma matrix, degamma, linear matrix, CGC, regamma, dithers, histogram. Each stage is written only if its blob changed.
5. Latch:
   - Through DECON `SHD_REG_UP_REQ` (0x0050): bit28 = DQE, bit30 = DQE_CGC, bit31 = GLOBAL.
   - In command mode: `decon_reg_update_req_dqe` / `_cgc` + the all-window shadow request + the trigger. This is the same `SHD_REG_UP_REQ` write our flip path already does (bits 31|20|0x3f); DQE adds bits 28/30.
   - So DQE updates latch at the next TE-triggered frame start, atomically with the plane flip.
6. 10-bit internal mode: DECON GLOBAL_CON (0x20) bit20 TEN_BPC_MODE.
7. On power-off / hibernation, `exynos_dqe_reset` drops the cache and everything is re-sent.
8. If no explicit dither blob is set, the kernel enables display dither automatically when in_bpc = 10 and out_bpc = 8 (`exynos_drm_dqe.c:870-880`).
9. CGC is written twice on consecutive updates (`cgc->first_write`), which suggests double-buffered LUT SRAM [inferred].

**CGC DMA (what Android uses on gs201)** [code: `exynos_drm_dqe.c:1029-1075`, `cal_9855/dpp_reg.c:150-246`]:
- The 3D LUT is fetched from memory instead of being written as 7371 MMIO registers.
- Buffer: 4913 x `{u16 r,g,b}` = 29478 bytes, natural order.
- Sequence:
  1. Set DQE CGC_CON.EN.
  2. Program the DMA: IRQ unmask, BASE_ADDR_SET_0 (+0x40) = IOVA via sysmmu_dpu, deadlock counter.
  3. Set CGC_CON |= COEF_DMA_REQ.
  4. Set CGC_ENABLE.START (+0x0).
  5. Poll until bit4 of CGC_CON clears (300 µs timeout).
  6. Set SHD bit30.
- Our display runs with the IOMMU in whatever state the bootloader left it. The direct SRAM path (0x4000-0xe660, inside the DQE window) avoids needing DMA/IOMMU and is the simpler first step [inferred].

### 1.2 Per-plane DPP HDR blocks [code + backup]

| Plane | DPP regs | attr | Color capability |
|---|---|---|---|
| L0, L2, L4 | DMA 0x1c0b0000+n·0x1000, DPP 0x1c0d0000+n·0x1000, **HDR 0x1c0e0000+n·0x1000** | 0x50047 (AFBC, BLOCK, FLIP, HDR) | EOTF / GM / OETF |
| L1, L3, L5 (`dpp,video`) | same | 0x50c7f (+ROT, CSC, SCALE, SBWC, HDR10+) | EOTF / GM / **TM** / OETF, YUV CSC |

(Stock live DT and `gs201-drm-dpu.dtsi:18-139` agree.)

HDR block (`cal_9845/regs-hdr.h`, `hdr_reg.c`):
- COM_CTRL 0x004 (EN)
- MOD_CTRL 0x008 (OETF bit0, EOTF bit1, GM bit2, TM bit5)
- shadow copy at +0x800

| Stage | Size / format |
|---|---|
| EOTF | 129 points, programmable X (10-bit input) / Y (16-bit output); posx 0x094-0x194, posy 0x198-0x398 |
| GM (gamut matrix) | 3x3 **S2.16** (19-bit) + 3 offsets S16.0; 0x39c-0x3c8 |
| TM (L1/3/5 only) | rgb→Y coefs, X/Y ranges, 33-point curve (Y = S10.16); 0x3cc-0x49c |
| OETF | 33 points, X 16-bit → Y 12-bit field (10-bit output); 0x00c-0x090 |

Stage order is presumably EOTF → GM → TM → OETF [inferred; the registers don't state it].

- Downstream plane properties (`exynos_drm_plane.c:583-814`, `include/uapi/drm/samsung_drm.h`): `eotf_lut`, `gammut_matrix` (sic), `tone_mapping`, `oetf_lut`, `standard`, `transfer`, `range`, `max_luminance`, `min_luminance`.
- **HWC programs the DPP stages for every layer, SDR and HDR alike.** Each layer is linearised, gamut-mapped into the blend space and re-encoded per plane. Blending then happens in a common encoded space, and the DQE does space → panel.

**Formats** (`exynos_drm_dpp.c:79-129`, `cal_9845/regs-dpp.h`):
- All DPPs: 8888 variants, RGB565, **ARGB/ABGR2101010, RGBA/BGRA1010102**.
- L1/3/5 add NV12/NV21/NV16/NV61, **P010**, YUV 10-bit.
- **No FP16 scanout on gs201** (Zuma only).
- Our driver today: DPP0 only, `DRM_FORMAT_XRGB8888` only [code: `gs-decon.c:989`; phone: debugfs plane state `format=XR24`].

### 1.3 Output bit depth [code]

- The panel link is RGB888 with DSC at 8 bpc: `panel-samsung-s6e3hc4.c:798,807`. All downstream hc4 modes are out_bpc 8.
- The DQE runs at 10 bpc internally when fed 10-bit or forced (`force_bpc`; the calibration's `force_dqe_10bpc = true`, §2.3), and dithers down to 8.
- So for banding-free gradients after a gamut transform: scan out 10-bit (XRGB2101010), let the DQE work at 10 bit, and enable display dither.

### 1.4 How downstream exposes DQE to userspace [code: `exynos_drm_crtc.c:1170-1240`]

- `drm_crtc_enable_color_mgmt(crtc, 65, false, 65)`:
  - standard **DEGAMMA_LUT (65)**
  - standard **GAMMA_LUT (65)**, which maps to the per-channel regamma
  - **no CTM**
- Custom blobs:
  - `linear_matrix`, `gamma_matrix` (24-byte `exynos_matrix`)
  - `cgc_lut` (3 x u32[2457], only without CGC DMA)
  - `cgc_lut_fd` (dma-buf with the 3D LUT, the gs201 path)
  - `disp_dither`, `cgc_dither` (4-byte raw reg)
  - `dqe_enabled`, `force_bpc`, a no-op `color mode` enum, `histogram_*`
- LUT blobs carry raw register-scale values, not 16-bit-normalised `drm_color_lut`.
- Connector (panel) properties: `hdr_formats`, `max_luminance`, `max_avg_luminance`, `min_luminance` (`panel-samsung-drv.c:4027-4030`).

### 1.5 Mapping to upstream DRM

**Legacy CRTC color management** maps 1:1 onto the DQE core:

| Upstream property | DQE stage |
|---|---|
| DEGAMMA_LUT (size 65) | DEGAMMA (single curve: reject per-channel-different LUTs in atomic_check, or use red) |
| CTM (S31.32 3x3) | LINEAR_MATRIX, once its fixed-point format is known |
| GAMMA_LUT (size 65) | REGAMMA (per channel) |

The 3D LUT has no legacy CRTC property.

**drm_colorop (plane pipeline)** fits the per-DPP HDR block:
- `1D_CURVE` (sRGB EOTF / PQ_125 EOTF / BT2020 inv-OETF / GAMMA22) or `1D_LUT` → EOTF (129 pts, X/Y programmable, so curves and LUTs are both expressible)
- `CTM_3X4` → GM (S2.16 + offsets)
- `MULTIPLIER` → folded into GM or OETF
- `1D_CURVE` inverse / `1D_LUT` → OETF (33 pts)

The **DQE (post-blend) has no colorop home upstream yet** (see §4.1). Expressed as colorops it would be:
```
1D_LUT(65, shared) -> CTM_3X4 -> 3D_LUT(17, tetrahedral?) -> 1D_LUT(65)
```
The pre-degamma gamma matrix would be a leading CTM_3X4. Interpolation mode of the CGC is not documented; the upstream enum offers only TETRAHEDRAL.

---

## 2. Stock calibration data

### 2.1 Where Android gets it [backup + code]

- `libdisplaycolor.so` is **closed source** (prebuilt, vendor/lib64, 681784 B, dlopen'ed by HWC with `GetDisplayColorGS101()`). The open parts are the interface headers `hwc-common/include/displaycolor/displaycolor.h` and `hwc-gs101/include/gs101/displaycolor/displaycolor_gs101.h`, and the HWC glue in `hwc-gs101/libhwc2.1/libcolormanager/DisplayColorModule.cpp`.
- HWC passes the library:
  - per display: `panel_name` and `panel_serial` (from panel sysfs `panel_name` / `serial_number`)
  - per frame: a `DisplayScene` with layer dataspaces, HDR metadata, color mode, render intent, the SF 4x4 color transform, DBV, nits, lux, temperature
- It gets back DQE and DPP register data, which it turns into the DRM blobs of §1.4.
- File paths (strings in `libdisplaycolor.so` [backup]):
  - `/mnt/vendor/persist/display/factory_cal` (+ `0.pb`) and `/mnt/vendor/persist/display/service_cal`: per-unit.
  - `/vendor/etc/display_golden_<panel>_cal0.pb`: fallback when the serial doesn't match or the factory file is missing.
  - `/vendor/etc/display_colordata_<panel>_cal0.pb`: per-model extras.
  - `/vendor/etc/panel_config`.
  - Log strings `device panel serial [` / `and cal panel serial [` show the library **checks the serial in the file against the panel's**.
  - HWC also reads `/mnt/vendor/persist/display/gamma_calib_data_*.cal` (not present on this unit).
- Panel serial [code: `panel-samsung-drv.c:39-54,340-401`, hc4 `:1308-1313`]: DVT1+ panels give 5 bytes from DCS **0xD6** after the F0 5A5A unlock = 10 hex chars. The factory file's serial `2b8d839104` is 10 hex chars, consistent with this [inferred].

### 2.2 Files found

**[phone]** `persist` = sda1 (PARTNAME=persist). Read with `debugfs -R` (read-only open), nothing mounted:
```
/display/factory_cal0.pb  118583 B  0600 uid 1000 gid 1003  28-Dec-2022
sha256 f2d5ce20623a2b88cc129a9dc4cd3ecf4cbd3005dcc0b96d9ca61210f41d654f  (identical to the backup copy)
```
There are no `hdr_cal_*`, `sdr_cal_*`, `service_cal*` or `gamma_calib_data_*` files.

**[backup]** factory image `vendor.img` (extracted to `tmp/stock-vendor/v`):

| File | Size | Content |
|---|---|---|
| `etc/display_golden_sdc-s6e3hc4_cal0.pb` | 118853 | Same structure as factory_cal0 for a reference panel (serial `b10d052534066b`, build TF1B.220208.006) |
| `etc/display_colordata_sdc-s6e3hc4_cal0.pb` | 1385 | `lhbm_regammas` keyed by DBV ranges "0,126", "127,220", "221,561": near-identity 65-pt curves used while local HBM (fingerprint circle) is on |
| `etc/display_colordata_cal0.pb` | 28276 | s6e3hc3 (Pixel 6 Pro) "LUT3D_TARGET_P3_ADAPTIVE" |
| `etc/displayconfig/display_id_4619827677550801152.xml` | | Android brightness/HDR config (§3) |
| `lib64/libdisplaycolor.so`, `lib64/libexynosdisplay.so` | | HWC + color library |

### 2.3 Format: recovered schema

`libdisplaycolor.so` embeds its protobuf `FileDescriptorProto`s: `src/common/displaycolor.proto` at file offset 0x14818 and `src/gs101/displaycolor_gs101.proto` at 0x13a70. I extracted and decoded them with `protoc --decode=google.protobuf.FileDescriptorProto`. Reconstructed schema: `tmp/colorscripts/desc/common.proto`, `gs101.proto`. Decoder scripts: `tmp/colorscripts/{pbtree,calinfo,gam,mat}.py`.

The file is `displaycolor.proto.gs101.Gs101DisplayColorCalibration`:
```
1 metadata  {soc, ver_major, ver_minor, ver_patch, panel=5, panel_serial=6, desc=7, sw_build=8, scal_ver, xcal_ver, ...}
2 dpp       {eotfs/gms/oetfs map<string, ...>}
3 dqes      map<string brightness_mode, Dqe>   // "BM_NOMINAL", "BM_HBM"
    Dqe { 1 dqe_ctrl {force_dqe_10bpc, cgc_dither_override, cgc_dither, disp_dither_override, disp_dither}
          2 degammas map<string, TransferLut1d>
          3 lms      map<string, Transform{dim, coeff Vector, offset Vector}>
          4 cgcs     map<string "STANDARD_x,LUT3D_TARGET_y", GmLut3dRgb{r,g,b Vector}>
          5 regammas map<string "REGAMMA_TARGET_x", TransferLutRgb{r,g,b Vector}> }
4 display   { 1 pre_cal_gamuts  map<bm, RgbwGamut{r,g,b,w CieXyz(float X,Y,Z), dbv}>
              2 post_cal_gamuts map<bm, RgbwGamut>
              3 lhbm_nits repeated DbvBrightness{dbv, grey_level, cond1_nit, cond2_nit, adj_nit, ...}
              4 refresh_rate_nits, 5 rr_dbv_ranges, 6 panels{brightness_table}, 7 hdr_config{hdr_nits_cap, hdr10_ootf, ambient_tuning_lut} }
5 lhbm_regammas, 6 rr_regammas, 7 comp_regamma_luts
Vector { desc DataDescriptor{sign, int_bit, frac_bit, ...}, attr, min, max, repeated int64 d (packed) }
enums: Transfer {LINEAR, SRGB, SMPTE_170M, GAMMA2_2, GAMMA2_6, GAMMA2_8, ST2084, HLG}, Standard {BT709, ..., DCI_P3=10, ...},
       Lut3dTarget {P3_NATIVE=0, P3_NATIVE_GAMMA22=1, P3_ADAPTIVE=100, P3_BOOST=101, ...},
       RegammaTarget {NATIVE=0, GREY_TRACKING=1, CONTRAST_ADJ=100, LHBM=101}, BrightnessMode {BM_NOMINAL, BM_HBM}
```

### 2.4 This unit's factory_cal0.pb [phone + decoded]

**Metadata:** soc = GS101 (1), ver 1.0.1, panel `sdc-s6e3hc4`, panel_serial `2b8d839104`, desc "generated by display color library", sw_build `Android/factory_cheetah/cheetah:Tiramisu/TF1B.220327.021.A7/9162659:userdebug/test-keys`.

**dqes:** for both BM_NOMINAL and BM_HBM:
- `dqe_ctrl = {force_dqe_10bpc: true, cgc_dither_override: true, cgc_dither: 69 (0x45), disp_dither_override: true, disp_dither: 165 (0xa5)}`. Decoded with the dither bitfield of §1.1:
  - 0x45: EN, FRAME_CON (temporal), TABLE_SEL_G
  - 0xa5: EN, FRAME_CON, TABLE_SEL_R, TABLE_SEL_B
- `cgcs["STANDARD_DCI_P3,LUT3D_TARGET_P3_NATIVE"]` and `["...P3_NATIVE_GAMMA22"]`: 3 x 4913 values, 13-bit unsigned, max 4096 = 1.0, blue innermost.
- `regammas["REGAMMA_TARGET_NATIVE"]`: 3 x 65. A per-channel ≈x^(1/2.2) curve; fitted exponent 0.45-0.46 below 3/4 of the range, deviating near the top. It encodes linear light to panel drive with per-channel white gains. Endpoints: nominal R 4074, G 4060, B 4096; HBM R 4052, G 4090, B 4096.
- `regammas["REGAMMA_TARGET_GREY_TRACKING"]`: 3 x 65, near-linear with the same endpoint gains. Used after the `_GAMMA22` 3D LUT, which works in encoded space [inferred].
- **No `degammas` or `lms` entries.** Degamma and linear matrix for a given mode (sRGB/"Natural", P3, "Boosted") are computed at runtime by libdisplaycolor [inferred].

**display.pre_cal_gamuts** (native panel, measured, absolute XYZ in cd/m²):

| | R x,y | G x,y | B x,y | W x,y | W Y (nits) |
|---|---|---|---|---|---|
| BM_NOMINAL (dbv 1706) | 0.6836, 0.3161 | 0.2346, 0.7160 | 0.1359, 0.0557 | 0.3112, 0.3282 | **505.3** |
| BM_HBM | 0.6839, 0.3161 | 0.2342, 0.7175 | 0.1359, 0.0556 | 0.3118, 0.3269 | **1002.9** |

Primary luminances, nominal: R 130.7, G 348.0, B 35.2 nits.

**display.post_cal_gamuts** (after calibration to the P3 target):

| | R | G | B | W | W Y |
|---|---|---|---|---|---|
| NOMINAL | 0.6786, 0.3205 | 0.2668, 0.6874 | 0.1502, 0.0625 | 0.3110, 0.3266 | 500.4 |
| HBM | 0.6779, 0.3211 | 0.2642, 0.6906 | 0.1512, 0.0629 | 0.3099, 0.3270 | 996.7 |

That is DCI-P3 primaries (0.680/0.320, 0.265/0.690, 0.150/0.060) within about 0.003.

**Post-cal white is not D65.** It is (0.311, 0.327), about 0.002 / 0.002 off D65 (0.3127, 0.3290), measured on the factory instrument. The golden panel measured (0.308, 0.324). I can't tell whether Google targets a slightly bluish white on purpose [inferred].

**display.lhbm_nits:** dbv 85/171/273/853 at grey 150 → 8.2/16.1/25.5/79.5 nits (cond1) and 7.9/16.0/25.1/80.9 (adj). LHBM-specific, not the normal brightness curve.

**Golden panel**, for comparison: native R 0.6841/0.3156, G 0.2339/0.7174, B 0.1367/0.0531, W 0.3081/0.3239 at 500.4 nits nominal and 996.2 HBM. Units differ only slightly, so the golden file is a reasonable fallback for other units.

**Derived** [inferred; `tmp/colorscripts/mat.py`]: linear-light sRGB(D65) → native panel RGB, from the pre-cal primaries and the measured white (0.3112, 0.3282), normalised so the largest row sum is 1 (white keeps 99.2% of native peak):
```
sRGB->native   [ 0.7222 0.2386  0.0392 ]   P3->native  [ 0.8739 0.0831  0.0430 ]
               [ 0.0384 0.9568 -0.0049 ]               [ 0.0069 0.9888 -0.0054 ]
               [ 0.0163 0.0702  0.8967 ]               [-0.0005 -0.0010 0.9848 ]
```
- The small negative terms mean sRGB/P3 blue is very slightly outside the native gamut: about -0.5%, so clipping is invisible.
- This matrix plus the native ≈2.2 response is a usable first-order correction without the 3D LUT.
- The per-unit 3D LUT additionally fixes primary non-additivity and channel crosstalk. Native R+G+B sums to (0.315, 0.336) rather than the measured W (0.311, 0.328), so the panel is measurably non-additive.

### 2.5 Reading from the panel [code]

- The S6E3HC4 driver (downstream and ours) never reads gamma/MTP or color registers. Only the ID/serial (0xD6 or 0xA1) and extinfo (0xDA/0xDB/0xDC/0xA1) are read.
- The panel's internal gamma is factory-trimmed in the DDIC OTP. Its primaries are not exposed over DSI in any documented way.
- **The persist protobuf is the only per-unit colorimetry source.** It must be preserved: it's in the backup, and persist stays read-only.

---

## 3. Panel side: modes, brightness, HDR

**DDIC color features** [code: `display-samsung-6.1/panel/panel-samsung-s6e3hc4.c`]:
- No gamut commands (no sRGB clamp, no P3/native switch, no SCR/"color mode" register), no ACL changes in the init sequence, no MTP colour reads.
- The panel runs native gamut, gamma ≈2.2, factory white. Stock does all colour in the DQE.
- HWC has generic sysfs paths for `acl_mode` / `cabc_mode` (`libexynosdisplay.so` strings), but hc4 doesn't implement colour modes.
- Our mainline driver (`panel-samsung-s6e3hc4.c`) likewise sends none [code].

**Brightness** [code: hc4 `:1631-1662`; backup: displayconfig XML]:

| | nits | DBV | Android slider |
|---|---|---|---|
| Normal | 2-600 | 4-2047 | 0.0-0.6 |
| HBM | 600-1000 | 2900-4095 | 0.6-1.0 (`hbm_mode`, WRCTRLD 0xc0) |
| Measured full-white | 505 at DBV 1706; 1003 in HBM | | (§2.4) |

- Our driver's `max_brightness` is 2047 (normal range only); 2048..4095 are noted as HBM [code: `panel-samsung-s6e3hc4.c:41`].
- HBM policy (displayconfig XML): ambient > 5725 lux, ≤ 300 s per 1800 s window. Thermal caps: 465 / 297 / 213 / 150 nits.

**HDR capabilities reported by stock** [code: hc4 `:1668-1672` + `getprop` in `reference/stock-cp4a`]:
- `hdr_formats = HDR10 | HLG`; max_luminance 1000 nits, max_avg 120 nits, min 0.0005 nits.
- `ro.surface_flinger.has_HDR_display=true`, `has_wide_color_display=true`, `use_color_management=true`.

**HDR headroom policy** (`sdrHdrRatioMap` in the displayconfig XML):
- HDR/SDR ratio is 8.0 at SDR white 2 nits, 7.99 at 75 nits, then about 600/SDR down to 1.311 at 457 nits. So HDR peak is about 600 nits while SDR white is ≤ 457 nits.
- Above 457 it rises again to 1.667 at 600 nits, i.e. 1000 nits peak with HBM.
- In other words, stock lets HDR highlights use the full normal range (600 nits) and HBM (1000) only when SDR brightness is already high.

---


## 4. Upstream state (late 2026)

Kernel facts marked [code] were checked in our 7.3.8 tree. The rest comes from web research of mainline, the mailing lists and compositor git as of 2026-12 (agent clones in `/tmp/cmresearch/*`). Points the agent could not confirm are marked unverified.

### 4.1 DRM color pipeline (drm_colorop)

**Merge history:**
- Merged in **6.19**: "Color Pipeline API w/ VKMS" V13 by H. Wentland / A. Hung; core commit `cfc27680ee20`.
- Docs: `Documentation/gpu/rfc/color_pipeline.rst`, https://docs.kernel.org/gpu/rfc/color_pipeline.html.
- 7.4 adds `DRM_COLOROP_FIXED_MATRIX` (YCbCr→RGB, `f6c58e4ae87c`); not in 7.3.8.

**What 7.3.8 has** [code]:

| Item | Details |
|---|---|
| Types (`include/uapi/drm/drm_mode.h:879-985`) | `1D_CURVE`; `1D_LUT` (`drm_color_lut32`, SIZE, LINEAR interpolation); `CTM_3X4` (S31.32 **sign-magnitude**, 4th column = offset); `MULTIPLIER` (S31.32); `3D_LUT` (SIZE = N per edge, index = R + N·(G + N·B), TETRAHEDRAL) |
| 1D curves (`include/drm/drm_colorop.h:42-128`) | SRGB_EOTF / _INV (piecewise), PQ_125_EOTF / _INV (10000 nits = 125.0), BT2020_INV_OETF / _OETF, GAMMA22 / _INV (pure power) |
| Driver helpers (`drm_colorop.h:405-424`) | `drm_plane_colorop_{curve_1d, curve_1d_lut, ctm_3x4, mult, 3dlut}_init()`, `drm_colorop_set_next_property()`, `drm_plane_create_color_pipeline_property()`. **Plane-only.** |
| Client cap | `DRM_CLIENT_CAP_PLANE_COLOR_PIPELINE` (= 7) needs atomic. Returns -EOPNOTSUPP if no plane has a pipeline (`drm_ioctl.c:376-392`). With the cap set, `COLOR_ENCODING` / `COLOR_RANGE` are **hidden** from the client (`drm_mode_object.c:428-434`), so YUV planes need FIXED_MATRIX (7.4) to stay usable. CRTC DEGAMMA_LUT / CTM / GAMMA_LUT are unaffected. |
| Drivers in 7.3.8 | `amd/display/amdgpu_dm/amdgpu_dm_colorop.c`, `i915/display/intel_color_pipeline.c` (also xe), `vkms/vkms_colorop.c`. Nothing for msm / rockchip / mediatek / exynos planes. |

**Per-driver pipelines** (agent):
- AMD DCN3+: curve → mult → 3x4 → shaper (curve + 1D LUT) → 3D LUT → blend curve + LUT.
- Intel ver ≥ 12: 1D LUT → CSC → 1D LUT, plus a 3D LUT on newer parts.

**No post-blend (CRTC) colorop pipeline is merged.** Series in flight:
- Collabora (N. Prado, A. D'Alessandro), "Introduce support for CRTC (post-blend) color pipeline":
  - v3, 21 patches, 2025-12-23.
  - Adds CRTC `COLOR_PIPELINE`, `DRM_CLIENT_CAP_CRTC_COLOR_PIPELINE` (hides legacy GAMMA / DEGAMMA / CTM) and `drm_crtc_create_color_pipeline_property()`.
  - Implementations: mediatek ccorr/gamma and vkms.
- Igalia (M. Wen), AMD post-blend colorops: v3, 2026-11-24.
- Also unmerged: R. Mader's `DRIVER_PLANE_COLOR_PIPELINE` guard (2026-06).

### 4.2 Compositors (agent; versions per their git tags)

**KWin**:
- Plane `COLOR_PIPELINE` offload since 6.6 (2026-02); on by default for all vendors on master; override with `KWIN_DRM_USE_COLOR_PIPELINE`.
- Post-blend uses the legacy CRTC DEGAMMA / CTM / GAMMA.
- Internal model (`doc/color-management.md`, `src/core/colorpipeline.*`): per-surface `ColorDescription` → blend space → output. Ops are TF, inverse TF, matrix, multiplier, tonemapper, 1D LUT and 3D LUT, with fusion.
- Offload only when a plane pipeline matches and the output isn't set to "prefer accuracy"; otherwise shaders.
- **Blend space**: output primaries encoded with gamma 2.2. In SDR mode 1.0 = reference luminance; in HDR mode 1.0 = max output luminance.
- SDR reference white default 200 nits. Night light = blend-space white-point change.
- Tone mapping: in ICtCp, a modified Reinhard on intensity relative to reference white.
- `wp_color_manager_v1` v3, color-representation v1.

**Weston**:
- color-management v2 plus color-representation since 15.0; color-lcms.
- DRM plane colorop offload (`libweston/backend-drm/colorops.c`) since 16.0 (2026-07); FIXED_MATRIX in 17-beta.

**wlroots**:
- 0.19: `wlr_color_manager_v1` + HDR output.
- 0.20: color-representation, v2.
- Color transforms are **Vulkan renderer only** (GLES2 has none); no KMS colorops.

**Mutter**:
- color-management v2 in GNOME 50, with an "sdr-native" mode for wide-gamut panels.
- HDR via KMS Colorspace / HDR_OUTPUT_METADATA; no plane colorops.

**Smithay**:
- **Nothing merged**: 0.7.0 / master 2026-12-09 has no color-management module, no colorops, no renderer color transforms. [code: our `.deps/smithay` = 0.7.0 also has none]
- Draft PRs #1143 (protocol scaffolding) and #982 (lcms transforms, stale). Forks with HDR experiments: dividebysandwich `hdr-for-niri`, alexparlett PR #7.
- niri and cosmic-comp: no HDR or color management. Gamescope: generic colorop support still in open PRs (#2113, #2218, #2566).

### 4.3 Protocols and clients (agent unless marked)

**color-management-v1** (staging):
- Releases:
  - v1: wayland-protocols 1.41 (2025-02).
  - v2: 1.47 (2025-12). `srgb` and `ext_srgb` TFs deprecated as ambiguous, `compound_power_2_4` added, 64-bit identities.
  - v3: 1.49 (2026-06). `create_windows_bt2100`.
- Features:
  - ICC
  - parametric descriptions (named or explicit primaries, named or power TFs, luminances min/max/reference, mastering metadata, `extended_target_volume`)
  - windows_scrgb
- PQ and HLG imply reference white **203 cd/m²**; the sRGB defaults are 0.2 / 80 / 80.
- **[code]** The Rust crate `wayland-protocols` 0.32.13 (already in `cheetah-shell/Cargo.lock`) ships `wp_color_manager_v1` **version 3** and `wp_color_representation_manager_v1` v1 under the `staging` feature.

**color-representation-v1**: alpha mode, YCbCr coefficients and range, chroma siting.

**Clients**:

| Client | Status |
|---|---|
| GTK | ≥ 4.18, still opt-in (`GDK_DEBUG=color-mgmt`) on 4.25 |
| Qt | 6.10.1+ |
| mpv | 0.40+ (gpu-next, `--target-colorspace-hint`) |
| Chromium | 141+, on by default; tags SDR as gamma22 |
| Firefox | behind `gfx.wayland.hdr` |
| SDL3 | 3.2.6+ |
| GStreamer waylandsink | 1.28 |
| Mesa Vulkan WSI | 25.1+ (VK_EXT_swapchain_colorspace and hdr_metadata over the protocol) |

**[phone]** panvk on Mesa 26.3.1 exposes `VK_EXT_swapchain_colorspace` and `VK_EXT_hdr_metadata`.

### 4.4 Practice: how a compositor should do color

- **Model**: every surface has an image description; it is converted to a blend space; the blend result goes through an output transform to the panel. Luminance is anchored on reference white: SDR white maps to the output's reference luminance, and HDR content above it uses the headroom.
- **Untagged / sRGB content: decode with pure gamma 2.2, not piecewise sRGB.** This is protocol v2 guidance and what KWin and Chromium do. It is visibly different near black on OLED.
- **Blend space**:
  - Gamma-2.2-encoded output primaries (KWin) is cheap and fits 8- or 10-bit buffers.
  - Linear / scRGB (1.0 = reference white, > 1.0 for HDR) needs fp16 and an extra pass.
  - Shader composition is the reference path. KMS colorops are an optimisation for direct scanout and post-blend, and offload is used only when the result is identical (KWin's matchPipeline / "prefer accuracy").
- **Tone mapping**: BT.2390 EETF or libplacebo spline (default); KWin uses a Reinhard variant in ICtCp.
- **Android** (for contrast): SurfaceFlinger composes in Display-P3. The per-layer dataspace goes to HWC, which programs the DPP EOTF / GM / OETF for each layer and the DQE (degamma → LM → CGC → regamma) per display. HDR uses per-layer SDR dimming driven by `sdrHdrRatioMap` (§3).

---

## 5. Recommendation

### 5.1 Kernel driver (gs-decon)

**Step 0, prerequisites (no new UAPI):**
1. Add `"dqe"` (0x1c2a0000, 0xf000) to the decon0 node in `gs201.dtsi`, and later `"cgc-dma"` (0x1c0be000).
2. At stage 0, log DECON DATA_PATH_CON_0 (main + 0x200, ENHANCE_PATH bits [14:12]) and DQE CON registers. This shows what the bootloader leaves enabled. I did not read them: no MMIO tool on the phone, and I avoided raw /dev/mem reads.
3. Add plane formats **XRGB2101010 / ARGB2101010** to DPP0. Mind Google's byte-order naming, as with 8888 (`IDMA_IMG_FORMAT_ARGB2101010` = 19, `ABGR2101010` = 18 in `cal_9845/regs-dpp.h`; verify which one is DRM's XRGB2101010 by test).
4. Enable DQE 10-bpc mode (GLOBAL_CON bit20) and display dither. The panel link stays 8 bpc.

**Step 1, legacy CRTC color management:**

`drm_crtc_enable_color_mgmt(crtc, 65, true, 65)`:

| Property | DQE stage | Notes |
|---|---|---|
| DEGAMMA_LUT | DEGAMMA, single curve | Reject LUTs whose R/G/B differ, or expose size 65 and use green |
| CTM | LINEAR_MATRIX | After the coefficient format is pinned down experimentally |
| GAMMA_LUT | REGAMMA | Per channel |

- Write in `atomic_flush`. Latch with SHD_REG_UP_REQ bit28 together with the flip.
- Re-send everything after screen-off / power loss, as downstream does.
- This is standard UAPI that any compositor understands. Degamma 2.2 → linear matrix (blend primaries → native) → regamma with the factory per-channel `REGAMMA_TARGET_NATIVE` already gives sRGB-correct colour with factory white balance. The 3D LUT then only adds the second-order (non-additivity / crosstalk) fix.

**Step 2, full DQE through a CRTC colorop pipeline instead of custom properties:**
1. Carry the Collabora CRTC color-pipeline series (v3) in the cheetah tree, rebased.
2. Expose: `1D_LUT(65)` (or a `1D_CURVE` with {GAMMA22, SRGB_EOTF, PQ_125_EOTF} implemented by filling the 65-pt degamma) → `CTM_3X4` → `3D_LUT(17)` → `1D_LUT(65)`, each with BYPASS.
3. Our compositor is the only consumer, so churn in an out-of-tree UAPI before merge is tolerable. Keep the legacy properties as the fallback front-end of the same internal `struct gs_dqe_state`.
4. 3D LUT loading: direct SRAM writes first (7371 MMIO writes, only on change), CGC DMA later.

**Do not** add Samsung-style custom blobs (`cgc_lut`, `linear_matrix`, …). They are the kind of ABI that would need replacing later.

**Step 3, HDR / video, later: per-plane colorops on the DPP HDR blocks:**
- Pipeline: `1D_LUT(129)` / `1D_CURVE` EOTF → `CTM_3X4` (GM S2.16 + offsets) → `1D_LUT(33)` / `1D_CURVE` inverse OETF. Present on all of L0-L5.
- Plus FIXED_MATRIX for YUV (7.4) on L1/L3/L5 when video overlays are added.
- The L1/3/5 tone-mapping block (luminance-driven 33-pt curve) has no upstream colorop type. Leave it unexposed and tone-map in shaders.
- Planes, AFBC and scaling come before any of this. Only direct scanout of a PQ or YUV video needs it.

**Luminance / HDR capability: no new kernel UAPI.**
- DSI panels have no EDID or HDR_OUTPUT_METADATA, and the panel takes no HDR signalling (it's a gamma-2.2 SDR panel driven brighter).
- The compositor gets primaries and white from the calibration file, and luminance-vs-DBV from a device profile:
  - normal 2-600 nits over DBV 4-2047
  - HBM 600-1000 nits over DBV 2900-4095
  - measured 505 nits at DBV 1706
- Optionally expose HBM levels (DBV 2048-4095) through the backlight with `max_brightness` 4095, as downstream does, gated by policy.

### 5.2 Compositor (Smithay)

**What Smithay gives us today**:
- No color management.
- GlesRenderer custom shaders: `compile_custom_texture_shader` / `compile_custom_pixel_shader` with uniforms (`.deps/smithay/src/backend/renderer/gles/mod.rs:1840,1969`).
- Offscreen targets in `Abgr16161616f` / `Abgr2101010` (`gles/format.rs:22-23`).
- `render_texture_from_to`.
- DRM backend support for any property through the raw `drm` crate (we would program CRTC color properties ourselves).
- **Protocol bindings**: `wayland-protocols` 0.32.13 `wp::color_management::v1` (v3) and `wp::color_representation::v1`. We write the server-side state ourselves; draft #1143 is a reference.

**Mali-G710 (Panfrost, GLES 3.1, Mesa 26.3.1)** [phone]:
- `GL_EXT_color_buffer_half_float`, `GL_EXT_color_buffer_float`, `GL_EXT_float_blend`, `GL_OES_texture_half_float_linear`, `GL_OES_texture_3D` / `GL_EXT_texture3D`, `GL_EXT_texture_norm16`, `GL_EXT_texture_sRGB_decode`, `GL_EXT_shader_framebuffer_fetch`.
- `EGL_EXT_pixel_format_float`, `EGL_KHR_gl_colorspace`, dma-buf import with modifiers.
- So fp16 blending and 3D-LUT shaders are available.
- **Scanout is the limit**: gs201 DPP has no FP16 (10-bit RGB / P010 at most), and our driver today offers only XRGB8888.

**Internal representation** (KWin-like, implemented now even where only SDR is used):
```rust
struct ImageDescription {          // from wp_color_management or defaults
    primaries: Primaries,          // xy r,g,b + white (named or explicit)
    tf: TransferFunction,          // Gamma22 | SrgbPiecewise | Power(f32) | Pq | Hlg | Linear(ext) | Bt1886
    lum: Luminances,               // min, max, reference (cd/m²); defaults per TF (sRGB 0.2/80/80; PQ 0.005/10000/203)
    mastering: Option<Mastering>,  // primaries + min/max lum, maxCLL/maxFALL
}
struct OutputProfile {             // from factory_cal0.pb (fallback: golden) + panel table
    native: Primaries,             // pre_cal_gamuts (nominal)
    native_tf: Gamma22,            // + per-channel regamma (REGAMMA_TARGET_NATIVE) for grey balance
    lut3d: Option<Lut3d17>,        // P3->native per unit, BM_NOMINAL / BM_HBM variants
    peak_nits(dbv), hbm_peak,      // 505@1706, ~600@2047, ~1000 HBM
}
enum ColorOp { Tf(TF), InvTf(TF), Mat3x4([f32;12]), Mul(f32), ToneMap(params), Lut1d(..), Lut3d(..) }
struct ColorPipeline(Vec<ColorOp>) // with fusion: drop inverse pairs, merge matrices/muls
```
- Per surface: `pipeline(surface_desc → blend_space)`.
- Per output: `pipeline(blend_space → panel)`.
- A codegen'd or uber shader implements any pipeline.
- An offload pass tries to map the output pipeline onto the CRTC (§5.1 step 1/2) and plane pipelines onto DPP colorops (step 3). Accept a mapping only if it is exact. The shader path is always the fallback and reference, and also the test oracle: compare a screenshot of the shader path against the offloaded path.

**Now (SDR, correct colour on the wide-gamut OLED)**:
1. Default every untagged surface to sRGB primaries + **gamma 2.2** + reference 1.0. Accept the protocol for tagged clients (Chromium, Qt, mpv, GTK opt-in) for SDR descriptions (sRGB / P3 / BT.2020 primaries, gamma22 / sRGB / power).
2. **Blend space** = Display-P3-D65 primaries (or native primaries), gamma-2.2 encoded, 1.0 = SDR reference white. Render directly into the scanout buffer: XRGB8888 now, **XRGB2101010** once the driver has it. No extra pass, same cost as today.
3. **Output transform** blend → panel:
   - (a) Today, in the composition shader: decode 2.2 → 3x3 matrix to native from `pre_cal_gamuts` (§2.4) → optional 3D LUT texture (factory 17^3) → per-channel regamma (factory 65-pt) → encode.
   - (b) Once DQE step 1/2 exists, move (a) into the CRTC, so the GPU shader only does surface → blend. Direct scanout of a fullscreen sRGB/P3 surface is then still colour-correct.
4. **Calibration source**: a small tool (host or phone) reads `/mnt/vendor/persist/display/factory_cal0.pb` (mount persist **read-only**, or extract once into our partition/rootfs). It falls back to `/vendor/etc/display_golden_sdc-s6e3hc4_cal0.pb`. It writes a compositor profile (JSON + raw LUT files). Check `metadata.panel_serial` against the panel's 0xD6 serial once the panel driver exposes it.

**Later (HDR10 / HLG / scRGB)**:
- Blend in **linear fp16** (1.0 = reference white, > 1 = HDR) offscreen only when an HDR surface is visible.
- Add a final pass: tone-map to the panel's current headroom (BT.2390 EETF or spline against peak nits), then output transform, then 10-bit scanout.
- Raise DBV for headroom and scale SDR down by the same factor, keeping SDR at the user's brightness. Follow stock's policy: headroom up to about 600 nits within the normal range, and HBM (1000 nits) only when SDR is already bright and thermal/time budgets allow (§3 `sdrHdrRatioMap`, HBM window 300 s / 1800 s).
- Global SDR dimming can be offloaded to the DQE linear matrix (diag(k)). Per-layer dimming stays in shaders, or the DPP GM matrix if offloading planes.
- Advertise `max_lum` = current headroom × reference via `preferred_changed2` as brightness changes.
- Advertise only once we can honour them: PQ and HLG TFs, BT.2020 primaries, `set_luminances`, mastering metadata, `windows_scrgb` (ext_linear).
- Do HDR video direct scanout through the DPP colorops only after the shader path is validated.

**Later still**: ICC (`icc_v2_v4`) through lcms2 by baking 3D LUTs; night light as a white-point change of the blend space (KWin); accessibility transforms (DQE gamma matrix, pre-degamma).

### 5.3 Open items to verify on hardware

1. DQE linear and gamma matrix fixed-point format and identity value (test pattern with diag(k); or a stock register dump via the exynos debugfs).
2. CGC index order and interpolation (feed the identity LUT, then a single-node bump).
3. Whether the bootloader leaves DQE / dither enabled (read DATA_PATH_CON_0).
4. The input domain of the `P3_NATIVE` versus `P3_NATIVE_GAMMA22` 3D LUTs [inferred: linear + REGAMMA_NATIVE versus 2.2-encoded + GREY_TRACKING].
5. **Verified on cheetah** — DMA ID 16 for XR30 and AR30, see the hardware follow-up above.
6. The persisted panel serial versus 0xD6.
