# USB power on Cheetah

13 December 2026, Pixel 7 Pro. The comparison uses the same handset and
the same two S2MPG12 outputs **L8M_USB and L9M_USB** in each OS.
The figures measure power supplied by the PMIC to those loads. Battery
current and VBUS power also reflect other consumers and conversion losses.
Adding the upstream bucks would double count some loads.

The [Linux follow-up](gs201-usb-power-results.md) measures the changes
on the same handset, including a screen-on test with the cable absent
in both conditions and a separate trial of the whole HSI0 island.

## Measured result

On battery the Android average on L8M plus L9M was **0.138 mW** across
253.008 seconds with 236.497 seconds asleep. The
[Linux battery run](gs201-sleep-usb-wake.csv) measured **98.487 mW**
across 211.580 seconds with 205.627 seconds asleep. The measured gap of
about **98 mW** makes USB power gating a high-priority target.
Android already turned off the four supplies while the display was lit.
The relevant event is loss of the data role.

| OS and state | L7M | L8M | L9M | L10M | L8M + L9M |
|---|---:|---:|---:|---:|---:|
| Android, laptop, display lit | 27.91 | 103.54 | 86.52 | 0.38 | 190.06 |
| Android, laptop, display dark, AP awake | 27.71 | 103.49 | 86.36 | 0.36 | 189.85 |
| Android, detached, display lit | 0.192 | 0.073 | 0.082 | 0.115 | 0.155 |
| Android, detached, dark, AP awake | 0.169 | 0.072 | 0.074 | 0.110 | 0.146 |
| Android, detached, dark, 93.47% asleep | 0.161 | 0.068 | 0.070 | 0.112 | **0.138** |
| Android, reconnected, display lit | 27.71 | 103.07 | 86.36 | 0.38 | 189.43 |
| NixOS, laptop, display dark, AP awake | 30.69 | 106.70 | 96.44 | 6.47 | 203.14 |
| NixOS, laptop, s2idle | 20.084 | 48.362 | 55.423 | 0.493 | 103.785 |
| NixOS, laptop, SYS_SLEEP | 2.212 | 46.881 | 51.495 | 0.454 | 98.376 |
| NixOS, battery up to USB wake, 97.19% asleep | 2.535 | 46.678 | 51.809 | — | **98.487** |

All numbers are mW, calculated before rounding. Sub-mW values include
the meter floor. Disabling the PHY on Linux still needs an A/B test to
establish the saving at the battery. Linux L10M used a separate meter
map in the [wired survey](gs201-sleep-ldo.csv). A dash indicates
missing coverage.

The [Android intervals](gs201-usb-stock-power.csv) include transition
rows. A field such as `0->1` shows the two endpoint states. Combine rows
by summing energy and time before division. Use the channel timer for
power and the clocks for sleep residency. The HSI0 and regulator
fields describe endpoints and can miss brief pulses between reads.

* Wired averages use the two back-to-back 30 s intervals in each state.
  The first unplugged lit window spans `detached` to `detached-24`.
  The dark awake interval spans `dark` to `wait-1`. Reconnection uses
  `reconnected` to `reconnected-20`.
* The second detached run temporarily disabled Wi-Fi. From `quiet-off`
  to `quiet-4`, USB was absent at all endpoints. L8M accumulated
  17,228 µJ and L9M accumulated 17,697 µJ in 252,936 ms of meter time.
  The four rails together averaged 0.411 mW. The always-on control
  L14S still counted 0.611 mW. FlexPMU reported 7 SoC and 22 MIF
  transitions. There were 7 successful suspends and one alarmtimer
  abort with EBUSY. The narrower interval `quiet-1` to `quiet-3`
  was 97.89% asleep and yielded 0.135 mW on the pair.
* The subsequent cable event woke the phone through IRQ 404
  `i2c-max77759tcpc`. The user saw the display turn on. The
  `quiet-4` to `quiet-5` interval straddles the attach and is excluded
  from the standby average. The controller returned to SuperSpeed Plus.
  After Wi-Fi was restored the pair measured 189.21 mW over 3.507 s.
* The Linux battery interval includes a short wake transition. The
  two OS runs differ in radio activity, charging state before detach
  and measurement boundaries. Repeating the comparison after a Linux
  fix should use identical radio settings and wake sources.

### Why the first dark run is a poor sleep benchmark

