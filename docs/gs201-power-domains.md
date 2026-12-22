# GS201 power domains on Cheetah

Stock describes 22 domains. The bootloader leaves all of them on, and until 2026-12-22 nothing of ours
turned one off. Now 16 of them belong to genpd and are off while their block is idle.

## State

| Domains | Linux |
|---|---|
| g3d, embedded_g3d | Off 50 ms after the last GPU job (`panthor` autosuspend) |
| mfc | Off without an open instance (`s5p-mfc` powers it with the first and loads its firmware again) |
| bo | Off 100 ms after the last AV1 frame (`bigocean`) |
| csis | Off until the camera overlay is loaded. **Not tested with the camera**, which the NixOS system does not start |
| pdp, ipp, g3aa, itp, dns, mcsc, gdc, tnr, g2d, tpu, aur | No user, off after boot |
| hsi0 | `clk-gs201-hsi0.c`, off without USB |
| disp, dpu | On. Panel self refresh and DECON hibernation first |
| aoc, eh, hsi2 | On. Audio and sensors, zram accelerator, UFS and Wi-Fi |

`grep -E '^[a-z]' /sys/kernel/debug/pm_genpd/pm_genpd_summary` shows them.

## Measured

ODPM (`tools/odpm.py`), idle, before (all on) and after:

| Rail | Before, mW | After, mW |
|---|---|---|
| VDD_G3D | 31 to 42 | 0 |
| VDD_G3D_L2 | 8.4 to 9.7 | 6.6 to 7.8 |
| VDD_CAM | 61 | 15 to 17 |
| VDD_INT | 34 | 10 to 13 |

G3D was compared on/auto/auto/on in one boot, twice (14 s windows with the panel on, 9 s with it off).
CAM and INT compare different boots. With a warm SoC (70 °C, during a build) the GPU drew 83 mW idle.

GPU resume, from timestamps in the kernel:

| Step | ms |
|---|---|
| g3d on, with its supplies | 0.98 |
| D_TZPC by the firmware, clock controller | 0.3 |
| embedded_g3d on, GPU protection by the firmware | 0.65 |
| `panthor`: MCU boot, L2, scheduler | 0.8 to 2.3 |

The last line was there without the domain too, once runtime PM is allowed. BO takes 0.25 ms.

Runtime PM of the GPU without its domain saved nothing (gs201-power-coverage.md), so a udev rule kept
it on. The rule is gone.

## How it works

`drivers/clk/samsung/clk-gs201-pd.c`, a `google,gs201-cmu-*` node per block. It uses the domain's power
notifiers: before off it saves the registers of the vendor's `*_save` list and clears bit 24 (automatic
gating) of CONTROLLER_OPTION, after on it puts them back. The order is the vendor's: domain, D_TZPC,
clock controller, then for the GPU its cores and SMC 0x82002010.

A block needs, before it can be used again:

1. D_TZPC: the firmware saves and restores it, `samsung,dtzpc` in the domain's node.
2. The clock controller's registers, and DRCG and MEMCLK in its SYSREG.
3. CTRL0 of its S2MPUs written to 0. After a power cycle it is 1 and lets no DMA through.
4. The System MMU set up again. Its driver does that on runtime resume, if its node is in the domain.
5. The gate in CMU_TOP left open: the firmware accesses the block's D_TZPC with the last clock off.

## What went wrong on the way

- **A domain without a restored clock controller hangs the firmware at system resume.** genpd turns on
  every domain that has devices, and the nodes of nested domains (`ipp` in `pdp`, `dns` in `itp`) are
  devices of their parent. ACPM found the controllers in their reset state: "APM Watchdog" 20 s later. So
  every switched domain has its `cmu` node, with or without a user.
- **`exynos-pm-domains.c` did not notice timeouts**: the loop ended with -1, the check was for 0, and
  success on the tenth try counted as failure. The GPU's 0.98 ms hit that under load: `-110`, and new
  clients fell back to llvmpipe.
- **The GPU's rate must not change while it is off.** Limits come from thermal and the battery current
  limiter at any time. `panthor` keeps them for the resume.
- **Test trees need the overlays** of `nix/pkgs/cheetah-dtb.nix`. Without them the power meter and the USB
  role setup are missing.

Open: after one deep sleep the interrupt of the S2MPG12 stayed asserted (100000 in 28 s, then "nobody
cared" disabled it). It had followed `pm_test=platform` and a rehearsal. Not reproduced in 17 more deep
sleeps on the same code, two of them after the same steps in part or in full, nor in 2 on the old one.

## Testing

Deep sleep with `/sys/power/pm_test`, then `rehearse` in `/sys/kernel/debug/gs201_sleep`, then for real
with an RTC alarm. The charger refuses to sleep on USB unless `charge_behaviour` is `inhibit-charge`.
Nine deep sleeps in a row, and five on the installed system (generation 111), with H.264, HEVC, VP9, AV1
and OpenGL after each: no error. 4K60 10-bit AV1 in mpv drops 0 to 2 frames per loop, with the GPU's
runtime PM on `auto` as well as on `on`.

To read the log of a crash: `pocketboot menu-next-boot --timeout 60` before the test. The first stage then
waits in its menu, and `/sys/fs/pstore/console-ramoops-0` there still has the crashed kernel's console,
followed by the bootloader's with the reset reason. The second kernel overwrites it. During sleep the
console is suspended, and `console_suspend=N` switches the VT, which keeps the display awake: take the
`console_suspend_all()` out of a test kernel instead.
