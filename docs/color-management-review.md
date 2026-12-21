# Review: GS201 color management (kernel, NixOS, Cheetah Shell)

Date: 2026-12-12. Reviewed read-only. Nothing was run on the phone.

Scope:
- kernel `~/cheetah_dev/kernel/src-7.3.8` (branch cheetah-7.3.8): 4cb55f0b4f, 695d3ef7ed, a60fbbb070, e29fe51981, d1c5cc4ee0, 353ffe5f13, e95841367c, f39a44ecdf
- nix c0ac022, 1bcf66c, 5b6460e, 2bdd9b2
- cheetah-shell d96f478 (plus the later change to `src/sensor.rs` in 60339ca)
- `cheetah-color` export and README, as far as they define the profile format

References: `docs/color-management-research.md`, `cheetah-color/measurements.md`, and the downstream code in `upstream/google-display-src/display-samsung-6.1`.

Line numbers refer to the files at the current HEAD.

---

## 1. High severity

### H1. Short custom blobs cause out-of-bounds kernel reads (memory safety)

`drivers/gpu/drm/google/gs-decon-main.c:1207-1208`:

```c
ret = drm_property_replace_blob_from_id(crtc->dev, dst, value, size,
                                        -1, -1, &changed);
```

In 7.3.8 the helper's signature is `(dev, blob, id, max_size, expected_size, expected_elem_size, replaced)` (`drm_property.c:772-778`). The code passes `size` as **max_size**. Any blob from 1 byte up to `size` is therefore accepted for both `GS_GAMMA_MATRIX` and `GS_CGC_LUT`. There is no further length check in atomic_check, and two places then read the full expected size:
- `gs_matrix()` (`gs-dqe.c:132-138`) reads 72 bytes of `drm_color_ctm`.
- `gs_dqe_prepare()` (`gs-dqe.c:164-168`) reads 4913 × 8 = 39 304 bytes.

The data beyond the blob is adjacent kernel heap. It goes into DQE registers and SRAM, so it shows up on screen. If it crosses into unmapped vmalloc space it oopses. Exploiting this needs DRM master, which the compositor or any session process that can take master has.

Core uses `-1, sizeof(struct drm_color_ctm), -1` for CTM (`drm_atomic_uapi.c:441-444`).

**Fix:** `drm_property_replace_blob_from_id(dev, dst, value, -1, size, -1, &changed)`. Add a negative test to kms-test. KUnit currently covers only the 65-point LUT check.

### H2. Nobody has checked that the CGC SRAM actually holds the LUT, and writes happen mid-scanout

`gs_dqe_prepare()` (`gs-dqe.c:150-169`) writes 7371 words directly into the CGC SRAM from `atomic_begin` (`gs-decon-main.c:1065`) while DECON is scanning out. It then relies on SHD bit 30 (`gs-decon-main.c:655-658`). The comment says this is "shadow SRAM". No evidence supports that:

- Downstream writes the CGC LUT a second time on the next update after every change (`cgc->first_write`, `exynos_drm_dqe.c:758-767` and `1063-1067`). This means either a ping-pong bank that has to be brought back in sync, or writes that can be lost while the block is busy.
- On stock, live MMIO reads of the SRAM were unstable. 1 769 of 14 739 entries disagreed and there were 0xdeadc0de holes (`measurements.md`, "Reading CGC registers did not produce a reliable table").
- The Linux "matched all 65, 65 and 4913 nodes on readback" result compares the **DRM property blobs**, not the hardware SRAM (`measurements.md`, crushed-shadows section). The camera tests (single corner bump, tetrahedral check) used one write per test on a static scene.

Possible failures:
- A subset of cells silently holds the wrong value. You would see local hue errors in some colors only.
- The bank alternates between old and new after a later GLOBAL or DQE latch. The colors would change after an unrelated flip.

Neither shows up in grey ramps.

**Verify:**
- With frames masked (`screen_off=1`, or the trigger masked), read the SRAM back after a commit and compare all 14 739 values with the blob.
- Repeat with frames running.
- Switch A→B→A with flips in between, and check a single-cell bump each time.

**Mitigation, cheapest first:**
- Mirror `first_write`, i.e. rewrite the same LUT on the next commit.
- Write the SRAM only while the trigger is masked.
- Move to CGC DMA as Android does on gs201.

---

## 2. Medium severity

### M1. Panel debugfs can leave a Samsung B0 offset armed

`panel-samsung-s6e3hc4.c:204-231`. For a vendor register, the code sends `B0 <offset> <cmd>` and then reads. If `mipi_dsi_dcs_read()` fails (timeout or short read), the loop breaks. Level 2 is relocked, but nothing confirms the DDIC consumed the B0 selector. If it is still armed, the next write of that register lands at the stale offset:
- `0xbd` is written by `s6e3hc4_write_rate()` on every rate switch or boost.
- `0xf4` and `0x92` are written during init.

