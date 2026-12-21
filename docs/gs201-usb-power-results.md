# USB power management on Pixel 7 Pro

Measurements on one Cheetah running 7.3.8-cheetah. The
[stock comparison](gs201-usb-stock-power.md) and
[earlier measurements](gs201-sys-sleep-results.md) describe the baseline.

This report covers controller and PHY runtime PM. The test generation used
automatic system sleep. The development phone now sleeps only on request.
For the subsequent charger, USB priority and cable tests see
[charging on Cheetah](gs201-charging.md).

## USB Type-C and the three PHY supplies

The controller keeps an extra runtime PM reference while a data role is
present. It starts with a reference, because the initramfs can bring up
the rescue gadget before the TCPC probes. A disconnect drops that
reference and keeps the peripheral as the hardware fallback. The role
switch reports `none`. A 250 ms idle delay absorbs short transitions.
A new device or host request resumes DWC3 before the role worker runs.

The USB PHY uses three S2MPG12 rails. Six DT supply references represent
the individual pins, shared across USB 2 and SuperSpeed. DWC3 initializes
UTMI first and releases it last. On the bench we saw three L8M votes,
two L9M votes and one L10M vote while active. We observed zero votes on
all three with USB detached. The two PMU isolation bits cleared and the
PMIC enable fields changed from 01/11/11 to 00/00/00. The voltage
selectors stayed at 10/44/48. The orientation callback records a cable
change while parked. Initialization then applies it with the clocks
running. The primary kernel checks isolation readback before releasing
the supplies.

## Battery experiment

On the phone, disconnect the laptop and leave the display on. In the
same boot compare `auto`, `on`, `on` and `auto` with no USB partner.
Change only the runtime PM policy of 11210000.usb between groups.
Exclude the transitions. Check UDC state, role, voltage selectors,
regulator users, sleep counters and the panel at both ends of each
window. The four steady windows are in the [per-rail CSV](gs201-usb-rails.csv).
The `on` control approximates keeping the old controller policy in
the same kernel. It is not a second boot of generation 89.

| Display lit, battery only | First sample | Second sample | Weighted mean |
|---|---:|---:|---:|
| L8M plus L9M, active controller | 118.418 | 118.406 | 118.412 |
| L8M plus L9M, automatic suspend | 0.192 | 0.182 | 0.187 |
| L7M through L10M, active controller | 141.603 | 141.580 | 141.592 |
| L7M through L10M, automatic suspend | 20.224 | 20.153 | 20.189 |

The units are mW at the regulator outputs. The two groups covered
32.357 s and 32.345 s respectively. The screen remained lit and sleep
residency was zero throughout. L7M was still enabled in this test and
its power rose by about 3 mW. The measured four-rail difference was
121.40 mW. The old 203 mW measurement had a live laptop data link, so
subtracting the detached result from that number would overstate the
saving from idle management alone.

The display then blanked and normal automatic sleep ran on battery.
The wake came from MAX77759 on I²C 1-0025, IRQ 146 on this boot. The RTC
and Power key counts did not change. FlexPMU reported one SoC and two
MIF power transitions. Across 144.936 s the phone spent 138.602 s
asleep and measured **0.161 mW** on L8M plus L9M. The earlier
[Linux test](gs201-sleep-usb-wake.csv) measured 98.487 mW. The same
handset running [Android](gs201-usb-stock-power.md) measured 0.138 mW.
The windows and radios differed. At these small readings, treat the
last decimals as counter arithmetic. Establish battery savings with
the fuel gauge on a longer run. Do not add these outputs to a sum
that also includes their upstream converters.

The laptop cable appeared in the reverse orientation after the test.
The previous connection was normal. Both negotiated 10 Gbit/s.
The display stayed asleep at eight checks after wake. The network,
sensor, audio and shell services returned. A direct read of the UFS
sentinel matched its pre-test hash. There was one expected host
reinitialization and no UFS error counters increased.

## HSI0 and L7M

