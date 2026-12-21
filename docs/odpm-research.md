# ODPM (on-device power monitor) of S2MPG12/S2MPG13 on cheetah: research

Date 2026-12-12. Research only: no code changes, no commits. Tags: **[V]** verified in a cited
source (code, the stock DT, logs), **[I]** inferred, **[?]** unknown, to be measured on the phone.

Sources used (local copies marked; downloads in /tmp/odpmres, untrusted, read-only):
- Google gs201 ODPM driver `drivers/iio/power/odpm-whi.c`, `include/soc/google/odpm-whi.h`,
  `drivers/regulator/s2mpg1{2,3}-powermeter.c`, `include/linux/mfd/samsung/s2mpg1x-meter.h`,
  `s2mpg1x-register.h`, `s2mpg1{2,3}-register.h`:
  https://android.googlesource.com/kernel/google-modules/soc/gs/+/refs/heads/android-gs-pantah-6.1-android16
  (gs201 builds `odpm-whi.o`; `odpm.c` is zuma only, see `drivers/iio/power/Kbuild`). Local copies of
  `s2mpg1x-meter.h`, `s2mpg1x-register.h`, `s2mpg13-register.h`, `s2mpg13_spmic_thermal.c`:
  `~/cheetah_dev/upstream/google-thermal/`.
- Stock live DT: `~/cheetah_dev/reference/stock-cp4a/live.dtb` (`dtc -I dtb`; the `odpm` nodes under
  `s2mpg12mfd@1f` and `s2mpg13mfd@2f`, regulator nodes with `channel-mux-selection`).