That would misprogram drive, timing or voltage registers, the same class of state as the unexplained "dark panel".

The risk is low-probability but cheap to remove:
- On a failed vendor read, send a harmless re-select, or don't touch that register.
- Or always pair the read with a write-free B0 reset.

The file also holds `ctx->lock` across up to 19 DSI transactions. A slow read blocks `set_refresh_rate()` and therefore the commit tail. That only matters while root reads the file.

### M2. Sunlight boost: bounded, with gaps in thermal coupling and edge cases

The time budget is correct:
- Lease 3 s, at most 30 s on, then at least 180 s off (`:398-425`, `:454-503`).
- Worst case is 9 × 30 = 270 s per rolling 1800 s, under stock's 300 s.
- Disable, unprepare, any backlight write (`:906`) and the delayed work all end it.
- On a DSI error it retries every second and keeps `hbm=true`.
- A dead or stalled shell cannot hold HBM.
- The command order matches downstream `s6e3hc4_set_hbm_mode()`: feat then WRCTRLD on, WRCTRLD then feat off.
- The 0xbd HBM tables match downstream `display-samsung-6.1/panel/panel-samsung-s6e3hc4.c:400-426`.

Gaps:
- **Thermal**: the code checks only `max170xx_battery` < 38 °C and `big-thermal` < 75 °C (`:477-478`). It ignores the panel (`disp` NTC) and the virtual-skin zones that now exist (T2a and thermal-virtual). Stock caps HBM by skin temperature (465/297/213/150 nits). Prefer `virtual-skin` or `disp` once they are in the deployed DT.
- `s6e3hc4_cool()` requires `temp > 0` (`:442`). Any reading at or below 0 °C refuses the boost. That is a real case outdoors in winter with bright snow. Use an `IS_ERR`/error check instead of the sign.
- An inherited panel keeps `ctx->hz == 0` until the first rate change or blank (`ctx->hz` is set only in prepare and `set_refresh_rate`). The store then returns -EBUSY (`:472`). If the shell stays at 60 Hz from boot, the boost never works.
- `s6e3hc4_remove()` (`:1116-1127`) does not end the boost. `devm_delayed_work_autocancel` cancels the off timer. `rmmod` during a boost leaves the panel in HBM until the next prepare. The budget (`hbm_retry`) also resets on module reload. This only affects development, but it is a "stuck in HBM" path.
- When the store returns -EBUSY with `ctx->hbm` already on (for example blank or pixel_off), the boost runs until its lease expires (≤ 3 s) instead of ending immediately. This is harmless.
- `thermal_zone_get_zone_by_name()` takes no reference. Nit.
- Android uses the BM_HBM calibration while in HBM. The shell keeps the nominal profile during the boost, which costs slight accuracy at DBV 3200.
- About the dark-state investigation: the HBM drive tables (`0xbd 21 00/80 83 03 01`, `00 00 00 01 00 03 00 0b`) differ from normal ones only in fields that `panel_vendor` already reads (`drive`, `drive_table`). Comparing a captured dark state against these tables would rule a stale HBM table in or out cheaply.

### M3. Shell: user adjustments go into the pre-degamma (encoded) matrix

`src/dqe.rs:89-127` and `:233`: Custom saturation, Kelvin, Night Light and color-blindness aids are all written to `GS_GAMMA_MATRIX`. That stage runs before degamma, on sRGB-encoded values:
- Diagonal gains (Kelvin, Night Light) behave almost like linear gains with an exponent of about 2.2. The warm shift is about twice as strong as the coefficients suggest (blue 0.44 encoded ≈ 0.16 linear), but this is consistent.
- Saturation and the grayscale "correction 1" use Rec.709 luminance weights on encoded values. That neither preserves luminance nor matches Android, which applies its color transform in linear light. HWC folded Night Light into the CGC (measurements: Night Light changed the tables).

For Natural and Custom (degamma on), the linear `CTM` is the correct slot: degamma → LINEAR_MATRIX → CGC. The shell currently forces it to 0 (`dqe.rs:231`). Adaptive has no degamma, so there the matrix stays in encoded space in either slot. Treat it as an "adjustment", not colorimetry.

### M4. Shell: one failed commit leaves calibration off until a setting changes

`src/dqe.rs:160-184`: `applied = Some(key)` is set even when `commit()` fails. The next `update()` with the same key returns early. Recovery happens only after a preference change, a session resume or a power toggle. `failed` only forces a reload once the key changes. Possible failures include EINTR, -EBUSY, or a temporarily missing property while modules reload.

