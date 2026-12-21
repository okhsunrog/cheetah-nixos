# PCA9468 (NXP 2:1 switched-cap direct charger): notes from Google's driver

These notes are for writing a small mainline driver for Pixel 7 Pro (cheetah, gs201). No public
datasheet exists, so everything here comes from Google's GPL-2.0 code (branch
`android-gs-pantah-6.1-android16`, see `SOURCE.txt`). Where the code is ambiguous or buggy, the
notes say so.

## Citation legend

| tag | file |
|---|---|
| C | `upstream/google-bms/pca9468_charger.c` |
| R | `upstream/google-bms/pca9468_regs.h` |
| H | `upstream/google-bms/pca9468_charger.h` |
| P | `upstream/google-bms/pca9468_gbms_pps.c` |
| D / DH | `upstream/google-bms/google_dc_pps.c` / `.h` |
| M | `upstream/google-bms/google_cpm.c` |
| U / UH | `upstream/google-bms/max77759_usecase.c` / `.h` |
| B | `upstream/google-bms/google_bms.h` |
| T | `kernel/src-7.3.8/drivers/usb/typec/tcpm/tcpm.c` |
| K | `kernel/src-7.3.8/drivers/power/supply/max77759_charger.c` |
| DTS | `/tmp/stock.dts` |

Key facts to remember:
- **`chg_mode` is 1 for wired 2:1.** The enum is `CHG_NO_DC_MODE=0, CHG_2TO1_DC_MODE=1,
  CHG_4TO1_DC_MODE=2` (H:310-314), and TCPM selects `CHG_2TO1_DC_MODE` (P:510-511). So every
  `* chg_mode` in the code is a ×1 for wired. The factor 2 of the 2:1 ratio is written out
  explicitly (`2 * vbat`, `cc_max / 2`).
- **The chip has no charge-current loop** (C:2270-2272, R:110-115). Battery current is set only by
  the adapter's PPS current limit. IIN_CFG is a backstop set about 100 mA above target. The control
  loop raises TA voltage until the adapter goes into current limit.
- In this driver "IIN" means the PCA9468 **input** current (= TA current, about I_bat/2), and
  "iin_cc" is the target input current.

---

## 1. Register map

I2C address 0x57 (DTS:8391-8393). Registers are 8-bit and the regmap is fully volatile (no cache),
max register 0x4F. Readable ranges are 0x00-0x10, 0x21-0x2A, 0x30, 0x31, 0x3D, 0x3F, 0x40-0x4F
(C:4648-4673).

### 1.1 Status / interrupt registers (read-only, runtime)

| reg | name | bits (R: lines) | meaning / use |
|---|---|---|---|
| 0x00 | DEVICE_INFO | [7:4] DEV_REV, [3:0] DEV_ID (R:19-22) | probe compares the **whole byte** with 0x18 and retries the read once (C:3947-3963) |
| 0x01 | INT1 | 7 V_OK, 6 NTC_TEMP, 5 CHG_PHASE, 3 CTRL_LIMIT, 2 TEMP_REG, 1 ADC_DONE, 0 TIMER (R:24-31) | interrupt flags. Clear-on-read is not documented |
| 0x02 | INT1_MSK | same layout, bit 4 RESERVED_M; 1 = masked (R:33-41) | set to 0xFF at probe (C:4216-4224) |
| 0x03 | INT1_STS | same layout, live status (R:43-50) | V_OK_STS is used as "VIN valid" (C:692) |
| 0x04 | STS_A | 7 IIN_LOOP, 6 CHG_LOOP ("not in pca9468"), 5 VFLT_LOOP, 4 CFLY_SHORT, 3 VOUT_UV, 2 VBAT_OV, 1 VIN_OV, 0 VIN_UV (R:52-60) | loop status read by every state handler (C:1001-1024) |
| 0x05 | STS_B | 7 BATT_MISS, 6 OCP_FAST, 5 OCP_AVG, 4 ACTIVE_STATE, 3 SHUTDOWN_STATE, 2 STANDBY_STATE, 1 CHARGE_TIMER, 0 WATCHDOG_TIMER (R:62-70) | ACTIVE/STANDBY/SHUTDOWN decide error vs retry (C:860-936). Log strings: OCP_FAST = "IIN > 50A instantaneously" (the 50 A looks wrong), OCP_AVG = "IIN > IIN_CFG*150percent" (C:4152-4158) |
| 0x06 | STS_C | [7:2] IIN_STS (R:72-73) | never decoded. Meaning unknown |
| 0x07 | STS_D | [7:1] ICHG_STS (R:75-76) | never decoded. Meaning unknown |
| 0x08-0x10 | STS_ADC_1..9 | packed 10-bit ADC results, see 1.3 | |

### 1.2 Control registers

