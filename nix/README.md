# NixOS on Pixel 7 Pro (cheetah)

Mainline Linux (Omamobile's kernel rebased onto v7.4) and NixOS on the Pixel 7 Pro, next to a
working Android on slot A. Built on the hardware work of [Omamobile](https://github.com/derekross/omamobile)
(MIT; kernel patches GPL-2.0): kernel, device tree, initramfs init, firmware extraction, driver policy.

## Layout on the phone

- Slot A: Android (stock CP4A + KernelSU Next), its own 64 GiB `userdata`.
- Slot B: our boot images (`boot`, `init_boot`, `vendor_boot`, `vendor_kernel_boot`, `dtbo`).
- `linux` (LUN0 partition 32, 165 GiB, ext4 label `nixos`): the NixOS root.
- Switch OS: from Settings, or with a cable `fastboot --set-active=a|b` ([two systems](../docs/two-systems.md)). Linux marks slot B successful on every good boot.

## Pieces

| | |
|---|---|
| `pkgs/kernel.nix` | Cross-built with GCC from [linux-cheetah](https://github.com/okhsunrog/linux-cheetah/tree/cheetah-7.4). After pushing a full kernel update, run `nix flake update linux-cheetah-74 linux-cheetah-mods` from `nix/` when the module list is empty. |
| `initramfs/init`, `pkgs/initramfs.nix` | storage guard (only `*_b` and `linux` writable), USB NCM + ACM rescue, handover to NixOS |
| `pkgs/boot-images.nix` | DTB per soc_id, empty dtbo, header v4 images, AVB footers |
| `nixos/device.nix` | `cheetah.*` device facts and boot settings; builds the initramfs and boot images from the configuration (`system.build.cheetahBootImages`, flake `.#bootImages`) |
| `pkgs/firmware.nix` | firmware from the owner's factory image (fixed-output, never in git) + Mali CSF |
| `nixos/` | Board policy, boot success, Cheetah Shell, power management, Phosh fallback and rootfs image |

## Linux 7.4

The default `cheetah` system, boot images, kernel development shell and
module builds use the same pinned kernel. The release string is
`7.4.0-cheetah`. Keep `kmods/list.nix` empty until a newer driver is
needed, then export it from `cheetah-7.4` with `tools/kmods-pack.sh`.

From `nix/`, build the kernel and the overlaid DTB and run the checks with

```sh
nix build --no-link --max-jobs 1 --cores 8 --print-out-paths \
  '.#kernel^*' .#nixosConfigurations.cheetah.config.system.build.cheetahDtb \
  .#checks.x86_64-linux.cheetah-sleep \
  .#checks.x86_64-linux.cheetah-sleep-kernel
```

Generation 106 uses the [RCU fix](https://github.com/okhsunrog/linux-cheetah/commit/f1a09b0db7170494c15529b8227d028236d98643).
Generation 105 retains the previous 7.4 kernel, modules and DTB.
To select it once, run `pocketboot boot-next --generation 105` on the
phone and reboot normally. Generation 104 still carries Linux 7.3.8.

### Pixel 7 Pro validation on 2026-12-21

Pocketboot first selected a separate toplevel with generation 104's userspace
inputs. The same system then booted normally as generation 105. The running GNU build ID
`ad765584ad8a0c14426b130fcee3045fdf762a1d` matched the kernel built from
`42f47054e7`. The initial 7.4 boot had no USB data link. Linux 7.4 uses
`n_phy_cfg` both to register PHYs and to validate DT indices. The GS201
table had a zero count, so both lookups warned in `exynos5_usbdrd_phy_xlate`.
Setting the array count restored USB with the same DTB.

The panel woke at 120 Hz and returned to 60 Hz without flip timeouts.
One 12-second s2idle test with charging explicitly inhibited woke on the
S2MPG12 parent IRQ 105. The RTC interrupt count advanced once and the
power key count stayed at zero. USB re-enumerated at 10 Gbit/s, a 32 MiB
SSH round trip matched by SHA-256, Wi-Fi SSH worked and PD reported 5 V / 3 A.
The parent recorded one unhandled interrupt after resume. Check the IRQ
counts before repeating the test. On an earlier 7.3.8 boot, IRQ 105 had
already logged “nobody cared” before the RTC wake failed. Power woke that
session and USB returned at 480 Mbit/s without a cable change.

One minute with the panel asleep, USB at 10 Gbit/s and Wi-Fi connected
gave 623 mW on 7.3.8 and 644 mW on 7.4 across 24 ODPM channels. These
single windows measure rail sums. Battery draw and Qi handover still
need separate tests.

Four explicit deep sleep attempts used a dark panel, Wi-Fi, a temporary
charge hold at 5 V and RTC alarms. The 12, 15 and 20 second trials passed
`tools/check-gs201-resume.sh` in the same boot. SoC and MIF counts each
advanced from 0 to 3. All four rails were restored, UFS direct reads
matched and UFS and PCIe error counts stayed at zero.

The second attempt (30 seconds) returned immediately. Linux recorded
`-95`, the coordinator recorded `-11` at `0x701` and neither firmware
counter advanced. The later RTC interrupt occurred while awake. USB
fell to 480 Mbit/s after the first wake and stayed there until a DWC3
driver rebind over Wi-Fi. The last wake retained 10 Gbit/s.
The kernel boots with `s2idle` selected, but logind explicitly selects
`deep` for suspend. See the [generation 105 follow-up](../docs/gs201-sleep-74.md).

## Everyday commands (from ~/cheetah_dev)

- `ssh cheetah` (NixOS) / `ssh cheetah-rescue` (initramfs rescue shell); serial console on `/dev/ttyACM0`.
- `tools/deploy.sh` -- rebuild and switch the NixOS system on the phone (builds on the phone).
- `tools/push-boot.sh` -- refresh the first-stage images only when changing the early loader or recovery environment. Check the image set before writing.
- `tools/kbuild.sh` -- incremental kernel build in `kernel/out-7.4` (worktree `kernel/src-7.4`, branch `cheetah-7.4`).
- `ssh cheetah-wifi` / `cheetah.lan` (10.77.77.139, static lease on the router) when off the cable.
  If the host rejects the system libvirt SSH include, use `ssh -F "$HOME/.ssh/config" cheetah-wifi` with the configured host alias.
- First install / full reflash from fastboot: `tools/flash-slot-b.sh IMAGES [ROOTFS_SPARSE]`.

## Development phone · 2026-12-21

Generation 106 on slot B uses Cheetah Shell and cheetah-powerd. Both binaries come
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

The kernel pin includes TCPM, max17042_battery, p9412_charger and
max77759_charger. The [module overlay list](kmods/list.nix) is empty.
For subsequent module-only work, add the drivers there and run
`tools/kmods-pack.sh REV` from the workspace root. Changes to built-ins
or shared interfaces need a matching kernel and modules. A live switch
leaves the running kernel and already loaded modules in place.

### Selecting an image

ABL starts the kernel in `boot_b` with the slot DTB and initramfs from
`vendor_kernel_boot_b`. Pocketboot reads the profile from the mounted root.
Ordinary boot, menu selection, menu timeout and `boot-next` use the same test.
The initramfs records the first kernel path, overlaid DTB path and ordered
kernel parameters in `/etc/pocketboot/{kernel,dtb,kernel-params}`. A matching
generation can start its init immediately. A mismatch triggers early kexec
before GPU, AoC and Trusty start. The next initramfs consumes
`pocketboot.boot=<toplevel>` and hands over to that generation once.

[device.nix](nixos/device.nix) supplies the overlaid board tree in Bootspec
extension `org.pocketboot.dtb.v1`. The loader keeps board-specific firmware
data and reserved memory from ABL. Legacy generations without this extension
inherit the slot tree. When upgrading just the loader, preserve the installed
slot kernel identity, parameters and DTB. Omit an unknown DTB marker. A
freshly built vendor image claiming a different installed kernel would make
the fast path unsafe. Use matching images when replacing the whole first stage.

For a new generation use `tools/deploy.sh boot` and reboot. A generation
kernel or DTB update does not require writing either boot partition.
For a one-shot rollback use `pocketboot boot-next --generation 105` and a
normal reboot. Avoid a late kexec from the running desktop. Hold Volume Up
during startup to open the menu. Rescue is below the generation list.
If a jump fails before the second Pocketboot starts, the next cold boot
consumes `/var/lib/pocketboot/kexec-pending` and enters rescue.

Check the profile, selected system, kernel identity and live DT independently.
The same release string can identify several builds.

```sh
readlink /nix/var/nix/profiles/system
readlink /run/booted-system
pocketboot list
tr ' ' '\n' </proc/cmdline | grep '^pocketboot.boot='
head -c 36 /sys/kernel/notes | tail -c 20 | od -An -tx1
ls /proc/device-tree/soc@0/clock-controller@11000000/*-supply
ls /proc/device-tree/soc@0/usi@10da00c0/i2c@10da0000/wireless-charger@3c
```

The boot argument is present only after kexec. Generation 89 on the
original slot kernel exercises direct handover and lacks these new DT nodes.
It boots the shell and USB, with a known ordering cycle between the old
power profile service, power-profiles-daemon and multi-user.target.
Systemd reports degraded in 89. Generations 104 through 106 boot with no cycle.

## System sleep

A short Power press only toggles the display. **Automatic sleep is off**
on this development phone. With `cheetah.sleep.automatic = false` the
watcher unit is absent. logind ignores idle and short Power events. Its
long-press poweroff action is unchanged.

To suspend explicitly, disconnect USB, lift the phone off the pad and tap
Sleep in the power menu. An idle Qi receiver may stay enabled. The shell checks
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
Choose the matching s2idle generation to revert the policy. Older generations
that lack a DTB use the first-stage tree.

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
