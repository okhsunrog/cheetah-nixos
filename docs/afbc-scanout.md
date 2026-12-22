# Compressed scanout (AFBC) and the GPU's top clock

22 December 2026, kernel 7.4, branch `cheetah-7.4` at 59a6c3663.

## What changed

The GPU writes the screen's buffer compressed (Arm AFBC), and the display controller reads it that way. The
picture is the same to the bit. `gs-decon` offers it as a DRM modifier, and Cheetah Shell picks it when it can.

At 120 new frames per second:

| | Linear | AFBC |
|---|---|---|
| GPU per simple frame, 572 MHz | 1.04 ms | 0.56 ms |
| Memory rails | 340–355 mW | 230–239 mW |

Without new frames nothing changes: the panel shows its own memory then.

## How it works

- DPP0's read DMA: `IDMA_AFBC_EN` in `RDMA_IN_CTRL_0`, the header's address in both `BASEADDR_Y8` and
  `BASEADDR_C8`, and the recovery counter, as in Google's driver.
- Only `AFBC(16x16 | SPARSE)` with `XBGR8888`. With the YTR transform the decoder reports errors on every frame.
  Ten-bit buffers stay linear.
- The headers hold offsets that the controller follows in physical memory. Only a DRM master can set such a
  buffer.

## How it was checked

DECON's DSI interface sums up each frame that goes out. `gs-decon` gives that through DRM's CRC files
(`/sys/kernel/debug/dri/2/crtc-0/crc`, registers from `nix/overlays/decon-afbc.dtso`). Sixteen pictures, noise
among them, had the same sums from linear and compressed buffers, with no decoder errors.

The display's dithering has four phases, so one still picture has four sums. Compare all four. A first try with one
sum per picture gave differences that were only the phase, and led to a wrong guess about a register.

The test program is `bench/vulkan` in the `vulkan` branch of cheetah-shell. `afbc` and `afbc_errors` are in
`/sys/bus/platform/devices/1c240000.display-controller/stats`.

## GPU up to 848 MHz

The GPU was held at 572 MHz because nothing answered a sagging battery. `gs201-bcl`
(`nix/overlays/battery-limiter.dtso`) now does: it lowers the GPU to 572 MHz and the CPUs to safe levels while the
charger or the PMIC signal a droop, as on stock. Tested with its debugfs `simulate` file under load. No real droop
has been seen yet.

A heavy shader runs 1.47 times faster at 848 MHz. A simple frame does not: it waits for memory.

Open: Panthor's governor jumps to the top clock once the GPU is busy for 45 % of the time, and takes the memory
clock with it. With the higher ceiling that costs more than before. See cheetah-shell's
`docs/vulkan-composition.md`.