Fix: leave `applied` unset on error and retry with backoff.

### M5. Forward-looking: no "DQE lost power" path, and LUT-only commits assume TE-driven frames

This is relevant to the idle-power agent:
- The kernel keeps `q->active`, the size registers, the CGC SRAM and `cgc_pending` across all transitions. It resets them only through `gs_decon_park()` (`gs-dqe.c:200-243`, `gs-decon-main.c:692-716`). Downstream drops everything on power-off or hibernation and resends it (`exynos_dqe_reset`, `exynos_drm_dqe.c:1178-1182`). If DPU or DQE power gating or a DECON re-init is ever added, it must clear `q->active` and force `cgc_pending` so that all stages, including the SRAM, are rewritten.
- `gs_decon_crtc_atomic_flush()` (`:1076-1079`) handles LUT-only commits by setting SHD bits and waiting for the next frame start. That works only while the hardware TE trigger runs continuously. With an on-demand or software trigger, a LUT-only commit would wait for the 100 ms flip timeout unless it kicks a frame.

### M6. Kernel ABI design: custom blobs, undocumented layout

- `GS_GAMMA_MATRIX` and `GS_CGC_LUT` (`gs-dqe.c:112-124`) are the Samsung-style custom blobs the research recommended against (§5.1). This is pragmatic for replaying HWC profiles, but nothing documents the layout:
  - `GS_CGC_LUT` is 4913 × `drm_color_lut`, 0xffff = 4096 (1.0), in hardware order with **blue fastest** (index = 289R + 17G + B, verified in measurements.md). The future `DRM_COLOROP_3D_LUT` is red fastest and uses `drm_color_lut32`.
  - `GS_GAMMA_MATRIX` is a 3×3 `drm_color_ctm` without offsets, clamped to ±2 Q2.12.

  Document both in a header comment and in the shell. When a CRTC colorop pipeline arrives, transpose in the kernel for the 3D_LUT op and keep the custom property as a legacy front end.
- Define how the custom props interact with a future `DRM_CLIENT_CAP_CRTC_COLOR_PIPELINE`. That cap hides DEGAMMA/CTM/GAMMA, but our custom props would stay visible. Either hide them too or reject the combination.
- `gs_dqe_update()` reads DRM properties directly. There is no internal `gs_dqe_state` that a colorop front end could fill (research §5.1 step 2.3), so expect a refactor before colorops.
- Because DRM values are normalized to 0xffff = 1.0, the 13-bit headroom above 4096 can't be reached. That is fine for SDR. A colorop `1D_LUT` with lut32 could expose it later if it is ever needed.

---

## 3. Low severity and design notes

- **No panel binding.** `/var/lib/cheetah-color/*.bin` has no panel serial (`cheetah-color/src/main.rs:186-232`, `shell src/dqe.rs:65-69`). After a panel swap, the old unit's 3D LUT is applied silently. Add the serial, or a hash of it, to v2 of the format once the panel driver exposes 0xD6. Check it in the shell.
- **Fallback is "native"** (oversaturated) when the profile is missing (`dqe.rs:211-217`). Research §2.4 already derives a primaries-only sRGB→native matrix from `factory_cal0.pb`/golden. That would be a better fallback through degamma, CTM and gamma.
- **CGC dither 0x45 only with CGC** (`gs-dqe.c:229-230`). When only the standard DEGAMMA/CTM/GAMMA are used, the bpp+2 → 10-bit step truncates before display dither. Android keeps 0x45 on. This is a minor bias, not banding.
- **Matrix rounding.** `drm_color_ctm_s31_32_to_qm_n()` truncates the magnitude (`drm_color_mgmt.c:138`), so the error is up to 1 LSB (2.4e-4 in Q2.12). Values outside ±2 are clamped without an error. Nit.
- **Probe hard-fails.** `gs_dqe_probe()` errors (unknown `dqe` > 3, missing resources on a non-cheetah gs201 board) abort the whole display probe (`gs-decon-main.c:1615-1619`, `gs-dqe.c:81-89`). Degrading to `GS_DQE_OFF` with a warning would be safer.
- **Blocking color commits in the shell's main loop** (`dqe.rs:234`, `AtomicCommitFlags::empty()`). Each slider step costs one blocking commit, about one frame, outside the flip. That causes some Settings stutter while dragging and leaves color unsynchronized with content. Smithay can't merge the props into its flip, so this is acceptable for now.
- **Sensor thread.** In auto mode with lux unavailable, it drops and reconnects the system bus every second (`src/sensor.rs:126-133` → `:77`).
- **Group permissions.** The udev rule (nix c0ac022/1bcf66c, `nixos/hardware.nix:86-87`) gives the whole `video` group write access to `brightness` and `sunlight_boost`. Every user app runs as that uid in `video`, so any app can strobe brightness or request HBM. The kernel bounds make this safe for the panel, not for photosensitive users. That is acceptable for now. A dedicated group for the shell would be tighter.
- **Doc and code drift:**
  - measurements.md says "The in-tree driver requires the named DT resources", but e29fe51981 added the hard-coded cheetah fallback (`gs-dqe.c:49-65`). The deployed DT (kernel738) relies on it.
  - Commit e95841367c is phrased as a fix, but measurements.md (generation 58) shows the dark state recurring.
