# Cameras

All four work since 2026-12-23: raw frames go from the CSIS receiver to memory, past Google's image
processor, and libcamera's software ISP turns them into pictures on the GPU. The drivers, the libcamera
series and the camera application are Omamobile's (`device/cheetah/CAMERA-PLAN.md` there has the bring-up).

| Camera | Sensor | Link | Full mode, raw | Focus |
|---|---|---|---|---|
| Main | Samsung S5KGN1 | 1, C-PHY | 4080x3072, 9 fps | AK7375 |
| Ultrawide | Sony IMX386 | 2, D-PHY | 4032x3016, 21 fps | AK7375 |
| Telephoto | Samsung S5KGM5 | 4, C-PHY | 4032x3024, 13 fps | SEM1215SA |
| Front | Samsung S5K3J1 | 0, D-PHY | 3840x2736, 26 fps | fixed |

The binned modes (2016x1512 and 1920x1080 on the front) run at 30 fps. One camera streams at a time: the
links share a write DMA. It loses lines that come faster than about 400 MB/s, so the sensors' lines are
longer than on stock, and the full modes slower.

## Parts

| What | Where |
|---|---|
| Drivers | kernel branch: `gs201-csis`, `phy-gs201-mipi-dcphy-rx`, `imx386`, `s5kgn1` (all three Samsung sensors), `ak7375`, `sem1215`, `slg51002-regulator`, `gpio-s2mpg13` |
| Device tree | Omamobile's overlays `camera-*` (`nix/nixos/configuration.nix`) |
| Register lists of the sensors and the PHY | from the camera HAL of our own factory image, never in git (`nix/pkgs/firmware.nix` says how) |
| libcamera 0.7.2 and 57 patches | `nix/pkgs/libcamera.nix`, only for PipeWire, WirePlumber and omacam |
| omacam | `nix/pkgs/omacam.nix` |
| Loading, names in PipeWire | `nix/nixos/camera.nix` |

The drivers load 40 s after boot (`omamobile-camera.timer`). If the phone hangs there, the next boot leaves
them alone until `omamobile-camera-start --retry`.

## Use

    cam -l                                                  # the cameras
    cam -c2 --capture=60 --file=/tmp/f-#.ppm --stream pixelformat=RGB888,width=2016,height=1512
    cam -c2 --capture=5 --file=/tmp/f-#.dng -s role=raw,width=4080,height=3072
    omacam --script "wait 4; shutter; wait 4; quit" --output-dir /tmp/out     # without touching the phone
    journalctl -t omacam

With `cam` the main camera is 2, the ultrawide 3, the telephoto 4 and the front one 1. PipeWire has them as
"Main camera" and so on, for browsers and calls.

omacam takes stills in the full modes, records 1080p with the MFC's encoder and merges bursts for Night (12
frames) and HDR (8). A merge takes 3 s.

## Power

WirePlumber's libcamera plugin keeps the nodes of every camera open for the whole session. That had three
effects, all gone:

- `ak7375` powered the lens while its node was open. Now the sensor's driver does it, during a stream and
  for one second after.
- The CSIS domain stayed on while the drivers were loaded. Now it is on during a stream.
- `cheetah-sleep` refused to sleep, because `/dev/video*` was in use. For the receivers it now looks at the
  runtime status.

After a system sleep `ak7375` also powered lenses that were off before (fix from Omamobile's kernel PR 426).

Idle, all rails that ODPM meters (`tools/odpm.py`), with WirePlumber running:

| mW | Drivers as they were | Now |
|---|---|---|
| VDD_CAM | 19.4 | 14.4 |
| All rails, panel on | 716 | 688 |
| All rails, panel off | 494 | 482 |

The supply of the lenses is not metered. What is left is within the noise: with the drivers loaded, unloaded
and loaded again in one boot, 536, 526 and 513 mW while the phone cooled down.

## Checked

- 40 starts in turn on the four cameras, and 66 more of random length on the front and the ultrawide: no
  error while a camera streamed.
- Three deep sleeps with the drivers loaded and WirePlumber running, twice, then a capture from each camera.
- MIF switched between 2028 and 3172 MHz (the receiver asks for at least 2028) twenty times a second during
  captures: no error.
- WDMA errors in the log (`LASTDATA`, 36 to 41 at once) come only after the driver has begun to stop: the
  sensor ends in the middle of a frame. The counter counts interrupts, not frames.
- Autofocus completes on the three back cameras.

Not checked: the picture of the front camera (it lay on the table), a video call, moving subjects.

## Known problems

- libcamera reports a new exposure a frame before the S5KGN1 has it. HDR in omacam put copies of objects all
  over the picture, usually from the second burst on: the first frame was still brighter, became the
  reference, and nothing matched it. `nix/patches/omacam/0001-burst-margin.patch` leaves two frames out.
  Anything else that changes the exposure and trusts the metadata has the same problem.
- Colours are tuned by eye (Omamobile's `docs/CAMERA-QUALITY-PLAN.md`), without a chart.
- No stabilisation in the viewfinder, no phase detection autofocus.
