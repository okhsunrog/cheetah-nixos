# ODPM (S2MPG12/S2MPG13 power meters) on cheetah: implementation

Date 2026-12-12. Follows `docs/odpm-research.md` (section numbers below refer to it). Built and
checked offline only; nothing has run on the phone yet. **[HW]** marks what must be verified on
the phone.

Kernel branch `odpm` in `upstream/linux-omamobile` (worktree `kernel/wt-odpm`), on top of
`cheetah-7.3.8` (3cd2e658e4). Out-of-tree build dir `kernel/out-odpm`.

## 1. What changed

### Commits (oldest first)

| Commit | Author | What |
|---|---|---|
| dt-bindings: hwmon: add the Samsung S2MPG12/S2MPG13 power meter | Ángel René (PR #278) | `samsung,s2mpg12-meter.yaml`; `power-meter` child in both PMIC bindings (conflict with our `adc` child resolved: both listed) |
| arm64: dts: ... gs201: keep the PMIC power meters off | PR #278 | disabled `power-meter` nodes on cheetah/felix/lynx, so the new MFD cells are left out without a DT that describes channels |
| mfd: sec: expose the S2MPG12 and S2MPG13 power meters | PR #278, merged by hand | see "MFD" below |
| hwmon: add a driver for the Samsung S2MPG12/S2MPG13 power meters | PR #278 | `drivers/hwmon/s2mpg12-meter.c`, `Documentation/hwmon/s2mpg12-meter.rst`, `CONFIG_SENSORS_S2MPG12_METER`; only change: regmap name `"mt_trim"` |
| arm64: dts: ... gs201-panther: describe the power meters | PR #278 | panther's 24 channels (unchanged; not used by us) |
| hwmon: s2mpg12-meter: set the external channels' sample rate | ours | CTRL2[2:0] = 2 (31.25 Hz, stock), written with the ext channel enables while EXT_METER_EN is off |
| hwmon: s2mpg12-meter: take the energy from the measured sample rate | ours | Google's formula (below); one 72-byte bulk read (9 ACPM IPCs instead of 12) |
| hwmon: s2mpg12-meter: share the meter block with the S2MPG13 NTC ADC | ours | coexistence and foreign-reset detection (section 2), debugfs stats, `reset_at_probe` |
| iio: adc: s2mpg13-adc: restart the NTC engine only when needed | ours | the ADC side of section 2 |
| hwmon: s2mpg12-meter: latch around system sleep | ours | dev_pm_ops: latch at suspend and resume |
| hwmon: s2mpg12-meter: stop checking a field that does not read back | ours | a field that differs right after being written is dropped from the readback (CTRL1 never), so a non-sticky bit cannot cause a reconfigure on every latch |

### MFD (`drivers/mfd/sec-acpm.c`, `sec-common.c`, `include/linux/mfd/samsung/s2mpg1{2,3}.h`)

One regmap per block, union of both drivers' ranges, our names kept (`"meter"`, `"mt_trim"`,
`enum s2mpg13_meter_reg`):

- S2MPG12 `meter`: read INT1..INT2M (as before), CTRL1..MUXSEL11 (0x08-0x1c), ACC_DATA..ACC_COUNT
  (0x63-0xad); write INT1M..INT2M, CTRL1..MUXSEL11. New `mt_trim` regmap: 0x29 only.
- S2MPG13 `meter`: read CTRL1..MUXSEL11 (0x08-0x1c, includes CTRL3), NTC thresholds (0x3d-0x54),
  ACC_DATA..ACC_COUNT (0x63-0xad), NTC data (0xd4-0xe3); write CTRL1..MUXSEL11 and the NTC
  thresholds. `mt_trim`: 0x34 only (unchanged). INT1-4 (clear on read), PWR_WARN (BCL), LPF
  coefficients and data stay out.
- Cells `s2mpg12-meter`, `s2mpg13-meter` (`MFD_CELL_OF`, matched on the `power-meter` node).
- Header enums: S2MPG12 gains CTRL1, MUXSEL11, ACC_DATA_CH0_1, ACC_COUNT_3, `S2MPG12_MT_TRIM_COMMON`;
  S2MPG13 gains MUXSEL11, ACC_DATA_CH0_1, ACC_COUNT_3. The two drivers use only their own local
  register defines (the hwmon driver) or names the old header already had (the ADC), so both
  build as kmods against the installed 7.3.8 kernel's headers.

