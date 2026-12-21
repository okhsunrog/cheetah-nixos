# Cheetah SYS_SLEEP bring-up

Pixel 7 Pro, GS201, NixOS and 7.3.8-cheetah, 2026-12-13.

The board can suspend through the Linux `mem` path and resume in the
same boot. The acceptance signal is a change in **both** FlexPMU sleep
counters, followed by working storage, input services and networking.
The firmware may decline a memory transition while still suspending the
application processors. A successful write to `/sys/power/state` alone
cannot distinguish those cases.

## Current policy and historical test configuration

**2026-12-14 update.** Generation 93 disabled automatic sleep on the development phone.
Generation 94 added Sleep to the shade. Deep suspend remains available by explicit
request. See the [board guide](../nix/README.md#system-sleep) for current controls.
The test setup below describes the earlier automatic policy.

Generation 89 defaulted to automatic SYS_SLEEP on battery, 30 seconds after
the compositor blanked the panel. USB, charging, active SSH, other
sessions, media and sleep inhibitors could veto automatic suspend.
Touch wake remains disabled. The screen cover is independent of this
policy. The Wi-Fi firmware stays loaded but incoming network traffic
cannot wake the sleeping phone.

| NixOS generation | Mode | Intended use |
|---|---|---|
| 89 | `mem`, `MemorySleepMode=deep` | Normal boot with the new Wi-Fi driver |
| 88 | `freeze` | Same kernel, boot images and modules with s2idle selected |

Both were installed during testing. Verify that generation 88 is still available before using it as a fallback. To make that policy persist, set `cheetah.sleep.mode = "s2idle";`
in the board configuration. The boot command line deliberately keeps
`mem_sleep_default=s2idle`. Before the first logind request,
`[s2idle] deep` can therefore be correct even on generation 89. Check
the systemd sleep settings and the actual FlexPMU deltas.

The [unplugged window](#unplugged-standby-measurement) on generation 87
included 900.859 s asleep and yielded about 0.41 W from the fuel gauge
and 193 mW on 24 ODPM channels. See also the [Power key](#physical-power-wake),
[USB attachment](#usb-attachment-during-sleep), [Wi-Fi latency](#bcm4389-disconnection-latency)
and [USB throughput](gs201-power-coverage.md#usb-throughput) tests.

## What stalled

| Experiment | Observation | Change |
|---|---|---|
| Early register inspection | A debugfs walk of the PMU range reset the AP. A separate boot hit a TCPM registration race. | Mark PMU registers precious and serialize early Type-C role changes with port registration. |
| Late idle check | The last marker was inside the ACPM idle check. A buffer channel had zero queue offsets. Treating it like an IPC ring reached protected SRAM. | Validate the descriptor type and bounds. Check the DVFS channel used by the stock idle check. Never walk the PMU register file. |
| First six firmware attempts | APM watchdog at `NOCL0_IN` (`0x18061ba4`), bit 6, error `0x110`. The same wait persisted with a stopped MCT comparator, normal watchdog suspend, no AoC, USB 2 and a direct boot. | In the last-CPU snapshot 25 of 27 domains were on. The unclaimed EH block has a direct coherent port to NOCL0. Saving its secure context and 24 registers and shutting it down allowed all five interconnect handshakes to finish. |
| EH off and sensor registry loaded | After `ent_slc-`, the APM handled group 26 bit 9 and stalled at `AOC_IN` (`0x180618a4`), bit 6, step `0x12`. Reproduced without a compositor sensor claim. | The AoC driver acquires its existing power request in device prepare, waits for acknowledgment and drops the vote in complete. The last CPU rejects an unacknowledged vote. |
| AoC running without a sensor registry | RTC returned normally. The SoC counter advanced by one and the MIF counter stayed unchanged. | Count this separately. The AoC vote above let the initialized stack keep its services and release DRAM. |
| First PCIe link cycle | BCM4389 returned hot, but PCIe logged a nonfatal transaction at BAR2 + `0x81024`. The hardware window reset to 0 while the host cached `0x400000`. The two BAR coherency bits were clear. | Reset the window cache and restore coherency before accessing the rings. Recheck AER counters, interface identity, D3 acknowledgment and L1.2. |

These are different failure stages. A manual reset during early setup,
an AP watchdog and an APM watchdog are distinct events. A ramoops record
may include more than one boot. Inspect the latest firmware block and
compare boot IDs. The current boot reason can describe an older reset
even after a successful sleep.

## Ownership and ordering

* Pinctrl owns the three EINT masks. GS201 has a hole in the wake bit
  numbering. The audit covers all 66 board lines. Power stays armed and
  the default touch policy remains off.
* Linux device PM prepares the retention votes while PMIC IPC can sleep.
  S2MPG13 B3S, B4S, B7S and B9S are held on during the transition. Only
  the opmode bit that separates the two enabled modes changes. Each
  attempt verifies the fields and restores the original mode. Voltage
  selectors, charging limits and thermal protections are unchanged.
* The active display driver requires a sleeping panel and no pending
  frame. DPU and DISP retain power. The compositor still owns screen
  transitions. The sleep coordinator does not schedule render work.
* The UFS device uses system PM level 5. VCC is off before entry. The
  reset and reference clock pins retain their mux. Restore storage
  coherency and the firmware-managed UFS filter before new transfers.
  A link reinitialization is expected. Check DME errors separately.
* The PCI core suspends BCM4389 and saves both ends. With PCI wake
  disabled, the host requests L2, asserts PERST# and releases the PHY
  for isolation. WL_REG_ON stays high. Keep the saved GPIO latch in
  sync with writes after the late pinctrl snapshot. Bring the link up
  before PCI restores endpoint configuration. Inbound Wi-Fi wake needs
  an independent wake path.
* The last CPU checks PMU masks, powered-down secondaries, UFS, Wi-Fi,
  the modem PHY, AoC and the firmware queues. G3D and EH go down in
  order. The CPU publishes hint 4 for SYS_SLEEP and checks the hint
  again at CPU_PM_ENTER. PSCI remains the suspend provider.
* On return, use the AP counter to choose the early or full exit path.
  On collapse restore saved DMA control and GPIO state before releasing
  retained pads. Restore the interconnect and domains before client
  drivers run. A rejected request unwinds its own successful steps.
  The built-in veto stays in place if setup fails.

The implementation is in `drivers/soc/samsung/gs201-sleep-*.c` and the
respective device drivers on `cheetah-7.3.8`. The [original audit](gs201-sys-sleep.md)
records the [Google GS201 tables](https://android.googlesource.com/kernel/google-modules/soc/gs/+/057ab18a9cc0e318538b419eafc565a7fbe1d320/drivers/soc/google/cal-if/gs201/)
and the split of responsibilities with the clock framework. The
[other Cheetah port](https://github.com/Cube-Oakley/omarchy-mobile/tree/f702f688288e59e3566f113d411ac7d18e4d0201/devices/pixel7pro/kernel/pd)
helped identify the unused EH domain. Its [PCIe implementation](https://github.com/Cube-Oakley/omarchy-mobile/tree/f702f688288e59e3566f113d411ac7d18e4d0201/devices/pixel7pro/kernel/pcie)
and [Google's host driver](https://android.googlesource.com/kernel/google-modules/soc/gs/+/057ab18a9cc0e318538b419eafc565a7fbe1d320/drivers/pci/controller/dwc-whi/pcie-exynos-rc.c)
document the order of the L2 transition. Other domains in that port's
boot list have real Linux consumers on this board.

## Validation before the full Nix build

| Setup | Result |
|---|---|
| Generation 83, EH off, no AoC, Wi-Fi temporarily unbound | Two RTC cycles. Both counters advanced twice. |
| Generation 83, initialized AoC, paired vote, Wi-Fi temporarily unbound | Two full cycles. Gyroscope samples, silent PipeWire playback through ALSA, Mali and USB returned. |
| Generation 84, AoC driver owns its vote and the sleep driver controls EH | Six full cycles and six deliberately cancelled rehearsals. No early wake. A separate test with an old AoC module refused at step `0x170`. |
| Generation 85 with the new GPIO and PCIe code | The first eight full cycles kept the Wi-Fi interface and firmware. A subsequent ordinary kernel `mem` cycle and a logind request also advanced both counters. |
| BCM4389 FWID `01-68777be5` | On each logind resume wpa_supplicant recreated the P2P device. Firmware returned discovery BSS 2 on primary ifidx 0 without an IF_ADD for BSS 2. Using the index and checking APSTA before cycling the radio removed a 1.5 s timeout and a first-scan error. Five consecutive logind sleeps passed with the managed and P2P interfaces. No peer session was tested. |

Each short trial used a programmed RTC alarm, an 8 MiB direct-I/O
checksum, post-wake UFS and PCIe counters and SSH over the recovered
network. The observed RTC path set WAKEUP2_STAT bit 13. The wake IRQ was
the PMIC parent. Rehearsals that create a pending wake return `-EBUSY`
by design. They increment Linux's failed-attempt count. A kernel
`pm_test=core` also returns without a firmware transition.

The display recovered from DPMS after a real sleep. A Wayland GPU test
advanced the frame counter by 182 with the same compositor process, no
underrun and no flip timeout. A silent stream reached ALSA pcm5p in
RUNNING state. This test did not assess audible sound or panel color.

### Repeated transitions on generation 85

This [100-cycle series](gs201-sleep-cycles.csv) used the ordinary
`mem` path through sysfs with an RTC backup nine seconds ahead and
the automatic watcher stopped during each test. The kernel was booted
once with kexec. The sleep coordinator and BCM4389 changes ran as test
modules. PCI wake was disabled for the duration and restored at exit.
Each trial checked one boot, a stable compositor PID, all eight online
CPUs, active AoC, the sensor proxy and speaker protection, the same
NetworkManager profile and Wi-Fi interface, all enabled ASPM controls,
the P2P device and a configured SuperSpeed Plus USB gadget.

| Check | Result |
|---|---:|
| Complete transitions | 100 of 100 |
| SoC and MIF counters | 22 → 122 each |
| Early exits, new PCIe errors, new UFS errors | 0 |
| Time asleep, min / median / p95 / max | 8,245 / 8,462 / 8,544 / 8,594 ms |
| Time in window outside sleep, median / p95 | 1,076 / 1,102 ms |
| BCM4389 D3 ACK, median / p95 | 13.504 / 14.101 ms |
| Battery temperature | 30.5–31.0 °C |

Each cycle included an 8 MiB direct-I/O checksum, a D3 acknowledgment,
PCIe link recovery, a hot firmware resume and a return to the same Wi-Fi
association profile. There was one expected UFS host reset per resume.
The firmware still returned four packets per association reported by
brcmfmac as `unexpected monitor pkt`. The trial did not measure packet
delivery during suspend. The network rejoined after each wake.

The 100 windows covered 953.42 s, with 845.898 s asleep. The 24-channel
energy subtotal divided by this time was 277.51 mW. The CSV includes the
energy for each window. Here, outside sleep means the elapsed time between
the two meter samples minus the frozen interval, including suspend entry,
resume and sampling. It does not measure button-to-frame latency. The
window ends before later Wi-Fi reassociation and other checks. These
short windows are sensitive to transition costs. Use the matched longer
windows below for the steady-state comparison.

After the series, pinned timers and C2 counters worked on all eight CPUs.
Mali drove another 186 flips without an underrun, a flip timeout or a
compositor restart. The gyro returned 54 samples without a sequence gap.
A silent stream reached pcm5p. The automatic USB policy refused sleep.
A separate `pm_test=devices` direct request with no explicit hold was
rejected by MAX77759 with `-EBUSY` even though the charge limit was
already holding the battery at 85%. Neither firmware counter changed.

## Release validation

Generations 86 and 87 used Linux commit `ebc1319ab3`. Kernel commit
`89e6d269d7` adds the maintenance notes and a DT comment. Rebuilding the
DTB with that comment produced identical bytes. Nix commits `6a8bb7d`
and `a19c176` package the kernel and check the modules and sleep policy.
Kernel build ID `78fc254869c22c2eee9b98f1452c56fe3b2e2351` was verified
from the running kernel notes. All 13 loaded driver build IDs matched
the in-tree modules from the same Nix build.

Generations 88 and 89 use Linux commit `e48b81af79`, packaged by
Nix `22b41c6` with the board policy in `7f6b04c`. Both images were
verified with full-partition readback. The kernel ran first through
kexec, then in both ordinary boots. The live build ID was
`c0967e481770281632a2e31f2208730d60bd83c9`. All 13 driver IDs were
verified on both boots. Compared with 86, the DTBs and kernel config
are identical. Excluding the GNU build IDs, the kernel matched byte for
byte and only brcmfmac changed among the 1,833 modules. The new
initramfs records the corresponding Nix store path for Pocketboot.

### Why the first release trial could not find Linux

The first handoff to the release kernel ended in the initramfs shell
with `root: no linux partition`. The console photograph establishes
failure of the PARTNAME lookup under /sys/block/sda. A long Power press
brought the previous system back on the same Linux partition. The
surviving console record covered the bootloader, so there is no UFS error
trace from the failed kernel.

The first-stage development kernel had inserted the UFS supplies and pins
in a private copy passed to unflatten_device_tree(). Its live OF tree
contained the GPIO. The FDT read from /sys/firmware/fdt still declared
ufs-vcc always-on without an enable GPIO. Both facts were verified on
the device. This difference matters across kexec.

1. Kernel shutdown invokes ufshcd_wl_shutdown(), which can power off VCC
   at link-off through ufshcd_suspend() and ufshcd_vreg_set_lpm().
2. of_kexec_alloc_and_setup_fdt() copies initial_boot_params. The next
   kernel inherits the original blob. With the old DT it expects power
   already applied, as on a normal boot from ABL.
3. A one-shot kernel with matching in-memory GPIO and retention properties
   booted successfully. After installing the corrected DT and ramdisk, the
   older kernel booted without its trial patch. The identical Nix release
   kernel then passed kexec, s2idle and deep sleep. Only the recorded
   Pocketboot kernel path changed among 445 ramdisk entries.

A missing enable after handoff is the leading explanation. The voltage
during the failed boot was not measured. Keep the two boot images and the
module set together. The test did not require a filesystem repair.

### Board and policy checks

The updated Linux boot images were installed separately with independent
full SHA-256 readback of both 64 MiB partitions after each step. Slot A,
the active slot and the bootloader were unchanged. The ordinary boot
used no trial command-line flags. Both the kernel and NixOS retained
suspend-to-idle as the initial setting in generation 86.

| Setup | Result |
|---|---|
| Development build with release modules | An active DECON refused at prepare, PCI wake enabled refused in noirq. Both returned `-EBUSY`. The core-only rehearsal reached 0x701 without a firmware transition. All four rail modes were restored. |
| Release kernel, generation 86 after normal boot | logind selected s2idle and both counters held at zero. A supervised deep trial advanced both by one. Two successes and zero failures. |
| Generation 87 with the same images | logind selected `mem` with `MemorySleepMode=deep`, required the GS201 coordinator and disabled PCI wake for BCM4389. The first RTC wake incremented both counters. Touch wake stayed disabled. |

Generation 87 also ran the normal compiled watcher and a private copy
of its guard for an end-to-end wired trial. Only the cable checks in the
copy were changed to require 5 V, an explicit charge hold, buck-only
mode, a temperature limit and an independent RTC alarm. A simulated
Power event blanked the real panel. The watcher asked logind to suspend
after 30 s. SoC and MIF each advanced once. RTC returned after 27.199 s
asleep and the display stayed dark. The production guard was unchanged.
After restoring normal policy, both the guard and an independent
device-only PM test blocked wired sleep. MAX77759 returned -EBUSY. The
intentional negative test counts as a failed PM request in Linux.

### Final installed driver set

The [100 consecutive logind trials](gs201-sleep-logind.csv) were run on
generation 89 with the normal kernel, DT, modules, udev rules and systemd
sleep configuration. The test stopped the automatic watcher for each
request, applied a temporary charge hold under a fixed 5 V USB contract
and called logind with an independent RTC alarm. There was no temporary
driver or sleep configuration override in these trials.

* The same boot, compositor process, managed Wi-Fi interface and connection
  profile survived. Linux reported 102 successes and zero failures, including
  two successful requests before the series.
* SoC and MIF each advanced from 2 to 102. The early count stayed zero.
  Each cycle produced a firmware D3 acknowledgment, one PCIe Gen 2 link
  recovery and a hot resume. The median D3 acknowledgment took 13.242 ms.
* The 100 direct 8 MiB storage checks matched, with no UFS error increments.
  Each resume reinitialized the UFS host once. Three PCIe error counters
  stayed zero. Both the managed and P2P interfaces were present. There
  were still four unexpected monitor packet messages per association.
* The measured windows covered 1,116.49 s with 994.124 s asleep. Median
  time outside sleep was 1,226.5 ms, p95 1,313 ms. The 24-channel subtotal
  was 278.37 mW for these short windows with frequent transitions.
* After the run, timed wakeups worked on all eight CPUs. A Mali workload
  drove 183 more flips with the same compositor process, no underrun and no
  timeout. A silent stream reached ALSA and the gyro delivered 54 samples
  with no sequence gap. USB returned at SuperSpeed Plus on each cycle.

There was one `SMC_SC_NOP 32000019 failed -7` during Trusty initialization
5.735 s after boot. The same message also occurred on two older boots
before the SYS_SLEEP work. The IPC device came online, GSA connected to
the AoC service and the event did not recur in the 100-trial log.
The message occurred on one survey boot as well, before the
virtio initialization-complete message. This ordering also occurred in
some boots without the warning. Its cause remains open. The tests do
not qualify every Trusty service.
An earlier 57-cycle run on generation 87 ended intentionally at a cycle
boundary to test the physical Power key.

## BCM4389 disconnection latency

One profiled cycle spent 510.603 ms in wiphy_suspend(), even though
the firmware had sent its LINK down event before that callback. The
D3 control message and PCIe power transition occur later. A diagnostic
driver traced an explicit disconnect, one matching LINK down, two closes
of the primary station and the Wi-Fi suspend callback. Each of the last
three paths waited 500 ms after local cleanup. None issued another
disassociation in six control cycles.

Kernel commit `e48b81af79` tracks confirmations on BCM4389 firmware
`01-68777be5`. It only accepts a successful LINK down with the expected
reason, interface, BSS and valid matching peer following a local disconnect.
A fresh association, role change, failed command or new disconnect clears
the confirmation. Both close and suspend still perform local cleanup.
Unconfirmed transitions keep the legacy delay. There is no change to
D3 acknowledgment, Wi-Fi wake policy or the PCIe recovery checks.

The observed wiphy callback dropped to 1.128 ms in a profiled cycle.
The [two groups of six logind cycles](gs201-sleep-wifi.csv) used the
same installed kernel, charger state and 12 s RTC request. Both ran in
one boot. The control had the original delays and event logging. The
second group used a clean test module with the change. The firmware and
managed interface survived each group, and both counters advanced 6/6 in
each. A separate diagnostic trial was excluded because a trace message
itself contained the words matched by the PCIe link failure check. Its
counter and error checks passed. The clean trials kept the original
failure detector.

| Metric | Original delays | Confirmed disconnect |
|---|---:|---:|
| Median time outside sleep in the logind window | 2,788.5 ms | 1,174 ms |
| Median time asleep | 10,621.5 ms | 12,234.5 ms |
| Mean 24-channel energy per window | 4.541 J | 3.768 J |
| Total energy divided by measured time | 338.80 mW | 284.07 mW |

These windows include logind preparation and completion, unlike the
direct sysfs series. A fixed alarm means that earlier entry allows more
time asleep. This measures the cost of frequent transitions. The
comparison is ordered, the battery temperature fell by roughly 0.5 °C
between groups, and the window excludes subsequent Wi-Fi reassociation.
Do not use the 54.7 mW difference as a constant saving during standby.

## Physical Power wake

A real short press woke generation 87 after 16.681 s in SYS_SLEEP.
The panel came on, confirmed by its owner and the DECON state. The RTC
backup had not fired. The host did not inject a key during this wake.

| Observation | Result |
|---|---|
| Boot ID | unchanged |
| SoC and MIF | 77 → 78 each, early count stayed zero |
| pm_wakeup_irq | 109, KEY_POWER on GPA10-0 in this boot |
| IRQ totals | KEY_POWER +2 (press and release), rtc-alarm0 +0 |
| WAKEUP_STAT, WAKEUP2_STAT | 0x10, 0x0 |
| Retention rails | verified 0xf, restored 0xf, no undo error |
| Storage and networking | direct-I/O checksum passed, USB SuperSpeed Plus and Wi-Fi returned |

The phone was connected to USB with the explicit charge hold for this
key test. The wake IRQ depends on probe order. Use the actual interrupt
label instead of hard-coding 109. RTC trials on this boot used the PMIC
parent IRQ 106 and advanced rtc-alarm0, IRQ 110.

## USB attachment during sleep

In a separate test the owner reconnected the laptop cable after 123.295 s
of deep sleep. The recorded wake IRQ was 145, GPA9-7, 1-0025
(max77759-tcpci). Power and RTC counters stayed unchanged. SoC advanced
79 → 80, MIF 84 → 86. The panel was still off in the first post-wake
sample. The kernel reported suspend exit at 19:45:58.628 MSK. The test
cleanup deliberately issued a software Power press and the shell reported
panel power on at 19:46:00.032. A live display after this test cannot be
used as evidence of a shell policy to light the screen on cable attach.

USB returned as SuperSpeed Plus on a 5 V PD contract in device/sink mode.
The charge limit stayed in force. The experiment's unplugged-only guard
returned nonzero after recording the wake and verifying storage because
external power was now present. The updated ODPM tool omitted the
battery estimate for that interval. None of its values were used in
the separate unplugged test below.

### Checking attachment without a simulated Power press

During a second [USB wake test](gs201-sleep-usb-wake.csv) the phone was
on battery until the owner connected the laptop. In that boot, Linux IRQ
136 was the same MAX77759 Type-C controller (1-0025). No RTC or physical
Power IRQ was recorded. The wake IRQ, controller, one SoC transition and
three MIF transitions were independently recorded. The display was
asleep at all eight checks after wake. The owner confirmed it stayed
black. USB was configured from the second check onwards, at SuperSpeed
Plus. A direct read of the storage test file matched afterwards.

This trial covered 205.627 s asleep in a 211.580 s window. Only channel
energy is used here. The gauge interval straddled attachment and therefore
cannot yield a battery-only estimate.

| Signal | With cable throughout SYS_SLEEP | On battery until USB wake |
|---|---:|---:|
| L8M_USB | 46.881 mW | 46.678 mW |
| L9M_USB | 51.495 mW | 51.809 mW |
| Combined | 98.376 mW | 98.487 mW |

The trials used the same two channel selections across two boots. A
short interval outside sleep is included in both. The similarity points
to a standing cost worth investigating. The precision shown reflects the
counter calculation, not sub-mW instrument accuracy or a promised saving.

The normal boot log for PHY 11200000 names six absent regulator supplies.
The release DT contains no supply links for this PHY. The matching
[Google board description](https://android.googlesource.com/kernel/devices/google/gs201/+/606d4345bc0dc66e3bc0a8deaa97cc288bbf53d1/dts/gs201-common.dtsi#335)
groups pll, dvdd-usb20 and vdda-usbdp on L8M, the two 1.8 V inputs on
L9M, and vdd33-usb20 on L10M. The GS201 PHY uses the GS101 init and
exit callbacks in drivers/phy/samsung/phy-exynos5-usbdrd.c. Its bulk
regulator operations currently address dummy handles.

No USB regulator behavior was changed in the measurement experiment.
For a follow-up, first verify the live operating modes and other
consumers. Check isolation, clock ordering, both USB roles and recovery
with a known-good boot available. Do not equate every measured mW with
the effect of adding a supply link.

The [same-phone Android comparison](gs201-usb-stock-power.md) now
confirms that stock releases all four HSI0 supplies on detach, even
while the display remains lit. L8M and L9M together averaged 0.138 mW
over a 253.008 s battery window with 236.497 s asleep. The report
includes the controller and domain transitions, the effect of Wi-Fi
wakes and the regulator modes to preserve on reconnect.

## Unplugged standby measurement

The owner unplugged the cable. Generation 87 with the updated test
driver used its normal watcher, policy and logind. There was no SSH
session, charger override or system sleep override during entry. The
Power key had already been tested separately. The wake for this run
came from the RTC. Samples were taken before and after the
suspend interval, with no polling of the phone while asleep.

| Measurement | Result |
|---|---:|
| Window / frozen time | 907.369 s / 900.859 s |
| Time outside sleep | 6.510 s |
| SoC count | 78 → 79 |
| MIF count | 78 → 84 |
| Early exits | 0 |
| RTC child / key IRQ increments | 1 / 0 |
| Display frame starts / flips | 64 → 64 / 57 → 57 |
| Gauge charge_counter | 0 → −24,000 µAh |
| Gauge voltage at endpoints | 4.267500 V / 4.271562 V |
| Estimated battery current / power | 95.2 mA / 406.5 mW |
| 24 ODPM channels | 175.459 J / 193.372 mW |
| Battery temperature | 31.4 → 29.1 °C |

The gauge estimate is for the window. It includes a few seconds of
entry and exit. Divide the 24 mAh drop by the elapsed hours and multiply
by the mean endpoint voltage. The MAX77759-FG is exposed by the
max17042_battery driver as max170xx_battery. The shunt is 5 mΩ and the
task period is 0x2d00. A 2 mAh step is 33.9 mW over this window. Report
about **0.41 W**, with further uncertainty from the voltage approximation
and gauge calibration. The displayed percentage stayed at 91% at both
endpoints. RepCap, exposed by charge_now, is a separate model estimate.

Google's [QH accumulation](https://android.googlesource.com/kernel/google-modules/bms/+/0dc346205b6bd3fdc5a963df1ceffb625eae001e/max1720x_battery.c#1224)
uses the difference of the signed readings. See the [capacity conversion](https://android.googlesource.com/kernel/google-modules/bms/+/0dc346205b6bd3fdc5a963df1ceffb625eae001e/maxfg_common.h#179),
[task period](https://android.googlesource.com/kernel/google-modules/bms/+/0dc346205b6bd3fdc5a963df1ceffb625eae001e/max_m5.c#443)
and [factor](https://android.googlesource.com/kernel/google-modules/bms/+/0dc346205b6bd3fdc5a963df1ceffb625eae001e/max_m5.h#190).
The Linux driver exposes signed QH directly. Only the difference is
relevant here.

The first version of the checker required exactly one MIF increment and
therefore exited with a false negative after saving the two snapshots.
The device completed one suspend and resume. The AP stayed asleep through
more than one MIF transition. Google's [exynos-pm.c](https://android.googlesource.com/kernel/google-modules/soc/gs/+/057ab18a9cc0e318538b419eafc565a7fbe1d320/drivers/soc/google/exynos-pm.c#255)
reports the MIF delta separately and regards an unchanged count as a
block. The corrected test requires one SoC increment and a positive MIF
delta matching the kernel's before and after samples. It passed both
original snapshots. The specific MIF requesters were not traced. A
separate direct-I/O read after the test verified the storage checksum.

A separate 127.84 s awake, unplugged sanity check integrated 1 Hz
current readings to 13.36 mAh. QH reported 12 mAh over that interval.
The difference is within one step. Both readings come from the same
fuel gauge, so this checks unit consistency rather than absolute calibration.

The [24-channel data](gs201-sleep-battery.csv) had no resets,
reconfiguration, short windows or drops. MIF and the two memory rails
accounted for 37.66 mW together. The difference between the rail sum
and battery estimate cannot be assigned to any individual load. The
older [generation 79 experiment](gs201-s2idle.md) measured about 0.98 W
at the gauge and 469 mW on the rails in s2idle. Its window was shorter,
at a different state of charge with different drivers. It is not a
matched comparison or a battery lifetime prediction.

## USB power measurements

The phone was connected to USB at 5 V with charging inhibited for each
test. The screen was off. Read the same 24 ODPM channels around the
suspend call. The window includes entry and exit. It excludes later
Wi-Fi reassociation. These are rail subtotals. Comparing them to total
battery drain or Android screen-on figures would be misleading.

| Approximate 45 s windows | s2idle | SYS_SLEEP |
|---|---:|---:|
| No AoC, Wi-Fi unbound | 490.38 mW | 200.97 mW |
| AoC and sensors enabled, Wi-Fi unbound | 495.77 mW | 211.89 mW |
| AoC and sensors enabled, BCM4389 driver bound | 504.53 mW | 216.06 mW |

The last pair included PLL/MIPI/UFS at 132.9 → 9.4 mW, INT at
62.9 → 13.9 mW and SLC at 20.8 → 0.5 mW. The measured MIF rail rose
from 10.4 to 22.6 mW. Do not infer either the number or duration of
MIF transitions from a rail label. The counters and power readings
answer different questions.

### Matched two-minute windows

The longer run used generation 85 with the paired PCIe drivers, the
BCM4389 discovery fix, normal AoC and sensor services, and the Linux PM
path. PCI wake was disabled for both arms. The BCM4389 stayed bound and
returned on the same interface. Each measurement used two snapshots of
the hwmon energy counters, with elapsed time from CLOCK_BOOTTIME. The
sleep interval excludes entry and exit time and was measured from the
change in CLOCK_BOOTTIME minus CLOCK_MONOTONIC.

| Order | Mode | Measurement window | Asleep | 24 channels |
|---:|---|---:|---:|---:|
| 1 | s2idle | 120.66 s | 119.687 s | 493.06 mW |
| 2 | SYS_SLEEP | 120.69 s | 119.583 s | 199.32 mW |
| 3 | SYS_SLEEP | 120.61 s | 119.511 s | 197.21 mW |
| 4 | s2idle | 120.46 s | 119.455 s | 485.86 mW |

The means were **489.46 → 198.27 mW**, a reduction of 291.19 mW
(59.49%). The [per-channel CSV](gs201-sleep-odpm.csv) shows the
individual readings. The largest savings were PLL/MIPI/UFS (125 mW)
and INT (52 mW). WLAN/BT was close to 23 mW in either mode.
Neither meter reported a short, lost or reset window. The SoC and MIF
counts advanced once in each deep trial, stayed flat in each s2idle
trial and ended at 21 each with no early wakeups. This small crossover
test controls for test order. The physical USB connection and disabled
modem limit how far it generalizes to battery use.

In another cycle the gyroscope stayed claimed at 30 Hz through 29.8 s
asleep. The client received 1,416 records with no sequence gaps and MIF
went down once. The client's monotonic stopwatch excludes time asleep,
so its displayed effective frequency across a suspend is misleading.

A separate logind run slept for 177.77 s of a 180.72 s window. Its
24-channel sum was 197.59 mW. The same connection profile, Wi-Fi
interface and USB 3.2 gadget returned. All three PCIe root-port error
counters stayed at zero. The meter reported no short or dropped windows.

## Extending the channel coverage

The [interactive report](gs201-sleep-report.html) and [two-map CSV](gs201-sleep-maps.csv)
separate the standard channels from the extra converter measurements.
For each map we took four consecutive 120 s readings in the order
s2idle, deep, deep, s2idle. Each was an explicit Linux PM request with
a separate RTC wake, 5 V USB input, the same charging hold, and a dark
panel. All eight meter windows passed the counter and data-integrity
checks. There were no dropped windows, short windows, resets or meter
reconfigurations in the intervals.

| Map, 24 channels per run | s2idle mean | SYS_SLEEP mean | Difference |
|---|---:|---:|---:|
| Standard map on generation 89 | 489.90 mW | 202.51 mW | −287.38 mW |
| Converter survey | 885.52 mW | 450.24 mW | −435.28 mW |

The separate [optional overlay](../nix/overlays/standby-bucks-odpm.dtso)
changes only ten meter inputs and their labels. All five external shunts
are retained. The normal tree and boot images are byte-identical with
or without this unused overlay in the source directory. For the hardware
survey, a one-boot hwmon module applied the same table during probe.
The parser checked each original label and mux. No supply selector,
regulator mode or driver write sequence changed. Kernel, DT and selected
NixOS profile remained unchanged. The two maps together cover all 24
buck and buck-boost outputs in the stock tree.

| Additional converter | s2idle, mW | SYS_SLEEP, mW |
|---|---:|---:|
| S7S_MLDO | 226.50 | 113.86 |
| S9M_LLDO3 | 90.06 | 59.91 |
| SD (BUCKD) | 29.32 | 29.33 |
| S3S_LLDO1 | 152.41 | 20.75 |
| S6S_LLDO2 | 23.16 | 19.30 |
| S7M_VDD_INT_M | 37.34 | 16.56 |
| SA (BUCKA) | 15.21 | 15.21 |
| S10S_LLDO3 | 11.23 | 10.91 |
| SC (BUCKC) | 9.72 | 9.75 |
| BB_HLDO (BUCKBOOST) | 0.00 | 0.00 |

In deep sleep the ten added readings totaled 295.58 mW. The displaced
readings in the standard map totaled 30.55 mW. The 14 common readings
changed from 171.96 to 154.66 mW across boots, including changes in AoC
and modem readings. Neither the new subtotal nor the difference between
the two maps is an estimate of potential savings. The USB-connected
test cannot account for the difference between the fuel gauge and the
standard map on battery. Rail and shunt coverage, supply dependencies,
conversion losses and low-current accuracy all matter.

### LDO measurements

The [LDO survey](gs201-sleep-ldo.csv) uses the normal five measured LDOs
and three additional sets of 17 LDOs each. The 56 output names come from
the CP4A board capture. The measurement programs read the same set of
thermal sensors and left the external shunts unchanged. Each diagnostic
mapping used a separate one-shot boot with the regular kernel. The fixed
channel limit means the rows do not describe one instant in time.

For each set, the panel was blanked for a 60 s awake reading, with no
new flips or frame starts. Both sleep modes were sampled for 120 s each.
The five standard LDOs use the two observations per mode above. Other
LDOs use a single observation per mode. At low power, even lines marked
SPARE can show small positive readings. Treat them as meter output.
The regulator framework and the device's power state provide separate
evidence of enablement.

* Two USB supplies L8M and L9M accounted for 203.14 mW with Linux awake,
  103.79 mW in s2idle and 98.38 mW in SYS_SLEEP with a cable attached.
  L10M was measured separately. See the [board supply mapping](https://android.googlesource.com/kernel/devices/google/gs201/+/606d4345bc0dc66e3bc0a8deaa97cc288bbf53d1/dts/gs201-common.dtsi#335).
* L4M_HSI and L7M_VDD_HSI fell from 95.11 to 6.83 mW combined between
  s2idle and deep. The modem PCIe supplies L16M and L18M went from
  41.99 to 0.47 mW. This does not establish support for an active modem.
* Never add the LDO outputs to the converter totals. An LDO may be
  downstream of an already counted converter.

To regenerate the survey tables, run the following from the workspace
with the stock reference present. Each overlay applies separately to the
ordinary channel map. The command only writes source files.

~~~sh
for i in 1 2 3; do
    uv run --offline --no-project tools/gs201-ldo-odpm.py "$i" >"$dir/ldo-$i.dtso"
done
~~~

## Final state

The phone was rebooted into its normal generation 89 after the surveys.
The stock channel map and standard hwmon module returned. The final RTC
test advanced both counters by one. All eight CPUs, a new Wayland GPU
workload, silent ALSA playback, gyro samples, USB, Wi-Fi and the direct
storage checksum passed. The test scripts restored charging control, PM
debug flags and the automatic watcher. No test alarm or one-shot boot
choice remains. The meter survey assignments are optional. Metering all
56 LDO and 24 converter outputs does not establish full Linux ownership
of those regulators or power domains.

## Reproducible checks on a development host

From `cheetah_dev`, point the test at the matching kernel tree.

```sh
uv run --no-project tools/test-gs201-sleep.py kernel/src-7.3.8 --sanitize
uv run --no-project tools/test-gs201-wifi-sleep.py kernel/src-7.3.8 --sanitize
uv run --no-project tools/test-odpm-sleep.py
bash nix/pkgs/cheetah-sleep/test.sh
(cd nix && nix build --no-link .#checks.x86_64-linux.cheetah-sleep .#checks.x86_64-linux.cheetah-sleep-kernel)
```

The host test runs the kernel's FlexPMU buffer lookup with fabricated
SRAM, including duplicate names, invalid offsets and a cyclic list.
It exercises all 16 combinations of the four enabled PMIC modes,
both sides of a timed-out write, stale modes and rollback failures. A
mock regmap checks wake-mask rejection, all 29 operation positions in
the PMU arm and enter sequence, early cancellation and full exit. The
coordinator tests cover a missing platform setup, owner checks, rejection
before syscore, 11 injected entry faults, a clobbered CPU hint, a pending
wake, retries reading the resume counters, full exit ordering and latching
of failed cleanup. These tests substitute the leaf devices. They cannot
test firmware or IRQ delivery. The host test never opens a device.
The Wi-Fi fixture uses the real disconnect, event-filtering, local
cleanup and delay-selection code. It covers both orders of the
command and LINK event, no event, duplicates, other firmware,
unexpected peers, reconnects and command failures. The shell fixtures
cover both policy choices,
missing board support, PCI wake, USB and charging, local sessions, SSH,
inhibitors, active media and late changes to display, power input and PCI wake before logind.

For a real-device comparison record the boot ID and counters on both
sides of a supervised sleep. A restart resets the counters. The kernel
log timestamp can exclude the sleep interval.

```sh
cat /proc/sys/kernel/random/boot_id
cat /sys/power/mem_sleep /sys/power/pm_test
cat /sys/kernel/debug/gs201_flexpmu /sys/kernel/debug/gs201_sleep
cat /sys/power/suspend_stats/{success,fail}
cat /sys/kernel/debug/ufshcd/14700000.ufs/stats
cat /sys/bus/pci/devices/0000:00:00.0/aer_rootport_total*
```

Keep the panel off and set an independent RTC backup alarm for button
tests. Confirm the wake IRQ and latched status. Software-generated input
after a timed wake only tests the compositor. It cannot verify a physical
key wake. Avoid broad register reads of the PMU or gated domains.

### Pocketboot smoke test

Use an uncompressed arm64 first-stage Image, a candidate Image with the
coordinator built in, and the LZ4 initramfs from the first stage.
The host needs qemu-system-aarch64, cpio, lz4, jq and fdtput.

~~~sh
tools/test-cheetah-kexec.sh "$first_image" "$candidate_image" "$first_initramfs"
~~~

The guest uses only BusyBox and Pocketboot from the specified initramfs.
It makes synthetic NixOS profiles, forces the next selection, loads the
second kernel and checks the chosen init path. An emulated virt machine
with a Cheetah compatible string lacks the GS201 PMU. The coordinator
must disable platform sleep and let Linux finish booting. No disks or
physical devices are passed to QEMU. This exercises the generic handoff
and error path. The board-specific drivers, actual NixOS init, UFS and
bootloader remain hardware tests.

### Verifying a physical wake

The [snapshot checker](../tools/check-gs201-resume.sh) reads sysfs,
selected debugfs counters and IRQ totals. It makes no writes and never
requests sleep. Capture on the device as root and compare on the host.
Use the same boot for both snapshots. The local filenames below are
examples inside a private measurement directory.

~~~sh
ssh root@cheetah.local bash -s <tools/check-gs201-resume.sh >"$dir/before"
# Allow one supervised sleep and wake, then reconnect.
ssh root@cheetah.local bash -s <tools/check-gs201-resume.sh >"$dir/after"
tools/check-gs201-resume.sh "$dir/before" "$dir/after" power
~~~

For a timer-only trial replace the final argument with `rtc`. The two
checks deliberately differ. The timer signal came through the S2MPG12
parent, with the RTC child interrupt incrementing once. To accept a Power
wake, require the boot's KEY_POWER IRQ, an increment of the key interrupt
and no RTC increment or second-latch bit 13. If the backup alarm fires
before the second snapshot, classify the evidence as inconclusive.
An unreported wake IRQ can also make the physical-key check inconclusive.
The checker counts one transition. It refuses to certify a reboot, a stale
debugfs result, an extra suspend, SoC sleep without MIF collapse, incomplete
rail restoration or new UFS and PCIe errors. Use a separate check of user
input, panel content, audio and network reachability.
