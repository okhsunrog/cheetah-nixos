# Idle power: MIF DVFS, frames on change, per-frame clock floors

Date: 2026-12-13. Implements steps 1-3 of `docs/idle-power-research.md` §5.1 (and §1.3 step A,
§2.3 items 1, 3 and 4). Nothing here has run on the phone yet: it is built and checked on the
laptop only (W=1 clean in tree and out of tree, checkpatch clean, every commit builds, the DT
overlay applies).

Out of scope, not touched: GPU power domains, Wi-Fi, panel LTPO auto mode, DECON hibernation,
INT scaling (see §6), `gs-dqe.c`.

## 1. What changed

### 1.1 Kernel: branch `idle-power` (worktree `kernel/wt-idle`, on `cheetah-7.3.8` at `011f528ca8`)

| Commit | What |
|---|---|
| `93a6be7989` gs-decon: floor MIF at 60 Hz, leave its rate to devfreq | The floors become parameters `mif_floor_khz` / `disp_floor_khz` (60 Hz, 120 Hz). On gs201 they now apply at 60 Hz too (MIF 1352, DISP 267 MHz), because MIF devfreq can go below what continuous 60 Hz scanout needs. The `mif_rest` reset to the probe rate (2028 MHz) when leaving 120 Hz is gone; devfreq owns MIF's rate. gs101/G3/G4 keep floors at 120 Hz only. |
| `1017448c97` gs-dsim-cmd: report link underruns | `gs_dsim_take_underrun()`: test-and-clear DSIM INTSRC bit 19 (UNDER_RUN). New exported symbol, so **gs-dsim-cmd.ko must be rebuilt together with gs-decon.ko** (§3). |
| `ec61817ab0` gs-decon: send frames only on change on gs201 | §1.2. Parameters `frames`, `vblank_off_ms`. New `stats` lines. |
| `4a2619812e` gs-decon: hold the clock floors only while frames go out | §1.3. Parameters `frame_floors`, `floor_hold_ms`, `disp_idle_khz`. |
| `0d4aae055b` gs201-mif-devfreq: report the rate the floors leave | `target()` reports the rate clamped to the consumers' `clk_set_min_rate()` floors (`clk_round_rate()`, no firmware call), so `cur_freq`/`trans_stat` show 1352 MHz while gs-decon holds MIF there, not the governor's 421. Governor unchanged. |
| `2bf5685b17` gs-decon: dirty framebuffers for the console | gs201 creates FBs with `drm_gem_fb_create_with_dirty`: the fbdev console (`gs_decon fbdev=1` is set in `nixos/configuration.nix`) gets a shadow buffer and turns its damage into DIRTYFB commits (≤ 20/s), so it works with frames on change. Compositors are unaffected (they flip with commits; DIRTYFB on an FB not on the plane commits nothing). |

| `421e95a656` gs-decon: close races around frames on change | Found in an independent review: TE interrupt under `dc->lock` (no stale vblank time on a flip completed on another CPU); INT_PEND_EXTRA re-read after the clear; TE storm → TE off and frames for a vblank user; vblank never without a source (also `frames=0` set at runtime with the trigger masked); frame-done count sampled with the idle state (no 50 ms false wait); park / wake frame raise floors and request under `floor_lock`; CRTC enable raises floors before vblank on; a failed takeover leaves the trigger running. |
| `b2e4a498f9` gs-decon: put MIF back on SoCs without MIF devfreq | gs101 (raven runs MIF at 1014) gets its probe-rate reset back; only gs201 (`mif_devfreq`) leaves MIF to devfreq. |

Commits `93a6be7989..2bf5685b17` alone have the two problems fixed by the last two; deploy the
branch head.

All of it is in modules: `gs-decon.ko`, `gs-dsim-cmd.ko`, `gs201-mif-devfreq.ko`. **No kernel
rebuild**: `CONFIG_PM_DEVFREQ=y`, `CONFIG_CPU_FREQ=y`, `CONFIG_PM_OPP=y` are already in the
7.3.8 config, and `gs201-mif-devfreq` only needs exported symbols (`devm_devfreq_add_governor`,
`get_cpu_idle_time`, `cpufreq_quick_get`, ...). For the day the kernel input catches up, the
config fragment line for `nix/pkgs/nixos-kernel.config` is:

```
CONFIG_ARM_GS201_MIF_DEVFREQ=m
```

### 1.2 Frames on change (gs-decon, gs201 only)

- **Arm.** `gs_decon_request_locked()` ORs `SHD_REG_UP_REQ` as before and then unmasks the HW
  trigger (`TRIG_CON.HW_TRIG_MASK_DECON=0`, `HW_TRIG_EN` untouched, as today). Everything that
  needs a frame goes through it: plane flips, **DQE/LUT-only commits in `atomic_flush`**, the
  park on the black boot framebuffer, and the black frame for a panel woken from sleep.
  `GLOBAL_CON` is never touched, DECON is never stopped.
- **Disarm.** At the frame start that latched the request (the flip is completed there, as
  before) the trigger is masked again if no newer request is pending; the frame already started
  goes out whole. Frame done does the same after a late latch. This is what Google's driver does
  after `flip_done`.
- **Vblank from TE.** While DRM has vblank on, DECON's `INT_EN_EXTRA.TE_RISE` (bit 16, plus
  `INT_EN.INT_EN_EXTRA` bit 4) on the "extra" SPI 239 (already in the DT) gives one vblank per
  TE pulse with or without frames. The frame start no longer reports vblanks then (one per TE,
  never two; a TE still pending at frame start is taken there so the flip event gets its time).
  The extra handler also counts DECON `TIME_OUT`/`RESOURCE_CONFLICT` reports.
- **TE self-test at probe** (about 100 ms, the panel keeps its image): TE interrupts for 50 ms
  with frames running, then 50 ms with the trigger masked. Log line:
  `gs-decon ...: TE interrupts in 50 ms: N, M with the trigger masked`. M ≥ 2 → `te_ok 1`.
  Otherwise (or after a TE interrupt storm) the driver falls back to `frames=1` by itself.
- **Fallback mode `frames=1`** (no TE interrupt): frames on change, but while vblank is on the
  trigger stays unmasked and the frame starts are the vblanks (PR #345's `idle_mask`, with a
  short vblank off delay).
- **Cheap vblank off.** At screen on the CRTC gets `drm_crtc_vblank_on_config(offdelay_ms =
  vblank_off_ms)`, default 50 ms instead of DRM's 5 s. No immediate disable (no HW counter).
- **Waits.** Rate switch and screen off wait for a frame done only if a frame is in flight or
  the trigger runs (`gs_decon_wait_idle()`); otherwise there is nothing to wait for.
- **60↔120 Hz:** floors up, wait idle, DSIM timers + panel `F7 0F` set, floors for the new rate;
  the commit's own flip sends the first frame at the new rate.
- **Screen off / on:** park (one black frame), drop to 60 Hz, vblank off, then with
  `screen_off≥1` mask + (2) panel sleep, as before. With frames on change `screen_off=0` also
  ends with the trigger masked (one black frame, then nothing). Wake: cold init, one black frame
  by a request, display on.
- **Remove / shutdown (kexec):** as before the panel is left lit with frames on every TE
  (`screen_on(dc, true)`), TE interrupt off, `INT_EN_EXTRA` restored, floors up.
- **DQE.** No change to `gs-dqe.c`. All DQE paths already end in `gs_decon_request_locked()`
  (`plane_atomic_update`, the LUT-only branch of `crtc_atomic_flush`, `park`), which now arms the
  trigger, so they reach the panel with frames masked in between. This also resolves
  `color-management-review.md` M5 point 2 (LUT-only commits assumed a running TE trigger). M5
  point 1 (re-send DQE state after DPU power loss / DECON re-init) does not apply: nothing here
  powers the DPU down or re-initialises DECON. A side effect for H2: the CGC SRAM writes in
  `atomic_begin` now mostly happen with the trigger masked.

Other SoCs (gs101, zuma, zumapro) keep a frame on every TE (`frames` reads as 0 there).

### 1.3 Clock floors only while frames go out (gs-decon)

