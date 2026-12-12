# Pixel 7 Pro color measurements, 2026-12-12

## Android CP4A.261205.008.B2

The Android system ran at 1080×2340. The Settings SDR page reported SRGB
with ENHANCE for Adaptive and COLORIMETRIC for Natural. In a live Adaptive
register dump the primary plane used RA24, DPP0 IO was 0xc0, GLOBAL_CON
was 0x00100113, DATA_PATH_CON_0 was 0x30b1 and DQE size was 0x09240438.
This is 8-bit storage feeding a 10-bit internal path with display dither.

| DQE0 stage | Adaptive | Natural | Natural with Night Light 4000 K |
|---|---|---|---|
| Gamma and linear matrices | off | off | off |
| Degamma | off | on | on |
| CGC | on | on | on |
| Regamma | on | on | on |
| CGC and display dither | 0x45 and 0xa5 | 0x45 and 0xa5 | 0x45 and 0xa5 |

In these three captures regamma matched the device's BM_NOMINAL
REGAMMA_TARGET_GREY_TRACKING at all 195 channel samples. This comparison
used the private persist profile. Plane 0 and plane 2 EOTF, gamut and OETF
were off in the SDR captures.

Reading CGC registers did **not** produce a reliable table. Twelve consecutive reads of the
same scene yielded 12,970 out of 14,739 entries with only one distinct
in-range value at each index. The remaining 1,769 positions disagreed
even after rejecting the 0xdeadc0de pattern. No conclusion about a specific
factory CGC target, interpolation or the Night Light implementation follows
from these data. Obtain the submitted DRM property blobs or the HWC input
before trying to reproduce that transform.

## Enhanced HDR brightness

The Settings preview contains a standard and an HDR image. Manual screen
brightness was 76 throughout. The values below come from SurfaceFlinger,
DisplayManager and panel0-backlight, without a photometer. SDR white was
296.876648 nits in every reading. The displayed peak is a software target.

| Enabled | Boost | HDR layer reported | Display target, nits | Panel DBV |
|---|---:|---|---:|---:|
| no | 1 | no | 296.88 | 1012 |
| yes | 0 | yes | 296.88 | 1012 |
| yes | 0.25 | yes | 315.76 | 1076 |
| yes | 0.5037461 | yes | 373.56 | 1274 |
| yes | 0.75 | yes | 466.87 | 1593 |
| yes | 1 | yes | 599.08 | 2044 |

For this preview the five enabled points fit
`target = SDR_white + intensity² × (allowed_peak − SDR_white)` within
0.01 nit. The endpoints and midpoint came from the UI. The 25% and 75%
points were set through the observed secure setting. Both HDR keys were
absent before the test and removed again afterwards. The effective settings
returned to enabled and 1.0.

Between the UI midpoint and maximum, plane 2 and plane 4 OETF Y tables
changed at 31 of 33 points each. Plane assignments varied across captures.
The preview used a temporary touch indicator to keep frames flowing. Some
DECON dumps showed a reset or idle state despite the active UI. Do not
infer a global DQE bypass policy from those dumps.

For Cheetah Shell keep enablement distinct from the intensity slider. Take
the allowed peak from content, thermal and panel constraints. Apply the
boost only when HDR participates in the frame and compensate SDR layers
so ordinary UI white stays stable. The Rust helper models the measured
interpolation only. It does not control brightness or implement tone mapping.

## Linux 7.3.8-cheetah

The running NixOS generation 55 had a two-resource DT. A temporary
out-of-tree build against its exact kernel development output supplied the
two GS201 addresses for this board only. The in-tree driver requires the
named DT resources for opt-in modes. The updated DTB was cross-compiled
and validated locally. That first test used temporary modules only.

After parking the stock Linux driver, stage=0 dqe=1 read DATA_PATH_CON_0
0xb1, GLOBAL_CON 0x133, DPP0 IO 0x80 and nine zero DQE control registers.
This is a handover reading after Linux ran, not a cold bootloader sample.

A Pixel 8 Pro in USB webcam mode observed the real 1440×3120 panel. With
8-bit internal processing, identity LUTs caused repeated grey ramps. Using
10-bit DPP and DECON processing plus DQE display dither 0xa5 fixed that
even with XR24 buffers. DMA ID 19 produced wrong colors and an alpha-
dependent result. ID 16 (BGRA1010102 in DMA byte order) gave the intended
RGB bars and smooth ramp with both XR30 and AR30. Primary blending is
disabled. Turning off red in GAMMA_LUT extinguished the red bar and turned
grey into cyan. Removing the tables restored grey.

The test rejected short degamma and gamma blobs and a non-shared degamma.
The sleep run disabled the CRTC from AR30 with both tables, observed
60 Hz, masked trigger and panel_asleep=1, woke to XR30 and returned to
XR24 at 120 Hz. No late flips or timeouts were reported. The camera
verifies gross channel and gradient behavior only. This does not establish
color accuracy, the number of optically distinguishable levels or HDR
support in the Linux compositor.

