# Cheetah power inventory and idle measurements

Pixel 7 Pro (GS201), 2026-12-13. Compare the device's CP4A capture with
the live NixOS kernel and the actual regulator consumers. The inventory
counts describe Linux visibility, constraints and ownership separately.

## Energy baseline

Generation 77 has the stock 24-channel ODPM selection. The PCIe test
overlay had replaced S1S_VDD_CAM and L9S_GNSS_CORE with L18S_PCIE1 and
L3S_PCIE1. The NixOS change removes only that meter override. The
wifi-power overlay, firmware PM2 timing and ASPM L1.2 remain in use.
USB was connected at 10 Gbit/s, NCM MTU 1280, Wi-Fi associated, Bluetooth
unblocked. These are rail totals, not battery or USB input power. No
battery lifetime estimate follows from them.

| Condition | Duration | Rail sum | Display | PLL/MIPI/UFS | WLAN/BT | INT | Camera rail | MIF | Flips |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| Home, DBV 921, 60 Hz | 120.46 s | 1021.7 | 320.0 | 134.4 | 113.2 | 61.7 | 58.0 | 15.9 | 11 |
| Display asleep, system awake | 120.47 s | 597.4 | 6.1 | 133.2 | 105.5 | 59.1 | 57.2 | 11.7 | 0 |

All power columns are mW. Sample each energy counter at the start and
end and compute the difference in µJ divided by elapsed seconds and
1000. Four consecutive 30 s windows showed no new DECON errors, flip
timeouts or underruns. Home is a live screen with a clock and status
updates. It is not a test of zero commits on an unchanging framebuffer.
The display-off interval recorded zero frame starts. With the test map
on generation 76 the two PCIe channels had drawn about 3.5 mW combined.

The prior Android measurements in notes/NOTES.md used 30 s windows and
different system conditions (933 mW Home and 283 mW screen off). Treat
these as historical targets. Generation 77 had AllowSuspend=no.
Turning the display off did not suspend Linux in this baseline. See
[the later SYS_SLEEP results](gs201-sys-sleep-results.md) for RTC and
Power wake tests and split rail measurements. The much smaller
screen-on gap partially reflects lower measured GPU and memory power
than in that Android capture. Comparing just totals hides significant
differences by subsystem.

## Panthor runtime PM

The running GPU node has no power-domains property. Panthor can idle
its MCU and L2, while the G3D power domain stays outside genpd. An
on/auto/auto/on test used 5 s settling and 50 s of sampling per window.
The default was restored. A GPU state transition alone is insufficient
evidence for a power saving.

| GPU control | Time runtime suspended | GPU + G3D L2, mW | Rail sum, mW | Flips |
| --- | ---: | ---: | ---: | ---: |
| on | 0 | 42.42 | 995.37 | 5 |
| auto | 49.857 s | 46.79 | 999.13 | 4 |
| auto | 49.844 s | 51.19 | 1008.09 | 4 |
| on | 0 | 41.95 | 997.21 | 5 |

Update 2026-12-22: with the G3D domain in genpd the GPU rail goes from
about 40 mW to 0, see [gs201-power-domains.md](gs201-power-domains.md).
The table is from before that.

No measured benefit here. Keep the existing on policy. Real domain
power down needs clock/CMU retention and secure context restoration
before any client accesses the GPU. See idle-power-research.md §3.

## What is connected

The S2MPG12 and S2MPG13 expose a total of 56 LDOs, 23 bucks and one
buck-boost in the stock capture. Fourteen LDOs have a spare designation.
Never derive a list of safe-to-disable rails from low current, absence of
a Linux consumer, or the designation alone. Firmware also owns clients.

* Generation 77 registered 56 LDOs and BUCKA. Six LDO nodes were enabled
  on the board (three GNSS, one fingerprint, two display). The camera
  I/O LDO node was disabled. The other 49 LDOs had no board node.
  Only LDO27M and LDO28M had active Linux consumer handles in this snapshot.
  BUCKA served panel VDDI and two audio amplifier VA consumers.
* Twelve consumer handles used regulator-dummy. Two belong to Bluetooth,
  two to the CS40L26 haptics driver, two to the Synaptics touchscreen
  and six to the USB PHY. Stock also used dummy supplies for haptics.
  A dummy handle may represent a supply outside software control.
  Resolve each using the board wiring, shared inputs and boot sequence.
* Android declared 22 samsung,exynos-pd domains, including 20 with
  status okay. AOC and HSI2 were disabled in that provider list. The
  NixOS DT had no power-domains references and pm_genpd_summary listed
  no domains. A firmware-controlled block may still be gated.
* The camera SLG51002 and related regulator descriptions are present
  but disabled. The S1S_VDD_CAM reading covers a SoC supply. It cannot
  establish that a sensor is running. Distinguish the sensor PMIC and
  board switches from the CSIS, PDP, G3AA, ISP and other SoC domains.
