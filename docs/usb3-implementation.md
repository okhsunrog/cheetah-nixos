# USB 3 (SuperSpeed) on cheetah: implementation

Status 2026-12-12: implemented and built, **not tested on the phone**. Kernel branch `usb3`
(worktree `kernel/wt-usb3`, base `cheetah-7.3.8` 3cd2e658e4), overlay `nix/overlays/usb3.dtso`.
The PHY driver is built in (`CONFIG_PHY_EXYNOS5_USBDRD=y`): **a kernel rebuild is needed**,
the overlay alone is not enough (see Risks, "overlay on an old kernel").

Tags: [V] verified (source, build, DTB), [I] inferred, [A] assumption to check on the phone.

## 1. Why the port runs at high-speed today

- `gs201.dtsi`: dwc3 has only `phys = <&usbdrd31_phy 0>` (UTMI) and `maximum-speed =
  "high-speed"`. Omamobile's M1 plan chose this on purpose: "Use HS only
  (`maximum-speed="high-speed"`) to skip the USBDP SS lanes and orientation"
  (`upstream/omamobile/device/cheetah/BRINGUP-M1.md`, USB PHY row). Its USB-C plan lists
  SuperSpeed as a later step. [V]
- `google,gs201-usb31drd-phy` used gs101's driver data unchanged (e575b89113, tested on USB 2
  only). With the USB 3 PHY wired up, that would have run gs101's 26 MHz PIPE3 tables on a
  19.2 MHz reference clock (section 2). [V]
- Pixel 6 (raven) with upstream DT at super-speed-plus: "SS link stayed `SS.Disabled` and USB 2
  never connected" (`device/raven/USB-PLAN.md`, a 7.0.6 kernel without the VBUS fix). [V]

## 2. gs101 vs gs201

| | gs101 (Pixel 6) | gs201 (Pixel 7 Pro) | Source |
|---|---|---|---|
| USBDP PHY | phy_version 0x301, sub_phy_version 0x404 (USBDP gen2 v4) | the same | stock `live.dtb`, Omamobile BRINGUP-M1 [V] |
| Register bases (phy / pcs / pma) | 0x11100000 / 0x110f0000 / 0x110e0000 | 0x11200000 / 0x11100000 / 0x110f0000 (+0x100000) | stock `live.dtb` `usbdrd_phy0` [V] |
| PMU isolation (USB20 / USBDP) | 0x3eb0 / 0x3eb4 | the same | stock `pmu_offset`, `pmu_offset_dp` [V] |
| **Reference clock** | **26 MHz** | **19.2 MHz** (`phy_ref_clock = <0x124f800>`) | stock `live.dtb`; `gs201.dtsi` usb_ref_clk comment [V] |
| dwc3 | `google,gs101-dwusb3` glue, SPI 463 | bare `snps,dwc3` at 0x11210000, SPI 379 | dtsi [V] |
| Stock dwc3 quirks | | `snps,dis-u1-entry-quirk`, `snps,dis-u2-entry-quirk`, `snps,usb2-gadget-lpm-disable`, `snps,quirk-frame-length-adjustment = 0x20`, `snps,dis-u2-freeclk-exists-quirk`, `maximum-speed = "super-speed-plus"` | stock `live.dtb` [V] |
| Stock SS tuning (`ss_tune`) | | node disabled, every value 0xffffffff (none) | stock `live.dtb` [V] |

Google's driver (`kernel/google-modules/soc/gs`, branch `android-gs-pantah-6.1-android16`,
`drivers/phy/samsung/phy-exynos-usbdp-gen2-v4.c`) has **no gs101/gs201 conditionals**. It picks
its PMA tables from the DT `phy_ref_clock` (`phy_exynos_usbdp_g2_v4_enable()`): 19.2 MHz gets
`pma_default_sfr_update_19_2Mhz()` + `_19_2Mhz_Gen1()` + `_19_2Mhz_Gen2()`, anything else the
26 MHz `pma_default_sfr_update()` that mainline's `gs101_tunes_pipe3_preinit[]` copies. [V]

What the 19.2 MHz set changes (all PMA registers):
- Gen1 part: LC PLL PMS M/AFC M divider 0x82, S dividers, SDM numerator 0x10 / denominator
  0x27, SDC N, IQ divider bypass, RO PLL phase and SDC N2, LC PLL SSC deviation/frequency, and
  the RX CDR M dividers of lanes 0 and 2 (Gen1 0x082, Gen2 0x104). Without these the PLL and the
  CDR run with dividers for 26 MHz. [V] (that it would not lock at 19.2 MHz: [I])