- Stock boot log and modules: `reference/stock-cp4a/{dmesg.txt,modules.txt,bus-devices-drivers.txt,getprop.txt}`.
- PowerStats HAL: `hardware/google/pixel/powerstats/dataproviders/IioEnergyMeter{DataProvider,DataSelector}.cpp`
  (https://android.googlesource.com/platform/hardware/google/pixel/+/refs/heads/main/powerstats/),
  `device/google/gs201/powerstats/Gs201CommonDataProviders.cpp`; stock binaries in
  `~/cheetah_dev/tmp/stock-vendor/v/{bin/hw,lib64,etc/init}`.
- **Prior art (most important):** Omamobile kernel PR #278 "hwmon: Samsung S2MPG12/S2MPG13 power
  meters on the Pixel 7" by Ángel René, open, approved by the owner, waiting on his 7 Pro boot:
  https://github.com/derekross/linux-omamobile/pull/278 (diff saved as /tmp/odpmres/pr278/pr278.diff).
  Drivers `drivers/hwmon/s2mpg12-meter.c` (682 lines), binding `samsung,s2mpg12-meter.yaml`, MFD
  meter + `mt-trim` regmaps, panther DT with all 24 channels; cheetah gets only *disabled*
  `power-meter` nodes. Not in linux-omamobile's `omamobile` branch nor in our tree.
- Mainline: `include/linux/mfd/samsung/s2mpg10.h` has the gs101 meter register map and
  `sec-acpm.c` an S2MPG10/11 meter regmap, but no meter driver; no gs101/gs201 power meter series
  found on the lists (web search, 2026-12) [I].
- Our tree: `~/cheetah_dev/kernel/src-7.3.8` (branch cheetah-7.3.8): af1a3761b8 (S2MPG13 meter +
  MT_TRIM regmaps, ADC cell), f8948f304d (`drivers/iio/adc/s2mpg13-adc.c`), f65243ea4d (pmic-1 =
  S2MPG12 enabled in the board DT); pmic-2 enabled by the `thermal-ntc-test` overlay
  (`nix/overlays/thermal-ntc-test.dtso`, `nix/nixos/configuration.nix:31`).

---

## 1. Meter hardware

### 1.1 Register map (ACPM access type 0x0a "meter"; same layout on both PMICs) [V]

From `s2mpg12-register.h` / `s2mpg13-register.h` (diffed: identical except the S2MPG13-only NTC
part) and the bit definitions in `s2mpg1x-register.h`:

| Reg | Name | Content |
|---|---|---|
| 0x00-0x01 (12), 0x00-0x03 (13) | INT1..INT4 | meter interrupts, clear on read: PMETER_OVERF, PWR_WARN_CH0-11, on 13 also NTC_CYCLE_DONE, NTC warn/fault (`S2MPG1x_IRQ_PMETER_OVERF_INT6/INT5`) |
| 0x04-0x07 | INT1M..INT4M | masks |
| 0x08 | CTRL1 | bit0 METER_EN, bit1 EXT_METER_EN, bits4:2 INT_SAMP_RATE, bits7:5 NTC_SAMP_RATE (13 only) |
| 0x09 | CTRL2 | bit7 ASYNC_RD (latch, self-clearing), bit6 ONESHOT_RD, bits5:3 EXT channel enables (VSEN_C1..3 / C4..6 = bits 1,2,4 after the shift), bits2:0 EXT_SAMP_RATE |
| 0x0a | CTRL3 | **S2MPG13: NTC channel enables** (absent on S2MPG12) |
| 0x0b / 0x0c[3:0] | CTRL4 / CTRL5 | ACC mode per channel, ch0-7 / ch8-11: 0 = power, 1 = current (`s2mpg1x_meter_set_mode`) |
| 0x0d / 0x0e[3:0] | CTRL6 / CTRL7 | LPF (instant) mode per channel, same encoding |
| 0x0f-0x10 | BUCKEN1-2 | per-buck "meter this buck" enables (needed for buck channels only) |
| 0x11-0x1c | MUXSEL0-11 | 7-bit source of channel n (mask 0x7f) |
| 0x1d-0x28 | LPF_C0_0-11 | LPF coefficient per channel |
| 0x31-0x3c | PWR_WARN0-11 | power warn thresholds (BCL interrupts) |
| 0x55-0x5a (12) / 0x3d-0x54 (13) | PWR_HYS1-6 / NTC OT_WARN, OT_FAULT, UT_WARN | |
| 0x63-0xaa | ACC_DATA_CHn_1..6 | 6 bytes per channel, LE, **41 bits** (`s2mpg1x_meter_read_acc_data_reg`) |
| 0xab-0xad | ACC_COUNT_1..3 | **20-bit** sample count (LE, low nibble of byte 3) |
| 0xae-0xd1 | LPF_DATA_CHn_1..3 | 21-bit low-pass "instant" value per channel |
| 0xd2-0xd3 | VBAT_DATA1-2 | |
| 0xd4-0xe3 | LPF_DATA_NTC0-7 (13 only) | what s2mpg13-adc reads |
| 0xe4-0xe5 | EXT_SIGNED_DATA | |

MT_TRIM block (ACPM type 0x0e): **bit 7 of 0x29 (S2MPG12, `S2MPG12_MT_TRIM_COMMON`) / 0x34
(S2MPG13, `S2MPG13_MT_TRIM_COMMON2`) is the meter master reset**, `S2MPG1X_PMETER_MRST_MASK`
in `s2mpg1x-register.h` [V]. Google's reset is `0 -> 1`, wait 2 us, set METER_EN again
(`s2mpg1x_meter_sw_reset`) [V]. **The NTC "restart" in our s2mpg13-adc is this same bit**
(`S2MPG13_MT_TRIM_COMMON2_NTC`, BIT(7)): the stock thermal driver logs "Applying NTC... disabling
odpm [s2mpg13]" before toggling it and re-enables METER_EN afterwards (b/228112807)
(`s2mpg13_spmic_thermal.c:185-227`) [V]. See section 4.

Mux sources (`s2mpg1x_meter_muxsel`) [V]: 0x01-0x0a BUCK1-10; S2MPG13 also 0x0b BUCKD, 0x0c BUCKA,
0x0d BUCKC, 0x10 buck-boost; 0x1c-0x1e VSEN_V/P (voltage-only senses); 0x21-0x3c LDO1-28;
**0x5c-0x5e VSEN_C1-3 (S2MPG12) / VSEN_C4-6 (S2MPG13)** = external shunt channels; 0 = none.

Sampling (`s2mpg1x-meter.h`, GS201) [V]: internal rate index 0-6 = 7.8125, 15.625, 31.25, 62.5,
125, 250, 1000 Hz (no 500 Hz on gs201); external index 0-4 = 7.8125 .. 125 Hz. NTC rate (13):
0.15625 .. 10 Hz.

### 1.2 Latching a consistent snapshot [V]

`s2mpg1x_meter_set_async_blocking`: set CTRL2.ASYNC_RD; the PMIC copies **all** accumulators and the
count into the readable registers and **clears the internal accumulators** ("For s2mpg1x chips,
clear ACC registers" in `odpm_configure_start_measurement`; every refresh *adds* the latched
value, `odpm_refresh_registers`). Poll until ASYNC_RD reads 0. On gs201 the latch can take up to one
internal sample period (b/209886118: "internal data and sample count are not updated at the same
timing on Pro due to the duty cycling"): Google polls every period/16, at most 16 times (8 ms at
125 Hz). Then bulk-read ACC_DATA (72 bytes) and ACC_COUNT. Reading the data registers does not
clear anything (only ASYNC_RD does), per PR #278's MFD commit message [I, consistent with Google's
design]. Google also measures the time of the ASYNC write (boottime) and rejects a refresh whose
I/O took >= 100 ms for frequency estimation.