* MAX77759, the fuel gauge, TCPM and PCA9468 are present. USB host uses
  the internal CHGIN OTG boost. The external stock OTG boost and the
  P9412 wireless path still need separate implementation and validation.
  CS35L41 and CS40L26 have their own boost configuration.
  CPU frequency policies exist for three clusters. GPU and memory have
  devfreq devices. INT and DISP have no equivalent devfreq instance.

## Ownership and measurement priorities

1. Reproduce the PLL/MIPI/UFS excess with a controlled USB link, storage
   activity and equal display conditions. Separate DSIM, UFS and shared
   PLL contributions. A rail name cannot attribute 133 mW to DSIM.
   For DSIM ULPS test entry, PLL restoration, first-frame latency and
   repeated wake without color loss. No idle vblank polling.
2. Coordinate cross-device frequency votes for INT with MIF and CSIS.
   Cover camera, video, GPU and display bursts. Preserve firmware DVFS
   ownership. Device-local frequency writes can race another client.
3. Establish power domain dependencies and save/restore before gating.
   Validate one complete domain at a time including IOMMU, clocks,
   DMA quiescence, firmware handoff and wake. Compare the actual rail.
4. For Wi-Fi, distinguish PCIe L1.2, firmware sleep and link D3. The last
   needs host wake and a tested resume path. Account for packet activity.
5. Test s2idle separately from a black screen. Check RTC, USB, power key,
   touchscreen, Wi-Fi wake, UFS, audio and resume with the actual kernel.
   Keep the default policy unchanged until these checks pass. The
   swipe cover is optional and is not an authentication boundary.

## Local evidence

Use tools/gs201-power-inventory.py with reference/stock-cp4a/live.dtb,
a saved /sys/firmware/fdt and /sys/kernel/debug/regulator/regulator_summary.
Pass --stock-summary reference/stock-cp4a/regulator_summary.txt for the
Android consumers and --states for name, state and microvolts from
/sys/class/regulator/regulator.* as tab-separated columns. Both DTBs
can carry private identifiers. Distribute the filtered CSVs only.

