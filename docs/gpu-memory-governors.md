# How the GPU, the memory and the CPUs choose their clocks

Measured 2026-12-22 and 23. The power is the sum of the memory, GPU, CPU and `VDD_INT` rails from the PMICs' energy
counters. Before that, both clocks went much higher than the work needed.

## GPU

Panthor's own choice, `simple_ondemand`, jumps to 848 MHz once the GPU is busy for 45 % of 50 ms, and the memory
follows to 3172 MHz. `governor_gpu_load` (kernel branch, `drivers/devfreq`) asks for the clock at which the same
work keeps the GPU busy for 65 % of the time. From 92 % on it doubles the clock, since a full GPU does not say how
much work waits. It looks every 25 ms and goes down after 100 ms. A udev rule in `nix/nixos/hardware.nix` selects it.

| Scene | `simple_ondemand`, mW | `gpu_load`, mW | |
|---|---|---|---|
| Chromium scrolls | 1034–1062 | 917–931 | same frames |
| es2gears | 567 | 506–522 | |
| glmark2 `terrain` | | | 63 FPS and 848 MHz with both |
| Overview gesture, GLES shell | ~500 | ~500 | same frames |

Back to the old way: `echo simple_ondemand > /sys/class/devfreq/28000000.gpu/governor`.

## Memory

A CPU cluster that is busy for 40 % of 50 ms asked for the memory clock of the vendor's table by CPU frequency.
Being busy says little about the memory. While Chromium scrolls the little cores wait 25 % of their cycles for data,
but only 16 % of their L2 misses go past the L3, so about 4 % are the memory's.

The vendor's kernel counts L3 misses per instruction (`memlat`). That does not tell these two apart, on a big core:

| Work | L3 misses per 1000 instructions | Cycles waiting for data | Slower at 1352 than at 3172 MHz |
|---|---|---|---|
| SHA-256 | 0.1 | 0 % | 0 % |
| zstd -6 | 2.6 | 29 % | 5 % |
| Random reads | 7.6 | 79 % | 33 % |

The prefetcher has zstd's data on the way. So `gs201-mif-devfreq` counts the waiting itself:

    share = (cycles waiting for data + for instructions) / cycles x min(1, L3 misses / L2 misses)

From the share, the present clock and the measured latency at each clock it takes the lowest clock at which the CPU
loses at most `max_slowdown` (10 %) against 3172 MHz. The vendor's table stays as the upper limit. Waiting for
instructions has to be in it: without, a browser started 6 % slower, because most of the big cores' misses are code.

| Scene | By load, mW | By waiting, mW | |
|---|---|---|---|
| Chromium scrolls | 973 | 832–851 | same frames |
| Overview gesture | 564–590 | 532–562 | same frames |
| SHA-256, big core | 774 | 647–666 | same speed |
| Random reads, big core | 1158 | 1156–1185 | same speed |
| zstd -6, big core | 1537, 2.60 s | 1295, 2.6–2.8 s | |
| Headless Chromium, start and page | 2.32 J, 1.50 s | 2.20 J, 1.52 s | median of 11 |

In the first two rows the weaker touch boost is included: 1352 MHz instead of 2028, with the first frame as early as before
([touch-latency.md](touch-latency.md)). It is most of the gain in the first row.

The counters cost nothing that shows: 2 to 3 mW at 4400 wake-ups per second, nothing at idle. They are ordinary perf
events, so `perf` works next to them. `max_slowdown=0` in `/sys/module/gs201_mif_devfreq/parameters` turns them off.

The driver polls with an ordinary timer now. The deferrable one let a CPU run with 421 MHz memory for up to 0.4 s,
and idle power is the same (932 against 933 mW, all rails).

## CPUs

`schedutil` follows the load, so it learns of a burst of work only while it runs. The first opening of the shell's
Settings took 133 ms of CPU, and 31 ms with the clocks held at the top. Android raises the clocks of an application
that starts for up to 5 s (`LAUNCH` in Google's `powerhint-cheetah.json`: 75 % of the capacity, by `uclamp`).

`cpu-burst` (kernel branch, `drivers/cpufreq`) puts a floor of 75 % of each cluster's highest allowed clock under them:

- for 150 ms from a touch, and again from the end of a tap. A finger that moves on ends it: scrolling is even work and
  gains nothing;
- for as long as a program asks through `/dev/cpu-burst`. The shell does from the tap on an icon until 1 s after the
  window is there, for 5 s at most. The floor ends with the file, if the shell goes.

Limits from heat, the battery or the power profile stay above the floor.

| Floor while a browser starts and loads a page, median of 8 | Time, s | Energy, J |
|---|---|---|
| None | 1.50 | 2.20 |
| 60 % | 1.34 | 2.13 |
| **75 %** | 1.29 | 2.16 |
| 75 %, memory at 3172 MHz | 1.23 | 2.29 |
| 100 % | 1.10 | 3.22 |

The work is over sooner and the CPUs sleep, so up to 75 % the floor costs nothing. At the top the voltage does.

| | Without | With |
|---|---|---|
| Tap in Chromium until the page has changed | 154 ms | 96 ms |
| Tap until Calculator shows its window | 516 ms | 390 ms, +0.12 J |
| Chromium scrolls | 801 mW | 804–810 mW |
| Five taps a second that do nothing | 129–131 mW | 155–158 mW |

## Not worth it

- **Less than 1352 MHz while frames go out.** 1014 and 845 MHz save about 30 of 820 mW while scrolling, without
  underruns, but the GPU clocks higher and the display has less margin.
- **Bus traffic counters, as in the vendor's kernel.** They could only find what the row above has left.
