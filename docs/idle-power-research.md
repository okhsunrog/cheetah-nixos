# Idle power on cheetah (gs201): why NixOS draws 2.29 W where Android draws 1.20 W

Research only (2026-12-12). No kernel or compositor edits, no phone access. Sources are cited
inline. **[V]** means verified in code, DT or a log we have. **[I]** means inferred (plausible,
not checked). **[M]** means it has to be measured.

Path abbreviations:
- `K/` = `~/cheetah_dev/kernel/src-7.3.8` (branch `cheetah-7.3.8`).
- `D/` = `~/cheetah_dev/upstream/google-display-src/display-samsung-6.1`, Google's GPL
  `google-modules/display` at `5a7677a "Update kernel to ab/13436313"`
  (upstream: `https://android.googlesource.com/kernel/google-modules/display`).
- `HWC/` = `~/cheetah_dev/upstream/google-display-src/hwc-common`.
- `DEV/` = `.../device-pantah` and `.../device-gs201`.
- `O/` = `~/cheetah_dev/upstream/omamobile/device/cheetah`.
- `S/` = `~/cheetah_dev/cheetah-shell`.
- `STOCK-DT` = `~/cheetah_dev/reference/stock-cp4a/live.dtb` (decompiled to /tmp; line numbers
  are from `dtc -I dtb -O dts`).
- `getprop` = `reference/stock-cp4a/getprop.txt`.

---

## 0. Root causes at a glance