| reg | name | fields (R: lines) | units / values | written when |
|---|---|---|---|---|
| 0x21 | IIN_CTRL | 7 LIMIT_INCREMENT_EN, 6 IIN_SS, [5:0] IIN_CFG (R:117-120) | IIN_CFG LSB 100 mA (R:190-192). Read back as `code*100 mA`, floored at 500 mA (C:4253-4256). Max code used is 0x32 = 5.0 A (C:359-360) | init: LIMIT_INCREMENT_EN=0 (C:3996-4001) and IIN_CFG (C:4035). Runtime: preset_config (C:3349), apply_new_iin (C:2192), adjust_ta_current (C:1936) |
| 0x22 | START_CTRL | 7 SNSRES (0=5 mΩ, 1=10 mΩ), 6 EN_CFG (0=EN active-high, 1=active-low), 5 STANDBY_EN (1=forced standby), 4 REV_IIN_DET, [3:0] FSW_CFG (R:122-127, 198-199, 232-235) | FSW table (R:212-229): 0=833, 1=893, 2=935, 3=980, 4=1020, 5=1080, 6=1120, 7=1160, 8=440, 9=490, 10=540, 11=590, 12=630, 13=680, 14=730, 15=780 kHz. **SNSRES is never written** (`PCA9468_SENSE_R_DFT=1` "10mOhm" is defined but unused, C:58) | init: FSW, REV_IIN_DET=1, EN_CFG=0, STANDBY=1 (C:3978-3994). Runtime: STANDBY_EN toggled to start/stop switching (C:547-549, 594-596). FSW rewritten at DC start (C:3471-3475) |
| 0x23 | ADC_CTRL | [7:6] FORCE_ADC_MODE, 5 ADC_SHUTDOWN_CFG, [4:3] HIBERNATE_DELAY, [2:0] SC_CLK_DITHER_RATE (R:129-133) | dither rate 0 = "25kHz" (C:124) | init: dither rate only (C:4045-4049) |
| 0x24 | ADC_CFG | bit n = CHn_EN, n=1..7 (R:135-142) | channels: 1 VOUT, 2 VIN, 3 VBAT, 4 ICHG, 5 IIN, 6 DIETEMP, 7 NTC (R:238-247) | init: 0x6E = CH6, CH5, CH3, CH2, CH1. **NTC (CH7) and ICHG (CH4) stay disabled** ("NTC is invalid if Bias is not enabled", C:4003-4012) |
| 0x25 | TEMP_CTRL | [7:6] TEMP_REG, [5:4] TEMP_DELTA, 3 TEMP_REG_EN, 2 NTC_PROTECTION_EN, 1 TEMP_MAX_EN, 0 SC_CLK_DITHER_EN (R:144-150) | threshold encodings unknown | init: DITHER_EN (C:4055-4058). Runtime: NTC_PROTECTION_EN forced to 0 on both enable and disable (C:541-542, 572-574) |
| 0x26 | PWR_COLLAPSE | [7:6] UV_DELTA, 4 IIN_FORCE_COUNT, 3 BAT_MISS_DET_EN (R:152-155) | unknown | never |
| 0x27 | V_FLOAT | [7:0] (R:157-158) | `code = (uV/1000 - 3725)/5`, i.e. 3.725 V + 5 mV·code, range 3.725-5.000 V (R:196). Readback is `(code*5+3725)*1000` uV (C:4281) | init (C:4040), preset_config (C:3353), apply_new_vfloat (C:2327) |
| 0x28 | SAFETY_CTRL | 7 WATCHDOG_EN, [6:5] WATCHDOG_CFG, 4 CHG_TIMER_EN, [3:2] CHG_TIMER_CFG, [1:0] OV_DELTA (R:160-165) | OV_DELTA is "VIN over voltage setting from 2*VOUT": 0=10 %, 1=30 %, 2=20 %, 3=40 % (R:203-209) | OV_DELTA=40 % at init (C:3971-3976) and again at DC start (C:3463-3468). **Watchdog and charge timer are never touched** |
| 0x29 | NTC_TH_1 | [7:0] NTC_THRESHOLD[7:0] (R:167-168) | 10-bit, LSB 2.346 mV (R:201) | DC start: `ntc_th/2346` (C:3477-3485). Cheetah value is 0 |
| 0x2A | NTC_TH_2 | [7:4] SC_CLK_DITHER_LIMIT, [1:0] NTC_THRESHOLD[9:8] (R:170-172) | dither limit 0xF = "10%" (C:125) | init: limit (C:4050-4054). DC start: NTC[9:8] |
| 0x30 | ADC_ACCESS | key register (R:174) | write 0x5B to unlock, 0x00 to lock (C:4015-4026, 512-514, 567-569) | init and on every enable |
| 0x31 | ADC_ADJUST | [7:4] ADC_GAIN, two's complement −8..+7 (R:176-177, C:34-35) | IIN ADC gain trim in % | read once at init (C:4029-4032) |
| 0x3D | ADC_IMPROVE | 3 ADC_IIN_IMP (R:179-180) | | cleared before enable, set after the 200 ms start-up wait (C:516-518, 560-563) |
| 0x3F | ADC_MODE | 4 ADC_MODE (R:182-183) | | init writes the whole byte = 0x10 while unlocked (C:4019-4022) |
| 0x40-0x4F | test regs | undocumented | | each enable writes 0x41=0x00, 0x43=0x01, 0x4B=0x00 "for fixing input current error" while 0x30 is unlocked (C:521-537). Dumped on errors (C:633-646, 824) |

### 1.3 ADC channels (C:196-332, LSBs R:250-265)

The driver never triggers conversions. It just reads results, so the ADC must be free-running in
the configured mode (open question).

| ch | raw 10-bit assembly | conversion |
|---|---|---|
| VOUT (1) | `ADC_5[7:0]<<2 \| ADC_4[7:6]>>6` (C:214-215) | ×5 mV, 0-5.115 V |
| VIN (2) | `ADC_4[5:0]<<4 \| ADC_3[7:4]>>4` (C:229-230) | ×16 mV, 0-16.368 V |
| VBAT (3) | `ADC_7[1:0]<<8 \| ADC_6[7:0]` (C:244-245) | ×5 mV, 0-5.115 V |
| IIN (5) | `ADC_2[1:0]<<8 \| ADC_1[7:0]` (C:259-260) | `raw*4.89 mA + (raw*4.89 mA − 900 mA)*gain/100`, clamped ≥0 (C:266-275). gain from 0x31[7:4] |
| DIETEMP (6) | `ADC_8[3:0]<<6 \| ADC_7[7:2]>>2` (C:288-289) | `(935−raw)*0.435` °C, clamped to −25..160 (C:292-296) |
| NTC (7) | `ADC_9[5:0]<<4 \| ADC_8[7:4]>>4` (C:309-310) | piecewise: raw<185 → `960 − raw*10/4`, else `730 − raw*10/8`. Comment says the unit is 0.1 °C (C:312-317). CH7 is never enabled (see 0x24) |
| ICHG (4) / IOUT | ADC_2[7:2] = IOUT[5:0], ADC_3[3:0] = IOUT[9:6] (R:82-87). LSB 9.78 mA (R:253) | **no read path in the driver** |

Derived output current, used for CURRENT_NOW (C:938-952, 4461-4466):
`I_out ≈ 2 * (IIN_ADC − iin_fsw_cfg[fsw_cfg])`. The offset is a per-frequency table in uA
(C:188-190). For FSW 3 (980 kHz) it is 11 520 uA. Comparisons in the control loop use the raw
compensated IIN ADC, not this value.

---

## 2. Probe and hw_init

### 2.1 DT properties read (C:4691-4816; cheetah node DTS:8391-8406)

| property | default if missing | cheetah value |
|---|---|---|
| `pca9468,irq-gpio` | none (optional) | `<&gpa9 0 1>` = GPA9-0, GPIO_ACTIVE_LOW. pinctrl `dc-charger-irq`: function 0xF (EINT), pull-up (DTS:3002-3007) |
| `pca9468,input-current-limit` → iin_cfg_max = iin_cfg | 2 500 000 uA (C:49) | 0x2625A0 = **2 500 000 uA (2.5 A)** |
| `pca9468,ta-max-vol` | 9 800 000 uV (C:74) | absent → 9.8 V |
| `pca9468,ta-max-vol-cp` | = ta-max-vol | absent → 9.8 V |
| `pca9468,float-voltage` → v_float_dt | 4 350 000 uV (C:51) | absent → 4.35 V |
| `pca9468,input-itopoff` | 500 000 uA (C:65) | 0x7A120 = **500 000 uA** |
| `pca9468,switching-frequency` | 3 (C:60) | **3 = 980 kHz** |
| `pca9468,ntc-threshold` | 0 | **0** |
| `pca9468,iin-max-offset` | 0 (C:100) | absent → 0 |
| `pca9468,iin-cc_comp-offset` | 25 000 uA (C:94) | absent → 25 mA |
| `pca9468,sc-clk-dither-rate` / `-limit` | 0 / 0xF (C:124-125) | absent |
| `pca9468,spread-spectrum` (bool) | false | absent → dither off |
| `pca9468,ta-max-cur-mult` | 1 | 2 (wireless only, P:489) |
| `google,usb-port-tz-name` | none | `"usbc-therm-adc"`: registers a thermal zone that reads ADCCH_NTC (C:4826-4835, 5256-5269) |
| `pca9468,psy_name` (C:5194-5198) | "dc-mains" | `"pca94xx-mains"` |
| `pca9468,google_cpm` → node holding `google,tcpm-power-supply` (P:30-74) | | `<&google_cpm>` (phandle 0x399). The CPM node has `google,tcpm-power-supply = <&max77759tcpc>` (phandle 0x373, DTS:8223) |