- **Up** (process context, before anything can send a frame): every commit's `atomic_begin`
  (floors for max(old, new rate)), `park`, the wake frame, the switch back to frames on every TE.
  A commit keeps them up until `atomic_flush` has made its request.
- **Down:** a delayed work (`floor_work`) drops them once the trigger is masked, no frame is in
  flight or requested, no commit is running, and none of that happened for `floor_hold_ms`
  (100 ms). It polls while frames keep going out and stops once the floors are down. The
  frame-start fallback (`frames=1`), which unmasks from an atomic context, gets its floors from
  that work (a few ms late).
- **Values:** `mif_floor_khz=1352000,1352000` (60, 120 Hz), `disp_floor_khz=267000,310000`.
  MIF/DISP floors are `clk_set_min_rate()`: they never lower a clock. Down = 0.
- **DISP** (step 3, opt-in): with `disp_idle_khz=134000` gs-decon owns DISP's rate (nobody else
  sets it): 134 MHz idle, `max(floor, idle)` while frames go out, back to the boot rate (400 MHz)
  when the parameter is set to 0 again. Default 0: DISP stays at 400 MHz as today.
- `frame_floors=0`: floors held for as long as the CRTC is on (dropped at screen off).

### 1.4 DT overlay: `nix/overlays/idle-power.dtso`

- `&mif { status = "okay"; }` → `gs201-mif-devfreq` probes on `/memory-controller` (devfreq
  device `memory-controller`, governor `gs201_mif`, 50 ms poll, 200 ms down hold).
- `&mif_opp_table` gains 421, 546, 676, 845, 1014 MHz (ECT MIF levels; stock's `freq_info`
  minimum is 421 MHz, stock idles at 421-546). INT stays at its boot 533 MHz, which is at or above
  stock's `mif_int_map` for every level, so these levels need no INT change.
- Check: `dtc -@` clean; `fdtoverlay` applies on the deployed
  `gs201-cheetah.dtb` after `thermal-ntc-test thermal-virtual-skin thermal-skin-policy
  usb-host-internal`; the merged table has all 9 levels and `&mif` is okay.

## 2. Switches (A/B)

All gs-decon parameters are 0644 under `/sys/module/gs_decon/parameters/` (or `gs_decon.<p>=`
on the command line / `options gs_decon ...`).

