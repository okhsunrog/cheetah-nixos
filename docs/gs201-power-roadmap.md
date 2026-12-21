# Cheetah power roadmap

The objective is lower energy per day at the same display luminance,
network reachability, interactive latency and thermal margins. Compare
like-for-like rail maps and separate a dark display, idle Linux, system
suspend and active work. A lower rail total in a different workload is
weak evidence. Do not add estimated savings for shared rails.

## Status on 2026-12-14 · generation 104

| Area | Verified | Remaining work |
|---|---|---|
| CPUFreq | Global schedutil interval 2000 µs, selected from six Chromium windows | **Next** — [profile ACPM and validate EAS and audio latency](gs201-dvfs.md). Compare energy per workload against Android. |
| Sleep and TMU | Explicit deep sleep, Power blanks only, six SoC zones recovered after two deep cycles with gs201_pm=2 | Longer standby, additional wake sources and aborted transitions. Wi-Fi wake from deep sleep remains unavailable. |
| Charging | [10 W EPP, measured M5 input, handover, profiles and PD cable identity](gs201-charging.md) | Repeat fixed PD after NO_AUTOIBUS, quantify the battery power gap, include synchronized ODPM load in charging PI, handle idle receiver temperature availability and qualify more sources and cables. Xiaomi 20 W is unverified. |
| Shell | Fullscreen hit testing, rotation after SensorProxy restart, [Battery](../cheetah-shell/docs/battery.md) in English and Russian | History graphs deferred. Verify the 80% hold over a full unattended cycle and one-shot reset at full charge on hardware. |
| Boot | Early Pocketboot selected the generation kernel and overlaid DTB on two ordinary boots of 104. One-shot 89 used the slot kernel. [Boot guide](../nix/README.md#selecting-an-image) | Verify future image changes across cold boot and rollback. Generation 89 has a known power-profile ordering cycle. |
| Awake idle | Earlier ODPM work reduced display submissions, MIF and Wi-Fi power | Recheck DSI ULPS, Wi-Fi runtime D3 and wake path, INT votes and camera power domains on matching rail maps. |

The CPUFreq worker cost is separate from the shell's [frame scheduler](../cheetah-shell/docs/0007-frame-scheduler.md). The TMU fix restored readings and did not establish the energy cost of a frequency change.

## Acceptance measurements

* Keep the stock 24-channel map for comparison. Document every temporary
  channel substitution. Record repeated windows, energy-counter resets,
  temperature, frame counts, display content, radio traffic and USB state.
* Use a separate unplugged run to validate whole-device drain. A connected
  USB cable changes power paths, wake sources and the state of HSI0.
  Treat any energy-counter sum as a subtotal. For a daily budget measure
  mWh in each state and per wake, then weight by actual dwell times.
* Run paired tests of response time and reliability. Count failed resumes,
  panel color changes, missed first packets, underruns, failed charging
  transitions and time to the first presented frame. Retain the previous
  NixOS generation and its matching boot images.

## Track A — screen-off time

**[GS201 platform sleep](gs201-sys-sleep-results.md)** now succeeds
on Cheetah through logind with both RTC and physical Power wakes, active
AoC services and Wi-Fi firmware retention. A 15 minute automatic cycle
on battery gave about 0.41 W at the gauge and 193 mW on the 24 measured
rails. Longer battery standby and additional wake sources remain important
for acceptance.
Keep results for s2idle, SoC sleep and MIF collapse separate.

1. **s2idle readiness.** [The two 100-cycle series](gs201-s2idle.md)
   passed on generations 78 and 80. Generation 80 enabled automatic
   battery-only s2idle 30 s after the panel turns off. The remaining
   work includes longer standby trials and complete wake coverage.
   Validate the RTC alarm and power button independently. Verify the kernel
   paths for UFS, USB gadget, host and PD roles, touchscreen, audio, Wi-Fi
   and display. Start with short supervised cycles and an RTC fallback.
   Capture suspend_stats, wakeup_sources, alarm reason, current and wake
   latency. Repeat with the cable detached before estimating battery life.
   System sleep should be gated by inhibitors for calls, playback, camera,
   active USB transfers and updates. Avoid lighting the screen for a
   maintenance wake. The swipe cover is optional and cannot authenticate.
2. **Wi-Fi reachability.** System suspend, firmware deep sleep and runtime
   PCIe D3 are three distinct transitions. Do not make the latter two
   prerequisites for the first RTC and button tests. Incoming Wi-Fi wake is still missing. With automatic sleep disabled,
   a blank panel alone leaves the system awake. Use an inhibitor during
   transfers that must survive a manual suspend request.
3. **Power off and charge transitions.** Verify plug/unplug, thermal
   limits, low-battery handling, OTG and role swaps separately. Keep the
   existing charge and brownout protections. Keep the P9412 handover regression in the test matrix.
   Track the board's external OTG path independently of display idle work.

## Track B — awake idle and activity

1. **INT votes.** Coordinate one ACPM rate owner with minimum requests
   for camera, display, MIF and other active users. The stock GS201
   mif_int_map has pairs 546→100, 1014→155, 1352→200, 1539→267,
   2028→332, 2730→465 and 3172→533 MHz. These are policy inputs.
   Use actual supported OPPs and applied clock rates. On rises establish
   INT headroom before increasing the load. Lower the dependent clocks
   first on the way down. In gs201-csis.c replace the saved-rate restore
   with a scoped minimum request. Its WDMA request defaults to 400 MHz.
   An end-of-stream restore of a stale rate can overwrite a newer vote.
   Exercise overlapping streams, failed starts, decode, camera, display
   and resume. Check actual INT and MIF clocks after every transition.
2. **DSIM and display.** First split USB, UFS and display activity against
   L2S_PLL_MIPI_UFS. Prove a bounded DSIM exit, PLL restoration, TE and
   first-frame path after a long idle before using ULPS for shorter gaps.
   Begin with long idle deadlines. Price entry and exit, use a minimum
   dwell and back off on failure. Track DQE restoration, brightness,
   refresh changes and the first soft wake. The panel has its own frame
   memory. No periodic KMS commits or synthetic vblank loop.
3. **genpd.** Start by mapping devices, ownership and effective runtime
   state without changing power. Android has four explicit parent links:
   DISP → DPU, G3D → EMBEDDED_G3D, PDP → IPP, ITP → DNS. Bring up one
   domain with consumers pinned on, then verify quiescence, CMU and
   non-CMU context, IOMMU, secure handoff, interrupts and parent order.
   Integrate a power-off path only for a block with proven restart.
   Camera is a stronger measured candidate than TPU in the present idle
   workload. GPU runtime PM alone did not save energy in the four-window
   trial. Revisit G3D with context restore and domain support.
4. **LTPO and clients.** Treat panel self-refresh separately from the
   compositor's existing automatic 60/120 Hz policy. Keep 10 Hz inside
   the panel/kernel and keep presentation feedback accurate. Introduce
   FIFO, commit timing and content hints with client tests, including
   static applications, video and the first interaction after idle.
   Avoid reintroducing a continuous tick to implement protocol timing.

## Wi-Fi runtime D3 work packages

The stock CP4A interrupt capture has a level interrupt named
dhdpcie_host_wake on gpa6 line 1. Its Bluetooth host wake is a separate
edge interrupt on line 6. The GS201 Cheetah board currently configures
the Wi-Fi pin as EINT but the PCIe endpoint does not bind it. The live
Linux interrupt table has the Bluetooth line and PCIe INTx. The
brcmfmac/of.c out-of-band setup is for SDIO. Do not replace the ordinary
PCIe data interrupt. Firmware in-band device wake (host → chip) cannot
by itself deliver an incoming wake to the host with the link stopped.

### W1 — establish the wake path

* Check the actual firmware's bus:hostwake_oob response. Google's
  dhd_linux.c checks it as a capability. Do not blindly set it.
* Bind the extra IRQ separately from PCIe INTx/MSI. Confirm that the
  gpa6-1 level and polarity match the board and the CP4A handler.
  Count events while keeping the link accessible. A lack of IRQs in
  D0 is inconclusive. Use a supervised short D3 exchange with a timer
  fallback if the firmware asserts the line only during host sleep.
* Keep the handler minimal. Latch a pending wake and schedule resume.
  Acknowledge and rearm after the device clears the level. Handle
  already-asserted IRQs and prevent an interrupt storm.

### W2 — endpoint state machine

* Introduce runtime_pm references covering TX, RX, firmware requests,
  mailbox, console polling and work queues. Serialize transitions with
  system sleep, driver removal, firmware recovery and PCIe error paths.
  Stop new posts, drain outstanding work, arm wake and recheck pending
  events before committing. A TX arriving during entry must survive.
* Reuse the D3 inform/ACK and host-ready handling from
  brcmf_pcie_pm_enter_D3 and brcmf_pcie_pm_leave_D3 in
  drivers/net/wireless/broadcom/brcm80211/brcmfmac/pcie.c.
  They currently service suspend/resume and freeze/restore. They are
  insufficient as runtime callbacks on their own. An ACK timeout can
  leave firmware state unknown. Recover through a controlled reset or
  reload and inhibit further autosuspend after repeated failures.
* Test host-initiated packets, incoming unicast from a separate peer,
  simultaneous RX/TX, multicast, DHCP renewal, scans and reconnect.
  An idle beacon or a successful outgoing ping cannot prove inbound wake.

### W3 — controller and PHY

* Add paired runtime suspend/resume to the GS201 root complex. The
  endpoint must quiesce first. Preserve PCI configuration, MSI/INTx,
  LTR, L1SS, address translation, clocks and the correct PHY state.
  Avoid probing registers while inaccessible. Bring the link up before
  device MMIO and host-ready. A runtime transition must preserve the
  wireless association and leave Bluetooth usable.
* Count D3 entries, ACK timeouts, pending-wake collisions, retrain errors,
  first-packet latency and lost connections. Start opt-in with a conservative
  dwell. Compare the same AP and traffic mix with L1.2 as the baseline.
  Require a net saving including transition energy and local throughput
  before enabling by default.

## Evidence locations

The matching source trees are in kernel/src-7.3.8, upstream/google-display-src
and tmp/dhd-src. See docs/wifi-power.md, docs/idle-power-research.md and
upstream/omamobile/device/cheetah/SUSPEND-PLAN.md. Source notes for earlier
versions describe experiments. Re-check the installed kernel and board.
The most useful Google files for W1–W3 are dhd_custom_google.c (IRQ),
dhd_linux.c (firmware capability), dhd_pcie_linux.c (runtime PM) and
pcie-exynos-rc.c (link and PHY).
