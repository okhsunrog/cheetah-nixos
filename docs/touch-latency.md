# Touch latency and memory speed

Measured 2026-12-22 on generation 113 and later. A script plays touches into `/dev/input/event0` and reads the
flip and TE counters of DECON at about 3 kHz, so each frame is known to one TE pulse (8.3 ms). Chromium 159, a
local page with 400 cards, a drag at 2000 px/s.

## From touch to the first scrolled frame

| Raised on the touch | Mean, ms |
|---|---|
| Nothing | 104 |
| GPU awake | 104 |
| MIF at 676 / 1014 / 2028 MHz | 88 / 82 / 79 |
| MIF at 2028 MHz and GPU awake | 76 |
| These and all CPUs at 1.4 GHz | 75 |

18 touches each, 12 for the 676 and 1014 rows. The home screen of the shell, by the same measure: 10 to 25 ms.
So about 75 ms are Chromium's, of which 26 are the distance it wants before it calls a touch a scroll. Not
looked into further.

`gs201-mif-devfreq` does it now, for every touch: `touch_khz` and `touch_ms` (500) in
`/sys/module/gs201_mif_devfreq/parameters`, and the GPU for 150 ms. In use: 78 ms, against 97 with it off in
the same session.

Since 2026-12-23 `touch_khz` is 1352000, not 2028000. Flings that follow each other kept the memory at 2028 MHz for
three quarters of the time, which cost about 100 mW. Medians in the same session: 76 ms at 2028 MHz
(18 touches), 76 at 1352 (12), 78.5 at 1014 (6). See [gpu-memory-governors.md](gpu-memory-governors.md).

Once scrolling runs, 99% of the frames come on time. Hitches of 60 to 80 ms were seen only on the first pass
over new parts of a real page.

## Memory (MIF) and INT

A big core, `performance` governor, pointer chase over 64 MB and four cores reading:

| MIF, MHz | INT, MHz | Latency, ns | Read, GB/s |
|---|---|---|---|
| 421 | 200 | 1182 | 3.9 |
| 1014 | 200 | 324 | 12.2 |
| 2028 | 200 | 181 | 22.2 |
| 2028 | 533 | 179 | 21.7 |
| 2288 | 533 | 171 | 22.4 |
| 2535 | 533 | 159 | 23.6 |
| 2730 | 533 | 140 | 23.9 |
| 3172 | 533 | 133 | 24.4 |

INT does nothing for the CPUs, it is the bus of the peripherals. The firmware leaves it at **200 MHz**, not at
533 as [idle-power-research.md](idle-power-research.md) has it from the ECT's boot entry.

GPU-bound (glmark2 `terrain`, off screen, 1440x3120, GPU at 572 MHz):

| MIF / INT, MHz | FPS | All rails, W |
|---|---|---|
| 2028 / 200 | 42 | 2.57 |
| 2028 / 332 | 43 | 2.57 |
| 2730 / 465 | 45 | 2.76 |
| 3172 / 533 | 46 | 2.88 |

So the levels above 2028 MHz are for a busy big core above 1826 MHz and for the GPU's top level only, as in the
vendor's tables. INT follows the vendor's `mif_int_map` both ways, but not below 200 MHz.