The counter assignments and supply names are in the [Google GS201 PMIC
DTS](https://android.googlesource.com/kernel/devices/google/gs201/+/606d4345bc0dc66e3bc0a8deaa97cc288bbf53d1/dts/gs201-pmic.dtsi).
The converter tables were checked against Google's [S2MPG12](https://android.googlesource.com/kernel/google-modules/soc/gs/+/refs/heads/android-gs-pantah-6.1-android16/drivers/regulator/s2mpg12-regulator.c)
and [S2MPG13](https://android.googlesource.com/kernel/google-modules/soc/gs/+/refs/heads/android-gs-pantah-6.1-android16/drivers/regulator/s2mpg13-regulator.c)
drivers and matching register headers. See also docs/odpm-implementation.md,
docs/wifi-power.md and docs/usb-host-implementation.md.

## Regulator and domain checks

At generation 77 the touch controller analog regulator LDO26M reported
disabled with control register 0xbc. The operating-mode bits were 10.
The regmap helper compared against 11 because the descriptor supplied
an explicit enable_val. Google's drivers check for any nonzero mode.
Commit 1f9cda970c removes enable_val for the two LDO tables. The regmap
enable helper uses the full mask by default. This preserves the explicit
enable write and changes how existing firmware modes are recognized.

Commits ba4be47763 and f45992acdd expose the other 23 converter control
and primary voltage selector pairs without writable regulator operations.
S2MPG13's secondary B9S_OUT2 is excluded. No new voltage constraints
are imposed and no DVFS owner is changed. The displayed value describes
the programmed selector, not the instantaneous voltage at a pin.

Run tools/check-gs201-regulators.py against the two Google driver and
register header pairs. For the inventory supply the optional --cal path
to drivers/soc/google/cal-if/gs201/flexpmu_cal_local_gs201.h on Google's
android-gs-pantah-6.1-android16 branch. tools/test-gs201-power.py checks
Cheetah's reference topology and rejects mutations to mode bits, addresses,
voltage encoding, access tables and cyclic or broken domain links.

The CP4A graph contains 101 references, consisting of 75 device links,
22 debug links and 4 child-to-parent links. A device can reference more
than one domain. Of 758 SAVE_RESTORE entries across the 22 providers,
707 point at their respective CMU base. Additional waits, status checks
and access-controller handoffs are separate. Do not replay the CSV as
a register script. Device matching by first translated MMIO resource is
only a starting point for the driver review.

## Wi-Fi idle control

On generation 77, with Bluetooth unblocked and L1.2 active, the BCM4389
deep_sleep=2 trial covered 15 consecutive 120 s windows. WLAN/BT averaged
116.78 mW (range 113.73–118.81). The firmware reported 1,282 acknowledged
entries, no exit timeouts and no mailbox send failures. The same access
point reconnected after restoring deep_sleep=0, with 116.82 mW over
three subsequent 120 s windows. Signal varied and this was not a randomized
test. The observed difference does not justify a default change. The
WLC_SET_ROAM_TRIGGER error and P2P creation timeout appeared at initial
probe and at the reloads in both modes. These need independent work.

The experiment exercised firmware sleep with an active PCIe connection.
It did not test runtime link D3, association across D3 or throughput under
deep_sleep=2. See gs201-power-roadmap.md for the staged Wi-Fi plan.

## Installed verification

Generation 78 runs f45992acdd with Nix 04f403f. Both boot partitions
matched the expected readback and the running kernel's GNU build ID was
84b03a7ff14639b58d32c634ca8bf8b5970d7415. The DTB was unchanged from
generation 77. Linux registered every converter listed by Android on the
two primary PMICs. The 48 control and selector registers are readable
and excluded from both ACPM write tables. The secondary selector of
BUCK9S remains excluded from the sub-PMIC read list. No register write
was attempted in this test.

All 80 voltage selectors were in range. Six readings differed between
a sysfs sweep and a later regmap sweep on dynamic rails. For each of
the six, a subsequent sequence of sysfs, regmap and sysfs readings
included at least one triple with equal values. This checks decoding
at stable points, without freezing DVFS. The little-cluster voltage
changed frequently during the measurement. The final sampler was pinned
to CPU 4 for that rail only. Across the two boots the LDO13M and LDO26M
mode readings changed from disabled to enabled. They had nonzero mode
bits of 01 and 10 respectively. Camera, touch, USB, Bluetooth and haptic
consumer work remains separate from the improved readback.

## USB throughput

On USB 3.2 SuperSpeed Plus with the laptop as host, sysfs reported a
10 Gbit/s link. MTU was 1500 on the host and 1280 on the Pixel. For
each direction the host ran iperf3 over USB NCM, one TCP stream with a
2 s warm-up and 10 s measured, then SCP of 256 MiB incompressible data
with compression disabled. Each copy was checked with SHA-256. The
remote file was stored in /run. The test includes encryption and SSH
startup for SCP, and does not measure phone UFS or USB host-mode storage.

| Test, median of three | Laptop to Pixel | Pixel to laptop |
| --- | ---: | ---: |
| Generation 77, kernel building on laptop, TCP | 1514 Mbit/s | 958 Mbit/s |
| Generation 77, kernel building on laptop, SCP | 66.0 MB/s | 70.6 MB/s |
| Generation 78, build done, TCP | 1659 Mbit/s | 2512 Mbit/s |
| Generation 78, build done, SCP | 156.3 MB/s | 182.9 MB/s |
| Generation 89, after SYS_SLEEP, TCP | 1675 Mbit/s | 2552 Mbit/s |
| Generation 89, after SYS_SLEEP, SCP | 153.2 MB/s | 170.3 MB/s |

The [generation 89 retest](gs201-usb-after-sleep.csv) used the same
MTUs, three runs and a SuperSpeed Plus connection. The USB device
re-enumerated after a real RTC wake on this generation. All six file
copies passed SHA-256. The UFS direct-I/O sentinel also matched before
and after the transfer tests.


Host load and the running generation both changed, so these runs cannot
isolate the cause of the speed difference.

## Reproducing the offline checks

The reference directory needs the four files described above plus the
GS201 PMUCAL header. The commands below expect a workspace checkout.
The inventory and tests use dtc to read FDTs.

```sh
uv run --no-project tools/check-gs201-regulators.py kernel/src-7.3.8 "$ref" --csv "$results/verified.csv"
uv run --no-project tools/gs201-power-inventory.py reference/stock-cp4a/live.dtb "$live_dtb" "$summary" "$results" \
    --cal "$ref/flexpmu_cal_local_gs201.h" --states "$states" \
    --stock-summary reference/stock-cp4a/regulator_summary.txt
uv run --no-project tools/test-gs201-power.py "$ref" "$live_dtb"
```

The board comparison includes all 22 stock power-domain nodes and
keeps debug links separate. The static checks include negative tests
for a lost access restriction, invalid address, mask, voltage minimum
or step, missing domain, cycle and mismatched PMU control register.

## Post-install repeat

The 120 s Home check on generation 78 yielded 1,004.7 mW on the same
24 channels, including display 319.7, PLL/MIPI/UFS 133.6, WLAN/BT 110.1,
INT 61.2 and camera 58.1 mW. There were 11 flips and no DECON errors or
flip timeouts. This is a repeatability check, not a claim that the
additional regulator visibility saved 17 mW.