Bus: hsi2c_13 at 400 kHz, shared with max77759tcpc@25 and max77759chrg@69 (DTS:8185-8223,
8355-8406).

### 2.2 Probe order (C:5120-5284)

1. Parse DT. Create an ordered workqueue `pca9468_dc_wq` (C:5174) and a wakeup source.
2. `devm_regmap_init_i2c` (C:5200). `pca9468_probe_pps` only checks that a TCPM phandle or WLC
   name exists (P:42-74).
3. `hw_ping`: DEVICE_INFO must read 0x18 (C:5220).
4. `hw_init` (below).
5. Register power_supply "pca94xx-mains", type UNKNOWN ("will not look online to Android"),
   supplied_to "pca9468-battery" (C:4675-4688, 5229-5238).
6. IRQ: request the GPIO, `request_threaded_irq(..., IRQF_TRIGGER_LOW|IRQF_ONESHOT)`, write
   INT1_MSK=0xFF, **then `disable_irq()` immediately** (C:4197-4238, 5241-5250). Interrupts are
   never used in practice (see section 5).
7. Debugfs/sysfs (`registers_dump`, `sts_ab`, `chg_stats`), thermal zone, `init_done=true`.

### 2.3 hw_init write sequence (C:3966-4062), with the values cheetah ends up with

| # | access | value |
|---|---|---|
| 1 | 0x28 update [1:0] | OV_DELTA = 3 (40 %) |
| 2 | 0x22 update [3:0] | FSW_CFG = 3 (980 kHz) |
| 3 | 0x22 update bits 6,5,4 | REV_IIN_DET=1, EN_CFG=0 (active-high), STANDBY_EN=1 (forced standby) |
| 4 | 0x21 update bit 7 | LIMIT_INCREMENT_EN = 0 |
| 5 | 0x24 write | 0x6E (VOUT, VIN, VBAT, IIN, DIETEMP ADC channels) |
| 6 | 0x30=0x5B, 0x3F=0x10, 0x30=0x00 | "ADC Mode change" |
| 7 | read 0x31 | adc_comp_gain = adc_gain[val>>4] |
| 8 | 0x21 update [5:0] | `set_input_current(2.5 A)`: `(2 500 000+50 000)/100 000 = 25`, +1 → **26 (2.6 A)** (C:348-369) |
| 9 | 0x27 write | `(4350−3725)/5` = **125 = 0x7D** (4.35 V) |
| 10 | 0x23 update [2:0] | dither rate 0 |
| 11 | 0x2A update [7:4] | dither limit 0xF |
| 12 | 0x25 update bit 0 | dither enable 0 |
| then | 0x02 write | 0xFF (irq_init) |

At every DC start (C:3454-3485) the driver also rewrites OV_DELTA=40 %, FSW_CFG and NTC_TH=0.

### 2.4 Enable / disable sequence (`pca9468_set_charging`, C:496-607)

Enable. This is a no-op if STANDBY_EN is already 0 (C:503-506).
1. 0x30=0x5B, 0x3D bit3=0, 0x41=0x00, 0x43=0x01, 0x4B=0x00.
2. 0x22 STANDBY_EN=0, which starts switching.
3. `mdelay(50)` + `msleep(150)`, so about 200 ms "to keep the start-up sequence".
4. 0x3D bit3=1, then 0x30=0x00, then 0x25 NTC_PROTECTION_EN=0.

Disable:
1. 0x25 NTC_PROTECTION_EN=0.
2. (Wireless only: ramp IIN and VOUT down.)
3. 0x22 STANDBY_EN=1.
4. `mdelay(5)`.

---

## 3. Direct-charging state machine

### 3.1 Driver states and timers

States (H:279-293) are NO_CHARGING, CHECK_VBAT, PRESET_DC, CHECK_ACTIVE, ADJUST_CC, CC_MODE,
START_CV, CV_MODE, CHARGING_DONE, ADJUST_TAVOL, ADJUST_TACUR and ERROR. Each handler sets
`timer_id`/`timer_period` and re-queues `timer_work` (C:3773-3924). `TIMER_PDMSG_SEND` sends the
PPS request and then goes back to the current state's handler.

Everything runs on one ordered workqueue under `pca9468->lock`. A wakeup source is held from DC
start until stop (C:3496, 1149). Suspend cancels `timer_work`. Resume re-arms it (C:5393-5423).

Timing constants (C:38-44, H:316-320):

| event | delay |
|---|---|
| CHECK_VBAT poll | 1000 ms |
| after each PPS request (wired) | **250 ms** (`PCA9468_PDMSG_WAIT_T`) |
| after enabling the chip (preset_config) | 150 ms, on top of the 200 ms inside set_charging |
| CC regulation tick | 5000 ms (CCMODE_CHECK1/2_T) |
| CV regulation tick | 10 000 ms |
| VIN_UVLO recheck | 1000 ms |
| return-to-loop after an IIN change | 1000 ms (C:1877) |
| PPS keep-alive | ≤ 9000 ms; 1000 ms retry on error (P:220-233) |

Step sizes:
- PPS voltage 20 mV, current 50 mA (C:113-114).
- ADJUST_CC voltage ramp 40 mV (C:87).
- Pre-CV voltage step 20 mV (C:89).
- Minimum TA current 1.0 A (C:78).

### 3.2 Who starts DC (entry conditions)