HSI0 contains both the USB controller and the clocks used to access it.
The Cheetah driver ties the whole island to the lifetime of those
clocks. The 0.85 V PLL input has an additional consumer while the clock
controller is active. CCF can power the block for a clock operation,
including an inspection. Avoid reading `clk_summary` during standby
measurements.

1. Once both PHYs are isolated and no clock consumer remains, check the
   PMU state and DMA protection ownership. Save the clock context,
   bus gating and memory-clock configuration. Hand off the secure context
   to firmware, select the PLL bypass and request domain power-down.
2. Wait for PMU acknowledgement before releasing the PLL supply and
   then L7M. The regulator driver independently rejects a request to
   disable L7M while the domain is on. The dedicated `ldo7m-hsi0`
   match also keeps a kernel without the HSI0 consumer from claiming
   this rail during unused-regulator cleanup after a kexec handoff.
3. On wake enable the digital and PLL supplies, power up the domain
   and restore the secure context. Replay the 51 clock register entries
   in [GS201 CAL order](https://android.googlesource.com/kernel/google-modules/soc/gs/+/057ab18a9cc0e318538b419eafc565a7fbe1d320/drivers/soc/google/cal-if/gs201/flexpmu_cal_local_gs201.h#524).
   Wait for lock before using an enabled PLL. Check the original DMA
   protection state before returning control to DWC3.

The first domain test stopped with EACCES on wake. The native S2MPU
context had changed during collapse. The driver now checks for an
unmanaged native context at entry, restores the captured value during
resume and verifies readback, following the existing Cheetah GPU suspend
path. If protection is already active the driver vetoes collapse.
On Android CP4A the saved boot command line selects protected KVM and
the HSI0 device was bound to `pkvm-s2mpu`. Google registers
[USB suspend/resume callbacks](https://android.googlesource.com/kernel/google-modules/soc/gs/+/057ab18a9cc0e318538b419eafc565a7fbe1d320/drivers/soc/google/pkvm-s2mpu/common/pkvm_s2mpu.c#423)
and delegates the [registered device](https://android.googlesource.com/kernel/google-modules/soc/gs/+/057ab18a9cc0e318538b419eafc565a7fbe1d320/drivers/soc/google/pkvm-s2mpu/common/pkvm_s2mpu.c#164)
to pKVM. The native NixOS test preserves the firmware state. It does
not implement Android's guest isolation.

### Selecting an L7M mode

The PMU-only trial with the clock island off but L7M still enabled
measured 2.077 mW on L7M. The first attempt to manage L7M used the
stock standby encoding 01. A watchdog reset occurred before a normal
systemd boot. With the same driver and the initial mode changed to
11, the native bootloader value, the trial succeeded. Linux programs
boot-on regulators during registration. All 14 PMIC virtual input
selectors matched the stock DT. The reset record alone cannot prove
which operation failed. The implementation uses normal on for L7M and
releases it explicitly only after the domain is off.

### Measurements with all four outputs managed

These tests used the same internal meter inputs as the Android run.
The clock driver was enabled for the trial after verifying initial
device and supply state.

| Battery-only condition | L7M | L8M | L9M | L10M | Sum, mW |
|---|---:|---:|---:|---:|---:|
| Screen lit, controller kept active | 16.792 | 52.661 | 65.536 | 6.335 | 141.324 |
| Screen lit, automatic suspend | 0.208 | 0.079 | 0.107 | 0.130 | 0.523 |
| Screen dark, 265.525 s asleep in 271.825 s | 0.192 | 0.083 | 0.087 | 0.127 | 0.489 |

The first two groups cover 32.394 and 32.330 s. This gives a
**140.8 mW** difference on the four regulator outputs. The two
standby samples were 0.513 and 0.533 mW, with zero votes on each
regulator, both PHYs isolated and HSI0 off. Voltages read through
`microvolts` are programmed selectors even when a rail is disabled.

The detached test finished on the RTC, with one SoC and two MIF
transitions. Display frame starts and flip counts stayed fixed.
All four regulators were disabled at both ends. Reconnection afterwards
restored SuperSpeed Plus and a 32 MiB SSH round trip matched.
A subsequent attempt to collect 15 minutes of battery data ended
before sleep because the cable was reattached. Exclude that attempt.
The 271.825 s run lost 6 mAh at about 4.27 V, or roughly 0.34 W
at the battery. A single 2 mAh step is 0.113 W in this short run,
so the difference from the earlier 15-minute 0.41 W run is inconclusive.

### Link checks

The [cycle data](gs201-usb-cycles.csv) cover the eight initial cycles
and twelve more with the release driver and a temporary meter map.
The host issued software disconnects while the cable stayed in place.
All twenty trials reached zero votes, both PHYs isolated and HSI0 off.
All twenty returned a configured link at SuperSpeed Plus. The twelve
later readings ranged from 0.513 to 0.581 mW for the four rails. Five
further RTC wakes passed with correct UFS checksums and no failed units.

* Eight automatic disconnect/reconnect cycles brought the island back
  with the same four voltage selectors. Three additional RTC cycles
  with the cable present returned USB and passed UFS checks.
* Eight rapid sequences issued duplicate role notifications with
  pauses of 20 to 800 ms. Each returned a configured link. A final
  idle interval still reached zero users and the domain powered off.
* With the configfs gadget temporarily limited to high-speed, the
  controller recovered after a domain cycle. Verified 32 MiB each way
  over SSH in high-speed and again after restoring SuperSpeed Plus.
  Some SSH attempts were early during host re-enumeration and timed
  out. Retrying once the route returned worked.

## How to verify

[Runtime PM](https://docs.kernel.org/power/runtime_pm.html) accounts for
individual users. Read the device state as well as requested policy.
The diagnostic DT changed the four measurement inputs to the same
sources as on Android. There is no voltage change in that substitution.
The normal 24-channel map does not measure these four outputs.

From the development root, run the observer on the phone through an
existing SSH connection. Use Wi-Fi for the detached case. A single
`report` query only prints state. `configured`, `high-speed`,
`super-speed-plus` and `detached` also check it. For example, with
the supplied USB networking settings the connected check is

```sh
ssh root@172.16.42.1 bash -s -- super-speed-plus < tools/gs201-usb-state.sh
```

With a USB partner, expect the display-independent `device` role,
an active DWC3 and regulator users. On a managed clock island expect
an additional vote for L8M and one vote for L7M. After a physical
disconnect, let the autosuspend delay expire. Expect `none`, UDC state
`not attached`, suspended DWC3 and disabled L8M, L9M and L10M. On the
full island version also check suspended CMU and disabled L7M. The
voltage-selector readings can stay nonzero. Confirm the domain is
off by PMU status when using a diagnostic kernel.

The host regression exercises extracted kernel functions and mock I/O.
Pass the release DTB from the boot image directory to check the supply
phandles. The fixture isolates faults on each supply, failed PMU reads,
busy domains and a blocked restore. It also checks that the controller
keeps one vote for a connected port, including duplicate role reports.

```sh
uv run --offline --no-project python tools/test-gs201-usb.py \
    kernel/src-7.3.8 --dtb "$image/gs201-cheetah.dtb" --hsi0 --sanitize
```

Omit `--hsi0` for the controller-only generation. The mock provider
does not exercise real hardware timings. Confirm on physical hardware
after the tests pass.

## Boundaries

* A configured data link keeps the active vote, even when no data is
  moving. This change targets the detached data path. TCPM remains
  responsible for power negotiation and physical attach.
* Physical cable tests used a laptop as host, including both plug
  orientations across the trials. The computer negotiated 5 V PD.
  USB 2 was selected via a gadget speed limit on that same cable.
  A wall charger without USB communication, actual OTG peripherals
  and a dedicated USB 2 cable remain separate acceptance cases.
* The early watchdog fallback on the 01 L7M trial left the installed
  images untouched. The test did not establish the exact reset site.
  Keep a working boot pair when changing the clock or supply path.
