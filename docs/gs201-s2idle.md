# Cheetah s2idle bring-up

Pixel 7 Pro, GS201, Linux 7.3.8, 2026-12-13. This covers suspend-to-idle.
It does not exercise firmware SYS_SLEEP, hibernation, or Wi-Fi runtime D3.
The relevant reference runbooks are upstream/omamobile/device/cheetah/SUSPEND-PLAN.md
and the device/panther/SUSPEND-PLAN.md in the same tree. Earlier runs on
other phones are context for interpreting logs, not evidence for this unit.

## Baseline and wake sources

Generation 78 selected s2idle in mem_sleep and exposed freeze. The sleep
configuration still disabled systemd suspend. The direct test used the
freeze path only. UFS spm_lvl was 5 (POWERDOWN and link OFF). A charger
input, even with no positive charge current, held a wakeup source in
max77759_charger.c. It protects the PPS control loop and battery temperature
checks. The source cleared on cable removal. Do not mask it.

The RTC was s5m-rtc s2mpg12-rtc. An awake 12 s alarm incremented rtc-alarm0
by one and cleared itself. The freezer and devices debug tests both passed.
An initial 20 s RTC run slept for 20.082 s measured by the difference
between CLOCK_BOOTTIME and CLOCK_MONOTONIC. While asleep, console timestamps
in the kernel journal are not a wall-clock duration.

A touch woke one trial on IRQ 97 (spi0.0) a few seconds before the Power
press illuminated the display. With touch wake disabled the next trial
returned on IRQ 109 (KEY_POWER), the RTC interrupt counter stayed unchanged
and the compositor unblanked the display. IRQ numbers are boot-specific.
The board now defaults to cheetah.sleep.wakeOnTouch = false. This controls
wakeup from system sleep. It does not disable normal touch input.

## RTC stress

With the panel asleep, Wi-Fi connected, charger disconnected, and AoC and
sensor proxy running, an on-device unit ran 100 consecutive 5 s RTC alarm
cycles. The first 18 completed before touch wake was switched off during
the run. Each row recorded actual frozen time, wake IRQ, RTC count delta,
network return and host reset count. All 100 incremented the kernel success
counter, all reported the parent S2MPG12 PMIC IRQ 105 and rtc-alarm0 +1,
and none changed the fail counter. Both debug tests and the shorter pilot
runs were excluded from the series.

| Quantity | Min | Median | P95 | Max |
| --- | ---: | ---: | ---: | ---: |
| Frozen interval, ms | 4601 | 4794.5 | 4881 | 4982 |
| Time outside sleep in the timed rtcwake call, ms | 933 | 983.5 | 1025 | 1197 |
| D3 ACK, µs | 13397 | 14081.5 | 14392 | 14708 |
| Wi-Fi interface up after return, ms | 2684 | 2798 | 2823 | 2829 |

The Wi-Fi figure measures operstate seen by a loop with 250 ms intervals.
It includes the post-resume checks. It is not a first-packet latency.
Each cycle had a D3 ACK via control message and a hot resume. No firmware
reload was required. The headset, phone calls and incoming network wake
were not exercised. The final UFS counters showed zero PM failures, aborts,
link startup failures and UIC errors.

### UFS caveat

Each recovery recorded one host reset and one failed DME write to 0x4021
(T_PEERDEVICEID = 1). The same diagnostic occurred during the devices
dry run. At this level the host reinitializes the link. The GS201 pre-link
path uses gs101_ufs_pre_link. It writes T_PEERDEVICEID directly. The shared
post-link function exynos_ufs_establish_connt sets CPORT_IDLE and writes the
peer ID again before CPORT_CONNECTED. The driver logs the failed command
without identifying the call site. There was no UFS error-handler entry
or I/O error in the recorded series. Instrument the two sites before
changing the link sequence. Preserve the error, and treat any new variant,
additional reset or error count as a separate failure.

## MIF during sleep

CP4A devfreq_mif freq_info includes 421000 kHz for both the minimum and the
suspend rate. Linux exposed 421–2028 MHz, but initially its MIF operating
point table lacked opp-suspend. In drivers/base/power/main.c dpm_suspend
invokes devfreq_suspend. The governor stops monitoring, and devfreq only
requests a specific target when a suspend OPP was found. Suspending at a
recently elevated rate can cost more memory power than ordinary idle.
This is inferred from the energy traces and controlled rate experiment.
The test did not read an instantaneous clock during the frozen interval.

With the old table the combined S1M_VDD_MIF, S4S_VDD2H_MEM and S5S_VDDQ_MEM
readings were 27.8 mW awake and 135.9 mW asleep. WLAN/BT fell by 85 mW.
A 55 s sleep with a temporary devfreq ceiling of 421 MHz brought those
memory channels to 26.5 mW. The temporary ceiling was cleared to 0
(unrestricted) after this run. The permanent change in overlays/idle-power.dtso
uses the existing 421 MHz OPP and the standard opp-suspend flag. It
does not install a runtime cap or override an active consumer's clock floor.
The resulting DTB differs from the previous DTB only in this flag.

Both long comparisons use the same test, the unlit panel and a disconnected
USB cable. QH is the signed gauge charge_counter in µAh. Battery power in
mW is ΔµAh × 3.6 × mean voltage in volts / elapsed seconds. The voltage is
averaged over the two endpoints. The observed charge step of 2000 µAh is
roughly 124 mW per step over 240 s at 4.13 V. Treat the battery estimate
as coarse. The 24 ODPM channel sum is not total battery power.