- Panel debugfs sits in the debugfs root (`:1106`) instead of the connector or panel debugfs hook. Nit.

---

## 4. Verified correct

Kernel register programming against downstream `cal_9845` + DQE_V3 offsets:
- GAMMA_MATRIX 0x1400 (14-bit fields, Q2.12), DEGAMMA 0x1800, LINEAR 0x1c00 (16-bit fields, Q2.14), CGC_CON 0x2000, REGAMMA R/G/B 0x2404/0x2488/0x250c (stride 0x84), CGC/DISP dither 0x2800/0x2c00, CGC SRAM 0x4000/0x8000/0xc000 with 2457 words each, `CGC_END` 0xe664 < 0xf000.
- Matrix packing (low half = even coefficient, last register low only) matches `dqe_reg_set_{gamma,linear}_matrix()`.
- Two's-complement masking is right.
- The identity is 4096 or 16384, consistent with the measured R' = (R−G)/2.

LUT handling:
- 65 points, exact length enforced in atomic_check (`gs-dqe.h:78-86`, core allows shorter).
- Degamma requires equal channels, and only red is written.
- Regamma is per channel.
- 0xffff→4096 rounds exactly against the shell's `(v*65535+2048)/4096`. KUnit covers all 0..4096.

Bypass: every NULL property writes CON=0. XR24 with no properties leaves the DQE path, TEN_BPC, DPP IO and dither untouched (true bypass). XR30 with no properties runs a 10-bit pass-through with dither 0xa5. That matches the Android dump: GLOBAL_CON bit 20, DATA_PATH 0x30xx, DPP IO 0xc0.

Atomic split:
- There are no hardware writes in atomic_check.
- SRAM writes happen in atomic_begin, and control registers are written under `dc->lock` in plane update or flush.
- One SHD request carries the DMA address, the DPP format, bit 28, and bit 30 when needed.
- State dup, destroy and reset handle blob references correctly.
- `color_mgmt_changed` is set by custom set_prop.
- LUT-only commits without the primary plane are latched and complete their event.
- DPMS off parks, disables everything and requests bit 30. The next enable rewrites all stages including the SRAM (`!old->active`).
- Rate switches don't touch DQE.
- Shutdown and remove park, so a kexec'd kernel finds DQE off. If DQE is inherited on, the driver drops to inspect-only.

Panel:
- An inherited panel's regulators are enabled in probe, so the first-blank reset is balanced.
- HBM and LHBM are mutually exclusive.

Shell:
- The profile decode checks length, magic, mode byte, FNV-1a and value ≤ 4096.
- The cube is passed in blue-fastest order, matching the kernel and hardware.
- Blob IDs are destroyed after the commit (the kernel holds its own ref).
- There is **no** shader color transform, so calibration is applied once, post-blend, for both GLES composition and direct scanout.
- Direct scanout of AR30 requires an opaque surface.
- The preferences file is written atomically, not while sliding.
- The boost lease is renewed only with raw lux ≥ 5725, auto and outdoor on, and DBV 2047 written.

---

## 5. HDR readiness

The current design is SDR-correct: Android's Natural and Adaptive DQE profiles are replayed on sRGB-encoded blending, matching SF's sRGB color mode. It closes no doors, with three points to keep in mind:
- **Blend and encoding contract.** The profiles expect sRGB-encoded input with SDR white at 1.0, and the CGC clamps at 1.0. HDR therefore needs the research §5.2 path: linear fp16 offscreen, then tone map, then re-encode to this contract at the current headroom, with DBV raised and SDR scaled down. The free linear CTM (Natural) can carry global SDR dimming as diag(k). Keep it free, which argues for moving the user matrix there only together with the dimming factor (see M3).
- The unused `hdr`/`intensity` preferences should follow measurements.md: keep enabling HDR separate from intensity, use a quadratic target and a peak from thermal limits (see M2 for the thermal inputs).
- There is no image-description handling yet. Wide-gamut and P3-tagged clients are treated as sRGB.