- Gen2 part: CDR watchdog restart time, LFPS detect filters, TX LFPS timers, bias calibration
  delays, receiver-detect compare delay, CDR data-mode exit extension, RX valid delays (0x300). [V]
- Default-SFR part: RCV_DET Vth 0x05 (26 MHz: 0x07), EDS 0x35 (0x36), CDR lock delay for JTOL,
  common reset for the 4 TX lanes, RX termination 90 ohm by a full write of 0xa0 (no rcal opt
  code), RX equalizer/VGA settings. No "bootloader bug" rewrite of 0x1e90/0x1e94 (the 26 MHz
  routine's typo; the 19.2 MHz routine writes 0x19e0/0x19e4 correctly). [V]

Other differences between Google's driver and mainline (gs101 and gs201 alike) [V]:
- Lock checks: Google polls PLL and CDR lock 1000 x 1 us, accepts any lock bit, and **ignores a
  failure** (enable always returns 0). Mainline polls 40 ms, needs all bits and fails PIPE3 init,
  which fails `dwc3_core_init()`, USB 2 included.
- Google re-runs the whole PHY init on every connection, with the orientation from extcon.
  Mainline programs the lanes at `phy_init()` only, i.e. at dwc3 probe; dwc3 is built in here and
  probes long before the `tcpci_maxim` module reports the orientation.
- Google's `tune_late()` writes the link's `LCSR_TX_DEEMPH*` (0x1121d060/64/68: Gen2 TX preset
  de-emphasis 4, pre-shoot 4) after lock. Mainline dwc3 has no such setting; not ported.
- Google applies "squelch off in U3" after lock; mainline had the table
  (`gs101_tunes_pipe3_postlock`) but never applied it.

Upstream status: André Draszik's "phy: exynos5-usbdrd: gs101 PIPE3 init fixes" v3 (9 Dec 2026,
reviewed, not yet merged when checked) fixes the last two for gs101: re-init on orientation
change and the post-lock table. [V]

## 3. What changed

Kernel, branch `usb3`, all in `drivers/phy/samsung/phy-exynos5-usbdrd.c` (+320/-7):

1. `de1245d621` phy: exynos5-usbdrd: gs101: re-init PIPE3 on orientation change. Draszik's v3
   1/2, adapted to this tree's VBUS-valid tracking (17f54de770): the PIPE3 init is run again
   from the orientation callback when the lanes have to flip, before VBUS valid is signalled;
   `TYPEC_ORIENTATION_NONE` is no longer stored; a new `attached` flag drives VBUS valid.