From `dark` to `wait-11`, 281.994 s elapsed and only 4.925 s were asleep
(1.75%). FlexPMU reported 11 SoC and 11 MIF transitions. Linux counted
11 successful suspends, all followed by IRQ 479 `dhdpcie_host_wake`,
and two failed attempts. A freeze abort listed WLAN wake sources.
ADB over Wi-Fi was connected. The IRQ identifies the waking device,
without identifying a particular packet or process.

Every successful resume included a short HSI0 LDO enable pulse. The
11 pulses lasted 66.270 to 87.821 ms, 809.514 ms in total. The
gadget stayed detached and the regulators returned to disabled. The
whole dark interval averaged 0.1635 mW on L8M plus L9M. A separate
read over Wi-Fi, taken after this interval, still showed USB absent,
the domain off and both controller devices suspended.

The gap after resume before another suspend attempt grew to about 40 s.
This matches [Android SystemSuspend](https://android.googlesource.com/platform/system/hardware/interfaces/+/refs/heads/master/suspend/1.0/default/SystemSuspend.cpp)
backoff for repeated short sleep or failed attempts. The delay is
part of the Android suspend policy. The phone's short-sleep threshold
was 2 s and the maximum retry delay was 40 s.

## Test conditions

* Installed Android A, CP4A.261205.008.B2 with KernelSU, running kernel
  `6.1.172-android14-11-g685790ab5382-ab16614533`. The live modules for
  ODPM, DWC3, Exynos power domains and HSI0 matched the CP4A factory
  vendor image byte for byte. Their SCM version was `gdb03c296b1cc`.
  This is the owner's Android configuration with ADB enabled.
* The laptop negotiated SuperSpeed Plus at 10 Gbit/s. Its port reported
  `power/control=on`. The Android gadget was configured with the phone
  as a power sink. There was no bulk traffic. The phone was charging.
  The two screen-off samples used Android's sleep key. Backlight power
  changed from 0 to 4, actual brightness fell to 0 and the framework
  reported Dozing. The AP stayed awake throughout both intervals.
* Linux measurements are from the
  [SYS_SLEEP experiments](gs201-sys-sleep-results.md#ldo-measurements)
  with the same phone running 7.3.8-cheetah. The wired, dark reference
  used NCM with charging inhibited. The detached run used battery until
  a physical USB wake. The different gadget functions and charging
  policies limit the precision of the wired comparison.

## Why the power falls

The disconnect trace from this Android boot gives a timeline. Times
are kernel log timestamps in seconds. They identify software requests.
Electrical settling times would require a separate measurement.

| Time | Event |
|---:|---|
| 353.699058 | Disable gadget |
| 353.705014 and 353.705040 | Two PHY power-off requests |
| 353.705375 | DWC3 role changed from device to none |
| 353.706535 | HSI0 LDO disable request, 7.477 ms after gadget stop |
| 354.341169 to 354.351436 | One 10.267 ms LDO enable pulse |

The parent 11210000.usb and its child 11210000.dwc3 went from active
to suspended. The domain changed from `on` to `off-0`, and all four
regulators changed from enabled with one user to disabled with zero.
The display was still lit at the first detached sample. A short power
pulse can occur without a new data role. The final state and the
integrated energy matter more than a single log line.

The live Android DT routes power through `sub-pd-hsi0`. The
[board description](https://android.googlesource.com/kernel/devices/google/gs201/+/606d4345bc0dc66e3bc0a8deaa97cc288bbf53d1/dts/gs201-common.dtsi#335)
groups the four rails as follows.

| Supply | Voltage when on | Function | Stock enable mode |
|---|---:|---|---|
| L7M | 0.75 V | VDD_HSI | 01 |
| L8M | 0.85 V | USB PLL, USB 2 and USBDP analogue supplies | 01 |
| L9M | 1.80 V | USB 2 and USBDP analogue supplies | 11 |
| L10M | 3.00 V | USB 2 high-voltage supply | 11 |

The public Pantah 6.1 source is a reference. Its commit differs from
the vendor module SCM version. The live DT, the CP4A module call sites
and the trace agree on the key operations.

* [Exynos OTG](https://android.googlesource.com/kernel/google-modules/soc/gs/+/057ab18a9cc0e318538b419eafc565a7fbe1d320/drivers/usb/dwc3/dwc3-exynos-otg.c#449)
  disconnects the gadget, releases its runtime PM reference, clears
  the USB PHY owner bit and releases its wake lock. Other owners, such
  as DisplayPort, can keep the block in use.
* [Power domain callbacks](https://android.googlesource.com/kernel/google-modules/soc/gs/+/057ab18a9cc0e318538b419eafc565a7fbe1d320/drivers/soc/google/exynos-pd.c#93)
  coordinate S2MPU and HSI0. The domain's off path checks a USB veto.
  It releases L8M, L9M, L10M and finally L7M after requesting power-off.
  The [HSI0 driver](https://android.googlesource.com/kernel/google-modules/soc/gs/+/057ab18a9cc0e318538b419eafc565a7fbe1d320/drivers/soc/google/exynos-pd_hsi0.c#29)
  starts the three PHY supplies in increasing voltage order after L7M.
  TCPM can still detect the next Type-C connection.
* The enable modes above come from the [board PMIC settings](https://android.googlesource.com/kernel/devices/google/gs201/+/606d4345bc0dc66e3bc0a8deaa97cc288bbf53d1/dts/gs201-pmic.dtsi#349)
  and the [regulator driver](https://android.googlesource.com/kernel/google-modules/soc/gs/+/057ab18a9cc0e318538b419eafc565a7fbe1d320/drivers/regulator/s2mpg12-regulator.c#38).
  They describe the intended enable writes. This test did not read raw
  PMIC registers.

## What is missing on Linux

This is a review of kernel `e48b81af79b1` and the generation 89 DT.
Two separate issues affect when the controller and supplies can shut down.

1. With the cable detached, TCPM can issue `USB_ROLE_NONE`.
   [The board](../kernel/src-7.3.8/arch/arm64/boot/dts/exynos/google/gs201-cheetah.dts#L1728)
   sets the fallback to peripheral. In
   [dwc3_usb_role_switch_set](../kernel/src-7.3.8/drivers/usb/dwc3/drd.c#L450)
   none therefore maps to the device role. If the role is unchanged,
   [the worker](../kernel/src-7.3.8/drivers/usb/dwc3/core.c#L165)
   exits without a gadget teardown. The generic DWC3 probe forbids
   runtime PM by default. On our phone control was `on`. The current
   controller is a direct `snps,dwc3` instance. The role and the
   physical presence of a data partner must be tracked separately.
2. During system suspend DWC3 can exit both PHYs. The
   [GS201 PHY](../kernel/src-7.3.8/drivers/phy/samsung/phy-exynos5-usbdrd.c#L1894)
   uses GS101 callbacks, which isolate the PHY and release the bulk
   regulators at UTMI exit. All six supplies were dummy handles on
   this board. L7M through L10M were enabled with zero regulator users.
   The controller and PHY lack the stock HSI0 power-domain wiring.
   A successful SYS_SLEEP entry therefore does not imply a PHY power cut.

There is also an ordering hazard on reattach. The Linux
[Type-C port manager](../kernel/src-7.3.8/drivers/usb/typec/tcpm/tcpm.c#L1215)
reports orientation **before** setting the USB role. Our
[orientation callback](../kernel/src-7.3.8/drivers/phy/samsung/phy-exynos5-usbdrd.c#L2024)
enables clocks, can retune PIPE3 and writes VBUS-valid registers
unconditionally. The running phone reported `force_vbus_valid=N`.
If the PHY is isolated, save attachment and orientation under the PHY
lock and defer MMIO until powered init. Apply the same rule to the
VBUS override. Quiesce a concurrent callback before isolating the PHY.
The path must still handle a cable already present at boot, before
the first TCPM report.

### Proposed order of work

* Start with a passive trace of attach, detach, both PHY lifetimes,
  runtime references, HSI0 and reattach. Keep USB 2 recovery usable.
  Use a single owner for L7M and the three shared PHY rails. Count
  host, gadget and future DP use before power-down. A live Type-C
  charging path can coexist with an idle USB data path.
* Preserve the board-specific two-bit modes before switching the rails.
  [s2mps11.c](../kernel/src-7.3.8/drivers/regulator/s2mps11.c#L2245)
  supplies a mask and no per-rail enable value. The generic
  [regmap helper](../kernel/src-7.3.8/drivers/regulator/helpers.c#L60)
  would write 11 for all four. L7M shares LDO_CTRL1 with other rails.
  Preserve unrelated fields and voltage selectors. Check the effect
  of `enable_val` on `is_enabled` before using it with firmware that
  can leave another valid nonzero mode.
* Pair actual detach with a runtime suspend path and a Type-C wake
  path that does not require the powered-down PHY. Quiesce transfers,
  isolate both PHYs, coordinate clocks, S2MPU and the HSI0 domain and
  unwind failed transitions. Restore power before MMIO or DMA. Keep
  gadget setup intact on the next attach. Avoid a blind global
  `power/control=auto` change. Both trees set the U1/U2 entry quirks. Tuning connected-link states is a separate experiment.
* Accept the change only after paired measurements with and without
  the cable, RTC and physical USB wake, repeated unplug, cold boot,
  both plug orientations, charging-only, PD negotiation, USB 2,
  SuperSpeed Plus and OTG. Check the gadget, storage and
  [bidirectional NCM throughput](gs201-usb-after-sleep.csv).
  Aim for less than 1 mW on L8M plus L9M with the cable detached.
  Repeat on battery with the fuel gauge for the handset total.
  No Linux regulator behavior was changed in this study.

## How to reproduce

The Android debug session used root on this specific handset. Before
changing any selection, record the IIO name, current mapping and the
available rail names. Device and regulator numbers can change across
boots. On this boot `iio:device1` was `s2mpg12-odpm`, sampled at 125 Hz.
The table records the temporary selections in `enabled_rails`.

| Channel | Saved source | Measured source | Name in energy_value |
|---|---|---|---|
| CH8 | BUCK8M | LDO8M | L8M_USB |
| CH9 | LDO15M | LDO9M | L9M_USB |
| CH10 | BUCK10M | LDO7M | L7M_VDD_HSI |
| CH11 | BUCK6M | LDO10M | L10M_USB |

Each write uses the driver's `CHn=source` syntax. This changes meter inputs.
It leaves the supplies under Android control. Never write CONFIG_COMPLETE
or the persistent PowerStats map for this experiment. Read back the map
and discard the first measurement after remapping. The HAL caches channel
names, so use the IIO files directly. The four displaced Android counters
have a discontinuity for this boot. The second meter stayed unchanged.

1. Capture the four lines in `energy_value` before and after each window.
   For each rail compute `(end_uWs - start_uWs) / (end_T_ms - start_T_ms)`
   in mW. Check the same label and channel at both ends. Channel start
   times differ after a swap. Verify all four deltas agree in duration.
   See the [meter driver](https://android.googlesource.com/kernel/google-modules/soc/gs/+/057ab18a9cc0e318538b419eafc565a7fbe1d320/drivers/iio/power/odpm-whi.c#1020).
   The stock DT has no `odpm_disable_in_sleep` flag on these LDOs.
2. Sample `CLOCK_BOOTTIME` and `CLOCK_MONOTONIC` next to the read. The
   change in their difference measures sleep time. Read the SLEEP rows
   of `flexpmu-dbg/lpm_count` and `/sys/power/suspend_stats` independently.
   Kernel debugfs was mounted read-only inside a private mount namespace.
   The HSI0 value is from `pm_genpd/pd-hsi0/current_state`. Stick to
   point states and driver events. Here `total_idle_time` sometimes
   decreased at resume so it cannot establish domain residency.
3. Check both runtime states under `/sys/bus/platform/devices`, the UDC
   speed and state, USB present, panel power and the four regulators'
   states and user counts. Take two wired windows per display state.
   Start local logging before unplugging. Leave the phone untouched and
   stop network queries before blanking it. Use a physical reconnect to
   wake it. For the second run, use a local non-waking CLOCK_BOOTTIME
   timer. Its deadline can pass while the CPU is asleep. The recorder
   then runs on the next natural wake and captures a fresh endpoint.
4. Restore the exact previous mapping, verify it by comparison and remove
   the temporary recorder. Keep the four-rail comparison separate from
   standard-map totals. The recorder changed only the meter inputs.

## Return to service

The phone booted the existing slot A and returned to slot B using
bootloader slot selection. No images were flashed. Android Wi-Fi was
back on with an IPv4 address. The 12 S2MPG12 selections matched their
saved values byte for byte and the temporary files were removed. Both
slots were marked successful.

NixOS returned to generation 89. Kernel build ID, system closure and
all 24 channel labels matched the pre-test state. USB NCM negotiated
SuperSpeed Plus and SSH worked over USB and Wi-Fi. Boot success,
the shell, the audio and sensor services, and the 30 s automatic sleep
configuration were verified. The systemd suspend policy selected deep
sleep, touch wake stayed disabled and charging thresholds were 75% and 80%.
