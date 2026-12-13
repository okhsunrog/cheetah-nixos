# cheetah-color

Host tools for the Pixel 7 Pro (GS201, SDC S6E3HC4). The reader understands
the DQE part of Google's DisplayColor protobuf. Unknown fields are skipped.
It leaves the original protobuf untouched and does not print the serial.
The export command writes a device-specific SDR profile for the shell.

## Capture stock Android

Use the rooted cheetah with KernelSU BusyBox. Choose an explicit ADB serial.
Keep an animation running on the display while collecting. Slow scrolling in
Display settings worked for SDR. The Enhanced HDR brightness preview supplies
a reproducible mixed HDR/SDR case. Keep brightness and the selected mode
constant throughout a sample.

```sh
umask 077
scripts/android-snapshot "$serial" "$dir/adaptive"
adb -s "$serial" exec-out su -c 'cat /mnt/vendor/persist/display/factory_cal0.pb' > "$dir/factory.pb"
cargo run --locked -- inspect "$dir/factory.pb"
cargo run --locked -- match "$dir/adaptive" "$dir/factory.pb"
cargo run --locked -- diff "$dir/adaptive" "$dir/natural"
cargo run --locked -- patterns "$dir/new-patterns"
```

Keep these files private and outside the checkout. The generic profile is
`/vendor/etc/display_golden_sdc-s6e3hc4_cal0.pb`. A successful decode only
identifies the model. It does not verify that a file belongs to this unit.

The script only reads a fixed set of DQE0 and active DPP debugfs entries,
plus display metadata. It mounts debugfs read-only in a private mount
namespace if needed. No clock tree walk or direct physical memory access.
Self-refresh can yield zero bytes. The parser rejects empty, truncated,
out-of-order and mixed-metadata captures. Sequential debugfs reads are not
an atomic snapshot. A block reported off while DECON is idle can be misleading.

`match` shows sum of absolute differences, target name and indexing, followed
by changed/usable samples and maximum delta at a zero-based index for R, G
and B. The alternative CGC order swaps the red and blue input axes, keeping
the output channels intact. Live CGC reads can contain 0xdeadc0de. The tool
excludes these holes, reports coverage, and never fills in the missing
values. Other in-range samples can also be unstable. A low score with
partial coverage cannot identify a factory transform.

The patterns are 16-bit sRGB PNGs. The three horizontal sections of
`gradient.png` use 256, 1024 and 1440 different grey levels. Viewing software
may reduce them to 8 bits.

## Passive S6E3HC4 transition history

On a kernel with the GS201 wake recorder, first save the history while
the fault is visible. This reads memory only. Keep the screen on the
same image for the external photo and the separate panel snapshot.

```sh
umask 077
ssh root@cheetah.local cat /sys/kernel/debug/1c2c0000.dsi/wake_history > "$dir/wake.txt"
cargo run --locked -- wake "$dir/wake.txt"
```

This file belongs to the DSIM host. The panel registers below are in
the sibling directory ending in `.dsi.0`. The recorder keeps the last
eight sleep attempts in RAM, up to 128 events per attempt. It starts
at panel disable and includes the black frame, the panel enable path
and the first plane after enable. Reboots clear it. An in-progress
transition can be incomplete. A nonzero dropped count marks truncation.

Each row starts with a monotonic timestamp in nanoseconds. A `tx` row
contains the DSIM transfer result, the transfer duration in microseconds
and up to six bytes of a DCS write, or the `pps` marker. Negative results
are errors. A positive result reports that the host sent the packet.
The panel may still have ignored a command. The controller records
shadow request masks in hex and frame start and done counters in decimal.
A latch value of 1 means that the driver observed the latch at frame
done. A successful wait has value 0. The timestamps use the kernel's
monotonic clock, which excludes system suspend.

The report shows the last Display Off (28) and AMP (F4 50) to Sleep In
(10), time between sleep and prepare, delay to Sleep Out (11), the
black frame, Display On (29), the first brightness command (51) and
the first plane completion. The `tx35_us` field measures the TE On transfer in microseconds.
The remaining intervals are start-to-start in milliseconds.
A dash indicates missing or reversed endpoints. Keep the original file
to examine the full sequence. Use an optical observation to classify
the appearance of the screen.

### Comparing panel sleep sequences

Record the current values before testing the first Power cycle and
restore them afterwards. Defaults vary across kernel builds. The first
blank during boot resets inherited state independently of the switches.

| Setting in sysfs | Effect when enabled |
| --- | --- |
| `/sys/module/panel_samsung_s6e3hc4/parameters/single_off` | Skip a second Display Off when backlight blanking succeeded. A failed transfer still allows a retry. |
| `/sys/module/panel_samsung_s6e3hc4/parameters/soft_sleep` | Keep supplies on and leave reset deasserted during sleep after native initialization. |
| `/sys/module/panel_samsung_s6e3hc4/parameters/reset_on_wake` | Pulse reset just before DSC initialization on return from soft sleep. Available from 6e67c3c436. |
| `/sys/module/gs_decon/parameters/sleep_te` | After Display Off, wait for a hardware TE edge with the trigger masked, then allow 8.82 ms before Sleep In. |

`pre_off_f7_to_28` measures the time between the last successful F7 0F
frequency update before blank and the first successful Display Off.
`11_to_29` measures Sleep Out to Display On. A reset on prepare adds time
to `prepare_to_11`, before this interval. Use the module parameters and
the trace together. The trace has no direct GPIO measurement.