### 1.3 Conversion and LSB per rail type [V]

`average power = ACC * res / COUNT`; `energy = ACC * res / f_sample`. Resolutions (mW per LSB,
IQ30 in `s2mpg1x-register.h`, power mode, gs201 values):

| Type | mW/LSB | Used by (cheetah channels) |
|---|---|---|
| CMS buck | 0.006105006 | S1M, S4M, S6M, S8M; S4S, S5S, S8S, S9S |
| CMD buck | 0.012210012 | S3M |
| CMT buck | 0.018315018 | S2M, S5M, S10M; S1S, S2S |
| VM buck / BB | 0.012210012 / 0.010989011 | S7S, SD, SA / buck-boost |
| DVS NLDO 150 / NLDO 300 / PLDO 150 | 0.000457875 / 0.000915751 / 0.000915751 | L9S / - / L7S |
| PLDO 300 | 0.001831502 | L14S |
| DVS NLDO 800 / NLDO 800 / PLDO 800 | 0.001221001 / 0.002442002 / 0.004884005 | L15M / L2S / - |
| NLDO 450 / PLDO 600 / NLDO 1200 | 0.001373626 / 0.003663004 / 0.001418251 | |
| External (shunt) | 2.1978021 mV x 0.7935698 mA x 8 x (10 mOhm / Rshunt) = 0.013953 at 10 mOhm, 0.027906 at 5 mOhm | VSYS_* |

Rail-to-type tables: `s2mpg12_muxsel_to_power_resolution()` / `s2mpg13_...()` in
`drivers/regulator/s2mpg1{2,3}-powermeter.c`; the external formula is
`odpm_get_resolution_milli_iq30()` (odpm-whi.c). PR #278 carries both tables in pW/LSB; I checked
all 10 bucks and 28 LDOs of each PMIC against Google's switch statements: identical [V].
Full scale (21-bit sample) [I]: CMS 12.8 W, CMT 38 W, PLDO150 1.9 W, external 10 mOhm 29 W.

### 1.4 Width, overflow [V for widths, I for the interplay]

41-bit accumulator of 21-bit samples = 2^20 samples, the same as the 20-bit count: at 125 Hz the
count saturates after 2^20/125 = 8389 s (139.8 min), at 1 kHz after 17.5 min. Google latches at
least every `max-refresh-time-ms` = 7 200 000 ms (2 h) with an `ALARM_BOOTTIME` alarm and a wakeup
source, so it also wakes the phone from suspend to latch [V]. The PMIC has a PMETER_OVERF
interrupt; nobody uses it (and our S2MPG13 has `no_irq`). PR #278 observed a **stuck meter on
panther after a reboot**: count at 0xfffff, latched values frozen, not cured by METER_EN off/on or
a power cycle that keeps the PMIC powered, only by the MT_TRIM reset [V, PR text].

### 1.5 Differences between the two PMICs [V]