| # | Cause on our stack | Evidence | Est. saving (screen on, static) | Also helps screen off? |
|---|---|---|---|---|
| 1 | **MIF stays at 2028 MHz and INT at 533 MHz forever.** Nothing scales them. The in-tree MIF devfreq driver is not built and its DT node is disabled. gs-decon puts MIF back to its probe rate (2028). | [V] `CONFIG_ARM_GS201_MIF_DEVFREQ is not set` (`kernel/out-7.3.8/.config:9967`); `&mif` `status = "disabled"`, OPPs only 1352-2028 (`K/arch/arm64/boot/dts/exynos/google/gs201.dtsi:843-871`); `gs_decon_set_floors()` `clk_set_rate(mif, mif_rest)` (`K/drivers/gpu/drm/google/gs-decon-main.c:751-756`, commit `499631d1e0`); INT boot level 533 (`O/ACPM-PLAN.md:119-135`) | **0.25-0.45 W** (2028→1352: −0.13 W on, −0.20 W off, measured by Omamobile; 1352→421 and INT 533→100-200 are still to come) | **yes, most of it** |
| 2 | **DECON sends a frame on every TE (60/s) with nothing changed.** The HW trigger is permanently unmasked. | [V] `gs_decon_set_trigger()` is called only on screen on/off (`gs-decon-main.c:800-912`); header comment `:14-17` | **0.07-0.30 W** (Omamobile `idle_mask` at 120 Hz: −0.13 to −0.30 W) | no (already masked with `screen_off=2`) |
| 3 | **Wi-Fi costs 0.2 W.** PCIe L1 substates are off by default on DT platforms; power save is not known to be on. | [V] `K/drivers/pci/pcie/aspm.c:885-910` (DT default L0s+L1, no L1SS); Omamobile: power_save makes no difference (493 vs 497 mA) | 0.08-0.15 W | yes |
| 4 | **Unused power domains stay on** (TPU, BO, G2D, AUR, camera chain, MFC when idle), because there are no gs201 PD nodes and we boot with `pd_ignore_unused`. | [V] no PD nodes in `gs201.dtsi`; driver present (`K/drivers/pmdomain/samsung/exynos-pm-domains.c:179-196`); stock lists 22 domains (`STOCK-DT:7226-7466`) | 0.05-0.17 W (gs101: ~45 mA, linux-omamobile PR #9) | yes |
| 5 | **The GPU is never runtime-suspended, and G3D is never powered off.** | [V] udev `power/control=on` (`nix/nixos/hardware.nix:95`); no `power-domains` on `&gpu` (`gs201.dtsi:2000-2006, 2105-2117`) | 0.02-0.10 W [M] | yes |
| 6 | **The DISP domain runs at 400 MHz** (boot level); stock idles at 134 MHz. | [V] `O/ACPM-PLAN.md:128`; stock `freq_info` min 134000 (`STOCK-DT` devfreq_disp) | 0.01-0.04 W [I] | yes |
| 7 | **The panel refreshes at 60/120 Hz on a static screen.** Stock drops it to 10 Hz (LTPO auto mode). | [V] our panel has manual mode only (`K/drivers/gpu/drm/panel/panel-samsung-s6e3hc4.c:321-396`); stock `D/panel/panel-samsung-s6e3hc4.c:260-285, 524-552` | 0-0.05 W [M] (Omamobile saw no 60/120 Hz difference) | no |
| 8 | **No DECON hibernation, DSIM ULPS or pd_dpu/pd_disp off**, so no SICD idle-IP; stock reaches SICD and cluster power-down (CPD) through its cpupm driver. | [V] `D/exynos_drm_hibernation.c`, `D/exynos_drm_dsim.c:465-500`; `STOCK-DT:2603-2650` (cpupm `cpd_cl1/2`, `sicd`) | 0.02-0.10 W, SICD unknown [M] | partly |
| 9 | **The SoC sits at 51-55 °C** (Android: 40 °C), so leakage is higher. Mostly a result of 1-5, but it feeds back into them. | user's measurement | follows the others | yes |

Gap to explain: 1.09 W screen on (2.29 → 1.20) and 0.75 W screen off (1.53 → 0.78). The mid
estimates of 1+3+4+5+9 come to about 0.6-0.8 W. That covers the screen-off gap, which is mostly
*not* display. The display-specific excess (our screen-off delta is 0.76 W, Android's 0.42 W)
is items 2, 6, 7 and 8.

**The CPU idle states are not quite the same as stock's.** Stock's sysfs shows only WFI and c2,
but its cpupm driver adds cluster power-down for clusters 1 and 2 and SICD (all 8 CPUs, gated
on idle IPs such as DSIM in ULPS). These are not cpuidle states (`STOCK-DT:2603-2650`;
`O/POWER-PLAN.md:53-112,187-209`). Offlining CPUs 4-7 saved only 0.02 W, so CPD is small.
SICD is unmeasured.

**Measurement caveat.** "KM003C on OTG" means the phone may be powering the meter through its
VBUS boost. Both systems must use the same setup. Prefer the fuel gauge with the charger in
`force-discharge` (section 5.0).

---

## 1. Frames only on change

### 1.1 Today in gs-decon [V]

- The bootloader leaves `TRIG_CON` at `0x3070`: masked, `HW_TRIG_EN=0`. Our initramfs/probe
  path writes `0x3061`: `HW_TRIG_EN=1`, `HW_TRIG_MASK_DECON=0`, TE from DDI0
  (`O/DISPLAY-PLAN.md:71-74`; `D/cal_9845/regs-decon.h:97-116`).
- From then on DECON sends one frame per panel TE. This is a **hardware TE trigger**, not a
  software trigger per commit.
- `gs_decon_set_trigger()` (`gs-decon-main.c:800-812`) masks the trigger only in
  `gs_decon_screen_off()` (`:852-878`, `screen_off>=1`) and unmasks it in `gs_decon_screen_on()`.
- **Vblank is DECON frame start.** The handler is `gs_decon_fs_irq()` → `drm_crtc_handle_vblank`
  (`:563-594`). `enable_vblank`/`disable_vblank` are no-ops (`:1134-1145`). So the vblank source
  only works while frames are being sent.
- **Flip.** The plane update writes `RDMA_BASEADDR_Y8` and ORs `SHD_REG_UP_REQ`
  (`gs_decon_request_locked`, `:650-662`). The event completes at the frame start that latches
  it, or at frame done (late), or by the 100 ms timeout (`:618-645`).
- **Rate switch.** `gs_decon_set_rate()` waits for a frame done (50 ms timeout), then writes the
  DSIM timers and the panel rate set (`:769-797`).
- **Our compositor is mostly quiet already.** The GPU runs 0.2 jobs/s. Cheetah Shell redraws
  only when `input.redraw` is set (`S/src/main.rs:315-525`). It drops to 60 Hz after 2 s without
  input (`S/src/phone.rs:271-313`, `fast = last_activity < 2 s`, `main.rs:503`). The 60 frames/s
  is therefore the kernel's doing.

### 1.2 How downstream gets to 0 frames/s [V]

1. **Commit = one frame.** `decon_atomic_flush()` requests the shadow update
   (`decon_reg_all_win_shadow_update_req`), then `decon_reg_start()`
   (`D/exynos_drm_decon.c:1184-1203`). In command mode `decon_reg_start()` does
   `direct_on_off(1)` plus a global update request, clears the pending frame start, waits for
   RUN_STATUS, then **unmasks** the trigger (`D/cal_9845/decon_reg.c:1872-1893`).
   - Trigger write in HW mode (`decon_reg.c:2034-2050`): unmask writes `HW_TRIG_EN=1,
     MASK_DECON=0`; mask writes `MASK_DECON=1, HW_TRIG_EN=0`.
2. **Mask after the flip.** `decon_wait_for_flip_done()` waits for `commit->flip_done`, which is
   signalled at the frame start that latched the update. It then masks the trigger, unless
   `keep_unmask` is set during DQE dimming (`D/exynos_drm_decon.c:1810-1873`). The
   frame-start-timeout path forces the vblank event and starts recovery (`:1838-1863`).
3. **Vblank comes from the TE GPIO, not from frames.** `decon_enable_vblank()` enables the TE IRQ
   (`decon_enable_te_irq`). With no TE GPIO it falls back to the frame-start IRQ
   (`:270-313`). `decon_te_irq_handler()` calls `drm_crtc_handle_vblank` in command mode
   (`:2462-2490`). The TE IRQ is enabled only while somebody holds vblank.
4. **Hibernation.** DECON DT has `hibernation;` (`STOCK-DT:5794-5834`).
   - Once nothing blocks it for 50 ms (`HIBERNATION_ENTRY_MIN_TIME_MS`, block count 0, i.e. vblank
     off and no commit), the driver runs a DRM self-refresh commit: `active=0,
     self_refresh_active=1` (`D/exynos_drm_hibernation.c:33,70-180`).
   - `decon_disable()` → `decon_enter_hibernation()`: wait for frame done, stop DECON,
     `pm_runtime_put` (DPU power domain off) (`D/exynos_drm_decon.c:1729-1753,1773-1776`).
   - DSIM goes to runtime suspend → **ULPS**: `_dsim_enter_ulps_locked()`,
     `dsim_reg_stop_and_enter_ulps()` (HS clock off, ULPS, link clock off, DPHY off, SW reset),
     plus `exynos_update_ip_idle_status(..., 1)` so the SoC may enter SICD
     (`D/exynos_drm_dsim.c:465-500,584-597`; `D/cal_9845/dsim_reg.c:2202-2234`).
   - ULPS exit needs a full `dsim_reg_init` (PLL relock) (`D/exynos_drm_dsim.c:256-287`).
   - An `early_wakeup` sysfs node (EWR) exits hibernation ahead of a commit, e.g. on touch
     (`:1896-1924`).
5. **Bandwidth votes drop to 0 in hibernation.** `dpu_bts_release_resources()` zeroes the BW,
   scenario and DISP QoS (`D/exynos_drm_bts.c:1031-1055`). That is why stock MIF can sit at
   421 MHz with a 120 Hz panel lit.
6. **`panel_idle`.** This is the panel driver's auto-refresh, not DECON's (section 6). Stock
   enables it through `ro.surface_flinger.support_kernel_idle_timer=true` plus
   `init.cheetah.rc` writing `primary-panel/panel_idle` (`DEV/device-pantah/device-cheetah.mk:51`,
   `conf/init.cheetah.rc:22-27`).

### 1.3 What gs-decon must change

**Step A: trigger per commit.** No new hardware blocks; DECON stays on.

- **Default state.** `TRIG_CON` is masked between frames: write `MASK_DECON=1, HW_TRIG_EN=0`,
  as downstream does. Never touch `GLOBAL_CON`. DECON stays enabled, as the bootloader left it.
- **Arm.** In `gs_decon_request_locked()` (covers plane flips **and** DQE/LUT-only updates in
  `crtc_atomic_flush`, `:1068-1099`): OR `SHD_REG_UP_REQ`, clear a stale `INT_PEND` frame start,
  then unmask. Downstream also does `direct_on_off(1)` plus a global update request; our boot
  pipeline is already running, so a write of `SHD_REG_UP_REQ_GLOBAL` should be enough [I]. Test
  this.
- **Disarm.** In `gs_decon_fs_irq()`, when the request bits are clear (the flip latched) and no
  newer request is pending, mask the trigger. The frame already started continues; the mask
  only stops the next TE.
  - Alternatively mask in `gs_decon_fd_irq()`. That costs nothing extra; it is what PR #345 does.
  - Masking at frame start reproduces downstream's "mask after flip_done".
  - A request made after the latch re-arms in the same lock (`dc->lock`).
- **Vblank from TE, not from frames.**
  - Option 1, simplest: DECON's own TE interrupt, `DECON_INT_EN_EXTRA` (0x64) bit 16
    `INT_EN_TE_RISE` plus `DECON_INT_EN` bit 4 `INT_EN_EXTRA`, on the "extra" SPI 239 already in
    the binding (`D/cal_9845/regs-decon.h` lines for `INT_EN_EXTRA`/`DECON_INT_PEND_EXTRA`;
    `gs201.dtsi` decon0 `interrupt-names`). Enable it in `enable_vblank` and disable it in
    `disable_vblank`. Remove `drm_crtc_handle_vblank` from the FS handler, so a frame is not
    counted twice. It must be shown that TE edges keep interrupting while the trigger is masked
    [I/M]: watch `HW_TE_CNT` (0x38) and the new counter.
  - Option 2, downstream's: the TE pad `gpp0-3` as an EINT. The PERIC0 pin controller now exists
    (`K/arch/arm64/boot/dts/exynos/google/gs201-pinctrl.dtsi:213`, `gs201.dtsi:988`). Function
    0xF is the EINT/TE function that DECON taps (`O/DISPLAY-PLAN.md:136-149`).
  - Make vblank cheap to drop. Either give DRM a hardware counter (`get_vblank_counter` from
    `HW_TE_CNT` if it is free-running [M], with `drm_crtc_set_max_vblank_count`) and set
    `drm->vblank_disable_immediate = true`, or lower `drm.vblankoffdelay`. With the 5 s default,
    PR #345 still sent about 600 frames after each flip (section 1.6).
- **Timeouts.** Keep the 100 ms flip timeout. Every "wait for a frame done" (`set_rate`,
  `screen_off`, `park`) must either arm a frame first, or skip the wait when no frame is in
  flight. Use a "frame in flight" flag set at arm and cleared at frame done; PR #345 instead
  unmasks inside `gs_decon_wait_frame_done()`.
- **60/120 Hz switch.** Order:
  1. Floors up.
  2. If a frame is in flight, wait for frame done.
  3. DSIM `UNDERRUN_CTRL`/`CMD_TE_CTRL1`, then the panel set ending `F7 0F` (`gs-dsim-cmd.c`
     `gs_dsim_set_refresh_rate`).
  4. Floors down after it.

  Nothing needs a DECON frame between the steps, because the panel takes `F7 0F` at its next
  internal frame [I]. The mode-change commit itself carries the flip that sends the first frame.
- **Frame-done handling.** Count frames. Release the bandwidth floors after an idle hold (stock
  uses 50 ms; start at 100 ms) with a delayed work, never in the middle of a frame (section 2.4).
- **TE and DSIM.** Command packets (brightness, LHBM) go out between frames as before. With
  fewer frames there is more LP time, which is easier for DSIM's TE-protect timers. No change
  needed [I].
- **Console.** `fbdev=1` (the fbcon console) draws without commits. Keep the trigger unmasked
  while the fbdev client owns the CRTC, or rely on the fbdev-dma damage worker that turns writes
  into dirty commits (as PR #345's parameter text warns).
- **DQE (Codex's `gs-dqe.c`).** DQE and CGC shadow bits latch at frame start, just like windows
  (`dc->flip_mask |= GS_DQE_SHADOW/GS_CGC_SHADOW`, `gs-decon-main.c:650-662`). Any DQE update
  path must go through `gs_decon_request_locked()` so it re-arms the trigger. That is the only
  coupling: nothing in DQE needs a continuous frame stream unless Codex adds DQE dimming. If he
  does, use downstream's `keep_unmask` around dimming (`D/exynos_drm_decon.c:2068-2089`).
  **Coordinate this one rule; don't plan any DQE rewrite.**
- **Reference.** Upstream PR **derekross/linux-omamobile#345** (`idle_mask`, baldarn, open,
  "changes requested → addressed") implements a weaker version: mask on frame done only while
  vblank is off, unmask on `enable_vblank`. Reuse its lock layering (`dc->lock → vbl_lock →
  trig_lock`). The vblank must come from TE, so frames stop even while the compositor holds
  vblank.

**Step B: hibernation (later, needs real DPU/DSIM init).**

Stop DECON, put DSIM in ULPS, power down pd_dpu/pd_disp (with their DTZPC SMC). Then exit with
a full DSIM init and DECON init on the first commit, or on an early-wakeup "kick" from touch.

This needs the init code that gs-decon deliberately lacks today ("never stops DECON",
`gs-decon-main.c:23-24`; DISPLAY-PLAN D5.3 rule: stop DECON with `decon_reg_stop_perframe_dsi`
before any DPU power-off, or the APM watchdog resets the SoC).

Defer it until step A and DVFS are done; it is the bridge to SICD.

### 1.4 What the compositor must guarantee

- **Zero atomic commits on a static screen.** No periodic redraws: the clock ticks once a
  minute; DQE `pipeline.update()` (`S/src/phone.rs:284-286`) should commit only on a real change.
- **Don't hold vblank.** No `drmWaitVBlank` loops. Use page-flip events only after a commit.
  Send frame callbacks to clients only when it actually presents. Smithay's
  `GbmBufferedSurface` arms flip events per commit (`S/src/phone.rs:150-205`).
- A redraw without damage must not commit. A commit with identical FBs (cursor-less) still costs
  a frame with step A, so skip it.

### 1.5 Which side is at fault: counters

| Counter | Where |
|---|---|
| Commits/flips | gs-decon `stats` → `flips` (`/sys/bus/platform/devices/1c240000.display-controller/stats`); or `bpftrace -e 'kprobe:drm_mode_atomic_ioctl{@[comm]=count()} interval:s:10{print(@);clear(@);exit()}'` |
| DECON frames | `stats` → `frame_start`, `frame_done`, `frame_count` (HW `FRAME_COUNT` 0x04); `grep gs-decon /proc/interrupts` (fs/fd lines) |
| Vblank holders | `stats` (add `vblank_on`); trace `drm:drm_vblank_event` |
| GPU | `/sys/kernel/debug/dri/*/` panthor job counts; `/proc/<shell pid>/fdinfo/*` (`drm-engine-*`) |

Reading the counters:
- frames/s ≈ panel Hz and flips/s ≈ 0: **kernel** (the trigger stays unmasked). This is today's
  case: 60 vs about 0.2.
- frames/s ≈ flips/s ≫ 0: **compositor** (commits without damage). Trace with
  `CHEETAH_TRACE_FRAMES=1` (`S/src/phone.rs:142`).
- frames/s > flips/s after step A: vblank-off delay, the fbdev console or DQE re-arms. Check
  `idle_masks` / `trigger_masked`.

### 1.6 Evidence for the saving [V, measured by others]

derekross/omamobile#943 (baldarn, Pixel 7 Pro, 120 Hz static, MIF dynamic; PR #345 description):
- `idle_mask` 0→1: median 720-742 → 620-697 mA, **−0.13 to −0.30 W**.
- Frames fell from 4835 to 952-1843 per 40 s, the residue being the 5 s `vblankoffdelay`.
- 0 underruns, 0 flip timeouts.

The same issue reports "60 Hz vs 120 Hz static at 10 % brightness: 771.9 vs 767.6 mA, no
measurable benefit" (MIF pinned). So the frame stream matters mostly together with what it
holds up: MIF floors, DPU/DSIM activity and the DRAM traffic at 2028 MHz. Expect 0.07-0.15 W
from frames alone at our 60 Hz, and more once the floors become per-frame.

---

## 2. DVFS for MIF, INT, DISP and the rest

### 2.1 How the domains are exposed in our tree [V]

- **ACPM DVFS domains as clocks.** `K/drivers/clk/samsung/clk-acpm.c` registers 14 plain domain
  clocks for gs201 (the gs101 list: `mif int cpucl0-2 g3d g3dl2 tpu intcam tnr cam mfc disp bo`,
  `:85-100`), with `CLK_GET_RATE_NOCACHE` (`:220-229`), plus a paired `gpu` clock (index 14, G3D
  plus G3DL2, capped by `gs201_gpu_max_khz`). IDs: `K/include/dt-bindings/clock/google,gs201-acpm.h`.
- **Plain domain clocks round nothing.** `determine_rate = clk_determine_rate_noop`
  (`clk-acpm.c:313-317`). The clock core still clamps a request into `[min_rate, max_rate]`
  before `determine_rate` (`K/drivers/clk/clk.c:1640-1651`). So `clk_set_min_rate()` floors from
  consumers **do** hold against a devfreq `clk_set_rate()`, and dropping a floor re-applies the
  last `req_rate`.
  - Consequence: a clock nobody ever `clk_set_rate()`s (DISP, INT) returns to its boot rate when
    a floor goes away (`req_rate` = rate at registration).
- **MIF devfreq exists but is off.** `K/drivers/devfreq/gs201-mif-devfreq.c` (commit
  `000481d91f`, upstream linux-omamobile PR #279, merged for panther).
  - Own governor: CPU clusters vote by frequency only when ≥40 % busy, the GPU votes by clock
    while powered; 50 ms poll, 200 ms down-hold.
  - It is **not built** (`.config:9967`), and `&mif` is disabled with OPPs **1352-2028 only**
    (`gs201.dtsi:843-871`).
  - Cheetah enable: linux-omamobile **PR #344** (open; measured −52 mA / −0.20 W screen-off and
    −0.13 W screen-on for 2028→1352, 5.5 h soak, 97 % at 1352).
- **gs-decon.** Floors MIF 1352 and DISP 310 at >60 Hz (`gs-decon-main.c:160-167,735-761`). It
  also *resets* MIF to its probe rate (2028) on leaving 120 Hz (`:751-756`). Once devfreq exists
  that write fights the governor and must go.
- (2026-12-22: INT reads 200 MHz after boot, not 533, see [touch-latency.md](touch-latency.md).)
- **Nothing scales INT, DISP, INTCAM, CAM, TNR, MFC or BO.** Boot levels: INT 533, DISP 400,
  INTCAM/CAM/TNR 67, MFC 100, BO 95 (`O/ACPM-PLAN.md:117-131`). Stock idles at INT 200 (min 100),
  DISP 134, BO 95, CAM 67, MFC 100. Only **INT and DISP** differ.

### 2.2 Downstream [V from STOCK-DT and D/]

- **`exynos-devfreq` nodes** for MIF/INT/INTCAM/DISP/CAM/TNR/MFC/BO (`STOCK-DT:14857-15010`). The
  MIF node:
  - `dfs_id 0xb040000`, `use_acpm`, `governor 0` (interactive), `use_alt_dvfs` with
    `um_list` = 10 bus utilisation monitors at 0x1e11..0x1e1a0000 (PPMU-like counters);
    `target_load 60/10/40`, `hispeed_freq 1352000`, `min_sample_time 20`,
    `hold_sample_time 60` ms.
  - `freq_info = <421000 421000 421000 421000 3172000 1014000>` (min 421, max 3172, reboot 1014);
    `boot_info = <60 2730000>` (2730 MHz for the first 60 s).
  - `mif_int_map` = 3172→533, 2730→465, 2028→332, 1716→267, 1352→200, 1014→155, 546→100 (MHz).
- **INT** has `freq_info` min 100, max 533 and `bts_update=false`. **DISP** has min 134, max 664.
- **Votes come through `exynos_pm_qos` classes.**
  - Display: `dpu_bts_init()` adds `PM_QOS_BUS_THROUGHPUT` (MIF), `PM_QOS_DEVICE_THROUGHPUT`
    (INT) and `PM_QOS_DISPLAY_THROUGHPUT` (DISP) requests (`D/exynos_drm_bts.c:1098-1103`).
  - Per commit, `dpu_bts_calc_bw()` sums each window's read BW, `w*h*Bpp*fps` with
    compression/rotation factors (`:784-893`). The DISP clock is the resolution clock
    `w*h*fps*1.1/ppc` (ppc 2, `bus_width 16`, `bus_util 65 %`, `STOCK-DT` decon0).
  - Raising happens before the shadow update, lowering after it (`:973-1029`). Everything goes
    to 0 in hibernation (`:1031-1055`).
  - MIF/INT bandwidth goes to the SoC `bts` driver (`bts_update_bw`), which also programs bus QoS
    and urgency for the real-time DPU master. That driver is not in our tree.
  - Wi-Fi PCIe holds INT ≥ 200 MHz while active (`pcie-pm-qos-int = <0x30d40>`,
    `STOCK-DT:12074,12130`).
- **Stock resolution is FHD+:** `persist.vendor.display.primary.boot_config 1080x2340@120`
  (`getprop`). The S6E3HC4's 1080x2340 modes use DSC slice height 78
  (`D/panel/panel-samsung-s6e3hc4.c:1450-1470`). Under load, stock DPU traffic is 56 % of our WQHD.

### 2.3 Minimal, correct design for us

1. **Build and enable MIF devfreq** (PR #344 plus `CONFIG_ARM_GS201_MIF_DEVFREQ=y` or `=m` in
   `nix/pkgs/nixos-kernel.config`). Delete gs-decon's `mif_rest` reset (`:751-756`); devfreq owns
   `req_rate`. Keep gs-decon's floors.
2. **Couple INT to MIF** inside the same driver: after a MIF change, `clk_set_rate(int,
   map(mif))` with stock's `mif_int_map`. Raise INT before raising MIF, lower it after. Use a
   paired clock like `gs201_gpu_pairs` (`clk-acpm.c:146-213`), or a DT table on the `mif` node.
   That is one more clock in the binding (`int`).
3. **Make the display floors per-frame** (needs §1.3 step A).
   - Raise before arming: MIF floor, DISP rate (267 MHz at 60 Hz, 310 at 120). The 60 Hz figure
     is the resolution clock 1440·3120·60·1.1/2 = 148 MHz, which rounds up to the 267 level; at
     120 Hz it is 297 → 310.
   - Hold until 100 ms after the last frame done. Then drop the MIF floor and set DISP to 134.
   - gs-decon owns DISP outright with `clk_set_rate`, because nothing else uses it.
4. **Extend the MIF OPP table down** to 421/546/676/845/1014. Do it only after 3; otherwise
   continuous scanout needs 1352 (PR #279: "1352 MHz, the lowest level I measured with the panel
   running cleanly at 60 Hz").
5. **Pick the display MIF floors empirically** (DISPLAY-PLAN D5c procedure), with full-screen
   motion, at each level from 845 up. Keep the lowest clean level plus one.
   - Bandwidth to cover: WQHD XRGB/10-bit is 4 B/px, so 1.08 GB/s at 60 and 2.16 GB/s at 120.
     Peak DRAM BW scales about linearly with MIF: 3172 MHz is about 51 GB/s on 4×16-bit LPDDR5
     [I], so 421 MHz is about 6.8 GB/s.
   - The limit is latency and QoS, not average BW, because we have no `bts` QoS programming
     [I]. Hence the sweep.
   - **Answer to "does 120 Hz need 1352?":** only *while frames are being sent*, and maybe not
     even then (stock runs 1014-1716 under a 120 fps app with the GPU busy). With frames on
     change the static floor is irrelevant: stock idles at 421 with the panel lit because DECON
     is hibernated and its votes are 0.
6. **Later, mainline-proper.**
   - An interconnect provider on the `mif` node (`icc_set_bw(avg, peak)`): gs-decon votes
     `w*h*Bpp*fps*planes`, gs201-mfc votes per stream, camera per pipeline. The provider maps BW
     to MIF/INT OPPs.
   - The CPU/GPU heuristic governor stays as the devfreq part. Alternatively consumers use
     `dev_pm_qos` min-frequency requests on the devfreq device.
   - The clk floor is an acceptable first step.
7. **Leave INTCAM/CAM/TNR/MFC/BO alone**; they already sit at their minimum. MFC should vote
   when decoding (gs201-mfc has `clocks = <&acpm_ipc GS201_CLK_ACPM_DVFS_MFC>`,
   `gs201.dtsi:2068-2071`).

### 2.4 Risks

- **Underrun** (horizontal flashing lines).
  - Detect it in software: DSIM `INTSRC` bit 19 `UNDER_RUN` (`D/cal_9845/regs-dsim.h`;
    `O/DISPLAY-PLAN.md:660-668`), and DECON `DECON_INT_PEND_EXTRA` `TIME_OUT`/
    `RESOURCE_CONFLICT`.
  - Expose an underrun counter in `stats`: gs-dsim-cmd reads `INTSRC` at frame done through a new
    `gs_dsim` call.
  - Stock "recovery" exists (`D/exynos_drm_recovery.c`); we just log it and raise the floor.
- **DVFS latency through ACPM.** Upstream `exynos-acpm-dvfs.c` waits for the reply on every
  message; stock fires MIF/INT/CPU requests without waiting (`O/ACPM-PLAN.md:93-100`). Measure
  with `trace-cmd record -e clk:clk_set_rate -e clk:clk_set_rate_complete`.
  - A DRAM frequency switch stalls traffic briefly [I]. Hence: raise *before* unmasking
    (synchronous, the first frame after idle is delayed by that latency, likely 0.1-1 ms [M]);
    never lower while a frame is in flight.
- **Reboot/kexec at a low MIF.** The driver's `.shutdown` restores the boot rate (PR #279
  review); `sysrq b` from 1352 was shown safe. Repeat from 421 before shipping.
- **Thermal and boot.** Stock boosts MIF to 2730 for the first 60 s; nothing requires that of us.

---

## 3. GPU runtime PM

### 3.1 What "the secure SMC to restore G3D power" is [V]

From `O/GPU-PLAN.md:133-186` (Google `pmucal_local.c`, `flexpmu_cal_local_gs201.h`,
`exynos-pd_el3.c`):
- `pd_g3d`: PMU `0x18061e00`, `cal_id 0xB1380007`, `need_smc 0x27F10204`. Its child
  `pd_embedded_g3d` (cores) is at `0x18062000`. Stock: `STOCK-DT:7249-7271`.
- **Power on:**
  1. PMU `G3D_CONFIGURATION` bit 0 through the secure register SMC `0x82000504` (the PMU regmap,
     `tensor_sec_reg_write`).
  2. **DTZPC restore SMC** `SMC_CMD_PREPARE_PD_ONOFF 0x82000410` (`EXYNOS_WAKEUP_PD_DOWN`,
     address `D_TZPC_G3D+0x204`, `RUNTIME_PM_TZPC_GROUP 2`).
  3. Restore CMU_G3D (PLL_CON, mux/div, QCH, `CONTROLLER_OPTION`) and SYSREG_G3D.
  4. Power on the embedded (cores) domain.
- **Power off** is the reverse, with the DTZPC save SMC and `CONTROLLER_OPTION` bit 24 cleared.
- **Rails** BUCK2S/BUCK8S/LDO1S follow the PD through PWREN (`GPU-PLAN.md:188-213`). So PD off
  removes G3D leakage entirely.
- **Our tree already has the SMC path.** `exynos-pm-domains.c` (André Draszik's gs101 series,
  commits `4cec459067`, `7a1b44c2ee`, `7ccf80e048`) issues `0x82000410` around power changes
  when the PD node has `samsung,dtzpc` (`:25-66,179-196,206-232`). It marks the domain
  always-on if the firmware answers `-ENOENT`.
  - Upstream status: only the bindings from v8 were applied (search: "[PATCH v8 00/10]
    pmdomain: samsung: add support for Google GS101", linux-arm-kernel 2026/03).
- **Not there:** gs201 PD nodes; a **CMU_G3D clock driver** for the context save/restore
  (`clk-exynos-arm64.c` already does runtime-PM save/restore of `suspend_regs` for a CMU with
  `power-domains`, `:198,319-365`); and the `CONTROLLER_OPTION` pre-off write.

### 3.2 Two steps

**G-A: let panthor runtime-suspend with no PD (cheap) [I/M].**
- With no `power-domains`, panthor's suspend halts the MCU, powers off L2 through GPU registers,
  stops devfreq and disables `core` (an ACPM clock with no gate op, so a no-op). Autosuspend is
  50 ms (`K/drivers/gpu/drm/panthor/panthor_device.c:296,555,606`).
- G3D stays powered and clocked at 151 MHz, so **no SMC is involved**. Omamobile's warning
  applies only to a PD that powers off.
- Our notes: it already ran suspended for 490 s under Phosh and resumed fine
  (`notes/NOTES.md:368-370`).
- Saving: MCU and L2 clocks, maybe 5-30 mW [M]. CSF firmware already powers shader cores off
  when idle.
- Change: drop the udev rule (`nix/nixos/hardware.nix:95`). Watch for "Failed to boot MCU" on
  resume and for job timeouts.

**G-B: real G3D power-off.**
- Add gs201 PMU PD children `pd_g3d@1e00` (`samsung,dtzpc = <&dtzpc_g3d>` at 0x27f10000) and
  `pd_embedded_g3d@2000` (`power-domains = <&pd_g3d>`), as in the gs101 binding example.
- Add a CMU_G3D driver: gates plus read-only PLLs, with `power-domains = <&pd_g3d>` and
  `suspend_regs` covering the PLL/mux/div/QCH and `CONTROLLER_OPTION` lists from
  `flexpmu_cal_local_gs201.h:443-522`.
- Panthor gets `power-domains = <&pd_g3d>, <&pd_embedded_g3d>` (its list attach supports 2-5,
  `GPU-PLAN.md` §3.1).
- On resume, re-send the ACPM G3D rate (the PLL comes back at reset values [I]). Never call ACPM
  G3D DVFS while the domain is off (panthor devfreq is suspended first [V]).
- **Risks:**
  - An SError or a hang if anything touches G3D/CMU_G3D while it is off. A `/dev/mem` read of
    PMU G3D already crashed the phone (`GPU-PLAN.md:31-41`).
  - The S2MPU for G3D is always-on, outside the domain.
  - ACPM may expect the kernel's pmucal sequence [I].
- **Expected saving:** 30-100 mW [M], the leakage of a 7-core G710 at ~0.6 V and 50 °C. Measure
  first with ODPM `S2S_VDD_G3D`/`S8S_VDD_G3D_L2` on Android (section 5.0).

---

## 4. Other idle gaps and how to measure them

| Item | State [V/I] | Measure | Fix |
|---|---|---|---|
| **Wi-Fi PCIe L1.2** | gs201 PCIe advertises L1SS only "when CLKREQ# is wired" (`K/drivers/pci/controller/dwc/pcie-gs201.c:105-114,416-458`, commit `21c80b228d`); the mainline DT default enables L0s+L1 only, no L1SS (`K/drivers/pci/pcie/aspm.c:885-910`; [Helgaas, "Enable only L0s and L1 for devicetree platforms"](https://www.mail-archive.com/linuxppc-dev@lists.ozlabs.org/msg246247.html)); stock `use-l1ss` (`STOCK-DT:12082,12136`) | `lspci -vvv -s 0001:01:00.0 \| grep -E 'LnkCtl:\|L1SubCtl1'`; `cat /sys/bus/pci/devices/*/link/{l1_aspm,l1_1_aspm,l1_2_aspm}` | `echo 1 > .../link/l1_2_aspm` (A/B), then a DT/driver default |
| **Wi-Fi power save** | Omamobile: on/off made no difference (#943) | `iw dev wlp1s0 get power_save`; `iw dev wlp1s0 station dump` | NM `wifi.powersave=3`; brcmfmac PM_MAX; DTIM/listen interval |
| Wi-Fi off entirely | −0.2 W (user) | — | the real target is L1.2 plus PM; Android's Wi-Fi idle is ~10-30 mW [I] |
| **Unused PDs** | none described for gs201; `pd_ignore_unused` (`gs201-cheetah.dts:37`) | after the change: `cat /sys/kernel/debug/pm_genpd/pm_genpd_summary` | gs201 PD nodes (`google,gs101-pd`) for TPU, AUR, BO, G2D, the camera chain and MFC; DT-disabled ones get powered off at sync_state (gs101 precedent: linux-omamobile PR #9, ~45 mA). Every domain with a Linux user (MFC, CSIS, AoC, HSI) needs its consumers' `power-domains` first. Never DPU/DISP until §1.3 step B. |
| **UFS** | software Hibern8 on clock gating (`UFSHCD_CAP_HIBERN8_WITH_CLK_GATING`); auto-hibern8 marked broken, as in the vendor driver (`K/drivers/ufs/host/ufs-exynos.c:237-290,2545-2569`) | `cat /sys/bus/platform/devices/*ufs*/clkgate_enable clkgate_delay_ms`; UFS lines in `/proc/interrupts` per second when idle | lower `clkgate_delay_ms` (default 150) if UFS IRQs persist; find the writers with `iotop`/`blktrace` |
| **DSIM ULPS/DPHY** | link stays in LP-11 between frames (non-continuous clock, `MIPI_DSI_CLOCK_NON_CONTINUOUS` in stock modes, `D/panel/...s6e3hc4.c:1360`); ULPS needs a DSIM re-init (`D/exynos_drm_dsim.c:256-287`) | DSIM `DPHY_STATUS` 0x1c (`ULPS_CLK` bit 9, data bits 7:4) | §1.3 step B |
| **SICD / CPD** | stock cpupm (`STOCK-DT:2603-2650`); ours: per-core C2 only | Android: `acpm_stats` (`google,power-stats`, `STOCK-DT:12981`) residencies [I path] | later, after DSIM ULPS (SICD needs idle IPs) |
| **AoC** | the AoC stack loads from Omamobile's services; `com.google.usf` is a top wakeup source (#943) | `cat /sys/class/wakeup/*/{name,event_count}`; wake/s with the screen off | non-wakeup sensor channels, pause sensors on blank (`O/AOC-PLAN.md`) |
| **USB PHY / OTG** | KM003C on OTG means VBUS boost on [I] | compare with the gauge in `force-discharge` and nothing attached | measure without OTG |
| **Temperature** | 51-55 °C vs 40 °C | `/sys/class/thermal/thermal_zone*/temp` | follows 1-5 |
| **Panel resolution** | stock is FHD+ 1080x2340 (`getprop`) | — | optional later: FHD modes (DSC slice 78) save DPU/DSI/GPU energy *under load* only |

---

## 5. Plan: ordered, with savings and on-phone checks

### 5.0 Measurement harness (do first, no kernel change)

- **Battery-side power.**
  - `echo force-discharge > /sys/class/power_supply/max77759-charger/charge_behaviour` (supported,
    `K/drivers/power/supply/max77759_charger.c:609-620,705-715,750-752`).
  - Sample `/sys/class/power_supply/max170xx_battery/{current_now,voltage_now}` at 1 Hz for 120 s
    per arm, ABAB with ≥4 arms. Restore with `echo auto`.
  - The KM003C only on the cable side; no OTG.
- **Snapshot before and after each arm:**
  - `cat /sys/bus/platform/devices/1c240000.display-controller/stats`
  - `grep -E 'gs-decon|dsi|ufs|pcie|wlan|brcm' /proc/interrupts`
  - `cat /sys/kernel/debug/clk/{mif,int,disp,gpu}/clk_rate` (or `clk_summary`)
  - `cat /sys/class/devfreq/*/cur_freq /sys/class/devfreq/*/trans_stat`
  - `cat /sys/devices/platform/soc@0/28000000.gpu/power/{runtime_status,runtime_suspended_time}`
  - the thermal zones
- **Android reference while it is booted (when adb is allowed again):** ODPM per-rail energy
  through `dumpsys android.hardware.power.stats.IPowerStats/default`, or
  `/sys/bus/iio/devices/iio:device*/energy_value` [I path].
  - Rails of interest: MIF/INT/DISP/G3D/VDD2H/VDDQ/display/Wi-Fi.
  - Also read the MIF devfreq `time_in_state` on Android [I path].
  - That turns every estimate below into a measured target.
- **Later on Linux:** port the S2MPG12/13 ODPM hwmon (linux-omarchy-mobile PR #278, panther
  only) with cheetah's channel map.

### 5.1 Steps

| Step | Change | Expected | Verify |
|---|---|---|---|
| **1** | Build `ARM_GS201_MIF_DEVFREQ`, enable `&mif` (PR #344), delete gs-decon's `mif_rest` reset | **−0.15 to −0.20 W** both states | `cat /sys/class/devfreq/memory-controller/{governor,cur_freq,trans_stat}`; `cat /sys/kernel/debug/clk/mif/clk_rate` = 1352000000 idle; no DSIM underrun (`devmem` read of `0x1c2c0050` bit 19, or the new counter) |
| **2** | gs-decon frames on change: trigger per commit, TE-rise vblank, cheap vblank-off, underrun/arm counters in `stats` (§1.3 A) | −0.07 to −0.15 W screen on (at 60 Hz) | static: `frame_start` delta ≈ `flips` delta ≈ 0 over 60 s; scrolling: `flip_timeouts=0`, `flips_late` low, `flip_latency_us_max` ≤ 1 frame + TE; vblank delivery 60/120 Hz while held (trace `drm:drm_vblank_event`); fingerprint LHBM, brightness, rate switch, `screen_off=2`, suspend cycles all work |
| **3** | Per-frame display floors (MIF, DISP 134 idle / 267 / 310), INT coupled to MIF, MIF OPPs down to 421; the D5c sweep for the floors | **−0.15 to −0.30 W** both states (MIF 1352→421-546, INT 533→100-200, DISP 400→134) | `clk_rate` of mif/int/disp at idle = 421/100-200/134 MHz; ftrace `clk_set_rate` latency; full-screen motion at 120 Hz 5 min: underrun counter 0 |
| **4** | Wi-Fi: L1.2 (sysfs A/B, then the default), `power_save on` | −0.05 to −0.15 W | `lspci -vvv` L1SubCtl1 shows `L1.2+`; idle `pcie` IRQ rate; iperf and ssh latency sane |
| **5** | gs201 PD nodes, unused domains off (TPU, AUR, BO, G2D first; then camera/MFC with consumers wired) | −0.05 to −0.17 W both | `pm_genpd_summary` shows them off; camera/MFC still work after their PD is wired |
| **6** | GPU G-A: drop `power/control=on` | −0.005 to −0.03 W | `runtime_status` suspended on a static screen; `runtime_suspended_time` grows; no panthor errors in dmesg after 100 resume cycles |
| **7** | GPU G-B: CMU_G3D driver, pd_g3d with DTZPC, panthor `power-domains` | −0.03 to −0.10 W | `pm_genpd_summary` pd_g3d off; glmark2 after 1000 suspend/resume cycles; MIF GPU vote still follows (`gs201_mif_gpu_khz`) |
| **8** | Panel auto/idle 10 Hz with early exit (§6) | 0 to −0.05 W [M] | panel debugfs `drive` registers (`0xBD`) show auto; first-frame latency after 2 s idle ≤ 1 TE (`flip_latency_us`) |
| **9** | Compositor timing protocols and rate policy (§6.4) | indirect (lower average Hz, fewer commits) | `stats` flips/s, GPU jobs/s for a video at 30/60 fps |
| **10** | DECON hibernation, DSIM ULPS, pd_dpu/disp off, then SICD | −0.02 to −0.10 W (plus SICD) [M] | `DPHY_STATUS` ULPS bits; genpd shows dpu off; no APM watchdog reset over 1000 cycles |

Total if the estimates hold: about 0.6-1.2 W screen on, about 0.4-0.8 W screen off. That is the
whole gap to Android.

---

## 6. Adaptive refresh on this LTPO command-mode panel

### 6.1 Downstream S6E3HC4 idle handling [V, `D/panel/panel-samsung-s6e3hc4.c` + `panel-samsung-drv.c`]

- **Modes.** `1440x3120x60` has `idle_mode = IDLE_MODE_ON_SELF_REFRESH`; `1440x3120x120` has
  `IDLE_MODE_ON_INACTIVITY`. The same applies to the 1080x2340 pair (`:1337-1470`). Refresh range
  is 10/30/60/120 (`:1333`); LP (AOD) is 10/30 (`:1337`).
- **Knobs** (sysfs on `primary-panel`, `panel-samsung-drv.c:1665-1801,2294-2297`):
  - `panel_idle`: default on when the panel has `set_self_refresh` (`:5768`). Stock toggles it
    with `graphics.display.kernel_idle_timer.enabled` (`DEV/device-pantah/conf/init.cheetah.rc:22-27`).
  - `min_vrefresh`: default 0, which means the 10 Hz idle (`:260-285`, rounds to 10/30/60). HWC
    sets it from throttle requests (`HWC/libhwc2.1/libmaindisplay/ExynosPrimaryDisplay.cpp:1430-1462`),
    1 Hz in doze through VRR (`ExynosPrimaryDisplay.h:213`).
  - `idle_delay_ms`: no auto mode until that long after the last mode set or self-refresh
    (`is_auto_mode_allowed`, `:244-258`; `panel_idle_queue_delayed_work`, `drv.c:1601-1661`). HWC
    sets it as the max over requesters (`ExynosPrimaryDisplay.cpp:1250-1281`).
  - `panel_need_handle_idle_exit`: set by HWC when layers can't take 120 Hz pacing
    (`ExynosPrimaryDisplay.cpp:1284-1320`).
- **120 Hz mode (`ON_INACTIVITY`).** The panel runs in **auto mode** (`FEAT_FRAME_AUTO`) with
  `idle_vrefresh` 10 Hz and **early exit plus fixed TE** (`update_refresh_mode`, `:524-552`).
  - The DDIC itself lowers its refresh to 10 Hz after about 2 frames without new data
    (`EARLY_EXIT_THRESHOLD_US 17000`, `:1131-1135`).
  - **TE stays at 120 Hz** (fixed TE `B9 51`), so DECON's trigger timing never changes.
  - A new frame early-exits the long frame, so the first update after idle comes within one
    120 Hz TE. No stutter.
- **60 Hz mode (`ON_SELF_REFRESH`).** Manual 60 Hz, changeable TE (`B9 04`), no early exit,
  while active.
  - When DECON hibernates (DRM self-refresh), `s6e3hc4_set_self_refresh(true)` switches to auto
    10 Hz with early exit and fixed TE (`:596-662`). It emits a uevent
    `PANEL_IDLE_ENTER=0,60,120` for HWC (`:577-594`).
  - On exit it returns to manual 60. If `panel_need_handle_idle_exit` is set it **waits one
    vblank**, because TE may still run at 120 Hz after the exit and the DPU config for 60 Hz
    would underrun (`:642-660`).
  - `s6e3hc4_atomic_check` raises the mode clock to the 120 Hz rate on self-refresh exit, so
    BTS/DISP clocks cover 120 Hz pacing for that frame, and restores it next commit (`:665-712`).
- **Per commit** (`commit_done` → `s6e3hc4_update_idle_state`, `:1147-1196`).
  - If ≥17 ms passed since the last commit: with `idle_delay_ms` set, switch auto off (manual)
    so the panel doesn't drop too fast, and let the idle work re-enable it later. With
    `force_changeable_te`, send `F0 5A 5A; F7 0F; F0 A5 A5` to force an early exit.
  - Timestamps come from `last_commit_ts` (`drv.c:2776-2780`).
- **DCS for auto mode** (`set_panel_feat`, `:287-505`), HS (non-NS), non-HBM:
  - Fixed TE: `B9 51`.
  - Early exit on: `BD 21 01 83 03 03`.
  - `B0 00 1E BD; BD 00 00 00 02 00 06 00 16`.
  - Auto: `B0 00 0C BD; BD 00 00; B0 00 12 BD; BD 00 00 16 00 06 01` (10 Hz idle) or
    `... 06 00 04 01` (30 Hz) or `BD 00 00 02 00 00 00` (60 Hz idle); then `BD 23`.
  - Manual instead: `BD 21; 60 <00|01|02|03>` for 120/60/30/10.
  - Always ends with `F7 0F` (freq update) and `F0 A5 A5`.
  - Our `s6e3hc4_write_rate()` sends only the manual branch (`K/.../panel-samsung-s6e3hc4.c:321-396`).
- **TE in idle.** Fixed TE means TE keeps 120 Hz while the panel refreshes at 10 Hz; changeable
  TE would follow the 10 Hz. So a command-mode host that waits on TE must use fixed TE in idle,
  or the first frame waits up to 100 ms.
- **LP/AOD:** 10/30 Hz with its own `lp_low/high` sets and auto 10 Hz (`:144-166,861-945`).
- **Interaction with DECON.** Auto mode only helps when DECON stops sending frames: a frame on
  every TE keeps the DDIC at its peak rate. Stock reaches 10 Hz on a static screen because the
  trigger is masked and DECON hibernates.

### 6.2 What 10 Hz would buy us

- **[M].** The DDIC and gate-driver toggling, from 60/120 down to 10 Hz. Omamobile saw no
  difference between 60 and 120 Hz static (#943), so expect tens of mW at most.
- The bigger value is that static content costs the same in "120 Hz mode" as in "60 Hz mode".
  The compositor can then stay at 120 Hz during intermittent interaction with no penalty.

### 6.3 The right split

**Kernel: transparent auto-idle.**
- Do it in the panel driver plus gs-decon, with no UAPI beyond optional sysfs. Mirror stock's 120
  Hz `ON_INACTIVITY` model for **both** our modes:
  - Whenever auto-idle is allowed, program auto mode with `idle_vrefresh` 10, early exit and fixed
    TE (120 Hz TE).
  - gs-decon keeps the trigger masked between commits (§1.3 A), so the panel idles on its own.
  - Frames resume at the next TE after a commit, with nothing to do at idle exit.
- Because TE is fixed at 120 Hz in auto mode, the 60 Hz KMS mode then means "DECON frames are
  paced at most every other TE".
  - Simplest: while auto-idle is on, keep the DSIM timers at the 120 Hz values and let the
    compositor's 60 Hz pacing come from vblank counting [I].
  - Or follow stock exactly: in 60 Hz mode use manual 60 while frames flow, and enter auto only
    after an idle period (e.g. 50-100 ms after the last frame done, the same timer that drops the
    floors).
  - Exit is implicit on the next commit: write manual 60 first, then arm. Keep MIF/DISP floors
    at 120 Hz levels for the first frame after idle, as stock's clock hack does, instead of
    waiting a vblank.
- Expose `panel_idle` (on/off) and `min_idle_hz` (10/30/60, 0 = off) as panel sysfs for
  debugging and for policy (e.g. 30 Hz floor during video calls).
- HBM disables auto mode, as stock does (`is_auto_mode_allowed`); so does LHBM (fingerprint).

**Compositor: owns the peak rate.**
- Cheetah Shell already switches 120 Hz while interacting and 60 Hz after 2 s idle
  (`S/src/phone.rs:271-313`). gs-decon does it as a seamless mode change with no modeset
  (`gs-decon-main.c:1016-1065`).
- With kernel auto-idle the 2 s fallback to 60 Hz no longer saves anything on a *static* screen.
  It still saves during continuous low-rate content: video at 24/30/60 fps should run in the 60
  Hz mode, not 120 with 2:1 repeats.
- Proposed policy:
  - 120 Hz while touch, scroll or animation is active.
  - Content-matched otherwise: 60 Hz when any visible surface presents at ≤60 fps, or declares
    `wp_content_type_v1` = video/game.
  - Let the panel's own idle handle static.
- **Next protocols.** Smithay 0.7 vendored in `S/.deps/smithay/src/wayland/` has
  `commit_timing`, `fifo` and `content_type` modules [V]; the shell registers none of them yet
  (no `delegate_*`, `S/src/server.rs:1001-1009`, `S/src/protocols.rs:61-73`).
  - `wp_fifo_v1` and `wp_commit_timing_v1` let clients (Mesa WSI, mpv, browsers) pace without
    busy frame callbacks, and tell the compositor the content rate.
  - `wp_presentation` is already wired (`feedback.presented` with `Refresh::fixed`). Once
    auto-idle runs, report `Refresh::fixed` at the current mode rate. TE stays fixed, so vblank
    timestamps remain regular.
- VRR proper (`VRR_ENABLED`, variable TE): not worth it on this panel. Command mode plus fixed TE
  plus frames on change already gives "present at any multiple of the 120 Hz TE", which is what
  a compositor needs.

### 6.4 Plan entries

These are step 8 (kernel auto-idle) and step 9 (compositor) in §5.1.

- **Kernel (8):**
  - In the panel driver: an auto-mode branch of `s6e3hc4_write_rate()` (the DCS above), plus a
    `set_idle(bool)` hook that gs-decon calls from its idle timer and before arming the first
    frame after idle (60 Hz mode). 120 Hz mode stays in auto with early exit permanently.
  - Verify:
    - Panel debugfs status (`K/.../panel-samsung-s6e3hc4.c:169-170` dumps `0xBD`) shows the auto
      bytes.
    - The `HW_TE_CNT` rate stays 120/s; DECON `frame_start` is 0/s.
    - First-flip latency after idle stays ≤ about 9 ms (`stats flip_latency_us_max`).
    - No flicker or brightness shift at the 10↔120 transitions, checked by eye at low brightness
      where LTPO gamma shifts show.
    - Battery A/B (static, 120 Hz mode): auto-idle on vs off.
- **Compositor (9):**
  - Content-type / fifo / commit-timing delegates.
  - A per-output "content rate" estimate from presented client frames; the 60/120 policy above.
  - Keep "no commit without damage".
  - Verify: `stats` flips/s equals the video fps; refresh_hz = 60 during playback; GPU jobs/s
    equal the fps; power A/B for a 30 fps video, 60 vs 120.

---

## Sources (external)

- linux-omamobile PR #345 (`gs-decon` `idle_mask`): https://github.com/derekross/linux-omamobile/pull/345
- linux-omamobile PR #344 (cheetah MIF devfreq): https://github.com/derekross/linux-omamobile/pull/344
- linux-omamobile PR #279 (gs201 MIF devfreq driver): https://github.com/derekross/linux-omamobile/pull/279
- linux-omamobile PR #9 (gs101 PDs off, MIF 1014): https://github.com/derekross/linux-omamobile/pull/9
- omamobile issue #943 (cheetah power baselines, A/B tables): https://github.com/derekross/omamobile/issues/943
- linux-omarchy-mobile PR #278 (S2MPG12/13 ODPM hwmon): https://github.com/derekross/linux-omarchy-mobile/pull/278
- DT ASPM default limited to L0s+L1: https://www.mail-archive.com/linuxppc-dev@lists.ozlabs.org/msg246247.html ; original series https://lkml.org/lkml/2025/10/14/1592
- GS101 pmdomain series v8: https://ratatoskr.run/lkml/2026/03/3466722/t
- Google display driver: https://android.googlesource.com/kernel/google-modules/display (local copy `D/`)