2. `5760df41d9` phy: exynos5-usbdrd: apply gs101 postlock tuning. Draszik's v3 2/2.
3. `097f80bec1` phy: exynos5-usbdrd: gs201: use 19.2 MHz PIPE3 settings. Own gs201 driver data
   (`phy_cfg_gs201`, `gs201_tunes`, `gs201_usbd31rd_phy`): `gs201_tunes_pipe3_preinit[]` is
   Google's three 19.2 MHz routines in Google's order (the Gen1/Gen2 read-modify-writes were
   converted to offset/mask/value mechanically, by compiling Google's register header);
   PCS init, lane muxing, lock checks and post-lock are gs101's. PIPE3 init refuses a reference
   clock other than 19.2 MHz. A CDR lock timeout is logged but not fatal on gs201 (as Google).
4. `5a711000fa` phy: exynos5-usbdrd: gs201: stay on USB 2 when PIPE3 fails. On a PLL lock
   timeout or a wrong reference clock, the link goes back to the PIPE3 override that UTMI init
   sets (PIPE clock from the suspend clock, PMA in reset and low power), a warning is printed and
   success returned, so dwc3 comes up at high-speed as today.

Without `usb3.dtso` none of this runs on cheetah (nothing calls the PIPE3 PHY; the orientation
path changes only in how it stores state, VBUS valid behaves as before).

Overlay `nix/overlays/usb3.dtso` (targets `/soc@0/usb@11210000`):
`phys = <&usbdrd31_phy 0>, <&usbdrd31_phy 1>`, `phy-names = "usb2-phy", "usb3-phy"`,
`maximum-speed = "super-speed-plus"`, `snps,dis-u1-entry-quirk`, `snps,dis-u2-entry-quirk`
(as stock). It does not touch the TCPC, the charger or `usb-host-internal`.

Not changed: `gs201.dtsi` (the overlay carries the change), dwc3, TCPM, the UTMI tuning.

## 4. Build checks

- `phy-exynos5-usbdrd.o` with W=1: no warnings. Full `Image` build in `kernel/out-usb3`
  (config from `nix eval --raw ~/cheetah_dev/nix#kernelConfig` + olddefconfig, -j6): exit 0,
  no warnings or errors in the log. [V]
- Overlay: `dtc -@` compiles it; `fdtoverlay` applies it to
  `$(nix eval --raw ~/cheetah_dev/nix#kernel)/dtbs/exynos/google/gs201-cheetah.dtb` after
  `thermal-ntc-test`, `thermal-virtual-skin`, `thermal-skin-policy`; result `phys = 0x84 0 0x84 1`,
  `phy-names = usb2-phy usb3-phy`, `maximum-speed = super-speed-plus`, `dr_mode = otg` kept.
  `usb-host-internal` still applies on top. [V]

## 5. Risks

| Risk | What happens | Mitigation / what to look for |
|---|---|---|
| **Overlay on an old kernel** | gs101 26 MHz tables at 19.2 MHz, PLL lock likely times out, PIPE3 init fails, **dwc3 fails, no USB at all** [I] | Deploy kernel and overlay together; keep Wi-Fi SSH as the second way in |
| PLL lock timeout (wrong tables, USBDP rails off, ref clock not 19.2 MHz) | `timed out waiting for PLL lock: 0x...` then `PIPE3 init failed (-110), SuperSpeed off, USB 2 only`; dwc3 runs at high-speed | Send the dmesg lines and the ref clock rate |
| CDR lock timeout at init | `timed out waiting for CDR(l0) lock` (or l2) without a host signal; on gs201 only logged | Harmless if the link still trains; report whether it appears |
| Link training fails (Gen2 eye, cable) | Host: "Cannot enable", warm resets, then the device should come up on USB 2; possible flapping during the retries | Try a Gen1 cap: `fdtput -t s ... maximum-speed super-speed` (dtbEdits) or a second overlay; Gen2 TX preset (`LCSR_TX_DEEMPH`) is the next suspect |
| No fallback to USB 2 when SS fails half-way | Device and host both stuck in SS retries [I, unlikely: USB 3 devices fall back after SS training fails] | Wi-Fi SSH; drop `usb3` from the overlays |
| Orientation known only after dwc3 probe | Lanes start as "reversed"; until `tcpci_maxim` loads, SS can only work in that orientation. When TCPM reports `none` then the real orientation, VBUS valid drops and returns, so the gadget reconnects (as today) with the right lanes | If the first report is already normal/reverse while connected, SS may need a replug |
| No TCPC driver (blacklisted, failed) | Lanes stay as at probe: one orientation SS, the other HS (or failed training then HS) | `force_vbus_valid` still works for USB 2 recovery |
| PHY re-init while connected | Re-init runs under `phy_mutex` with VBUS valid not yet re-signalled; if Type-C reports a flip while the link is up (no `none` in between), the PMA is reset under a live link [I] | Watch for dwc3 errors after an orientation change |
| System suspend | `dwc3_core_exit()` exits and isolates the PIPE3 PHY; resume runs PIPE3 init again (up to 40 ms per lock check) with the stored orientation | Test suspend/resume when suspend is in use |
| kexec (pocketboot) | The second kernel re-initializes the PMA from reset; the known post-kexec USB issue may look different | Re-test pocketboot `--kexec` with SS |
| Power | PMA and PLLs run while connected; U1/U2 entry disabled (as stock), so no SS link power saving in device mode | Compare ODPM with HS when convenient |
| Regulators | `vdda-usbdp`/`vddh-usbdp`/`pll` are dummies, rails as ABL left them [A: on in a normal boot] | A PLL lock failure would be the symptom |
| gs101 users of this tree | Commits 1-2 change gs101 behaviour too, as Draszik's upstream patches do | none needed |

## 6. Deploy

1. Kernel from branch `usb3`: either merge it into `cheetah-7.3.8` and `nix flake update
   linux-cheetah-738`, or build with
   `--override-input linux-cheetah-738 'git+file:///home/okhsunrog/cheetah_dev/upstream/linux-omamobile?ref=usb3&shallow=1'`.
2. Add `"usb3"` to `cheetah.boot.dtbOverlays` in `nix/nixos/configuration.nix`, after
   `thermal-skin-policy` (order relative to `usb-host-internal` does not matter).
3. Build and install as usual (boot images with the new DTB and kernel; `tools/deploy.sh boot`).
   Before the reboot, make sure Wi-Fi SSH works, and prefer a one-shot boot (pocketboot
   `boot-next`) so that a plain reboot returns to the current generation.
4. Rollback: remove `"usb3"` from the overlay list (the kernel changes are inert without it).

## 7. Test plan, device mode first

Phone side unless noted. Laptop port: the one that showed USB 3.20 / 10000 Mb/s with stock
(bus 2). The current cable is USB 3.0 (5 Gb/s): expect super-speed / 5000M; use the USB 3.2
Gen 2 cable (NOTES, cable 2) for super-speed-plus / 10000M.

0. Data first (send all of it):
   `dmesg | grep -iE '11200000.phy|11210000.usb|dwc3|PIPE3|PLL|CDR'`,
   `grep -i usb /sys/kernel/debug/clk/clk_summary` (rate of
   `gout_hsi0_usb31drd_i_usb20_phy_refclk_26`: must be 19200000),
   `cat /sys/class/typec/port0/orientation`.
1. Speed: `cat /sys/class/udc/11210000.usb/current_speed` -> `super-speed` (5 Gb/s cable) or
   `super-speed-plus` (Gen 2 cable); `maximum_speed` -> `super-speed-plus`.
   Laptop: `lsusb -t` (port at 5000M / 10000M), `cat /sys/bus/usb/devices/<dev>/speed`,
   `dmesg | tail -30` (no warm-reset loops, "new SuperSpeed (Plus) USB device").
2. Throughput: phone `iperf3 -s`; laptop `iperf3 -c 172.16.42.1 -t 20` and `-R`, also `-P 4`.
   HS baseline about 300 Mb/s. Note usb0 has MTUBytes 1280 (NOTES): try MTU 1500 on both ends
   for a fair number; NCM over SS is usually CPU bound (watch `top`).
3. Both orientations: unplug, flip, replug; each time step 0 (orientation line) and step 1. Both
   must reach SS. A failure in one orientation only = lane mux/re-init path.
4. Unplug/replug 10 times per orientation, with a few seconds and with quick replugs: SS each
   time, SSH over NCM back, no dwc3 errors.
5. Fallback: a USB 2-only cable (cable 1 in NOTES): `high-speed`, enumerates normally, no SS
   retry storm on the laptop.
6. Boot with the cable plugged in both orientations (the probe-before-TCPC case): note the
   speed after boot and whether a replug was needed.
7. If suspend is used: suspend/resume with the cable in, then step 1.
8. pocketboot kexec boot with SS (the old post-kexec descriptor errors).
9. If Gen2 is unstable: retest with `maximum-speed = "super-speed"` and report.

## 8. Host mode (later)

- The same PIPE3 PHY serves xHCI: with `usb-host-internal` and a USB 3 device or hub, `lsusb -t`
  on the phone should show the device under the 5000M/10000M root hub. TCPM reports the
  orientation in source mode too, so the same re-init path applies.
- dwc3 role changes do not re-run `phy_init()` (`__dwc3_set_mode()` only calls `phy_set_mode()`),
  so the lanes come from the orientation callback, not from the role switch.
- Bus power: an SS device draws up to 900 mA (vs 500 mA for USB 2); the OTG current limit
  question in `docs/usb-host-research.md` (OTG_ILIM, ~1 A external boost) matters more.
- Not ported and possibly relevant for host-side Gen2 margins: Google's `LCSR_TX_DEEMPH`
  preset writes; stock's `snps,quirk-frame-length-adjustment = 0x20` and
  `snps,dis-u2-freeclk-exists-quirk`.

## 9. References

- Google: `https://android.googlesource.com/kernel/google-modules/soc/gs/+/refs/heads/android-gs-pantah-6.1-android16/drivers/phy/samsung/`
  (`phy-exynos-usbdp-gen2-v4.c`, `-reg.h`, `phy-exynos-usbdrd.c`, `phy-exynos-usb3p1.c`).
- Draszik, "[PATCH v3 0/2] phy: exynos5-usbdrd: gs101 PIPE3 init fixes":
  http://www.mail-archive.com/phone-devel@vger.kernel.org/msg01761.html (1/2: msg01793, 2/2: msg01760).
- Stock DT: `reference/stock-cp4a/live.dtb` (`usb@11210000`, `phy@11200000`).
- Omamobile: `device/cheetah/BRINGUP-M1.md`, `device/cheetah/USB-C-PLAN.md`, `device/raven/USB-PLAN.md`.