### Driver behaviour (`drivers/hwmon/s2mpg12-meter.c`)

- hwmon devices `s2mpg12` and `s2mpg13`: `power[1-12]_average` (uW, last window),
  `energy[1-12]_input` (uJ since load), labels from DT, `update_interval` (ms, default 1000).
- Meter config: internal 125 Hz, external 31.25 Hz, all three ext channel enables (b/181251561),
  MUXSEL per channel, BUCKEN for the metered bucks, power mode (CTRL4/5 = 0).
- **Energy** of a window = `acc * res / count * elapsed` (Google's odpm-whi.c): the measured rate
  is used when count >= 20, the ASYNC_RD write took < 100 ms and count/elapsed is within 7/8..9/8
  of 125 Hz; otherwise the nominal 125 Hz (= only the samples taken count). The window boundary
  is the time right after the ASYNC_RD write, as Google. External channels use the internal count,
  as Google (whether that is right is checked in P4).
- **Foreign resets / reconfiguration** (each latch): read back CTRL1..MUXSEL11 (21 bytes, 3 IPCs)
  and compare the fields the driver sets (METER_EN, EXT_METER_EN, INT rate; CTRL2 ext enables and
  rate; CTRL4, CTRL5[3:0]; BUCKEN1/2; MUXSEL of used channels). Any difference: warn
  (ratelimited), configure again, drop the window. A window with fewer samples than its time
  allows (count + 2 < 7/8 of expected, expected >= 20) is counted at the nominal rate and counted
  in `short_windows`.
- **Stuck meter**: saturated count (0xfffff) with a window shorter than 124 min, more samples than
  9/8 x elapsed + 2, identical count and accumulators to the previous latch, or ASYNC_RD that never
  clears (also at probe): reset (MT_TRIM bit 7 low-high, METER_EN), reconfigure, drop the window.
  At most one reset per 10 min; within that, windows are dropped and reads return -ENODATA.
  A saturated count after >= 124 min (long sleep) drops the window without a reset.
- **No reset at probe** (PR #278 and Google reset there). `s2mpg12_meter.reset_at_probe=1`
  restores that.
- **Suspend/resume**: latch in both (the sleep is a window of its own), flush work cancelled for
  the sleep. No 2 h wake alarm (see section 4).
- debugfs `/sys/kernel/debug/s2mpg12-meter/stats` and `.../s2mpg13-meter/stats`: latches,
  last_count, last_elapsed_us, last_rate_mhz, nominal_rate_windows, short_windows, reconfigs,
  resets, dropped_windows.

## 2. NTC conflict: what was chosen and why

The S2MPG13's MT_TRIM 0x34 bit 7 is the master reset of the whole meter block (power meter + NTC
engine). Both drivers need it: the ADC for Google's NTC channel-enable sequence (b/200582715), the
meter for a stuck meter. Choice: **both drivers avoid the reset unless needed, and each tolerates
the other's** (research option (a), strengthened); no shared lock or cross-driver API, so the ADC
kmod still works on the current kernel and the two modules stay independent.

ADC (`s2mpg13-adc`):
1. Probe writes the NTC rate and the OT fault thresholds only where they differ, and runs Google's
   restart sequence only if one of them changed, CTRL3 != 0xff, or a channel reads 0. Cold boot:
   restart as before. Reload / warm reboot with the engine running: no reset
   ("NTC engine already running, not restarted"). `s2mpg13_adc.restart=1` forces the sequence.
2. Removal leaves the engine running (Google disabled the channels with two resets). This also
   keeps the PMIC hardware shutdown (NTC1 OT_FAULT = 0x50 = code 0x50e, 59 C) armed with the
   driver unloaded.
3. A channel reading 0 within 20 s of its last non-zero code returns -EAGAIN (the thermal core
   retries quietly) instead of -ENODATA, for the one NTC round (6.4 s) after a meter reset.

Meter (`s2mpg12-meter`):
1. Resets only for a stuck meter, at most every 10 min (above).
2. Around its S2MPG13 reset it reads CTRL1 (NTC rate bits), CTRL3 and all 24 NTC threshold
   registers, and after the reset writes back whatever changed, with a warning. Stock resets the
   meter with the NTC programmed at every boot (HAL CONFIG_COMPLETE, 3 ms after the NTC setup,
   `reference/stock-cp4a/dmesg.txt`), so nothing is expected to change **[HW: P2c]**.
3. Owns only its CTRL1 bits (update_bits; ACPM does the read-modify-write atomically), never
   touches the NTC rate bits otherwise.
4. Detects the ADC's restart (METER_EN off -> reconfigure; short window -> nominal rate).

Why not the alternatives: a shared mutex/generation counter in the MFD (option b) is exact but
makes the ADC module depend on a new symbol in built-in code; one driver for the whole block
(option c) is a rewrite. The remaining race is benign: if a meter latch sees METER_EN cleared in
the middle of the ADC's 50 ms settle, it sets METER_EN early, which the ADC then sets again; the
ADC only restarts at probe.

**[HW] to verify** (P2): the reset leaves the OT/UT thresholds, CTRL3 and the NTC rate as they
were (no "the reset changed" warning); NTC codes come back within one round; MUXSEL/BUCKEN
survive a reset (if not, the readback restores them; one dropped window per reset); no thermal
zone errors.

## 3. Deployment

### Needs a kernel rebuild (built in: `CONFIG_MFD_SEC_CORE=y`, `CONFIG_MFD_SEC_ACPM=y`)

- `drivers/mfd/sec-acpm.c`, `drivers/mfd/sec-common.c`, the two headers: the meter regmap ranges,
  the S2MPG12 `mt_trim` regmap and the two cells. Without them the meter driver has nothing to bind
  to; the old kernel and the new modules are still safe together (nothing binds).
- `gs201-cheetah.dts`: the disabled `power-meter` nodes (only needed so a boot *without* the odpm
  overlay does not log "Failed to locate of_node" for the new cells; the overlay works on either
  DTB).
- Config: add `CONFIG_SENSORS_S2MPG12_METER=m` to the kernel config if the module should come with
  the kernel package; not needed when it ships through kmods.

Kernel build: `cheetah-7.3.8` + the `odpm` branch (fast-forward; 11 commits).

### Modules through kmods (rebuilt against the installed kernel)

Suggested entries for `nix/kmods/list.nix` (export with `tools/kmods-pack.sh odpm`):

```nix
  { dir = "drivers/hwmon"; obj = "s2mpg12-meter"; }   # ODPM power meters (new; needs the odpm MFD in the kernel)
  { dir = "drivers/iio/adc"; obj = "s2mpg13-adc"; }    # NTC restart only when needed (works on the current kernel too)
```

Both build W=1-clean against the installed kernel (`kernel.dev`, the same way `pkgs/kernel-modules.nix`
does). The ADC kmod can go first, on the current kernel (stage 1); the meter needs the rebuilt
kernel (stage 2).

### Overlay

`nix/overlays/odpm.dtso`: the 24 channels of stock (research 2.3), `status = "okay"` on both
`power-meter` nodes, pmic-2 enabled too (as thermal-ntc-test does) so it also works alone. Paths, no
labels, plain dtc. Add it last: `cheetah.boot.dtbOverlays = [ ... "odpm" ];`.
Checked: `dtc -@` compiles it; `fdtoverlay` applies it to the 7.3.8 DTB after thermal-ntc-test +
thermal-virtual-skin (and also after thermal-skin-policy), and to the odpm branch's DTB (which has
the disabled nodes); `dtbs_check`-style validation of the result against the bindings: see section 6.