Same meter layout and rates, 12 channels each. S2MPG13 adds CTRL3 + NTC block (0x3d-0x54,
0xd4-0xe3) and INT3/INT4; S2MPG12 has PWR_HYS1-6 at 0x55-0x5a instead. MT_TRIM reset register 0x29
vs 0x34. Different rail/resolution tables; S2MPG13 has BUCKD/A/C and buck-boost. Externals:
VSEN_C1-3 vs C4-6 (both at mux 0x5c-0x5e).

### 1.6 Access path [V]

Through the existing ACPM regmap bus in `drivers/mfd/sec-acpm.c` (type 0x0a meter, 0x0e mt_trim),
REGCACHE_NONE. Bulk transfers are max 8 bytes per IPC (`ACPM_MAX_BULK_DATA`), so 72 bytes of
ACC_DATA = 9 IPCs. `regmap_update_bits` on these volatile registers goes to ACPM's own
read-modify-write (`sec_pmic_acpm_bus_reg_update_bits`; regmap.c:3262 takes `reg_update_bits` when
`regmap_volatile()`), which does **not** consult `wr_table` (PR #278 notes this). Today:
- S2MPG12 meter regmap: INT1..INT2M only (`s2mpg12_meter_registers`), no MT_TRIM regmap.
- S2MPG13 meter regmap (ours, af1a3761b8): CTRL1-CTRL3, NTC thresholds, NTC data; writes CTRL1,
  CTRL3, thresholds; MT_TRIM regmap named `"mt_trim"` with 0x34 only.
- PR #278 adds for both: rd CTRL1..MUXSEL11 + ACC_DATA..ACC_COUNT, wr CTRL1..MUXSEL11, an
  `"mt-trim"` regmap (0x29 / 0x34). **It conflicts textually with af1a3761b8** (second
  `regmap_cfg_mt_trim`, second `s2mpg13_regmap_config_meter`, second `enum s2mpg13_meter_reg`,
  `"mt_trim"` vs `"mt-trim"`): merge by hand into one regmap per block with the union of ranges.

---

## 2. Downstream conversion, rates, refresh, cheetah channel selection

### 2.1 Energy and power (odpm-whi.c) [V]

- `odpm_refresh_registers()`: latch (1.2), then per channel
  `uWs += odpm_calculate_uW_sec(acc, f)` = `acc * res_mW * (1000/f_Hz ms)` in IQ arithmetic with
  u128. **f is not the nominal 125 Hz** but `odpm_estimate_sampling_frequency()` =
  `count / elapsed_ms` when count >= 20 (`ODPM_MIN_INTERVAL_ACC_COUNT`), the latch took < 100 ms and
  the estimate is within +-12.5 % of nominal ("per the datasheets"); otherwise nominal. So energy
  = average power x wall time, which absorbs the PMIC RC clock error. External channels use the
  internal rate too (one count for all channels).
- Refresh: on every `energy_value` read if >= 20 samples (160 ms at 125 Hz) since the last; on rail
  swap, sampling-rate change, suspend and resume; and the 2 h alarm.
- Units: cumulative **uWs** per channel since `CONFIG_COMPLETE` (= uJ).
- LPF ("instant") values: `lpf_power` / `lpf_current`: set LPF mode, wait one acquisition time, read
  21-bit LPF_DATA x res. BCL (`google_bcl_data_logging.c`) reads these on gs201; it writes no meter
  registers on gs201 (only zuma writes PWR_WARN, `google_bcl_core.c:949ff`) [V].
- Suspend (`odpm_suspend_resume_operations`): latch; for rails with `odpm_disable_in_sleep`
  (BUCK2M-7M, BUCK10M, BUCK1S, BUCK2S, BUCK8S: CPU, INT, TPU, CAM, GPU) MUXSEL = 0 and their BUCKEN
  bit cleared ("in case it saves on power"); resume restores them and latches, **dropping the sleep
  window for those rails only** (they are off in sleep anyway). The other rails keep counting
  through suspend [V; that the PMIC keeps sampling in suspend is I].
- Start: probe configures (`odpm_configure_chip`: int rate, ext rate, MUXSELs, BUCKEN, EXT off ->
  CTRL2 ext enables = all 3 (b/181251561) -> METER_EN, EXT_METER_EN), blank ASYNC. The HAL then
  writes `CONFIG_COMPLETE` to `enabled_rails`: on gs201 a **meter reset** (MT_TRIM), blank ASYNC,
  timers zeroed. Stock log: `odpm: S2MPG13: Starting at timestamp (ms): 4778`, `Boot config
  complete!`, the same for S2MPG12 at 4781 ms, 3 ms after `s2mpg13-spmic-thermal` finished its NTC
  setup (`reference/stock-cp4a/dmesg.txt`) [V]. So on stock the NTC setup (which resets the meter)
  runs before the ODPM's own reset, and the NTC keeps working after the ODPM reset.

### 2.2 Sysfs ABI the HAL reads [V]

`/sys/bus/iio/devices/iio:deviceN/` (IIO device, name `s2mpg12-odpm` / `s2mpg13-odpm`):
`energy_value` ("t=<ms>\nCH<n>(T=<duration ms>)[<schematic name>], <uWs>" x 12),
`enabled_rails` (read "CH2[VSYS_PWR_RFFE]:Cellular"; write "CHn=<rail node name>" or
`CONFIG_COMPLETE`), `available_rails`, `sampling_rate`, `ext_sampling_rate`, `measurement_start`,
`measurement_stop`, `lpf_power`, `lpf_current`; plus IIO channels with `scale` only. HAL:
`IioEnergyMeterDataProvider` matches the names, parses `enabled_rails` once and `energy_value` on
every read; `IioEnergyMeterDataSelector` applies `/data/vendor/powerstats/odpm_config` and sends
`CONFIG_COMPLETE`. gs201 consumers: CPUCL0/1/2 = S4M/S3M/S2M, GPU = S8S+S2S, MODEM =
VSYS_PWR_MODEM+RFFE+MMWAVE, GPS = L9S (`Gs201CommonDataProviders.cpp:276-413`). None of this ABI is
needed on NixOS; it is custom IIO ABI that mainline would not take.

### 2.3 Cheetah configuration (stock live DT) [V]

Both PMICs: `sample-rate-uhz` 125 000 000 (125 Hz), `sample-rate-external-uhz` 31 250 000
(31.25 Hz, ext index 2), `max-refresh-time-ms` 7 200 000.

| ch | S2MPG12 (main) | mux | | S2MPG13 (sub) | mux |
|---|---|---|---|---|---|
| 0 | VSYS_PWR_MMWAVE (VSEN_C1, 10 mOhm) | 0x5c | | VSYS_PWR_DISPLAY (VSEN_C4, 10 mOhm) | 0x5c |
| 1 | VSYS_PWR_MODEM (VSEN_C2, 5 mOhm) | 0x5d | | VSYS_PWR_WLAN_BT (VSEN_C5, 10 mOhm) | 0x5d |
| 2 | VSYS_PWR_RFFE (VSEN_C3, 5 mOhm) | 0x5e | | L9S_GNSS_CORE | 0x29 |
| 3 | S1M_VDD_MIF | 0x01 | | S1S_VDD_CAM | 0x01 |
| 4 | S2M_VDD_CPUCL2 | 0x02 | | S2S_VDD_G3D | 0x02 |
| 5 | S3M_VDD_CPUCL1 | 0x03 | | S4S_VDD2H_MEM | 0x04 |
| 6 | S4M_VDD_CPUCL0 | 0x04 | | S5S_VDDQ_MEM | 0x05 |
| 7 | S5M_VDD_INT | 0x05 | | S8S_VDD_G3D_L2 | 0x08 |
| 8 | S8M_LLDO2 | 0x08 | | S9S_VDD_AOC | 0x09 |
| 9 | L15M_VDD_SLC_M | 0x2f | | L7S_SENSORS | 0x27 |
| 10 | S10M_VDD_TPU | 0x0a | | L14S_ALIVE | 0x2e |
| 11 | S6M_LLDO1 | 0x06 | | L2S_PLL_MIPI_UFS | 0x22 |

BUCKEN bits from `channel-en-byte-offset`/`channel-en-index` = bit (n-1) for BUCKn (BUCKC shares
BUCKA's bit in Google's DT). VSEN_C6 is "VSEN_C6_NC" (5 mOhm, unused). This is **the same channel
map, shunts and order as panther** in PR #278's `gs201-panther.dts` and as the 24 channels of the
user's `dumpsys` (s2mpg13 first: it is `iio:device0`) [V]. Stock rc
`etc/init/android.hardware.power.stats-service.pixel.rc` writes `CH0=BUCK9M` to `iio:device0` on
sub-6 SKUs including this phone's **GP4BC** (`getprop.txt`), but device0 is the S2MPG13, which has
no BUCK9M, so the write fails and VSYS_PWR_MMWAVE stays [I]. On a sub-6 phone that channel reads
~0 (PR #278 on panther: "VSYS_PWR_MMWAVE 0"); S9M_LLDO3 (mux 0x09) is the better use of channel 0
on NixOS.

---

## 3. Design for our kernel

### 3.1 Recommendation: take PR #278 (hwmon), rebased, with fixes

hwmon fits better than IIO: slow rail monitors with `powerN_average` (uW) and `energyN_input`
(uJ = uWs, hwmon `energy64`), `label`, `update_interval`; precedent ina2xx/ina3221 and the hwmon
`energy` ABI; mainline IIO has no accepted "accumulated energy per rail" ABI beyond custom
attributes, and Google's text attributes would not pass review. The PR already has the binding
(`samsung,s2mpg12-meter.yaml`, child `power-meter` of the PMIC node, `channel@N` with `reg`,
`samsung,source`, `label`, `shunt-resistor-micro-ohms`), the MFD cells (`MFD_CELL_OF` matched on the
`power-meter` node; a disabled node keeps the cell out), the resolution tables, software
accumulation (any number of readers), the stuck-meter reset, and an OF match table for autoload.
Cheetah's DT is panther's 24 channel nodes verbatim (2.3), in a `odpm-test` overlay first
(pmic-1 is already on in the board DT; pmic-2 comes with the thermal overlays).

Changes I would make before using it here:
1. **Merge with af1a3761b8**: one S2MPG13 meter regmap: rd CTRL1..MUXSEL11 (0x08-0x1c), NTC
   thresholds (0x3d-0x54), ACC_DATA..ACC_COUNT (0x63-0xad), optionally LPF_DATA (0xae-0xd1), NTC
   data (0xd4-0xe3); wr CTRL1..MUXSEL11 and the NTC thresholds. PWR_WARN (0x31-0x3c), INTx, LPF
   coefficients stay out. One MT_TRIM regmap name for both drivers. S2MPG12: the PR's tables plus
   an MT_TRIM regmap with 0x29 only.
2. **Ext sample rate**: the PR never writes CTRL2[2:0]; set 31.25 Hz (index 2) as stock does, so
   the VSYS_* numbers are taken the same way as Android's.
3. **Energy from wall time**, as Google: `energy = acc*res*elapsed/count` when count >= 20 and the
   estimate is within +-12.5 % (else nominal). The PR's `acc*res/125` carries the PMIC clock error
   (up to 12.5 %) into energy, while its `power_average` (acc*res/count) does not.
4. **Detect foreign resets** (section 4): on each latch read back CTRL1 (METER_EN, EXT_METER_EN,
   INT rate) and MUXSEL0-11 (one 21-byte bulk read = 3 IPCs); if changed, reconfigure and drop the
   window. Also treat `count < elapsed*rate*7/8 - 2` as "meter was reset/stopped in this window"
   (the PR only checks the upper bound).
5. **Suspend**: latch in `suspend`/`resume` (dev_pm_ops). A suspend longer than 139.8 min saturates
   the count; the PR's flush is a plain delayed work (does not run in suspend), so its stuck check
   then resets the meter and drops the whole sleep. Either an `ALARM_BOOTTIME` alarm every ~2 h
   with a wakeup source (Google's choice, one wake per 2 h), or accept and log the loss. Google's
   per-buck "disable in sleep" can be skipped (savings unproven).
6. Optional: `power*_input` from the LPF registers (instant power, needs CTRL6/7 power mode, 21-bit
   LPF_DATA x res); channel 0 of S2MPG12 = S9M_LLDO3 instead of MMWAVE on this sub-6 phone.

### 3.2 Coexistence with s2mpg13-adc (same block)

Shared state [V]: CTRL1 (METER_EN bit0 / EXT bit1 / INT rate 4:2 are the power meter's, NTC rate
7:5 the ADC's), MT_TRIM 0x34 bit 7 (one reset for both engines), CTRL3 (ADC only; writing it
"stops the power meter", b/228112807). RMWs of CTRL1 are atomic in ACPM (single update IPC), so the
two drivers can own different bits without a lock. The problem is the reset:
- The ADC resets twice in `s2mpg13_adc_set_channels()` (probe and remove) and only sets METER_EN
  again. Whether MUXSEL/BUCKEN/EXT config survive the reset is **[?]**; Google's ODPM resets at
  `CONFIG_COMPLETE` and then does not reconfigure, which suggests the config registers survive and
  only the engine and METER_EN are cleared [I]. Point 4 above covers both cases.
- The meter driver's reset (probe, stuck recovery) restarts the NTC engine. Stock does exactly this
  3 ms after the NTC setup and the thermistors keep working [V, dmesg], but whether NTC LPF data go
  to 0 for one NTC round (6.4 s at 0.15625 Hz) and whether the OT_FAULT1 threshold (our 59 C
  hardware shutdown at 0x50) survives are **[?]**. If data go to 0: s2mpg13-adc currently returns
  -ENODATA for a 0 code more than 20 s after its start; it should return -EAGAIN (or the last code)
  for one round after a reset.
- Options, simplest first: (a) the two drivers as they are plus point 4, plus "meter probes after
  the ADC" (the ADC's resets happen once at boot; the meter's own reset only at probe and when
  stuck); (b) an MFD helper `sec_pmic_meter_reset()` with a mutex and a generation counter in the
  parent's drvdata, used by both (exact, but cross-driver API); (c) one driver for the whole meter
  block registering both the IIO ADC and the hwmon device. (a) is enough for us; (b) if (a) shows
  lost windows.

### 3.3 Userspace reader (sketch for later, not created)

hwmon gives `/sys/class/hwmon/hwmonN/{name=s2mpg12|s2mpg13, energyK_input, energyK_label,
powerK_average, update_interval}`. A 30-line shell/awk or a small Rust tool: read every
`energy*_input` with its label, sleep T, read again; print per rail `dE/dT` in mW, sorted, totals
per PMIC, and the battery power from `/sys/class/power_supply/max170xx_battery/{voltage_now,
current_now}` averaged over the same interval (1 Hz samples), i.e. the same thing Android's dumpsys
deltas give. Energy readers trigger a latch at most every `update_interval` (default 1000 ms), so
one read pass per interval is cheap. Format to mirror Android for comparison:
`RAIL  mW  mWs` per line, VSYS_* first.

---

## 4. Risks

- **What gets written** [V]: meter CTRL1/CTRL2/CTRL4/CTRL5/BUCKEN/MUXSEL and MT_TRIM bit 7 only.
  Nothing in the PM block (regulators), no PWR_WARN thresholds (BCL interrupts), no trim besides
  the reset bit; the access tables enforce it for plain writes, and the drivers' constant register
  numbers for update_bits (which bypasses `wr_table`, 1.6). BUCKEN only gates metering of a buck,
  not the buck (Google toggles it at every suspend) [I from usage].
- **Stuck/saturated meter at boot** [V PR]: Android or a previous kernel leaves the meter running;
  after 139.8 min without a latch the count saturates. The reset at probe handles it.
- **NTC side effects** (3.2): transient NTC data loss and threshold survival after a reset are [?];
  test before enabling the meter on a phone that relies on the NTC zones (T2b: quiet-thermal
  critical 57 C, hardware shutdown 59 C).
- **ACPM bandwidth** [I]: one snapshot per PMIC = 1 update + 1-2 polls + 9 bulk reads (72 bytes) +
  1 count read (the PR reads 6 bytes per channel: 12 + 3 IPCs); Google states 1-2 ms per refresh
  (odpm-whi.c comment) [V]. At 1 Hz on both PMICs, ~30 IPCs/s: negligible next to DVFS traffic. The
  latch sleeps up to 8 ms (poll); keep it out of atomic context. A 30 min / 2 h flush is the only
  periodic cost when nobody reads.
- **Suspend**: no wake-ups unless an alarm is added; losing a > 2.3 h sleep's energy is the cost of
  not adding one (3.1, point 5). Meter's own consumption is not documented [?].
- **Accuracy** [I]: buck channels measure the buck's output (rail) power, VSYS_* the input power
  through the shunt; rail sums therefore miss conversion losses and unmetered rails (BUCK7M, BUCK9M,
  S3S/S6S/S7S/S10S, buck-boost, most LDOs, PMIC quiescent, battery path). Do not expect the 24
  channels to add up to battery power. External channels: Google computes their energy with the
  internal count; whether the ext accumulator really sums per internal tick is [?] (check below).

---

## 5. Plan with verification on the phone

P0 (offline). Rebase PR #278 (5 commits) onto cheetah-7.3.8; reconcile with af1a3761b8 (3.1/1);
apply points 2-5; cheetah `power-meter` nodes in `nix/overlays/odpm-test.dtso` (panther's 24
nodes); `CONFIG_SENSORS_S2MPG12_METER=m`. `dt_binding_check`/`dtbs_check`; build as kmod first.

P1 (read-only look, before loading the meter module). With pmic-1/2 bound, dump the meter regmaps
(`/sys/kernel/debug/regmap/*meter*/registers` once the ranges are readable): CTRL1/2, MUXSEL0-11,
ACC_COUNT. Expect Android's config (125 Hz, the map above) and probably a saturated count
(0xfffff). Record NTC raw codes and `NTC_OT_FAULT1` (expect 0x50).

P2 (load). `modprobe s2mpg12-meter`: two hwmon devices, 12 labels each. Check: count per latch
~125/s (debug print or the driver's own check), no "meter stuck" repeats, `power*_average` change
between reads. NTC: codes and OT_FAULT1 unchanged after the reset; thermal zones without errors
for 30 s (watch for -ENODATA). Then `rmmod`/`modprobe s2mpg13-adc` (its resets) and check the
meter recovers (point 4) with only one dropped window.

P3 (plausibility, as PR #278 did on panther). Two big cores busy (`taskset -c 6,7`):
S2M_VDD_CPUCL2 ~2 W; brightness step: VSYS_PWR_DISPLAY follows; Wi-Fi iperf: VSYS_PWR_WLAN_BT rises;
GPU load (Panthor): S2S/S8S rise; idle: MMWAVE ~0.

P4 (totals vs the gauge). Force discharge
(`echo force-discharge > /sys/class/power_supply/max77759-charger/charge_behaviour`; restore
`auto`), 120 s arms, 1 Hz `max170xx_battery/{voltage_now,current_now}`, ODPM deltas over the same
window. Compare **differences between arms** (load on/off: Δbattery ≈ Δrail / buck efficiency,
~0.85-0.9 [I]; VSYS_* deltas ≈ Δbattery directly). This also checks the external-channel scaling:
a display brightness step must show the same ΔVSYS_PWR_DISPLAY as Δbattery (± gauge noise); a 4x
mismatch would mean the ext accumulator runs at 31.25 Hz and the formula needs the ext rate.

P5 (against Android). Same scenario on both OSes (static screen at a fixed brightness, Wi-Fi
associated and idle, 120 s, force-discharge). Android: `dumpsys
android.hardware.power.stats.IPowerStats/default` before and after (energy in uWs; Δ/Δt = mW per
rail). NixOS: the reader over the same 120 s. Expect per-rail agreement within a few % for the same
load (same hardware, same formula), and use the differences to split the 2.29 W vs 1.20 W idle gap
(`docs/idle-power-research.md` 5.0): MIF/INT/DDR (S1M, S5M, S4S, S5S), display, Wi-Fi, GPU.

P6 (suspend). s2idle for 10 min and for > 2.5 h: energy keeps rising across the sleep on rails
that are on in sleep (L14S_ALIVE, S9S_VDD_AOC, VSYS_PWR_WLAN_BT); with no alarm the long sleep shows
the dropped window and the log line.
