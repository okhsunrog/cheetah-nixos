# Haptics

The Pixel 7 Pro has a Cirrus Logic CS40L26A (I2C, `0x43` on PERIC0 USI8): a DSP with a boosted
amplifier for a linear resonant actuator. Its driver is `drivers/input/misc/cs40l26-vibra.c` in the
kernel branch. It began as Omamobile's minimal driver; the effects described here are ours.
What stock Android plays, and when, is in the shell's
[pixel-haptics.md](https://github.com/okhsunrog/cheetah-shell/blob/main/docs/pixel-haptics.md).

## What it plays

The input device is `cs40l26_vibra`. feedbackd and the shell use it at the same time.

| Effect | Source | Notes |
| --- | --- | --- |
| `FF_RUMBLE`, `FF_SINE` | buzz generator at the actuator's resonance | the period of a sine is ignored |
| `FF_CUSTOM`, data `{0, index}` | waveform of `cs40l26.bin` | 14 in the stock file |
| `FF_CUSTOM`, data `{1, index}` | waveform of the chip's ROM | 39, not listened to |

The bank and index are what Google's HAL and the mainline CS40L50 driver use. The stock file has, by
index: 0 long, 1 reserved, 2 click, 3 short, 4 thud, 5 spin, 6 quick rise, 7 slow rise, 8 quick fall,
9 light tick, 10 low tick, 11-13 for manufacturing.

* **Level:** the effect's magnitude times `FF_GAIN`, as an attenuation in the firmware. For
  `FF_CUSTOM` a magnitude of 0 is full scale, because the other drivers ignore the field.
  `FF_GAIN` belongs to the device, not to the client: feedbackd sets 75% when it starts.
* **Length:** the firmware ends the effect. A waveform with length 0 plays to its end. Everything
  stops after `max_buzz_ms` (10 s, module parameter).
* **One effect at a time:** the last one started wins. Stopping an effect that has been replaced does
  nothing. Give a waveform a length a little above its own (40 ms for the click): the driver then
  knows that the firmware is free, and does not send a stop before the next effect.

`tools/haptics.py` plays all of these on the phone: `haptics.py demo`, `haptics.py wave click 60`.

## Applications: feedbackd

Applications do not open the device. They tell feedbackd what happened (`button-pressed`, a call) or
ask it for a vibration, and its theme and profile decide. Our feedbackd
(`nix/nixos/haptics.nix`, `nix/patches/feedbackd/`) can play the waveforms by name:

* **Themes:** a feedback of the type `VibraEffect` with `effect` and `magnitude`. The theme for this
  phone uses it for buttons, keys and closing a window, so squeekboard and other clients click
  without a change of their own.
* **D-Bus:** `org.sigxcpu.Feedback.Haptic.PlayEffect(app_id, effect, magnitude)`, next to `Vibrate`.
  It returns false for an unknown effect and in the `silent` profile. `Effects` lists the names:
  click, tick, low-tick, thud, spin, quick-rise, slow-rise, quick-fall.

```sh
busctl --user call org.sigxcpu.Feedback /org/sigxcpu/Feedback org.sigxcpu.Feedback.Haptic \
  PlayEffect ssd my.app click 0.8
```

The udev property `FEEDBACKD_VIBRA_EFFECTS` maps the names to waveforms, so nothing in feedbackd knows
the chip. The shell plays its clicks directly, to save the way over the bus, and stays still in the
`silent` profile too.

## Firmware files

`cs40l26.wmfw` (the DSP's program), `cs40l26.bin` (waveforms), `cs40l26-svc.bin` (closed loop) and
`cs40l26-dvl.bin` (voltage limiter) come from the vendor image (`nix/pkgs/firmware.nix`). All but the
first are optional. The closed loop matters: without its file a click rings on for about 100 ms and
is 2.7 times weaker. The loader warns that some coefficient versions differ from the program's;
stock has the same mismatch.

Loading takes about 1.7 s in udev's worker. Nothing waits for it.

## Measurements

Pixel 7 Pro, 2026-12-23. The recordings are from the phone's own microphone, so they compare effects
with each other and say nothing about acceleration.

| | Omamobile's driver | now |
| --- | ---: | ---: |
| Request to the DSP's start command, the same effect again | 2-5 ms | 0.05-0.1 ms |
| the same, after another kind of effect | | 1-4 ms |
| Two equal 7 ms taps, ratio of their peaks | 1.5 | 1.0 |
| 500 ms fade-in | restarts every 50 ms | even |

* The strength of `FF_RUMBLE` did not change: within 0.2 dB before and after the level moved to the
  attenuation, with the same firmware files.
* The level of the click follows the magnitude from 100% down to 5%.

## Not done

* **Hibernation.** The DSP is kept awake while the driver is bound. Stock lets it sleep after 2 s.
  The cost has not been measured.
* **The interrupt.** Amplifier errors are not read or released.
* **Calibration.** Resonance and resistance are the board's defaults, 145 Hz and 13 ohm. The factory
  values of this phone are within 3% of them.
* **Composed effects (OWT)** and vibration from an audio stream.

## Cirrus Logic's own driver

It was posted in 2023 and 2025 as an MFD with input and ASoC children and has not been merged; the
review asked for a much smaller core. We took its patch for several coefficient files as it is. Its
effects code is not a good base: it reads the magnitude as 0-255, so that feedbackd would always
play at full level, takes the gain in percent, switches `FF_RUMBLE` off, and waits for microseconds
between rounds where it means milliseconds.