## Android HWC buffers and Linux calibration

The two uncached HWC DMA buffers contained identical 29,478-byte CGC
tables in stable SDR scenes. The active Natural and Adaptive cubes were
different from one another and from the raw P3 factory target. The Natural
cube was unchanged at DBV 232 and 1586. Night Light at 2900, 3600 and
4000 K and the wide-color stimulus changed the tables. In a separate HDR
scene the reported target was 621.08 nits with SDR white at 464.86 nits,
DBV 2963 and active plane EOTF, gamut and OETF. Only the two SDR profiles
without Night Light were exported. Each export is private to this panel.

On Linux, driving the gamma matrix with signed Q2.12 and the linear matrix
with signed Q2.14 produced the expected channel changes, including
R' = (R − G)/2 on grey. The CGC input index is 289R + 17G + B. A single
bright (1,1,1) corner in the first cell gave about half intensity at
(0.5,0.5,0.5) and a quarter at (0.25,0.5,0.75) relative to reference
patches. This agrees with tetrahedral interpolation at the sampled points.
The camera cannot characterize rounding errors.

## Intermittent crushed shadows on S6E3HC4

The 135×135 Floppa icon crop in the shell's XR24 framebuffer was identical
before and after recovery, including its #235C72 background. The same
defect persisted in direct KMS grey steps with the shell stopped, with and
without calibration, at 60 and 120 Hz, on XR24 and XR30. A normal display
sleep did not clear it. At DBV 1024, the same XR24 framebuffer at 120 Hz
changed visibly after a panel reset during a CRTC disable/enable cycle.
The Natural input, output and CGC blobs matched all 65, 65 and 4913
nodes on readback. Both matrices were bypassed. The user confirmed the
recovered appearance. The webcam records the change, not absolute color.

To compare, run `kms-test levels /var/lib/cheetah-color/natural.bin`
with the shell stopped. Record the panel externally and compare the
calibrated XR24 steps immediately before and after the blank. For a
forced reset, temporarily set the panel module's `soft_sleep` to N for
the test and restore the original value afterwards. Keep brightness
constant. With good colors, six ordinary wakes and six full resets,
a NixOS reboot and a round trip through Android all preserved them.
These trials identify a recovery path, not the register or event that
originally put the panel in the dark state.

Generation 56 installed the persistent DQE modules and shell. A manual
sunlight boost request at maximum normal brightness returned to off
within four seconds without renewal. The outdoor ALS trigger has not
been verified in sunlight. Generation 57 adds kernel change e95841367c.
It resets a panel inherited from the bootloader at the first blank and
keeps ordinary soft sleep after a successful native initialization.
On boot the panel logged handover at 4.91 s and a single reset at 10.00 s.
Repeating the levels sequence on generation 57 preserved the recovered
appearance and the reset count remained one.

On generation 58 the dark state recurred after the first-blank fix.
At 120 Hz, Adaptive and DBV 1187, a full hardware reset across one
Power cycle restored the appearance. The user confirmed that a subsequent
ordinary soft sleep kept it correct. Both `modetest -M gs-decon -p`
dumps matched byte for byte. So did XR24 scanout below the first 144
rows of the app drawer (SHA-256
`5e99a9818d201b236333d01fb9e00fab08419e148aa1154e5b02605fddd374e1`).
KMS readback alone cannot confirm the physical color state. The first
blank is insufficient to prevent all recurrences.

For manual recovery while the shell is running, start with the screen
awake and run `ssh root@cheetah.local bash -s < scripts/recover-panel`.
Press Power to turn off the screen, wait for the confirmation, then
press it again. The script restores the original soft sleep setting on
exit, including a 30 second timeout. This can cause a brief flash.

## S6E3HC4 register snapshots

Generation 61, kernel modules f39a44ecdf, 2026-12-12. The
[panel snapshot](README.md#linux-panel-readback) reports seven DCS and
twelve vendor entries. Three pre-reboot reads at fixed settings agreed.
On the installed module, the following changes were reproducible.

| Controlled change | Observed readback |
| --- | --- |
| DBV 1187 → 874 → 1187 at 60 Hz | 52 = 04a3 → 036a → 04a3, all other panel fields unchanged |
| 60 → 120 Hz at DBV 1187 | B9 = 04 → 51, BD = 2181830303 → 2101830303 |
| Two soft sleep cycles, back at 60 Hz | 0F = c0 → 80 → c0, all other fields unchanged |
| Read while asleep | Both files returned EHOSTDOWN, panel_asleep stayed 1 |

The rate command 60 read 00 in both modes. Use DECON and B9/BD when
comparing refresh modes. The diagnostic byte 0F alone is unsuitable
for classifying dark colors. IRC read 21, SP read 0909090a0a0a, VREG
read 1717171717 and AMP read 70 with the screen on. These are digital
register values. Voltage, luminance and the actual appearance of this
sample were not measured. Capture a visually confirmed dark case and
the recovered screen under matching conditions before inferring a cause.