| Step | Off / baseline | On (default) | Takes effect |
|---|---|---|---|
| 1 MIF DVFS | `echo 2028000000 > /sys/class/devfreq/memory-controller/min_freq` (pins 2028), or don't load `gs201_mif_devfreq` / drop the overlay | `min_freq` back to `0` (= lowest OPP, 421 MHz) | next 50 ms poll |
| 1 without the new low levels | `echo 1352000000 > .../min_freq` | `0` | next poll |
| 2 frames on change | `frames=0` (a frame on every TE, as before) | `frames=2`; fallback `frames=1` | next frame/commit; the vblank source at the next vblank enable |
| 2 vblank off delay | `vblank_off_ms=0` (DRM's 5 s) | `50` | next screen on (DPMS cycle) |
| 3 per-frame floors | `frame_floors=0` (floors while the CRTC is on) | `frame_floors=1`, `floor_hold_ms=100` | next floor work run (≤ 100 ms) |
| 3 MIF floor sweep | `mif_floor_khz=1352000,1352000` | e.g. `1014000,1352000` | next commit |
| 3 DISP idle | `disp_idle_khz=0` (DISP 400 MHz always) | `disp_idle_khz=134000` (opt-in) | next floor change |

Parameter changes take effect at the next commit or frame, not at the write: e.g. switching
`frames` 0→2 or `frame_floors` 0→1 on a static screen leaves the floors up until the next
commit (touch the screen once after each switch).

Notes: with `frames=0` the floors stay up while the screen is on (frames run), so `frames=0`
alone is the full "step 2+3 off" arm. Step 1's saving without step 2 is MIF 2028 → 1352 with the
screen on and → 421 with it off.

## 3. Deploy

1. **Kernel modules** come from `next` today (`kernel/kmods-src/REV` = `667e542145 Merge branch
   'cheetah-7.3.8' into next`, which carries usb-host's `max77759_charger`). Packing from
   `idle-power` alone would drop the usb-host charger changes. Merge (clean, checked with
   `git merge-tree`):
   ```
   R=~/cheetah_dev/upstream/linux-omamobile
   git -C $R worktree add /tmp/wt-next next
   git -C /tmp/wt-next merge --no-ff idle-power
   git -C $R worktree remove /tmp/wt-next
   ~/cheetah_dev/tools/kmods-pack.sh next
   ```
2. **`nix/kmods/list.nix`**: add (both required; gs-decon needs the new gs-dsim-cmd symbol, and
   an old gs-dsim-cmd.ko makes gs-decon fail to load with "Unknown symbol gs_dsim_take_underrun"):
   ```nix
   { dir = "drivers/gpu/drm/google"; obj = "gs-dsim-cmd"; }   # gs_dsim_take_underrun (idle-power)
   { dir = "drivers/devfreq"; obj = "gs201-mif-devfreq"; }    # MIF DVFS (idle-power)
   ```
   The first one lands in the same Kbuild as the gs-decon entry (kernel-modules.nix groups by
   dir), so gs-decon links against it. Checked by building exactly that way against `out-idle`.
3. **Overlay**: `cheetah.boot.dtbOverlays = [ ... "usb-host-internal" "idle-power" ];` in
   `nixos/configuration.nix` (needs the boot image to be rewritten, as for the other overlays).
   `gs201_mif_devfreq` then autoloads from the OF modalias.
4. Optional, for a clean boot: make sure the display floor exists before MIF scales,
   `softdep gs201_mif_devfreq pre: gs_decon` in `boot.extraModprobeConfig`. Without it MIF
   devfreq may scale for a moment while the boot splash is scanned out continuously with no
   floor (cosmetic at worst; the CPU votes are high during boot anyway).
5. `PHONE=root@10.77.77.139 tools/deploy.sh switch`, then reboot (DT + module set).

No change to `options gs_decon screen_off=2 dqe=3` / `fbdev=1` is needed.

## 4. Test plan

Shell setup on the phone (root):

```sh
S=/sys/bus/platform/devices/1c240000.display-controller/stats
P=/sys/module/gs_decon/parameters
MIF=/sys/class/devfreq/memory-controller
C=/sys/kernel/debug/clk
B=/sys/class/power_supply
clk() { for c in mif int disp; do printf '%s %s\n' $c $(cat $C/$c/clk_rate); done; }
snap() { cat $S > /tmp/s.$1; }
delta() { paste /tmp/s.$1 /tmp/s.$2 | awk '{ printf "%-22s %s -> %s", $1, $2, $4; if ($2 ~ /^[0-9]+$/) printf "  (+%d)", $4 - $2; print "" }'; }
# battery power, mean of N 1-s samples (current_now < 0 = discharge)
pw() { echo force-discharge > $B/max77759-charger/charge_behaviour; sleep 5
       for i in $(seq ${1:-120}); do echo $(cat $B/max170xx_battery/current_now) $(cat $B/max170xx_battery/voltage_now); sleep 1; done |
       awk '{ p = -$1 * $2 / 1e12; s += p; n++ } END { printf "%.3f W over %d s\n", s / n, n }'
       echo auto > $B/max77759-charger/charge_behaviour; }
```

Power A/B: same brightness, same screen, Wi-Fi state fixed, no cable, 10 s settle after each
switch, `pw 120`, ABAB with ≥ 4 arms per configuration. Record `clk`, the stats delta and the
thermal zones per arm. Later the same with ODPM rails (MIF, DDR/VDD2H/VDDQ, display, LLDO1).

### 4.0 Probe (all steps)

```sh
dmesg | grep -E 'gs-decon|gs201-mif|memory-controller|devfreq'
cat $MIF/governor $MIF/available_frequencies $MIF/min_freq $MIF/max_freq
grep -E '^(frames|te_ok|trigger_masked|vblank_on|floors_hz) ' $S
```
Pass: `TE interrupts in 50 ms: 3, 3 with the trigger masked` (6/6 at 120 Hz) or similar, M ≥ 2;
`frames 2`, `te_ok 1`; governor `gs201_mif`; 9 frequencies 421000000 ... 2028000000; no
"Unknown symbol", no `flip not taken`, no `no frame done` in dmesg.

### 4.1 Step 1: MIF DVFS (run with `echo 0 > $P/frames` first, so it is isolated)

| Check | Command | Pass |
|---|---|---|
| Screen on, static, frames on every TE | `clk; cat $MIF/cur_freq` | mif 1352000000 (the display floor), cur_freq 1352000000 |
| Screen off (power key), 20 s | `sleep 20; clk; cat $MIF/trans_stat` | mif 421000000; trans_stat time mostly in 421000000 |
| CPU load | `for i in 1 2 3 4; do yes > /dev/null & done; sleep 2; clk; kill %1 %2 %3 %4` | MIF up (1014-2028 by the cluster tables), back down ≤ 0.3 s after |
| GPU load | scroll/animate in the shell, or glmark2 | MIF ≥ 1352 while the GPU is ≥ 251 MHz |
| No underruns | 5 min scrolling, then `grep underruns $S` | 0; no horizontal lines |
| Reboot from 421 | screen off 20 s, then `reboot` | normal boot (the driver's `.shutdown` restores 2028 MHz first) |
| Power | `pw` with min_freq 2028000000 vs 0, screen on static and screen off | §5 |

### 4.2 Step 2: frames on change (`echo 2 > $P/frames`; touch the screen once)

| Check | Command | Pass |
|---|---|---|
| Static screen | `snap a; sleep 60; snap b; delta a b` | `frame_start`, `flips`, `arms` +0..2 (a clock tick may add one each); `te_irqs` +0 with no vblank user; `trigger_masked 1`, `vblank_on 0` |
| Frames = flips | scroll for 10 s between `snap c` and `snap d` | `frame_start` ≈ `flips` (+ ≤ 1 per burst), `flip_timeouts` +0, `underruns` +0, `decon_errors` +0, `flips_late` small, `flip_latency_us_max` < 25000 |
| Smoothness | drag the cursor/scroll lists, open/close apps, at 120 Hz and after the 2 s drop to 60 Hz | no stutter, no tearing, no stale frame after the finger stops |
| 60↔120 Hz | interact, wait 2 s, interact; `grep refresh_hz $S` both ways; `dmesg \| tail` | `60 Hz` / `120 Hz` lines, no `no frame done`, no `flip not taken` |
| DPMS off/on ×20 | power key; with `screen_off=2` | image back each time, no orange/blue band; `panel_asleep` 1 then 0; `flip_timeouts` +0 |
| DQE (dqe=3) | change the colour mode / Night Light / Custom while the screen is otherwise static; then leave it 60 s | each change shows at once (`flips` +1, `frame_start` +1); colours stay after 60 s static and after a DPMS cycle |
| Console (fbdev=1) | stop the compositor (or switch VT), type at the console / `echo test > /dev/tty1` | text appears within ~50 ms; `flips` grow with typing, stay flat when idle (apart from the cursor blink) |
| Fallback mode | `echo 1 > $P/frames`, repeat the static and scrolling checks | static: `frame_start` +0 once vblank is off (50 ms after the last flip); scrolling as above |
| Runtime A/B | `echo 0 > $P/frames` → static `frame_start` rises at 60/120 per s; `echo 2` → back to 0 | both directions without a glitch |
| Power | `pw` frames=0 vs 2, static home screen at 60 Hz and at 120 Hz (hold the 120 Hz mode if the shell allows) | §5 |

If `te_ok 0`: note the self-test numbers. The driver runs `frames=1` then; the GPIO TE (gpp0-3
EINT, as Google does) is the next option, but freeing that IRQ switches the pad to input and
would cut DECON's TE, so it needs care before trying.

### 4.3 Step 3: floors only while frames go out (default with step 2)

| Check | Command | Pass |
|---|---|---|
| Idle | static 5 s: `grep floors_hz $S; clk` | `floors_hz 0`; mif 421000000 (546 with some CPU activity) |
| Busy | `while :; do grep floors_hz $S; clk \| head -1; sleep 0.2; done` while scrolling | `floors_hz 60`/`120`, mif ≥ 1352000000, back to 0/421 ≈ 0.1-0.3 s after the last frame |
| First frame after idle | `grep flip_latency_us_max $S` after many idle → touch cycles | < 25000 µs (includes the ACPM MIF raise; compare with `frame_floors=0`) |
| Floor latency | `cd /sys/kernel/tracing; echo 1 > events/clk/clk_set_rate/enable; echo 1 > events/clk/clk_set_rate_complete/enable; cat trace_pipe` while touching | MIF set_rate → complete ≤ ~1 ms |
| Floor sweep (DISPLAY-PLAN D5c) | `echo 1014000,1352000 > $P/mif_floor_khz`, 5 min full-screen motion at 60 Hz; then 845000, 676000; same for the 120 Hz entry | `underruns` +0 and no lines; keep the lowest clean level plus one |
| DISP idle (opt-in) | `echo 134000 > $P/disp_idle_khz`; static: `clk`; scroll | idle disp 134000000; busy 267000000 (60 Hz) / 310000000 (120 Hz); underruns +0; `echo 0` → disp 400000000 |
| Power | `pw`: frame_floors 0 vs 1; disp_idle_khz 0 vs 134000 | §5 |

## 5. Expected savings (battery side, from research §0/§5.1; to be measured)

| Arm | Screen on, static | Screen off |
|---|---|---|
| 1 MIF devfreq, frames every TE (MIF 2028 → 1352 on, → 421 off) | −0.13 W (Omamobile measured 2028→1352) | −0.20 to −0.25 W |
| + 2 frames on change (60 → 0 frames/s) | −0.07 to −0.15 W | — |
| + 3 per-frame floors (MIF 1352 → 421 on a static screen) | −0.05 to −0.15 W | — |
| + DISP 400 → 134 MHz idle | −0.01 to −0.04 W | −0.01 to −0.04 W |
| Total | about −0.25 to −0.45 W (2.29 → ~1.9 W) | about −0.2 to −0.3 W (1.53 → ~1.25 W) |

Android reference (NOTES.md): home idle 1.20 W with 0 DECON frames/s, MIF 421-546, DISP 134,
INT 200; rails MIF 35 mW + DDR 61 mW. INT (533 → 200) and the rest (Wi-Fi L1.2, power domains,
GPU) are the remaining gap.

## 6. Not done, next

- **INT scaling** with MIF (stock `mif_int_map`, INT 533 → 200 at idle): not needed for the
  new MIF levels, but worth another 0.03-0.08 W [I]. It needs a joint design with `gs201-csis`,
  which sets the INT rate itself while streaming (floors from the MIF driver instead of rates).
- Floors per bandwidth (interconnect provider) instead of fixed per-rate values.
- DECON hibernation / DSIM ULPS (research step 10), panel auto 10 Hz (step 8).

## 7. Known limits

- `frames=1` (fallback only): a vblank enabled by a client outside a commit unmasks from an
  atomic context; its floors come from the floor work a few ms later.
- Vblank sequence numbers do not advance while vblank is off (no HW counter, no timestamp
  query), as with the old `screen_off=1`. Page-flip events are unaffected.
- The gs201-mif governor sees the floored rate as its previous rate, so the first drop after
  the display floor goes skips its 200 ms hold (harmless; it is the display that held MIF up).
- Bootloader handoff: if `TRIG_CON` were left at `0x3070` (HW_TRIG_EN=0) frames never start,
  as before; our initramfs writes `0x3061`.

## 8. Rollback

- Runtime: `echo 0 > $P/frames; echo 0 > $P/frame_floors; echo 0 > $P/disp_idle_khz;
  echo 2028000000 > $MIF/min_freq` restores the old behaviour (frames every TE, floors while on,
  MIF pinned at 2028), except that the 60 Hz MIF floor remains (harmless at 2028).
- Persistent: drop `"idle-power"` from `dtbOverlays` (MIF devfreq does not probe, MIF stays at
  2028), and/or `options gs_decon frames=0`.
- Full: remove the two list.nix entries and re-pack kmods from the old `next`
  (`tools/kmods-pack.sh 667e542145`): gs-decon from that commit, gs-dsim-cmd and no MIF devfreq
  from the kernel package.