The PCA driver does not decide to start. GCPM (section 6) does, and then writes
`GBMS_PROP_CHARGING_ENABLED = pps_index(1)` to the PCA psy (C:4565-4566). `set_charging_enabled`
(C:4285-4352) handles it as follows:
- index>0 in NO_CHARGING: state=CHECK_VBAT and `timer_work` runs now.
- index>0 in ERROR: returns −EINVAL.
- index>0 in other states: no-op (this is GCPM's 9 s "ping").
- index==0, or state CHARGING_DONE: TIMER_ID_NONE, then stop_charging.

Battery and adapter conditions that are actually enforced:
- GCPM (M:963-1024, 852-938; values in 6.1): VBAT ≥ 3.4 V (with debounce down to 3.2 V once
  running), VBAT ≤ 4.25 V to start and ≤ 4.45 V to keep running, SOC < 100 %,
  cc_max > 1.0 A (`dc_limit_cc_min`, M:4502-4505), and (cc_max mA · fv mV) > 560 000.
- PCA `check_vbatmin` (C:3518-3575) **does not compare VBAT with anything**, despite its name. It
  only waits until GCPM has set `cc_max ≥ 0` and `fv_uv ≥ 0` (1 s poll, more than 3 retries →
  −ETIMEDOUT → stop).
- PCA `preset_dcmode` rejects VBAT_ADC > fv_uv (C:3242-3248).
- While active, `check_error` fails if VBAT_ADC ≤ 3.4 V (`PCA9468_DC_VBAT_MIN`, C:47, 876-896).
- Adapter: a PPS APDO with max V ≥ 9.8 V. It first tries max I ≥ 2.6 A, then any current
  (C:3295-3307). If none is found: state=ERROR and DC_AVAIL is voted 0 (C:3303-3306, 2576-2594).

### 3.3 CHECK_VBAT → PRESET_DC (`start_direct_charging` + `preset_dcmode`, C:3454-3515, 3213-3332)

1. Rewrite OV_DELTA, FSW and NTC_TH. `set_ta_type(TCPM)` sets ta_type=USBPD, chg_mode=1
   (P:499-511).
2. `ta_max_cur = get_iin_max(cc_max) = min(iin_cfg_max, iin_max_offset + cc_max/2)`
   (C:1402-1414, 3251). On cheetah this is min(2.5 A, cc_max/2).
3. APDO query `pca9468_get_apdo_max_power(9.8 V, 2.6 A)` (P:266-306 → D:933-991):
   - Read source caps via Google's `tcpm_get_partner_src_caps()` (D:171-202).
   - **ta_max_pwr** = `pdo_max_power()` of the **last Fixed PDO** (D:953-963). That macro decodes
     the battery-PDO power field (bits 9:0 × 250 mW). On a Fixed PDO those bits are the max
     current in 10 mA units, so ta_max_pwr = I_max[A] × 25 W (e.g. 3 A → "75 W"). This is a bug,
     and it makes the constant-power branch below practically dead.
   - Pick the **first** APDO (in source-cap order) with max V ≥ 9800 mV and max I ≥ 2600 mA.
     Set ta_max_vol/ta_max_cur to that APDO's maximums and ta_objpos = index+1 (D:966-984).
4. `set_wired_dc(vbat)` (C:1767-1803):
   - `iin_cc = min(iin_cfg_max, cc_max/2 + iin_max_offset, ta_max_cur)` (C:1726-1738).
   - `ta_max_vol = min( round20mV(ta_max_pwr / (round50mA(iin_cc)/1000) ), 9.8 V )`. The
     "power-limited" TA max voltage comes out in mV, then is converted to uV.
   - `ta_vol = round_down_20mV( max(8.0 V, 2*VBAT_ADC + 0.5 V) )`, clamped to ta_max_vol. The 2:1
     ratio plus a 500 mV headroom, with an 8.0 V floor (C:81, 85).
   - `ta_cur = round_down_50mA(iin_cc)`.
   - Example: VBAT 3.80 V, cc_max 5 A → iin_cc 2.5 A, ta_vol 8.10 V, ta_cur 2.50 A.
5. `timer_id = PDMSG_SEND` sends the request, then 250 ms later `TIMER_PRESET_CONFIG`.

### 3.4 PRESET_CONFIG → CHECK_ACTIVE (C:3335-3378, 3384-3451)

`preset_config`:
1. IIN_CFG = set_input_current(pdata->iin_cfg). That is round(iin)+1 step, so 2.6 A for 2.5 A.
2. V_FLOAT = fv_uv.
3. set_charging(true).
4. CHECK_ACTIVE after 150 ms.

`check_active_state` → `check_error` (C:860-936):
- STS_B.ACTIVE set: OK if VBAT > 3.4 V and INT1_STS.TEMP_REG is clear. Go to ADJUST_CC, retry_cnt=0.
- Not active: `check_not_active` decodes the fault and returns −EINVAL (5.2). If no fault is found:
  `msleep(200)` ("T_REVI_DET is 300ms"), then `check_standby` (C:791-842):
  - ACTIVE now → −EAGAIN (counted as RCP).
  - STANDBY → −EAGAIN.
  - otherwise (shutdown) → −EINVAL.
- −EAGAIN: set_charging(false) and go back to TIMER_PRESET_DC, which re-queries the APDO and
  re-presets. After 3 retries (C:106): ERROR plus DC_AVAIL=0.
- Any other error: ERROR plus DC_AVAIL=0.

### 3.5 ADJUST_CC: ramp to TA current-limit (C:2600-2715, 2439-2574)

On every tick: `check_error`, then read STS_A with priority VIN_UV > IIN_LOOP > CHG_LOOP >
VFLT_LOOP > inactive (C:1011-1021). Branches:
- **IIN_LOOP**: the chip's input limit is regulating, so the target is overshot. If ta_cur > 1.0 A,
  ta_cur −= 50 mA, else ta_vol −= 20 mV. Go to CC_MODE and send.
- **VFLT_LOOP**: go to START_CV.
- **VIN_UV**: recheck in 1 s.
- **Loop inactive** (normal while ramping): read the IIN ADC, then `adjust_ccmode_wired`:
  1. `iin > iin_cc − 20 mA` → reached. CC_MODE now.
  2. `ta_vol == ta_max_vol` → CC_MODE.
  3. `iin < iin_cc − 100 mA` (PPS tolerance) → ta_vol += 40 mV (clamp), prev_inc=VOL.
  4. `iin > prev_iin + 20 mA` (still rising) → ta_vol += 40 mV.
  5. `prev_inc == CUR` (a current step did nothing) → ta_vol += 40 mV.
  6. `!can_inc_ta_cur` → CC_MODE. Here `can_inc = ta_cur+50 mA < min(ta_max_cur, iin_cc+200 mA)`
     (C:371-375).
  7. else ta_cur += 50 mA (clamp to ta_max_cur), prev_inc=CUR.
  8. Then `prev_iin = iin`, and a step means send + 250 ms.

From 8.10 V to about 8.6 V this takes roughly 12 steps × 250 ms ≈ 3 s.

### 3.6 CC_MODE regulation (C:2742-2884)

Each tick (5 s, or 250 ms after a request):
1. `check_error`.
2. `apply_new_limits` (C:2718-2739). Priority: a lower new_iin first, then new_vfloat, then a higher
   new_iin.
3. Read STS_A:
   - **Inactive** → compensation, choosing between:
     - `ta_cur ≤ 1.0 A`: ta_cur=1.0 A and **voltage compensation** (C:1537-1630). Window is
       iin_cc ± comp_offset (25 mA). Above the window: ta_vol −20 mV. Below: +20 mV unless at
       ta_max_vol. Inside: wait 5 s.
     - `ta_max_vol ≥ ta_max_vol_cp (9.8 V)`: **current compensation** (C:1168-1396), same ±25 mA
       window.
       - IIN high: if ta_cur > iin_cc, ta_cur −50 mA. Else, if IIN fell more than 20 mA vs
         prev_iin, assume the TA is in CV and do ta_vol −20 mV. Otherwise ta_cur −50 mA.
       - IIN low: IIN rising by more than 20 mA → ta_vol +20 mV (or ta_cur +50 mA at max V).
         Otherwise alternate V and I depending on prev_inc and the max limits. When both are at
         max, wait 5 s.
       - Inside the window: wait 5 s, prev_inc=NONE.
     - otherwise, **constant-power compensation** (C:1418-1533):
       - IIN > iin_cfg + 25 mA → ta_cur −50 mA.
       - IIN < iin_cc − 20 mA → ta_vol +40 mV. At ta_max_vol with IIN < iin_cc − 25 mA, first
         lower iin_cc by 25 mA and recompute ta_max_vol from ta_max_pwr.
       - Otherwise wait 5 s.
   - **VFLT_LOOP** → START_CV.
   - **IIN_LOOP** → ta_cur −50 mA, or ta_vol −20 mV if ta_cur ≤ 1 A. Send.
   - **VIN_UV** → recheck in 1 s.

### 3.7 Changing limits while running

- **cc_max** comes from `CONSTANT_CHARGE_CURRENT(_MAX)` (C:4392-4395 → 2274-2313).
  `new_iin = min(get_iin_max(cc_max), ta_max_cur)`.
  - In NO_CHARGING or CHECK_VBAT it is applied directly to iin_cfg/iin_cc.
  - Otherwise it is stored in `new_iin`, or −EAGAIN is returned if an adjustment is in progress
    (C:2229-2267).
- `apply_new_iin` (C:2182-2223):
  1. Write IIN_CFG(new_iin) and set iin_cc = new_iin.
  2. If iin_cc < 1.0 A: ta_cur = 1.0 A and **ADJUST_TAVOL**. That steps ±20 mV until IIN is within
     ±50 mA, VFLT_LOOP is active, or ta_max_vol is reached (C:1987-2079).
  3. Otherwise **ADJUST_TACUR**: ta_cur = round50(iin_cc) and send. The next tick returns to the
     loop (C:1887-1982). The `iin_cc > iin_cfg` re-ramp branch (C:1930-1957) cannot be reached
     from this path, because iin_cfg was just set to new_iin (C:2195).
  4. `return_to_loop` restores CC or CV state with a 1 s timer (C:1858-1880).
- **fv** comes from `CONSTANT_CHARGE_VOLTAGE(_MAX)` (C:4382-4385 → 2360-2388, 2319-2358). It
  rewrites V_FLOAT. In CV_MODE with |Δ| > 25 mV (C:127), `reset_dcmode` recomputes ta_vol/ta_cur
  as in 3.3 (without a new APDO query) and goes back to ADJUST_CC.

### 3.8 START_CV (pre-CV) and CV_MODE (C:2888-3013, 3041-3207)

START_CV (back to back at 250 ms):
- IIN_LOOP → ta_cur −50 mA (or ta_vol −20 mV if ≤ 1 A).
- **VFLT_LOOP → ta_vol −= 20 mV** (C:2962-2965).
- Inactive → CV_MODE. VIN_UV → 1 s.

CV_MODE (10 s ticks):
1. `check_error`, then `apply_new_limits`.
2. Read STS_A:
   - Inactive → test EOC.
   - VFLT_LOOP → ta_vol −20 mV.
   - IIN_LOOP → current, or voltage at the 1 A floor, −1 step.
   - VIN_UV → 1 s.

EOC (`check_eoc`, C:3015-3038): **IIN_ADC < iin_topoff (500 mA) AND VBAT_ADC ≥ 4.425 V**. The
4.425 V is a hard-coded `PCA9468_COMP_VFLOAT_MAX (4.45 V) − 25 mV`, independent of fv_uv. If fv is
below 4.425 V, the PCA never declares done. Then GCPM ends DC instead, either when cc_max falls
to ≤ 1 A or when VBAT > 4.45 V.

On EOC: state CHARGING_DONE plus `power_supply_changed`. It keeps polling every 10 s. The next
`CHARGING_ENABLED` ping from GCPM (≤ 9 s) turns into a stop (C:4294-4295).

### 3.9 Stop, error and recovery

- Any handler returning < 0 makes `timer_work` call `pca9468_stop_charging` (C:3916-3923).
  −EAGAIN is only retried in CHECK_ACTIVE. In other states RCP or standby is fatal.
- `stop_charging` (C:1078-1152):
  1. Cancel `timer_work` and `pps_work`. State becomes NO_CHARGING, unless it is ERROR.
  2. Reset iin_cfg to the DT max and v_float to the DT value. cc_max = fv_uv = −1.
  3. set_charging(false).
  4. If mains are online, `recover_ta`. This sets ta_vol=9 V, ta_cur=2.2 A, objpos=1, but the only
     effect is `pps_prog_offline()` → TCPM ONLINE=FIXED (C:1052-1075, P:186-192). The 9 V/2.2 A
     values are unused.
  5. Release the wakeup source.
- ERROR is sticky:
  - `stop_charging` keeps ERROR, and `CHARGING_ENABLED` returns −EINVAL.
  - The DC_AVAIL vote is 0, so GCPM will not select DC.
  - `GBMS_PROP_CHARGE_DISABLE=1` (GCPM, on disconnect or disable) clears ERROR to NO_CHARGING and
    re-votes DC_AVAIL=1 (C:4569-4577).
- `ONLINE=0` on the psy calls stop_charging and clears mains_online (C:4368-4378).
- `check_apdo_switch` (C:3581-3663) recomputes ta_cur at constant power when the (V, I) request no
  longer fits the current APDO. However, **ta_objpos is never sent to the adapter**:
  - `pca9468_request_pdo` is an empty stub (P:79-106).
  - `pps_update_adapter` only sets VOLTAGE_NOW/CURRENT_NOW.
  - So TCPM picks the APDO, and objpos is only used for stats.

---

## 4. PPS: how requests reach the adapter

### 4.1 Google interface (power_supply on the TCPM, D:*)

The TCPM psy is found through `google,tcpm-power-supply` in the CPM node, using a name that starts
with "tcpm" (D:875-900, P:117-140). Properties used:

| op | property | value |
|---|---|---|
| read online | `POWER_SUPPLY_PROP_ONLINE` | 0 offline, 1 FIXED, **2 PROG/PPS** (DH:36-40) |
| enter PPS (done by GCPM, not PCA) | set ONLINE=2 (D:278-296) | |
| leave PPS | set ONLINE=1 if it was 2 (D:299-317) | |
| availability | VOLTAGE_MAX, VOLTAGE_MIN, CURRENT_MAX, VOLTAGE_NOW, CURRENT_NOW (D:129-149) | |
| set current | `CURRENT_NOW` = ta_cur (uA) (D:794-820) | |
| set voltage | `VOLTAGE_NOW` = ta_vol (uV) (D:821-842) | |
| keep-alive ("ping") | set ONLINE=2 again (D:152-167, 691-708) | |
| type check | `USB_TYPE` ∈ {PD_PPS, PD, C} (D:80-107) | |

Source caps come from the Google-only `tcpm_get_partner_src_caps()` (D:184-199). That function
**does not exist in mainline** (checked in src-7.3.8).

`pps_update_adapter(pending_uv, pending_ua)` (D:766-871) sends **one change per call**:
- It sets current first. If voltage is also pending it returns 0, and the PCA turns that into
  another `pps_work` 250 ms later (P:220-221).
- If nothing changed and fewer than 7 s have passed since the last update (`PD_T_PPS_DEADLINE_S`),
  it returns the time left to 9 s.
- Otherwise it pings and returns 9000 ms (`PD_T_PPS_TIMEOUT`, DH:23-24).

`pca9468_send_pd_message` (P:162-256):
- Bails out if mains are offline, or if the TCPM is not ONLINE=2. `pps_prog_check_online`
  re-reads ONLINE every time and moves the stage to ACTIVE (D:218-271).
- Otherwise calls `pps_update_adapter`.
- Re-arms `pps_work` on `system_wq` with the returned interval.

So during DC the **PCA driver is the only keep-alive source** (period ≤ 9 s; GCPM only checks that
ONLINE is still 2, M:1688-1698). Background: USB PD 3.x requires a sink in a PPS contract to
re-request within tPPSRequest (10 s max). Otherwise the source times out and hard-resets. This
requirement comes from the spec, not from this code.

### 4.2 Mainline TCPM equivalent (T)

The psy is named `tcpm-source-psy-<tcpc-dev>` and registered with the TCPC device's fwnode
(T:8775-8806). Properties: USB_TYPE, ONLINE, VOLTAGE_MIN/MAX/NOW, CURRENT_MAX/NOW (T:8543-8551).
Writable: ONLINE, VOLTAGE_NOW, CURRENT_NOW (T:8762-8773). Set returns −EOPNOTSUPP if the port is
not PD-capable (T:8741-8742).

- **ONLINE=2 (TCPM_PSY_PPS_ONLINE)** → `tcpm_pps_activate(true)` (T:8698-8711, 7744-7795).
  - Requires a PPS-capable partner (`pps_data.supported`) and state SNK_READY (else −EAGAIN).
  - It requests at the **current** supply voltage and current limit (T:7779-7783).
  - It has no "already active" shortcut, so writing 2 again re-sends the same request. That is
    usable as a keep-alive, matching Google's ping.
- **ONLINE=1** → back to the fixed PDO contract (T:8704-8706).
- Reading ONLINE gives 2 only while VBUS charging and PPS is active (T:8553-8568). While active,
  VOLTAGE_MIN/MAX and CURRENT_MAX report the **selected APDO's** range (T:8570-8615). VOLTAGE_NOW
  and CURRENT_NOW report the last requested value (T:8596-8623).
- **VOLTAGE_NOW** (uV) → `tcpm_aug_set_out_volt(mV)`: rounded **down** to 20 mV. Rejects with
  −EINVAL if `current_limit*V < operating_snk_mw`. −EAGAIN if not SNK_READY (T:7680-7742).
- **CURRENT_NOW** (uA) → `tcpm_aug_set_op_curr(mA)`: rounded down to 50 mA. −EINVAL if above the
  APDO max or if `I*supply_voltage < operating_snk_mw` (T:7615-7678).
- Both calls are **synchronous**: they wait for Accept/PS_RDY up to `PD_AUG_PSY_CTRL_TIMEOUT` = 10 s
  (include/linux/usb/tcpm.h:34). Each call is one full negotiation, so V and I can be set back to
  back (no "one per cycle" limit, but two round-trips).
- APDO choice is **automatic on every request**: among APDOs whose [min,max] contains
  `req_out_volt`, TCPM picks the one maximising `min(src_ma, req_op_curr)*V` (T:4553-4598). The
  RDO object position is chosen from that (T:4789-4846). A sink cannot pin an object position, and
  doesn't need to.
- **No automatic PPS keep-alive exists in mainline TCPM.** The consumer must re-request every
  ≤ 10 s.
- Cheetah sink caps (DTS:8236-8237, decoded):
  - Fixed 5 V/3 A, Fixed 9 V/2.2 A, **PPS APDO 5.0-11.0 V / 3.0 A**.
  - op-sink-microwatt 2.6 W (0x27AC40). At 8 V that is ≥ 325 mA, so the 1 A PPS floor always
    satisfies it.

---

## 5. Interrupts and status/fault bits

### 5.1 IRQ handler

The handler exists (C:4064-4195) but is effectively dead:
- All sources are masked (INT1_MSK=0xFF), and the IRQ is `disable_irq()`'d right after request
  (C:4224, 5249).
- The mask logic is wrong: `masked_int = INT1 & !INT1_MSK` uses a logical NOT (C:4091). It yields
  INT1 when MSK==0 and 0 otherwise.

What the handler intends to do:
- V_OK → `mains_online = INT1_STS.V_OK_STS`.
- CHG_PHASE with VFLT_LOOP → mask CHG_PHASE and jump to START_CV in 10 ms.
- Log NTC, OCP_FAST/AVG, TEMP_REG, charge timer and watchdog.

Everything is polled instead.

### 5.2 Polled fault decoding (`check_not_active`, C:678-787)

It reads INT1..STS_D (0x01-0x07) in one burst. Order of checks:
1. `!INT1_STS.V_OK` → "VOK invalid". Refined by STS_A: CFLY_SHORT, VOUT_UV, VBAT_OV, VIN_OV,
   VIN_UV. → −EINVAL.
2. `INT1_STS.NTC_TEMP` → NTC protection (reads NTC_TH and the NTC ADC). → −EINVAL.
3. `INT1_STS.CTRL_LIMIT` → OCP_FAST / OCP_AVG, or "No Loop active". → −EINVAL.
4. `INT1_STS.TEMP_REG` → die temperature regulation. → −EINVAL.
5. `INT1_STS.TIMER` → CHARGE_TIMER or WATCHDOG_TIMER expired. → −EINVAL.
6. `STS_A.CFLY_SHORT` → −EINVAL.

Other uses of the status bits:
- `check_error` also fails on TEMP_REG while active (C:885-890).
- `get_status` (P:579-624): not ACTIVE or not V_OK → NOT_CHARGING (online) or DISCHARGING.
  Otherwise mapped from the SW state.
- `is_present` = STS_B & (ACTIVE|STANDBY) (P:626-635).
- `get_charge_type` uses the SW state: FAST in ADJUST_CC, CC and ADJ*, TAPER_EXT in START_CV and CV
  (P:535-571).

---

## 6. MAX77759 and GCPM coordination

### 6.1 GCPM policy (M) with cheetah DT values (DTS:18181-18199)

| property | raw | decoded | parsed at |
|---|---|---|---|
| `google,chg-power-supplies` | "main-charger", "pca94xx-mains" | index 0 = MAX77759, index 1 = PCA9468 | M:4277-4282 |
| `google,dc-en` | `<&s2mpg12_gpio 1 0>` | PMIC GPIO1, active-high | M:4481-4494 |
| `google,dc-en-value` | present | GPIO driven **HIGH at probe and never toggled**: `gcpm_dc_enable` only writes it when `!dcen_gpio_default` (M:581-582) | |
| `google,dc_limit-demand` | 0x88B80 | 560 000. Compared with `(cc_max/1000)*(fv_uv/1000)` (mA·mV) (M:894-896) | M:4497 |
| `google,dc_limit-vbatt_min` | 0x33E140 | **3.40 V**. vbatt_low defaults to min − 200 mV = 3.20 V | M:4514-4524 |
| `google,dc_limit-vbatt` | 0x426030 | 4.35 V. **Not parsed by this google_cpm.c** | |
| (absent) vbatt_max / vbatt_high | | 4.45 V / 4.25 V defaults (M:57-59, 4540-4550) | |
| (absent) dc_limit-cc_min | | 1.0 A (M:50). Wired is identified because mdis_in[0] = TCPM psy (M:3582, 839-844) | |
| (absent) soc_high | | 100 % (M:62) | |
| `google,tcpm-power-supply` | `<&max77759tcpc>` | | M:4465 |
| `google,pps-awake` | present | read from the *PCA's* own node by `pps_init` (D:526-527), so it has no effect for the PCA's pps_data | |

### 6.2 Hand-over to DC (GCPM pps work, M:1373-1485, 1622-1882)

1. `chg_select_logic`: if DC is selected and dc_state==IDLE:
   - reset the PPS state;
   - dc_state = ENABLE_PASSTHROUGH;
   - hold a wakeup source;
   - run pps_work in 500 ms (M:1455-1474).
2. `gcpm_pps_work`: `pps_work()` sets TCPM ONLINE=2 and waits for PROG_ONLINE plus source caps
   (D:563-688).
   - Retries every 2 s. Gives up after 10 s (PROG, M:1753-1771), or after 25 s if ACTIVE is never
     reached (M:1778-1797; constants M:98-103).
3. `gcpm_pps_wait_for_ready`: pings with `pps_update_adapter(-1,-1)` (M:1123-1162).
4. `gcpm_chg_offline(main)`: on MAX77759, set `GBMS_PROP_CHARGING_ENABLED=0` and `ONLINE=0`
   (M:451-477, 1844).
5. `gcpm_dc_start` (M:722-784):
   - PCA preset `CONSTANT_CHARGE_VOLTAGE_MAX=fv`, `CONSTANT_CHARGE_CURRENT_MAX=cc` and `ONLINE=1`
     (M:480-540). `ONLINE=1` sets `mains_online`, which the PPS path needs (P:171-172).
   - PCA `CURRENT_MAX=out_ua`, which the PCA ignores (C:4398-4400).
   - **Vote `GBMS_CHGR_MODE_CHGR_DC` (0x20) on the "CHARGER_MODE" votable** (M:579-595, B:680, 692).
   - In the MAX77759 use-case code this is **GSU_MODE_USB_DC, "wired mode 0x0"**, i.e.
     CHG_CNFG_00.MODE = 0x0, buck and charger off (UH:62). Moving from USB_CHG to USB_DC skips the
     standby transition (U:465-471). Entering USB_DC only touches the WLC_TX/POGO paths (U:1223-1236).
     The vendor max77759_charger.c that maps the vote to the use case is not in this tree.
6. dc_state=PASSTHROUGH. Every `DC_RUN_DELAY_MS` = 9 s (M:95) the work:
   - sets PCA `GBMS_PROP_CHARGING_ENABLED = pps_index`. The first call starts the PCA state machine.
   - "pings" MAX77759 with `ONLINE=0` (M:405-419, 1715-1725).
   - checks that TCPM is still ONLINE=2, and otherwise sets dc_index=0 (M:1688-1698).
7. cc_max updates during DC go to the PCA via the GCPM_FCC votable callback →
   `CONSTANT_CHARGE_CURRENT_MAX` (M:3502-3530).

Gap: between steps 4/5 and the PCA reaching ACTIVE (about 0.5 s + 1 s + 0.6 s), the MAX77759 buck
is off and the PCA is in standby. The system runs from the battery.

### 6.3 Hand-back (M:1549-1614, 604-636)

Triggers: dc_index ≤ 0 (DC deselected, PPS offline, PCA error, or the PCA stopped).
1. `gcpm_online_default` (MAX77759 preset plus ONLINE=1).
2. `gcpm_dc_stop`:
   - PCA `CHARGING_ENABLED=0` + `ONLINE=0`. The PCA then stops: STANDBY_EN=1, TCPM ONLINE=1.
   - unvote CHGR_DC, so MAX77759 goes back to USB_CHG (mode 0x5/0x4, UH:61).
3. `gcpm_pps_offline`: TCPM ONLINE=1 (M:1247-1274).
4. `gcpm_enable_default`: MAX77759 `CHARGING_ENABLED=1` and start (M:1513-1533).

dc_index = −1 (`GCPM_INDEX_DC_DISABLE`) blocks DC until disconnect, or until VBAT goes over high
(M:1440-1446).

### 6.4 Mainline MAX77759 charger today (K)

- **Read-only** psy "max77759-charger" (K:474-480).
- `psy_work` writes **CHG_BUCK_ON (0x5)** whenever the input psy is online with a current limit,
  and OFF otherwise (`psy_work_item`, K:680-723). Mode values: OFF 0x0, BUCK_ON 0x4, CHG_BUCK_ON 0x5, OTG 0xA
  (`include/linux/mfd/max77759.h:208-211`).
- It **will re-enable the buck during DC** unless it gains a DC-inhibit hook.

---

## 7. Proposal for a first mainline driver

### 7.1 Scope (keep)

- Wired PPS 2:1 only. No WLC/4:1, gbms/gvotable/logbuffer, chg_stats, ftm/debugfs knobs,
  check_apdo_switch (TCPM picks the APDO), or ADJUST_TACUR/TAVOL sub-states.
- Replace the constant-power comp2 with a simple clamp at `VOLTAGE_MAX`/`CURRENT_MAX` of the
  active APDO.
- regmap I2C:
  - 8/8 bits, max_register 0x4F;
  - readable/volatile tables as in C:4648-4664, cache off;
  - `regmap_field`s for STANDBY_EN, FSW_CFG, IIN_CFG, OV_DELTA, ADC_GAIN.
- Probe:
  1. ID == 0x18.
  2. The exact hw_init sequence from 2.3, including the 0x30/0x3F unlock dance.
  3. Optional IRQ, left masked initially. Polling is enough for v1, since Google never used it.
- Enable/disable exactly as in 2.4, including the test-register writes, until a datasheet says
  otherwise.
- State machine on one delayed_work (an ordered or freezable wq) with a wakeup source while active:
  `IDLE → PPS_ON → PRESET → ENABLE(+150 ms) → CHECK_ACTIVE → RAMP (=ADJUST_CC, 250 ms/step) → CC (5 s) → PRE_CV (250 ms) → CV (10 s) → DONE/STOP`.
  - Same thresholds as Google: 20 mV / 50 mA / 40 mV ramp steps, 1 A floor, 20/25/100 mA windows,
    250 ms settle, 3 enable retries, VBAT > 3.4 V while active.
  - Use the IIN ADC formula with gain trim.
- EOC: IIN < topoff (DT, 500 mA) **and** VBAT ≥ fv − 25 mV (not the hard-coded 4.425 V). Hand back
  to the MAX77759 for taper and termination.
- Separate keep-alive delayed_work (**≤ 8 s**):
  - re-send the last VOLTAGE_NOW, or write ONLINE=2;
  - retry in 1 s on −EAGAIN;
  - stop DC if the TCPM leaves ONLINE=2.

### 7.2 Interfaces

- **TCPM**:
  - Get the psy with `devm_power_supply_get_by_reference(dev, "usb-pd-source")` (new DT phandle to
    the max77759 TCPC node). TCPM registers its psy with that device's fwnode (T:8786). Verify that
    the lookup matches on fwnode.
  - Start sequence:
    1. check `USB_TYPE == PD_PPS` (or `PD_PPS_SPR_AVS`) and ONLINE ≥ 1;
    2. set ONLINE=2;
    3. read VOLTAGE_MAX/CURRENT_MAX. Require VOLTAGE_MAX ≥ 2·VBAT + 0.5 V and at least 9.8 V like
       Google, plus CURRENT_MAX ≥ 1 A;
    4. set CURRENT_NOW then VOLTAGE_NOW. Both block, so never hold the driver mutex in a way that
       other paths wait on.
  - Stop: ONLINE=1.
  - React to `external_power_changed` (TCPM calls `power_supply_changed`) for unplug.
- **Policy without GCPM** (in-driver, DT-tunable, defaults copied from GCPM):
  - start if PPS available, 3.4 V ≤ VBAT ≤ 4.25 V, requested Ibat > 1.0 A, temperature OK;
  - stop if VBAT > 4.45 V, cc ≤ 1 A, or EOC.
  - Requested Ibat/fv: from `monitored-battery` (`constant-charge-current-max-microamp`,
    `constant-charge-voltage-max-microvolt`), overridable via writable
    CONSTANT_CHARGE_CURRENT_MAX/VOLTAGE_MAX.
  - Expose `CHARGE_BEHAVIOUR` (auto/inhibit) as a user kill-switch.
- **power_supply** (type USB or BATTERY-charger style):
  - ONLINE, STATUS, CHARGE_TYPE (FAST/TAPER mapping as P:556-570);
  - VOLTAGE_NOW (VBAT ADC), CURRENT_NOW (`2*(IIN−fsw_offset)`), INPUT_CURRENT_LIMIT (IIN_CFG);
  - CONSTANT_CHARGE_VOLTAGE_MAX (V_FLOAT, rw), CONSTANT_CHARGE_CURRENT_MAX (target, rw);
  - TEMP (die).
  - Optionally a hwmon or IIO interface for VIN/VOUT/IIN.
- **MAX77759 hand-off** (needs a K patch):
  - a way to force CHG_CNFG_00.MODE=0x0 while DC runs. Options: make the psy writable (e.g.
    `CHARGE_BEHAVIOUR=INHIBIT_CHARGE` → mode OFF), or a power_supply notifier keyed on the PCA psy.
    psy_work must not re-arm BUCK_ON while DC is active.
  - Order, mirroring Google:
    - start: PPS ON → MAX77759 mode 0 → set TA V/I → PCA enable.
    - stop: PCA standby → TCPM ONLINE=1 → MAX77759 back to charging.
- **DT**:
  - `compatible = "nxp,pca9468"`, reg 0x57;
  - `interrupts-extended = <&gpa9 0 IRQ_TYPE_LEVEL_LOW>` (optional);
  - `nxp,input-current-limit-microamp = <2500000>`, `nxp,input-topoff-microamp = <500000>`,
    `nxp,switching-frequency-hz = <980000>`;
  - `usb-pd-source = <&tcpc>`, `monitored-battery`.
  - The s2mpg12 GPIO1 "dc-en" must be held high, either as a GPIO hog or as an `enable-gpios` on
    the PCA node (see Q11).

### 7.3 Open questions (need a datasheet, NXP/Google, or live register dumps)

1. Reset defaults of all control registers, especially 0x28 (is the **watchdog** enabled by
   default? The driver never kicks it), 0x25 TEMP_REG/TEMP_DELTA encodings, and 0x26.
2. What the hidden writes do and whether this silicon revision needs them: 0x30 key 0x5B,
   0x3F=0x10, 0x3D bit3, 0x41/0x43/0x4B "input current error fix". Dump DEVICE_INFO.REV and
   0x40-0x4F on stock.
3. **SNSRES** (bit 7 of 0x22): never written. What is the board's sense resistor, and do the
   IIN_CFG and IIN ADC scaling assume 5 or 10 mΩ? Dump 0x22 on stock.
4. IIN_CFG minimum code (the readback floors at 500 mA), what IIN_SS and LIMIT_INCREMENT_EN do,
   and the exact OCP_AVG (150 % of IIN_CFG?) and OCP_FAST thresholds.
5. Which node VFLT_LOOP regulates (VOUT pin or a VBAT sense pin), its accuracy, and V_FLOAT's upper
   limit (the code allows up to 5.0 V).
6. Meaning of STS_C[7:2] / STS_D[7:1], and how to read the ICHG/IOUT ADC (CH4, ADC_2/ADC_3 fields).
7. ADC operating mode: FORCE_ADC_MODE/HIBERNATE defaults. Does the ADC convert while in standby?
   VBAT is read in CHECK_VBAT before enabling.
8. NTC: CH7 is disabled yet a thermal zone reads it, so is that reading garbage? Real NTC formula
   units, and whether the USB-C thermistor is wired to this chip.
9. Interrupt semantics: is INT1 clear-on-read, and is the line level-low (DT/flags say active-low)?
10. Validity of the per-FSW IIN offset table (C:188-190) and the ×2 output-current estimate.
11. What exactly `google,dc-en` (s2mpg12 GPIO1, held high) drives: the PCA9468 EN pin (EN_CFG=0,
    active-high), or an OVP/load switch?
12. Power topology: where PCA VOUT connects (battery directly, past the MAX77759 BATFET?), whether
    VIN is VBUS behind the MAX20339 OVP, and why MAX77759 mode 0x0 is required (vs BUCK_ON 0x4)
    during DC. Back-feed risk?
13. T_REVI_DET (300 ms) and the RCP (reverse current) behaviour that triggers standby during
    start-up.
14. OV_DELTA reference (2·VOUT) and the absolute VIN OV/UV thresholds. Behaviour if TA voltage
    overshoots before the IIN loop engages.
15. Die TEMP_REG thresholds, and whether thermal regulation should be treated as fatal (Google
    does).
16. Whether the 50 + 150 ms start-up delay and the 200 ms RCP re-check are datasheet minimums or
    empirical.
17. Real-adapter behaviour with mainline TCPM: APDO auto-selection when 8-9.8 V spans two APDOs.
    Google's "first APDO with ≥ 9.8 V" rule never actually reaches the adapter.
