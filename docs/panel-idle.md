# Panel idle refresh (LTPO)

The S6E3HC4 can lower its own refresh rate while it gets no frames. Google's driver uses that. Ours, from
Omamobile, had only the fixed 60 and 120 Hz. Now it does so in the 120 Hz mode, down to 10 Hz by default:
`/sys/class/backlight/1c2c0000.dsi.0/idle_hz` takes 0 (off), 10, 30 or 60.

## Measured

2026-12-22, VSYS_PWR_DISPLAY from the ODPM, brightness 102 of 2047, static home screen, no frames sent:

| Mode | mW |
|---|---|
| 120 Hz | 311 |
| 120 Hz, idle 60 | 243 |
| 60 Hz (what the shell used on a static screen before) | 225 to 242 |
| 120 Hz, idle 30 | 210 |
| 120 Hz, idle 10 | 188 to 190 |

About 1.1 mW per Hz. The estimate in [idle-power-research.md](idle-power-research.md) (0 to 50 mW) was at its
upper end against 60 Hz, and far off against 120 Hz.

With updates (a video, darker than the home screen: 284 mW at a fixed 120 Hz), idle 10:

| Updates per second | 1 | 3 | 6 | 10 | 15 | 30 | 60 |
|---|---|---|---|---|---|---|---|
| mW | 193 | 205 | 217 | 230 | 242 | 281 | 281 |

From about 6 updates per second the fixed 60 Hz mode should be cheaper (about 216 mW for this picture,
estimated from the difference above, not measured). So Cheetah Shell (`src/cadence.rs`) uses the 120 Hz mode for
touch, animation and a still screen, and 60 Hz for a steady stream: 30 fps video after 1 s, 60 fps after 2.5 s.

At brightness 430: 366 mW at 120 Hz, 242 with idle 10.

## How it works

- 0xBD 0x23 instead of 0x21, and the table of steps down. The panel starts to slow down after two frames.
- TE stays at 120 Hz (checked with DECON's counter, one pulse every 8.3 ms also with 10 updates per second), and
  a new frame ends the long one. The display controller does not notice.
- Off in high brightness mode, during the fingerprint light and before Display Off, as in Google's driver.

## Checked

Three blank and wake cycles, three deep sleeps, video at 1 to 60 fps: no underruns, no DECON errors.
By eye, at low brightness: no flicker, no brightness steps, no stutter when scrolling starts.

The tests also found false flip timeouts in gs-decon, without idle refresh too: 5 in about 3500 flips at 10 per
second, 0 in 3050 after the fix (same branch).