The host command `cargo run --locked -- wake wake.txt` reports the
observed count of successful Display Off commands and the time from the
last AMP write to Sleep In. With the wait selected, `te_wait` measures
the counter wait and `edge_to_10` measures the time from edge detection
to issuing Sleep In. A negative `sleep_te_edge` result is a failed wait.
The driver continues shutdown on timeout. Such a sample does not establish
a synchronized transition. A dash in both timing columns is normal with
older kernels and when the wait is disabled.

Verify the waveform on the **first soft wake** after each fresh boot.
The earlier reset of the inherited bootloader state is a separate cycle.
Report both counts, keep the same input pixels, backlight, refresh history
and camera setup, and separate a new transition into dark shadows from
persistence of an already dark state.

## Linux panel readback

With the display awake, capture the suspected fault **before** cycling
Power, resetting the display or changing the brightness. Repeat at the
same refresh rate, brightness and HBM state after recovery.

```sh
ssh root@cheetah.local bash -s < scripts/panel-snapshot > "$dir/dark.txt"
ssh root@cheetah.local bash -s < scripts/panel-snapshot > "$dir/recovered.txt"
diff -u "$dir/dark.txt" "$dir/recovered.txt"
```

The script prints the DECON rate and backlight setting, then live
`name command:offset bytes` fields in hex, in panel wire order.
The files in `/sys/kernel/debug/1c2c0000.dsi.0/` require root. Use
`panel_status` alone for standard DCS queries. `panel_vendor` temporarily
opens Samsung level 2, selects known offsets with B0 and closes level 2
under the panel lock. It does not program the sampled parameters.
Each file is a separate transaction. The script checks the rate and
backlight at both ends, but cannot rule out a change and return in between.
An asleep panel refuses reads. There is no continuous sampling.

## Linux scanout test

Build `scripts/kms-test.c` for the phone with libdrm headers. It uses direct
DRM ioctls and no libdrm runtime. Run with Cheetah Shell stopped, fbdev
active and the GS201 KMS driver loaded with the corresponding dqe level.
The tool owns the whole display during each run. It restores bypass and
returns control to the console on normal exit.

```sh
"$CC" -O2 -Wall -Wextra -Werror -I"$DRM_INCLUDE" scripts/kms-test.c -o kms-test
./kms-test lut      # dqe=2 or 3, 8-bit scanout
./kms-test ten      # dqe=3, also switch to XR30 and AR30
./kms-test visual   # dqe=3, four seconds per step
./kms-test sleep    # dqe=3, screen_off=2, disable CRTC and wake from AR30
./kms-test cycles   # six CRTC disable and wake cycles with the same grey steps
```

In portrait, look for red, green and blue from left to right and a smooth
black-to-white ramp below. Identity must look like bypass. Only the red
channel should disappear during the third step. Check the physical output
with a second camera, since a framebuffer capture precedes DQE. Check
`panel_asleep`, `refresh_hz`, `flips_late` and `flip_timeouts` under
`/sys/devices/platform/soc@0/1c240000.display-controller/stats` as well.

## Validation

```sh
cargo test --locked
cargo clippy --locked --all-targets -- -D warnings
shellcheck scripts/android-snapshot
```

See [the Pixel measurements](measurements.md) for what has been verified.

## Capture and verify the actual sRGB pipeline

On rooted stock cheetah the CGC register dump can include stale SRAM.
Build `scripts/android-cgc.c` for static Linux arm64, push it to
`/data/local/tmp/cheetah-cgc` with adb, and give it execute permission.
The helper checks the HWC process name and reads the two uncached CGC
DMA buffers. Run the desired mode with a moving SDR stimulus, HDR absent
and Night Light off. The included test activity in scripts/probe takes an
integer extra named mode (0 default, 1 wide color, 2 HDR). Confirm the
actual dataspace and stage status in the capture.

```sh
umask 077
scripts/android-snapshot "$serial" "$dir/natural.snap"
adb -s "$serial" exec-out su -c '/data/local/tmp/cheetah-cgc $(pidof android.hardware.composer.hwc3-service.pixel)' > "$dir/natural.banks"
cargo run --locked -- match "$dir/natural.snap" "$dir/factory.pb" --banks "$dir/natural.banks"
cargo run --locked -- export "$dir/natural.snap" "$dir/natural.banks" "$dir/natural.bin"
```

Repeat for Adaptive using separate filenames. Both banks must match.
Keep the captures and exports private. On that same phone install just
natural.bin and adaptive.bin under /var/lib/cheetah-color, root:video
0640. The v1 layout is seven ASCII bytes GS201v1, a byte for degamma
enabled, 65 shared input values (zero if bypassed), 65 RGB output values,
4913 RGB CGC nodes in B-fast order and FNV-1a32 over all preceding bytes.
Values are little-endian u16 with 4096 representing unity.

`kms-test verify /var/lib/cheetah-color/natural.bin` reads the active DRM
properties while the shell is running. Disable correction and Night Light.
With the shell stopped, use `kms-test matrix` for the two matrix domains
and axis order, `kms-test probe` for interpolation, and
`kms-test levels /var/lib/cheetah-color/natural.bin` for grey steps over
mode, depth and sleep transitions. Compare the panel externally. These
tests temporarily replace the primary framebuffer.
