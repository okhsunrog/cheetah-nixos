# NixOS on Pixel 7 Pro (cheetah)

Mainline Linux (Omamobile's kernel rebased onto stable v7.3.8) and NixOS on the Pixel 7 Pro, next to a
working Android on slot A. Built on the hardware work of [Omamobile](https://github.com/derekross/omamobile)
(MIT; kernel patches GPL-2.0): kernel, device tree, initramfs init, firmware extraction, driver policy.

## Layout on the phone

- Slot A: Android (stock CP4A + KernelSU Next), its own 64 GiB `userdata`.
- Slot B: our boot images (`boot`, `init_boot`, `vendor_boot`, `vendor_kernel_boot`, `dtbo`).
- `linux` (LUN0 partition 32, 165 GiB, ext4 label `nixos`): the NixOS root.
- Switch OS: `fastboot --set-active=a|b`. Linux marks slot B successful on every good boot.

## Pieces

| | |
|---|---|
| `pkgs/kernel.nix` | cross-built (GCC). Branch `cheetah-7.3.8` of `../upstream/linux-omamobile` (Omamobile's 905 commits rebased onto v7.3.8 + ours; after committing there, `nix flake update linux-cheetah-738`). |
| `initramfs/init`, `pkgs/initramfs.nix` | storage guard (only `*_b` and `linux` writable), USB NCM + ACM rescue, handover to NixOS |
| `pkgs/boot-images.nix` | DTB per soc_id, empty dtbo, header v4 images, AVB footers |
| `nixos/device.nix` | `cheetah.*` device facts and boot settings; builds the initramfs and boot images from the configuration (`system.build.cheetahBootImages`, flake `.#bootImages`) |
| `pkgs/firmware.nix` | firmware from the owner's factory image (fixed-output, never in git) + Mali CSF |
| `nixos/` | the system: hardware policy, boot-success, Phosh, rootfs image |

## Everyday commands (from ~/cheetah_dev)

- `ssh cheetah` (NixOS) / `ssh cheetah-rescue` (initramfs rescue shell); serial console on `/dev/ttyACM0`.
- `tools/deploy.sh` -- rebuild and switch the NixOS system on the phone (builds on the phone).
- `tools/push-boot.sh` -- after kernel/initramfs/DTB changes: write slot B's images, then reboot.
- `tools/kbuild.sh` -- incremental kernel build in `kernel/out-7.3.8` (worktree `kernel/src-7.3.8`, branch `cheetah-7.3.8`).
- `ssh cheetah-wifi` / `cheetah.lan` (10.77.77.139, static lease on the router) when off the cable.
- First install / full reflash from fastboot: `tools/flash-slot-b.sh IMAGES [ROOTFS_SPARSE]`.

## System sleep

The compositor turns the panel off. The watcher then waits for
`cheetah.sleep.delaySeconds` (30 by default) and checks the panel,
charging, USB, logins, SSH, inhibitors, media and calls before asking
logind to suspend. `cheetah-sleep check` reports the first blocker without
requesting sleep. A connected USB cable and an active SSH session are
both expected blockers. Touch wake is opt-in via `cheetah.sleep.wakeOnTouch`.

| `cheetah.sleep.mode` | logind configuration | Board behavior |
|---|---|---|
| `"s2idle"` | `SuspendState=freeze` | Device suspend and per-CPU idle. |
| `"deep"` | `SuspendState=mem`, `MemorySleepMode=deep` | GS201 SYS_SLEEP, Wi-Fi firmware retained, PCI wake disabled for BCM4389. |

Cheetah selects `"deep"` in the board configuration. Use
`cheetah.sleep.mode = "s2idle";` for the fallback. The kernel still boots
with `mem_sleep_default=s2idle`. Check the effective
settings with `systemd-analyze cat-config systemd/sleep.conf`. The deep
policy requires `/sys/devices/gs201-sleep`. Switching between the two
policies on identical kernel and DT images only requires a system generation.
Reboot into it so the PCI wake rule also runs on interface creation.
Choose the matching s2idle generation to revert the policy. A generation
change alone cannot undo a kernel image or DT update.

For the first physical Power test use an independent RTC backup.
Check the boot ID and both `sleep_soc_down` and `sleep_mif_down` in
`/sys/kernel/debug/gs201_flexpmu` before and after the test. Check
`/sys/kernel/debug/gs201_sleep` for the CPU hint, wake status and
restored rails. A successful PM request alone does not establish MIF
collapse. Wi-Fi can reconnect after a wake. It cannot wake this port
from SYS_SLEEP on an incoming network packet.

The host checks cover both policies, a mocked guard and the release
kernel modules. Run them before replacing a module overlay.

~~~sh
nix build --no-link .#checks.x86_64-linux.cheetah-sleep .#checks.x86_64-linux.cheetah-sleep-kernel
~~~

## Optional ODPM channel map

The normal `odpm` overlay keeps the 24 channels used in the stock comparison.
For a separate diagnostic build, append `"standby-bucks-odpm"` after `"odpm"`
in `cheetah.boot.dtbOverlays`. Use the original channel map as the base.
This replaces ten inputs on the two meters with the remaining converter
outputs. The external shunts stay in place. The overlay contains no
supply or regulator changes.

Measure both variants in matched conditions. Treat the maps as separate
sets of observations. Shared channels and cascaded regulators prevent
adding their totals. Restore the normal map after the comparison.

## Safety

- Never write LUN1/LUN2 (bootloader): this phone's BootROM rejects the public recovery BL1, a
  broken bootloader is permanent. `fastboot flash bootloader` also resets the partition table.
- Never OTA Android (it would write slot B); update it with `fastboot --slot a update`.
- Linux never writes `efs`, `efs_backup`, `modem_userdata`, `persist`, `modem_*`, `devinfo`
  (except the slot bytes via cheetah-bootctl). Backups: `../backup/`.
