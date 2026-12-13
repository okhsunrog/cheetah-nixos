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

## First soft wake after boot, generation 70

On 2026-12-13 the Pixel 7 Pro reproduced the transition from normal
shadows to crushed shadows. This run used the same kernel image, system
packages and installed shell as generation 69. The out-of-tree display
modules were built from linux-omamobile branch cheetah-7.3.8, commit
b3d99c0e01. Both loaded ELF build IDs matched. The passive
[DSIM history](README.md#passive-s6e3hc4-transition-history) was active.
The original fault also occurred without the recorder on generation 69.

### Reproduction

The original log showed a first Power blank at 354.089 s of uptime,
a wake at 356.192 s and a 60 → 120 → 60 Hz transition. For the replay
we used one 432 × 936 fullscreen SHM client, the same six-column grid
as Cheetah Shell's `frame-client --levels`, a Pixel 8 Pro USB webcam,
Natural, XR24, 1440 × 3120 and DBV 921. A timer replayed the previous
boot's interactive intervals using synthetic input. The client
resubmitted the same image every 13 ms during the active part of each
interval, stopping 1.75 s before its end. These were the target
120 Hz intervals in seconds since boot.

```text
225.250–231.552  231.751–241.014  241.652–244.856
245.028–261.085  262.008–264.153  265.452–297.074
311.671–318.285  335.965–340.881  341.788–347.620
```

The client made 5276 updates. At 353.897 s the panel was at 60 Hz and
vblank was off. The shell reported off at 354.125 s and on at 356.228 s.
We had held the Power key for 179 ms, waited for panel_asleep=1, waited
another 2100 ms, then pressed it for 236 ms. The cover was swiped away
after wake. The interval between kernel sleep_end and prepare_begin was
2197 ms. These two pairs of timestamps refer to different operations.

The camera recorded 5 samples/s across the blank. The shadow statistic
was (Y40 − Y0) / (Y96 − Y0) using median samples of the grey patches.
The same camera viewed the same grid in each measurement. The score is
relative and depends on exposure, white balance and crop. The transition
is bounded by the last visible grid before blank and the first stable
grid after the cover. The optical recording cannot resolve which DSI
command caused it.

| State or intervention | Shadow ratio |
| --- | ---: |
| Before the first Power blank | 0.548 |
| First soft wake, stable sample | 0.283 |
| Rewrite DBV 921 | 0.285 |
| Pixel off via brightness 0, restore DBV | 0.310 |
| Display off and on via bl_power without Sleep In | 0.303 |
| Park DECON and restore KMS with screen_off=1, no panel sleep | 0.310 |
| Another ordinary soft wake | 0.276 |
| Reset GPIO on one blank with soft_sleep=N | 0.519 |
| Three more soft wakes with soft_sleep=Y | 0.552, 0.518, 0.549 |
| Second workload replay in the same boot | 0.517 |

After recovery the same timers ran with a 559 s offset, again producing
5276 updates. The shell's off and on messages were 2.107 s apart by
journal timestamps. Shadows stayed normal. The workload alone did not
reliably trigger the change. Comparing first wakes across boots still
requires further samples.

The user also saw the fault. The XR24 framebuffer matched across all
these samples (SHA-256 `8b50d60ad77095b6c5f9408dbcec32e0b78380c18abfedc7d2fcde92756c336b`).
Both matrices were bypassed. All 65, 65 and 4913 DRM LUT entries matched
Natural. These checks cover DRM property contents, not SRAM. All 19
panel fields matched between the faulty first wake and the first good
soft wake after recovery, including 0F = 80. VDDI, VDDD and VCI used
dummy regulators. A GPIO reset does not establish a supply power cycle.

### Driver observations

| Cycle | Appearance | TE On 35 transfer, µs | Black request to start, ms | Black done to 29, ms |
| --- | --- | ---: | ---: | ---: |
| 1, reset at shell startup | Normal | 5 | 1.134 | 0.350 |
| 2, first soft wake | Dark | 816 | 15.224 | 0.288 |
| 3, soft wake | Dark | 10 | 6.422 | 0.360 |
| 4, forced reset | Normal | 6 | 2.542 | 0.285 |
| 5, soft wake | Normal | 6 | 3.329 | 0.321 |
| 6, soft wake | Normal | 536 | 14.512 | 0.306 |
| 7, soft wake | Normal | 5 | 1.842 | 0.303 |
| 8, second workload replay | Normal | 4 | 1.242 | 0.306 |

The 94 recorded transfer results and prefixes matched, with no dropped
events. The history includes the first six bytes of a DCS command and
a marker for the DSC PPS. In both appearances DECON recorded the black
frame latch and completion before Display On (29) and a successful
brightness command (51 03 99) before the first plane latch. A long
TE On transfer also occurred on a good wake. Host transfer time includes
scheduling delays.

Each cycle had **two** Display Off (28) sequences. In Linux
`drm_panel_disable()` first calls `backlight_disable()`. The S6E3HC4
backlight handler sends 28 and lowers VREG and AMP. The panel disable
callback then sends that whole sequence again. On the first faulty
transition the last AMP write (F4 50) and Sleep In (10) started 16 µs
apart. In Google's display-samsung-6.1 S6E3HC4 disable path the driver
waits for vsync after the display-off sequence before Sleep In. A useful
controlled comparison would isolate duplicate suppression from the wait.
The repeated sequence also occurs with normal shadows, so the trace
alone cannot attribute the symptom to it.

## Comparing Display Off and sleep synchronization

Generation 71 used the same system packages, kernel image and installed
shell as generation 70. Changes were confined to the S6E3HC4, DSIM and
DECON modules. The kernel commits were 192970755e and 050a109650.
The two diagnostic parameters start disabled. To keep the inherited
panel handover identical, the test selected each combination after
startup and before the first Power blank. All runs used the original
normal soft-sleep path and the same framebuffer, Natural LUTs and DBV 921.

The 60 Hz DECON hardware TE counter continued to advance with the frame
trigger masked. The driver sampled that counter for up to 20 ms while
vblank was off. The synchronized path waited another 8820 µs after
detecting an edge, matching the 8400 µs TE width and 5% margin used
in the Google S6E3HC4 and common panel drivers. This estimates the
falling edge. It does not sample the TE wire or implement Google's
pre-Display-Off handling of changeable TE.

Each main trial replayed the same scheduled interactive intervals and
Power press as generation 70, starting once on a fresh boot. The client
used the same pixels for all updates. Before and after hashes covered
the entire framebuffer. The camera statistic below is the median of
20 per-frame (Y40 − Y0) / (Y96 − Y0) samples in each stable window.
This differs slightly from the earlier five-frame calculation. These
are correlated samples of one panel state, not independent wake trials.

| First soft wake | Display Off count | AMP to Sleep In, ms | Detected TE to Sleep In, ms | Shadow ratio |
| --- | ---: | ---: | ---: | ---: |
| Control | 2 | 0.023 | — | 0.540 → 0.318 |
| Single Display Off | 1 | 0.022 | — | 0.531 → 0.298 |
| TE wait | 2 | 20.411 | 8.893 | 0.508 → 0.315 |
| Both | 1 | 25.661 | 8.904 | 0.545 → 0.347 (camera reconnected) |

The two waits succeeded. Waiting for the TE edge took 11.500 ms with
both off sequences and 16.736 ms with one. The total AMP to Sleep In
time includes this wait and the subsequent margin. The count of recorded
DSI transfers fell from 94 to 85 with single_off. The control had the
same dark appearance as the first captured transition on generation 70.
Each switch alone and their combination still produced crushed shadows.
These observations rule out either change as a sufficient fix for this
replay. They do not prove that the off sequence has no effect on incidence.

The webcam disconnected before the fourth blank. Its replacement burst
was taken after reconnecting and repositioning the camera, with no
further sleep and an unchanged framebuffer and wake trace. At this new
position a continuous recording across a GPIO reset measured 0.355
before and 0.527 after recovery. VSYS_PWR_DISPLAY at DBV 921 and
60 Hz measured 273.9 mW over 9.16 s before and 284.0 mW over 15.28 s
after reset (the initial 120 Hz interval was excluded). This is one
paired observation. The power delta has not been validated as a
classifier for this problem.

### Timing controls

For a separate short run on another boot, the same SHM client stayed
static and Power was pressed at 65.8 s of uptime. Wake after 2.104 s
kept the ratio at 0.546 → 0.541. Black request to frame start was
14.974 ms. A long delay there can also occur on a healthy wake.

On another boot we kept the same static image and restored the original
354 s blank time and final input burst, omitting the earlier interactive
intervals. The ratio was 0.528 → 0.527. Display power over 18 s windows
at 60 Hz was 282.9 and 282.7 mW. This run logged a flip timeout at
10.196 s before the inherited-state reset. The counter stayed at one
throughout the measurements. The original symptom and both full-load
controls occurred without a flip timeout.

The complete panel snapshots (all 19 fields plus rate and brightness)
were identical across the four main runs and both static controls. TE On
(35) took 4–6 µs in all four main runs, despite taking 816 µs at the
first captured failure on generation 70. The long transfer is therefore
unnecessary for this symptom.

Across generations 70 and 71 the original full workload on the first
soft wake produced two failures in two independent boots. The three
modified full-load variants each failed on their one boot. A repeated
workload after GPIO reset on the same boot had stayed normal. The earlier
47 post-recovery wake samples exercised different conditions and should
not be pooled with first soft wakes to estimate a failure rate.

An additional trial with the original input timing but static content
was interrupted by a separate system update before the first blank. It
provides no optical outcome. The six completed generation 71 trials do
not distinguish repeated frame submissions from repeated rate switches.
Test that separation before attributing the issue to either subsystem.
