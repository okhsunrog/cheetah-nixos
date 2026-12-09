# NixOS on Pixel 7 Pro (cheetah)

Mainline Linux (Omamobile's kernel, v7.3-rc6 + gs201) and NixOS on the Pixel 7 Pro, next to a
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
| `pkgs/kernel.nix` | linux-omamobile tag + `patches/kernel/`, cross-built (GCC) |
| `initramfs/init`, `pkgs/initramfs.nix` | storage guard (only `*_b` and `linux` writable), USB NCM + ACM rescue, handover to NixOS |
| `pkgs/boot-images.nix` | DTB per soc_id, empty dtbo, header v4 images, AVB footers |
| `pkgs/firmware.nix` | firmware from the owner's factory image (fixed-output, never in git) + Mali CSF |
| `nixos/` | the system: hardware policy, boot-success, Phosh, rootfs image |

## Everyday commands (from ~/cheetah_dev)

- `ssh cheetah` (NixOS) / `ssh cheetah-rescue` (initramfs rescue shell); serial console on `/dev/ttyACM0`.
- `tools/deploy.sh` -- rebuild and switch the NixOS system on the phone (builds on the phone).
- `tools/push-boot.sh` -- after kernel/initramfs/DTB changes: write slot B's images, then reboot.
- `tools/kbuild.sh` -- incremental kernel build in `kernel/out` (worktree `kernel/src`, branch `cheetah`).
- First install / full reflash from fastboot: `tools/flash-slot-b.sh IMAGES [ROOTFS_SPARSE]`.

## Safety

- Never write LUN1/LUN2 (bootloader): this phone's BootROM rejects the public recovery BL1, a
  broken bootloader is permanent. `fastboot flash bootloader` also resets the partition table.
- Never OTA Android (it would write slot B); update it with `fastboot --slot a update`.
- Linux never writes `efs`, `efs_backup`, `modem_userdata`, `persist`, `modem_*`, `devinfo`
  (except the slot bytes via cheetah-bootctl). Backups: `../backup/`.