| Configuration | State | Window, s | QH drop, mAh | Gauge, mW | ODPM, mW | MIF + DDR, mW |
| --- | --- | ---: | ---: | ---: | ---: | ---: |
| 78 | Awake | 210.15 | 16 | 1135 | 554 | 27.8 |
| 78 | s2idle | 211.09 | 18 | 1267 | 597 | 135.9 |
| 79 | Awake | 240.16 | 18 | 1110 | 549 | 27.7 |
| 79 | s2idle | 240.93 | 16 | 984 | 469 | 26.3 |

The last frozen time was 239.91 seconds. All four windows kept the panel
asleep and had zero flips and frame starts. With the new suspend OPP
the display-off Wi-Fi/BT rail fell from 101.6 to 19.5 mW. The common
PLL/MIPI/UFS rail remained about 133 mW and camera about 53 mW.
The post-wake devfreq range remained 421–2028 MHz and we observed the
controller at the high end again.

## Delivery

The updated DECON module (0199192940) adds a cached pollable panel_asleep
attribute. A transition into hardware blank, rather than a timer in the
compositor, starts a 30 s idle period. The exposed flag is driver state.
It is not a hardware sensor. The sleep watcher never writes a KMS
property. It uses logind, so NetworkManager can delay suspend while it
prepares its devices. Incoming Wi-Fi wake is not implemented. Do not rely
on remote SSH connecting to a phone already asleep.

See nix/pkgs/cheetah-sleep/README.md for options, inhibitors and tests.
A system generation selects the updated module and sleep policy. It does
not select the boot DTB. Only vendor_kernel_boot_b changed for this test,
and both old and new partitions were checked by SHA-256. A full rollback
of the OPP change also needs the old boot DTB.

## INT, offline only

tools/check-gs201-int-votes.py extracts the stock mapping and actual Linux
MIF table. It exercises 648 proposed transition cases with independent
camera requests, including overlapping streams. Between the stock rows it
conservatively rounds upward for this model. CP4A uses 1539 MHz for the
267 MHz INT row. This is a feasibility check, not a deployed change to
the memory governor or INT hardware. It does not resolve all bandwidth
clients or prove safe rates for camera capture.
## Generation 80 policy and regression run

The [later SYS_SLEEP experiments](gs201-sys-sleep-results.md) use the
same board and a different suspend path. Keep these freeze results as
the reference for device-level suspend.

Generation 79 added the MIF OPP and the watcher. One dry run exposed
a client-side systemctl check that refused sleep with the graphical seat
owner present. Generation 80 (Nix 264b9a5) checks logins and calls
SuspendWithFlags with SD_LOGIND_ROOT_CHECK_INHIBITORS. This retains
block and block-weak semantics. Real tests rejected a lit screen, SSH,
a blocking logind inhibitor and a silent PipeWire stream. The ALSA
stream still blocked sleep for a short time after playback stopped.
With the blocks removed, the 30 s deadline triggered systemd-suspend,
the RTC woke the system and the display stayed dark until the test
issued a Power press. The shell, AoC, sensor proxy and Wi-Fi returned.

A second series of 100 raw RTC cycles ran with the watcher stopped on
generation 80. All 100 reported one PMIC alarm, D3 ACK, Wi-Fi hot
resume, UFS host reset and the 0x4021 message. There were no I/O errors,
failed suspends or failed resumes. The median sleep interval was 4815.5 ms,
median D3 ACK 13676 µs, median interface-up delay 2803 ms. Touch wake
stayed disabled throughout. The test re-enabled the watcher afterward.
These 200 direct cycles test the kernel and drivers. Only the separate
end-to-end policy run tests entry through logind.

## Remaining standby gap

The achieved state is [Linux suspend-to-idle](https://docs.kernel.org/admin-guide/pm/sleep-states.html).
CPU idle states, a successful suspend callback and working RTC wake
are insufficient evidence for platform power collapse. Mainline PSCI
can advertise deep here while PMU, wake masks, CMU and pin retention
handling for GS201 are still missing. Do not select deep for this test.
Instrument AP-down residency, early wake and rail retention before
attempting a supervised SYS_SLEEP path with a known recovery method.

## USB and stock comparison

After the second stress run the USB cable was reattached. The controller
enumerated at SuperSpeed Plus and SSH over usb0 worked again. During a
34-second blank with input power present the watcher refused sleep for
the charger, and the success count remained at 102. No suspend was
forced with USB attached. A silent audio stream was detected before
the policy test. The tests did not verify audible playback, live camera
capture, phone calls or full touch event delivery after every cycle.

The stock CP4A tree declares exynos-pm with suspend_mode_idx 8. The
captured modules list includes exynos_pm. See the [vendor suspend code](https://android.googlesource.com/kernel/google-modules/soc/gs/+/refs/heads/android-gs-pantah-6.1-android16/drivers/soc/google/exynos-pm.c)
and [GS201 tables](https://android.googlesource.com/kernel/google-modules/soc/gs/+/refs/heads/android-gs-pantah-6.1-android16/drivers/soc/google/cal-if/gs201/flexpmu_cal_system_gs201.h).
The sleep context array contains 545 operations. Of those, 300 are
unconditional SAVE_RESTORE entries, 41 are conditional and 204 are reads
including conditional reads. There are separate exit and early-wake
sequences. The PM code compares the AP-down counters around suspend.
The 32–50 mA range in the Omamobile notes is an external reference,
not a matched measurement of stock SYS_SLEEP on this handset. Neither
the Android display-off-with-wakelock data nor the short QH experiment
measures overnight stock drain.