## 4. Known limits

- No wake alarm: a single sleep longer than ~124 min saturates the counter and its energy is lost
  (logged, `dropped_windows`). Google wakes the phone every 2 h for this. If long-sleep energy
  matters, add an `ALARM_BOOTTIME` alarm + wakeup source (~30 lines); not done to avoid a wake-up
  every 2 h.
- Google's "disable in sleep" (MUXSEL 0 and BUCKEN off for CPU/GPU/TPU/CAM/INT bucks in suspend)
  is not done; those rails are off in sleep anyway.
- Whether the PMIC keeps sampling in s2idle is unknown: P6 shows it (rate_mhz of the resume
  window ~125000, or a short window).
- Channel 0 of S2MPG12 stays VSYS_PWR_MMWAVE as stock (~0 on this sub-6 phone); the overlay
  comment shows how to use S9M_LLDO3 instead.
- Rails do not add up to battery power (research section 4, accuracy).

## 5. On-phone test plan

Root shell on the phone; `~/cheetah_dev/tools/odpm.py` copied to the phone (python3 stdlib only;
`python3 odpm.py ...` or `uv run odpm.py`). Battery path `max170xx_battery`, charger
`max77759-charger`. Rail order everywhere: S2MPG13 ch0-11, then S2MPG12 ch0-11 (Android's).

Helper used below (regmap debugfs; values are hex):

```sh
reg() { grep "^$2:" $(ls -d /sys/kernel/debug/regmap/*$1*)/registers; }   # reg <name-part> <addr>
ls /sys/kernel/debug/regmap/ | grep -E 'meter|mt_trim'                    # find the names first
```

The S2MPG12 meter regmap also has INT1/INT2 (clear on read): dumping `registers` reads them; harmless,
nothing uses the meter interrupts (sec-irq masks them).

### Stage 1 (current kernel + new s2mpg13-adc kmod) — P0

1. Deploy the ADC kmod only. Reboot.
2. `dmesg | grep -i s2mpg13-adc` — cold boot after power-off: no "already running" line (the
   restart ran) and `NTC1 over-temperature fault at code 0x50e`. After `reboot` (warm): expect
   `NTC engine already running, not restarted`.
3. `cat /sys/bus/iio/devices/iio:device*/name` -> `s2mpg13-adc`;
   `cat /sys/bus/iio/devices/iio:deviceN/in_voltage{0..7}_raw` -> codes 0x600-0xc00 at room
   temperature (not 0); `cat /sys/class/thermal/thermal_zone*/temp` for the NTC zones plausible,
   no `thermal` errors in dmesg for 60 s.
Rollback: drop the kmods entry (the kernel's own s2mpg13-adc returns).

### Stage 2 (kernel from `odpm` + meter kmod + `odpm` overlay)

**P1, read-only look before the meter driver runs.** Add `boot.blacklistedKernelModules =
[ "s2mpg12_meter" ];` for this boot (blocks the autoload only). Boot, then:

```sh
for r in 08 09 0a 0b 0c 0f 10 11 12 13 14 15 16 17 18 19 1a 1b 1c ab ac ad; do
  echo "$r: main $(reg pmic-1-meter $r | cut -d' ' -f2) sub $(reg pmic-2-meter $r | cut -d' ' -f2)"; done
reg pmic-2-meter 46        # NTC_OT_FAULT1
reg mt_trim 29; reg mt_trim 34
```
(adapt the name parts to what `ls /sys/kernel/debug/regmap` shows.) Expected: CTRL1 0x13 (main) /
0x33 (sub; NTC rate 1) if Android's or a previous config is left, possibly 0 after a cold boot;
CTRL2 0x3a; MUXSEL as the table in research 2.3; ACC_COUNT (ab-ad) likely saturated
(ff ff 0f) or growing; **0x46 = 0x50**; CTRL3 (0a, sub) = ff; mt_trim bit 7 set (0x80 | trim
bits). Record all of it.

**P2, load.** Remove the blacklist (or `modprobe s2mpg12_meter`).
- a. `dmesg | grep -i meter`: no errors; at most one "meter stuck ..., resetting it" per PMIC
  (a stuck meter from the previous boot), never repeating.
- b. `grep . /sys/class/hwmon/hwmon*/name` -> `s2mpg12`, `s2mpg13`; 12 `energy*_label` each, the
  names of the overlay. `python3 odpm.py -t 10` prints 24 rails, non-zero CPU/MIF/INT/memory
  rails, VSYS_PWR_DISPLAY with the screen on.
- c. Stats after 30 s of `watch -n1 cat /sys/class/hwmon/hwmon*/energy1_input`:
  `cat /sys/kernel/debug/s2mpg1[23]-meter/stats`: `last_rate_mhz` 109375-140625 (125 Hz +-12.5 %,
  note the actual value: it is the PMIC clock), `last_count` ~ 125 x seconds per window,
  `reconfigs` 0, `resets` <= 1, `nominal_rate_windows` small.
- d. Registers after load: CTRL1 main 0x13, sub 0x33; CTRL2 0x3a; BUCKEN main 0f=bf 10=02, sub
  0f=9b 10=01; 0x46 still 0x50; CTRL3 still ff.
- e. **Meter reset with the NTC running** (the meter's direction):
  `rmmod s2mpg12_meter; modprobe s2mpg12_meter reset_at_probe=1`. Expect `resets: 1` in the sub's
  stats, **no** "the reset changed the NTC ..." warning, `reg pmic-2-meter 46` still 0x50, CTRL3
  ff; NTC codes non-zero again within 20 s (`in_voltage*_raw` may return EAGAIN meanwhile);
  thermal zones without errors. If the warning appears, the reset does clear NTC state and the
  driver restored it: record which registers.
- f. **ADC restart with the meter running** (the ADC's direction): boot with
  `boot.blacklistedKernelModules = [ "s2mpg13_adc" ];` (NTC zones defer until the ADC is there; do
  it at idle, short), then after the meter is up: `modprobe s2mpg13_adc restart=1`, wait 10 s,
  read the sub's stats twice 2 s apart. Expect one ratelimited "meter register 0x8 is ..., not
  ...: configuring it again" or a `short_windows` +1, `reconfigs` <= 1, then normal windows
  (`last_rate_mhz` ~125000) and energy still increasing monotonically; no reset. The NTC zones
  appear and read plausibly.
- Rollback: remove `odpm` from dtbOverlays (cells left out) or `rmmod s2mpg12_meter`; the meter
  keeps running harmlessly in hardware.

**P3, plausibility** (research P3). `python3 odpm.py -t 10 --sort` each:
- idle, screen on: VSYS_PWR_DISPLAY a few hundred mW; MMWAVE ~0.
- `taskset -c 6,7 sh -c 'while :; do :; done' & taskset -c 6,7 sh -c 'while :; do :; done' &`:
  S2M_VDD_CPUCL2 up by ~1-2 W; kill them, it falls back.
- brightness step (`/sys/class/backlight/*/brightness` low -> high): VSYS_PWR_DISPLAY follows.
- Wi-Fi `iperf3 -c <host> -t 20`: VSYS_PWR_WLAN_BT rises by 100s of mW.
- GPU load (e.g. `glmark2-es2-wayland` or vkmark): S2S_VDD_G3D and S8S_VDD_G3D_L2 rise.

**P4, totals against the gauge.** Unplugged or force-discharge:
`echo force-discharge > /sys/class/power_supply/max77759-charger/charge_behaviour`
(restore: `echo auto > ...`). ABAB arms of 120 s: `python3 odpm.py -t 120 -n 4 --csv /root/odpm-p4.csv`
while toggling the load (big cores busy / idle; or brightness max / min) at each arm. The script
prints the battery V x I over the same window (1 Hz samples; negative = discharging). Compare
**differences between arms**: delta(VSYS_* rails) ~ delta(battery) directly; delta(buck rails) ~
delta(battery) x 0.85-0.9. A 4x mismatch on a VSYS channel means the external accumulator runs at
the external rate (31.25 Hz) and the energy needs the ext rate: report it.

**P5, against Android.** Same scenario on both (static screen at a fixed brightness, Wi-Fi
associated and idle, 120 s, force-discharge):
- Android: `adb shell 'cat /sys/bus/iio/devices/iio:device*/energy_value' > before.txt; sleep 120;
  adb shell 'cat /sys/bus/iio/devices/iio:device*/energy_value' > after.txt;
  python3 tools/odpm.py android before.txt after.txt` (same table; or the dumpsys
  `IPowerStats/default` deltas by hand).
- NixOS: `python3 odpm.py -t 120`.
Expected: same-load rails within a few %; the differences point at the idle gap (research
idle-power 5.0): S1M_VDD_MIF, S5M_VDD_INT, S4S_VDD2H_MEM, S5S_VDDQ_MEM, VSYS_PWR_DISPLAY,
VSYS_PWR_WLAN_BT, S2S/S8S.

**P6, suspend.**

For a window that overlaps system sleep, use the same
`uv run --offline --no-project odpm.py -t 120 --sort --csv readings.csv`
on Cheetah. This is a passive sampler. The tool needs to run independently
of an SSH session for automatic suspend. Do not expect the 120 s window
to wake the phone. Start with the panel on, disconnect power, blank the
display and wake normally after several minutes. Time spent awake contributes
to the result. For a tighter estimate start sampling just before the watcher
delay expires and check both firmware counters independently.

* While awake, `V*I` is a mean of instantaneous battery current and voltage
  pairs. This estimate cannot represent an interval in which the sampler
  was frozen.
* If the boot and monotonic clocks diverge across the window, the sampler
  reports elapsed and suspended time. On battery it uses the signed change
  in `charge_counter` and the mean of the two voltages. Discharge is negative
  in the table and CSV. CSV uses the measured duration even when it exceeds
  the requested interval. Both chargers must report offline at both ends.
  Keep them disconnected for the entire test. A nondecreasing reading,
  missing property or unavailable voltage suppresses this estimate.
* ODPM uses energy deltas and its own per-device timestamps in both cases.
  As root, the tool checks the meter health counters. A reset, short window,
  dropped window, reconfiguration, missing channel or decreasing counter
  invalidates the rail result. Without debugfs, continuity is unverified.
  The tool suppresses rail totals for windows with at least two hours asleep in this
  case because the hardware sample count can saturate.

See the [15 minute test](gs201-sys-sleep-results.md#unplugged-standby-measurement)
and `uv run --no-project tools/test-odpm-sleep.py` for the underlying
counter values and regression tests.

- `cat /sys/kernel/debug/s2mpg1[23]-meter/stats; systemctl suspend`, wake after 10 min (power
  key), read stats again: `latches` +2 (suspend + resume),
  `last_elapsed_us` of the resume latch ~ the sleep, `last_rate_mhz` ~125000 if the PMIC samples in
  sleep (then L14S_ALIVE, S9S_VDD_AOC, VSYS_PWR_WLAN_BT energy grew across the sleep), or a
  `short_windows` +1 if it does not (record which: it decides whether sleep energy is measured).
- Sleep > 2.5 h: dmesg `no latch for ... s, sample count saturated: window dropped`,
  `dropped_windows` +1, no reset.

Rollback overall: remove "odpm" from `cheetah.boot.dtbOverlays` and the s2mpg12-meter kmod entry
(the kernel's MFD changes are inert without the overlay); the ADC kmod can stay.

## 6. Build checks done

- Full build of `odpm` (Image, modules, dtbs) in `kernel/out-odpm` from the 7.3.8 config
  (`nix eval --raw .#kernelConfig`, olddefconfig, plus `CONFIG_SENSORS_S2MPG12_METER=m`): OK.
  W=1 for `drivers/hwmon/s2mpg12-meter.o`, `drivers/iio/adc/s2mpg13-adc.o`,
  `drivers/mfd/sec-acpm.o`, `drivers/mfd/sec-common.o`: no warnings.
- Both modules built out of tree with W=1 against the installed kernel
  (`nix eval --raw .#kernel.dev`, as `pkgs/kernel-modules.nix` does): no warnings; the ADC uses
  only the old header's names.
- `checkpatch --strict`: clean on all our commits and both driver files (one long line in the PR's
  MFD commit message was rewrapped).
- `dt_binding_check` (dtschema from PyPI in /tmp) for `hwmon/samsung,s2mpg12-meter.yaml` and both
  PMIC bindings: OK.
- Overlay: `dtc -q -@` OK; `fdtoverlay` onto `$(nix eval --raw .#kernel)/.../gs201-cheetah.dtb`
  after thermal-ntc-test + thermal-virtual-skin: OK, also with thermal-skin-policy (now in the
  working configuration.nix) and onto the odpm branch's DTB (disabled nodes become okay). 24
  channel nodes; `dt-validate` of the result: no meter/PMIC errors (a deliberately broken channel
  is reported, so the schema is applied).
- `tools/odpm.py`: tested on a fake sysfs tree (`ODPM_ROOT=...`) and on fabricated Android
  `energy_value` captures.
- Not done: anything on hardware.

Side effect outside the worktree: a ref `pr278` (PR #278's head) was fetched into the
linux-omamobile repo; delete with `git -C upstream/linux-omamobile branch -D pr278` if unwanted.
