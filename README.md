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
| `nixos/` | Board policy, boot success, Cheetah Shell, power management, Phosh fallback and rootfs image |

## Everyday commands (from ~/cheetah_dev)

- `ssh cheetah` (NixOS) / `ssh cheetah-rescue` (initramfs rescue shell); serial console on `/dev/ttyACM0`.
- `tools/deploy.sh` -- rebuild and switch the NixOS system on the phone (builds on the phone).
- `tools/push-boot.sh` -- after kernel/initramfs/DTB changes: write slot B's images, then reboot.
- `tools/kbuild.sh` -- incremental kernel build in `kernel/out-7.3.8` (worktree `kernel/src-7.3.8`, branch `cheetah-7.3.8`).
- `ssh cheetah-wifi` / `cheetah.lan` (10.77.77.139, static lease on the router) when off the cable.
  If the host rejects the system libvirt SSH include, use `ssh -F "$HOME/.ssh/config" cheetah-wifi` with the configured host alias.
- First install / full reflash from fastboot: `tools/flash-slot-b.sh IMAGES [ROOTFS_SPARSE]`.

## Development phone · 2026-12-14

Generation 103 uses Cheetah Shell and cheetah-powerd. Both binaries come
from the same shell input. The [board power service](nixos/powerd.nix)
installs the system bus rules and starts the daemon at graphical.target.
[Hardware policy](nixos/hardware.nix) registers P9412 on old device trees,
starts supervised Qi and configures the 75/80% fallback. USB takes priority.
Settings → Battery persists the charge policy and offers a temporary pause
or a single charge to 100%. The default profile is balanced on this unit.

The [power profile watcher](nixos/thermal.nix) applies the standard D-Bus
selection to CPU, GPU and skin limits. The daemon's fake platform backend
makes all three choices available. The board watcher performs the actual
writes. All three profiles retain charging and SoC protections. The global
schedutil interval is 2000 µs, set by cheetah-cpu-boost after the droop
guard becomes available.

Run these read-only checks on the phone as root or the configured session user.

```sh
readlink /nix/var/nix/profiles/system
readlink /run/current-system
systemctl is-active cheetah-shell cheetah-powerd cheetah-power-profile cheetah-qi cheetah-qi-auto
powerprofilesctl get
cat /sys/devices/system/cpu/cpufreq/schedutil/rate_limit_us
cat /sys/class/power_supply/max77759-charger/device/wcin_state
busctl --system call org.cheetah.Power1 /org/cheetah/Power1 org.cheetah.Power1 Snapshot
```

With automatic Qi enabled and no field, expect `waiting`. With a cable, also
check wired online and battery current. `waiting` alone does not establish
which input conducts. For policy changes prefer the UI. A direct sysfs
write can diverge from the saved preferences in /var/lib/cheetah-powerd.

### Kernel, modules and Pocketboot

The [module list](kmods/list.nix) currently updates tcpm, max17042_battery,
p9412_charger and max77759_charger. After committing kernel changes, run
`tools/kmods-pack.sh REV` from the workspace root to refresh the generated
export and flake lock. Check the diff. The module overlay requires matching
kernel interfaces. A change to a built-in driver or a shared structure can
require a full kernel rebuild. A live switch does not replace loaded modules.
For TCPM and gauge updates reboot and compare loaded module build IDs with
the intended files in /run/current-system/kernel-modules.

[device.nix](nixos/device.nix) publishes the overlaid DTB in the Bootspec
extension `org.pocketboot.dtb.v1`. The loader already on slot B can still
use its embedded kernel and DT during normal boot. The installed generation,
running Image, loaded modules and live device tree must be checked separately.
The updated Pocketboot passed VM handover and hardware prepare/unload tests.
Updating the early initramfs and verifying the DTB handover on the phone
remain separate work. Switching generations does not flash boot partitions.

## System sleep

A short Power press only toggles the display. **Automatic sleep is off**
on this development phone. With `cheetah.sleep.automatic = false` the
watcher unit is absent. logind ignores idle and short Power events. Its
long-press poweroff action is unchanged.

To suspend explicitly, disconnect USB, lift the phone off the pad and tap
Sleep in the shade. An idle Qi receiver may stay enabled. The shell checks
the inputs again after panel blanking and uses logind with inhibitors.
A manual request can interrupt SSH. The optional automatic policy instead
checks SSH, media, calls and other blockers after the configured delay
(30 seconds by default). `cheetah-sleep check` only evaluates those guards.
See the [sleep guide](pkgs/cheetah-sleep/README.md). Touch wake is opt-in.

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

The host checks cover both sleep modes, a mocked guard and the release
kernel modules. Run these commands from the flake directory.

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
