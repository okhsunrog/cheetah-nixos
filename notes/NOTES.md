# NOTES

Latest checkpoint: [generation 103](#2026-12-14-generation-103). Older entries retain the settings in effect at the time.

## Phone

- Pixel 7 Pro, cheetah, SKU GP4BC, hw rev MP1.0, 256 GB, 12 GB RAM.
- Bought for experiments; no user data. Bootloader unlocked, factory reset by the owner.
- Battery 2026-12-09: 392 cycles, charge_full 4900000 / design 5002000 uAh (~98 %).

## 2026-12-09: initial state (read over adb, nothing written)

- Stock Android 17 `CP4A.261205.008.B2`, SPL 2026-12-05, user/release-keys, running from **slot _b**.
- ABL `cloudripper-17.0-16466937`, baseband `g5300q-260818-261007-B-16536936`.
- verifiedbootstate orange, kernel 6.1.172-android14-11. No root.
- Owner turned off automatic system updates (developer options) and enabled stay awake.

## 2026-12-09: base choice

- Upstream mainline has no gs201 (only gs101 and laguna). postmarketOS doesn't boot cheetah.
- Omamobile (github.com/derekross/omamobile) has cheetah as its reference device: kernel
  `derekross/linux-omamobile` (mainline v7.3-rc6 based, tags `kernel-YYYY.MM.DD`, latest seen
  `kernel-2026.11.24`), every subsystem working per docs/DEVICES.md (2026-11-24).
- We take its hardware layer (kernel, DT/overlays, boot image layout, AVB footers, firmware
  extraction, device daemons) and replace Arch/Omarchy userspace with NixOS.
- Omamobile layout: Linux on slot B (boot, init_boot, vendor_boot, vendor_kernel_boot, dtbo),
  stock on slot A as fallback, both slots must carry the same ABL. Tested by them on CP2A/CP3A
  ABLs only; CP4A ABL untested.
- AVB: stock vbmeta_b chains boot and init_boot (rollback locations 2, 4). Images there need
  hash footers or ABL stops in fastboot ("BL1 requested"). Footer rollback index below the
  stored one boots when unlocked (Omamobile NOTES 2026-10-29).
- Failed slot B boot -> fallback to stock A; stock recovery then rewrote efs, efs_backup,
  modem_userdata, persist on their phone. Back up before the first foreign boot.

## 2026-12-09: factory image CP4A.261205.008.B2

- `factory/cheetah-cp4a.261205.008.b2-factory-862d8cbe.zip`,
  sha256 862d8cbe33f712263652dc61cce5df69cb637c079f5c5a3ca0236d3457bdd326 (matches Google's page).
- bootloader.img is FBPK v2 (platform gs201, cloudripper-17.0-16466937), 15 entries: ufs x2,
  partition:0..3, bl1, pbl, bl2, abl, bl31, tzsw, gsa, ldfw, ufsfwupdate.
- partition:N are FBPT v2 tables (Google's format, not GPT), decoded by `tools/fbpt.py`,
  raw copies in `factory/cp4a/partitionN.bin`:
  - LUN0: persist, klog, misc, frp, efs, efs_backup, modem_userdata, metadata, fips, A/B of
    boot, init_boot (8M), vendor_boot, vendor_kernel_boot, dtbo, vbmeta*, pvmfw, modem (200M),
    super (8136M), userdata (flags 0x10: grows to the end of the LUN).
  - LUN1 / LUN2: bootloader stages for slot a / slot b (bl1, pbl, bl2, dram_train, abl, bl31,
    tzsw, gsa, ldfw, dpm).
  - LUN3: devinfo, pinfo, blenv, mfg_data.
- So the bootloader is on LUN1/2, away from LUN0; a LUN0 repartition is restorable with the
  stock partition:0 from fastboot (to verify: whether ABL accepts a custom partition:0, and
  whether it rewrites LUN0 on its own).

## Plan

1. Stock CP4A onto slot A (set-active a, flash-all; wipes), so both slots run ABL 16466937.
2. KernelSU Next (v3.4.2, LKM android14-6.1) on init_boot_a, patched on the host with ksud.
3. Read-only backup of device-unique partitions + all GPTs into backup/, reference captures
   from the stock kernel (device tree, dmesg, modules).
4. ROM-recovery RAM test (hack-different/pixel-restore, gs201 pack): before any repartition.
5. Nix flake: linux-omamobile kernel + their config fragment, DTB + overlays, boot images with
   AVB footers, their initramfs patched to hand over to NixOS stage 2. First boots: NFS root
   from the host over USB NCM, userdata untouched.
6. Repartition LUN0 (custom partition:0: userdata fixed, nixos after it) if Android on A is kept.
7. Port Omamobile device services to NixOS modules.

Open question: keep a usable Android on slot A (needs step 6) or Linux on all of userdata?

## 2026-12-09: step 1 done, stock CP4A on slot A

- Logs: `logs/getvar-all-before-step1.txt`, `logs/step1-flash.log`.
- Before: current-slot b; slot a successful yes but unbootable yes (left so by the last OTA);
  slot b successful, retry 2. Battery 95 %, 4338 mV. secure-boot PRODUCTION, unlocked yes.
  snapshot-update-status none.
- `fastboot --set-active=a`, then by hand the steps of flash-all.sh: flash bootloader (to _a),
  reboot-bootloader, flash radio (modem_a), reboot-bootloader, `fastboot -w update image.zip`
  (fastboot 37.0.0p1, fastboot-info.txt flow: boot images and vbmeta to _a, super written from
  the bootloader, system_other to system_b, userdata + metadata erased). 188 s, no errors.
- **`fastboot flash bootloader` rewrites partition:0..3** (log: "Flashing partition
  partition:0" ... ":3", plus "ufs" twice and a ufsfwupdate sideload). Any future bootloader
  flash resets a custom LUN0 layout.
- Booted to Android afterwards (enumerated as 18d1:4ee1 MTP).

## 2026-12-09: decision: Android and Linux both, permanently

- The owner develops Android root modules and kernel modules (vpnhide: GKI kmod via kprobes,
  KPM, Zygisk, LSPosed); this phone is to be their Android test device too. Android on slot A
  need not stay stock.
- So: repartition LUN0 (userdata for Android + a NixOS partition), Linux boots from slot B.
- Never OTA Android (it writes the inactive slot = our slot B): update with
  `fastboot --slot a update` (no -w). Never flash-all / flash bootloader casually.
- Phone was on USB 2.0 (bus 3, behind the Genesys 05e3:0610 hub with the POWER-Z); owner is
  moving it to a direct USB-C port with a better cable.

## 2026-12-09: USB, KernelSU Next image prepared

- Phone now on bus 2 directly: USB 3.20, 10000 Mb/s (18d1:4ee1 during setup).
- KernelSU Next v3.4.2 assets in `downloads/kernelsu-next-v3.4.2/` (ksud x86_64 musl,
  aarch64_android14-6.1_kernelsu.ko, manager APK).
- `out/kernelsu/init_boot-cp4a-ksun-3.4.2.img` = stock CP4A init_boot patched by
  `ksud boot-patch -m <ko> --kmi android14-6.1 --allow-shell` (adb shell gets root without a
  prompt: test device). sha256 dd871b94...; stock becf6196...
- ksud keeps the AVB hash footer (stale digest, updated original size): rollback index
  1796428800 (= CP4A, 2026-12-05). A digest mismatch is fine unlocked; a missing footer is not.
- CP4A footers carry rollback index 1796428800: slot B images for Linux need a footer index
  (Omamobile ships CP2A's 1783209600, below it, which unlocked ABL accepted on CP3A).

## 2026-12-09: step 2 done, KernelSU Next on slot A

- Manager APK installed, `fastboot flash init_boot_a out/kernelsu/init_boot-cp4a-ksun-3.4.2.img`
  (log `logs/step2-kernelsu.log`). Root works: `adb shell su -c id` -> uid 0, `u:r:ksu:s0`.
  The first `su` right after boot_completed failed (ksud not up yet); fine a few seconds later.
- The phone has no lock screen password on purpose: reachable over adb right after boot.

## 2026-12-09: step 3 done, read-only backup and stock reference

- `tools/backup-android.sh backup/2026-12-09-android-cp4a` (log `logs/step3-backup.log`): whole
  sdb, sdc, sdd (both GPT copies each), sda head up to super (primary GPT + every small LUN0
  partition, 1230921728 bytes), sda tail 1 MiB (backup GPT), named copies of efs, efs_backup,
  modem_userdata, persist, misc, frp, metadata, fips, devinfo, pinfo, blenv, mfg_data. Every
  file sha256 matched phone vs host; each named partition read twice, identical. SHA256SUMS,
  LAYOUT.txt inside. GPT headers and entry CRCs valid on all 4 LUNs (primary and backup).
- LUN0 (sda): 4096-byte LBAs, last LBA 62436351, userdata LBA 2383334..62436346 (229.08 GiB),
  super starts at 512-sector 2404144. sdb/sdc 32 MiB, sdd 4 MiB.
- `reference/stock-cp4a/`: /proc/device-tree tar, /sys/firmware/fdt, dmesg, /proc/modules,
  config.gz, cmdline + bootconfig, getprop, cpuinfo/meminfo/iomem, interrupts, vendor firmware
  listing, regulator_summary, bus devices -> drivers.
- **Crash: reading debugfs `clk/clk_summary` on stock panics the SoC** (SError in
  `readl [cmupmucal]` from `cat`, watchdog reboot, boot reason `watchdog,apc`). pstore saved as
  `reference/crash-2026-12-09-0129-console-ramoops.txt`. Never read clk_summary (or other
  register-backed debugfs) on gs201. regulator_summary is fine. Nothing else harmed.

## 2026-12-09: step 4 done, ROM recovery (BootROM USB) test: **NOT available on this phone**

- hack-different/pixel-restore @ 7c10ba8 built into `out/pixel-restore-target/`;
  `pixel-restore boot --device cheetah --wait --verbose`, log `logs/step4-rom-recovery.log`.
- Phone powered off (battery 4.42 V), Power + Vol+ + Vol- held, USB plugged: the ROM came up as
  "Pixel ROM Recovery" (/dev/ttyACM0, on the port's USB 2 bus 3-5), chip id 9855 (gs201),
  `exynos_usb_booting::09855000...`, requested BL1.
- Pack tensor-usbdl v0.2.0 gs201 BL1 (APBL, flags 0x401, 2023) sent 4 times; the ROM asked for
  BL1 again after each upload: rejected (anti-rollback raised by the current ABL
  cloudripper-17.0-16466937). Never reached DPM. Then the ROM kept re-enumerating every ~5 s.
- Forced restart (Power held): booted normally, slot _a, root fine. Nothing was written.
- **Consequence: a broken bootloader (bl1/pbl/bl2/abl etc. on LUN1/LUN2) is a permanent brick.**
  No public USB-bootable BL1 newer than the 2023 pack. Rules: never write LUN1/LUN2 except a
  verified `fastboot flash bootloader` with a charged battery; LUN0 changes only in the FBPT
  format ABL itself writes, leading partitions at the same offsets, only the tail changed.

## 2026-12-09: step 6 done (moved ahead of the Linux boot): LUN0 repartitioned

- Decision: Android userdata 64 GiB, new `linux` partition ~165 GiB after it.
- `tools/mkgpt-split.py backup/2026-12-09-android-cp4a out/gpt-split`: entries 1..30
  byte-identical, entry 31 userdata end 62436346 -> 19160549 (start 2383334 unchanged), new
  entry 32 `linux` 19160576..62436346 (1 MiB aligned, 26-block gap), type Linux filesystem
  0fc63daf-..., unique GUID e726e3fd-8617-4544-8bbf-35dbfca1fccc, attrs 0; entry count 31 -> 32
  (capacity 128); CRCs recomputed; the script asserts nothing else changed.
  `sfdisk --sector-size 4096 --verify` on a sparse image: no errors.
- Rollback files: `out/gpt-split/stock-head.bin` (LBA 0..5, d7d0d5ac...) and `stock-tail.bin`
  (LBA 62436347..62436351, 6984b34f...); write back from root with dd, or
  `fastboot flash bootloader` (CP4A) rewrites stock partition:0..3.
- Written from rooted Android (log `logs/step6-repartition.log`): checked the on-disk table was
  the stock dump first; dd new-head at LBA 0 (6 blocks), new-tail at LBA 62436347 (5 blocks),
  conv=fsync; read back after drop_caches: head 106550a4..., tail cc36b55e... = new.
  (toybox dd has no iflag=direct: it reads nothing, sha of empty input.)
- Fastboot after reboot: partition-size userdata 0x1000000000, linux 0x29455fb000; ABL did not
  restore the stock table (`logs/getvar-all-after-gpt.txt`). Then erase userdata + metadata,
  reboot: Android formatted userdata and reached the setup wizard.
- After the wipe: KSU manager reinstalled; root for Shell had to be granted again in the manager
  (Superuser list -> Shell -> Superuser on; `--allow-shell` alone doesn't do it). Table still the
  new one after a full Android boot; sda31 userdata 64 GiB, sda32 `linux` (by-name/linux), /data
  64G. `ota_disable_automatic_update` was null after setup: set to 1 with `settings put`.

## 2026-12-09: step 5 in progress: the Nix flake (`nix/`)

- Inputs: nixpkgs nixos-unstable; omamobile @ e30fb65e (flake=false); linux-omamobile tag
  `kernel-2026.11.24` (tarball, base "Linux 7.3-rc6" squashed, 905 commits on top since
  2026-10-11; rebase onto v7.3.8 later with `git rebase --onto v7.3.8 62b3c79`).
- `pkgs/kernel.nix`: pkgsCross.aarch64-multiplatform (GCC, not their Android clang) +
  linuxManualConfig; config = arm64 defconfig + omamobile.config + `pkgs/nixos-kernel.config`
  (LOCALVERSION -cheetah, NixOS/systemd needs, ext4/lz4 initrd built in); the config step checks
  every fragment line survived. `uname -r` 7.3.0-rc6-cheetah.
- `pkgs/initramfs.nix`: Omamobile's initramfs/init with three seds (userdata -> linux,
  /usr/lib/systemd/systemd -> /nix/var/nix/profiles/system/init), static musl busybox,
  dropbear, e2fsprogs, their devmem.c and reboot-to.c; etc files as their initramfs_config for
  cheetah (compatible, simplefb trig 0x1c240030 0x3061, bringup-probe, ufs-rw "boot_b init_boot_b
  vendor_boot_b vendor_kernel_boot_b dtbo_b linux" + slot marker "running", usb product
  "Pixel 7 Pro (NixOS)", root label omamobile-root, root mode persistent-development);
  root's authorized_keys = `nix/keys/authorized_keys` (owner's two pubkeys). Android userdata stays RO.
- `pkgs/boot-images.nix`: as their cmd_images: overlays (none for the first boot), bootargs
  written into /chosen with fdtput (theirs minus quiet/splash/plymouth/cursor, plus loglevel=6
  systemd.gpt_auto=0), one DTB per soc_id (b0 0x9855001 as built, a0 0x9855000 rewritten),
  empty dtbo (board 0x30306 rev 0x10000), header v4 boot/init_boot/vendor_boot/
  vendor_kernel_boot, AVB footers on boot (0x4000000) and init_boot (0x800000) with the AOSP
  test key (fetched at their pinned avb commit, decoded sha checked) and **CP4A's** rollback
  index 1796428800 / SPL 2026-12-05 / os 17.0.0 / patch 2026-12 (equal to what ABL stores).
- `nixos/`: no initrd, no boot loader; root by label; networkd usb0 172.16.42.1/24 (gw .2);
  sshd keys only; user okhsunrog (wheel, no sudo password); getty on ttyGS0;
  `cheetah-boot-ok` clears /var/lib/omamobile/root-boot-pending after sshd (their
  persistent-development safety net). `rootfs-image.nix`: make-ext4-fs image labelled
  omamobile-root with /nix/var/nix/profiles/system -> toplevel inside; nix db loaded on first boot.
- `tools/prep-rootfs.sh` (grow to 177257558016 bytes, ext2simg), `tools/flash-slot-b.sh`
  (flashes the five _b images [+ linux], set-active b, reboot).
- Host: NM profile `cheetah-usb` (match.driver cdc_ncm, 172.16.42.2/24, never-default).
- Build strategy (decided): kernel/initramfs/boot images cross-built on the x86 host; the NixOS
  base native aarch64 from cache.nixos.org; our patched packages (mesa, libfprint, neard...)
  built natively on the phone itself as a remote builder (nix.distributedBuilds over USB NCM)
  once it boots. qemu/binfmt only as a stopgap.
- UI (decided): start with Phosh (nixpkgs module). Not in the first boot: first boot is console +
  SSH only; Phosh comes as the next generation once display/touch/GPU are confirmed.

## 2026-12-09: first flash set (out/flash-1)

- GCC rejects `*(float *)&tmp` in drivers/soc/google/aoc/alsa/aoc_alsa_hw.c (-mgeneral-regs-only;
  clang lets it through): kernel/src branch `cheetah` commit "ALSA: aoc: copy float coefficients
  with memcpy" (4 places), exported to nix/patches/kernel/ and applied as kernelPatches.
- Incremental kernel builds: `tools/kbuild.sh` in kernel/out (worktree kernel/src from the
  upstream clone, devShell .#kernel with the same cross gcc and the Nix .config).
- callPackage pitfall: an argument named `overlays` gets pkgs.overlays (renamed dtbOverlays).
- Boot images: /nix/store/9w19gmvi3a6nl48gvhnlwikdg7n5kafv-cheetah-boot-images-7.3.0-rc6-cheetah (kernel /nix/store/f0b4j79y...-linux-...-7.3.0-rc6, initramfs
  02m7b1lm..., no DTB overlays). Footers rollback 1796428800, SPL 2026-12-05.
- Rootfs: /nix/store/dmlxvjqa...-ext4-fs.img (2.3 GB, 564555 blocks) grown to 177257558016 bytes,
  ext2simg -> out/flash-1/rootfs.sparse.img (4.67 GB), sha256 in rootfs.sha256.
- nix repo commit: b83b353 First bootable set: omamobile kernel-2026.11.24 + AoC float fix, initramfs for NixOS, boot images, rootfs

## 2026-12-09 03:46: FIRST BOOT. Our kernel + initramfs on slot B, NixOS on `linux`

- `tools/flash-slot-b.sh out/flash-1/images out/flash-1/rootfs.sparse.img` (log logs/flash-1.log):
  five _b images + linux (sparse, 17 s), set-active b, reboot. Battery 4335 mV.
- ~30 s later the host saw "Pixel 7 Pro (NixOS)" (1d6b:0104, Mfr Omamobile): cdc_ncm + cdc_acm
  on the port's USB 2 bus (3-5, high-speed). NM profile cheetah-usb gave the host 172.16.42.2.
  `ssh root@172.16.42.1` -> initramfs (Linux omamobile 7.3.0-rc6-cheetah #1-NixOS aarch64).
- Screen (owner's photo): "omamobile: first light on 7.3.0-rc6-cheetah", USB gadget up on
  11210000.usb, ssh line, ufs-probe table: rw only sda20-24 (*_b) and sda32 (linux).
- **Bug 1: the handover check failed** ("no systemd on /dev/sda32"): the profile links are absolute
  (/nix/store/...), so `[ -x /newroot/nix/var/nix/profiles/system/init ]` resolved them against the
  initramfs root. Fix in pkgs/initramfs.nix: the check runs
  `chroot /newroot /nix/var/nix/profiles/system/sw/bin/test -x /nix/var/nix/profiles/system/init`.
  Tested read-only from the rescue shell first (exit 0).
- New vendor_kernel_boot written from the rescue shell (the guard allows vendor_kernel_boot_b):
  scp, dd to /dev/sda23, read back exactly 7202816 bytes: sha da27979d... = host. (A dd count of
  size/4096 truncated a non-4K-multiple image and gave a false mismatch.) `reboot -f`.
- **NixOS 27.05 booted**: hostname cheetah, PID 1 systemd, SSH on 172.16.42.1, boot marker cleared.
  State: degraded only by systemd-backlight@backlight:1c2c0000.dsi.0 (write brightness: EPERM).
  /dev/dri/card1 (gs-decon), input: Synaptics TouchComm Touchscreen, gpio-keys. 8 CPUs, 11.4 GiB.
  Battery capacity readable (97 %). brcmfmac sees BCM4389/3 (wants brcm/brcmfmac4389c1-pcie),
  firmware missing -> dongle setup failed; BT wants brcm/BCM.google,gs201-cheetah.hcd. No RTC
  (clock Nov 5), no network beyond USB. Root fs 162.5 G.

## 2026-12-09 03:50: second generation via nixos-rebuild --target-host; console on the panel

- Screen after handover was black: udev loads gs_decon, which takes the panel from simpledrm
  ("taken over from the bootloader") and draws nothing without a KMS client. gs_decon has
  `fbdev` (default off; Omamobile starts Plymouth/Hyprland at once). Set
  `options gs_decon fbdev=1` -> fb0 "gs-decondrmfb", text console on the panel.
- systemd-backlight@ suppressed (panel backlight write EPERM). System state now `running`.
- Panthor: Mali-G710 id 0xa862 found, wants firmware mali_csffw.bin (missing).
- Host NM profile cheetah-usb switched to ipv4.method shared (NAT + dnsmasq on 172.16.42.2): the
  phone has internet through the laptop; timesyncd synced.
- Deploy path works: `NIX_SSHOPTS="-o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null"
  nixos-rebuild switch --flake ~/cheetah_dev/nix#cheetah --target-host root@172.16.42.1`
  (warning "do not know how to make this configuration bootable" is expected: the initramfs execs
  the system profile, boot images are flashed separately).
- **Pitfall:** /dev/disk/by-partlabel has no sda partitions (the guard removes the /dev/sda
  whole-disk node, udev can't read the GPT): a dd to /dev/disk/by-partlabel/vendor_kernel_boot_b
  created a regular file in devtmpfs (removed; partition untouched). Always resolve partitions by
  PARTNAME in /sys/block/sda/sda*/uevent and check `[ -b ]` before writing.
- vendor_kernel_boot_b rewritten from NixOS (sda23, sha b9ca7622... read back): initramfs text
  "Arch Linux" -> "NixOS", chroot-based system check.
- Branding cleanup planned: own copy of the init in nix/initramfs/ (MIT notice kept), prefixes
  cheetah:, gadget manufacturer NixOS + real serial, /etc/cheetah/*, /var/lib/cheetah marker,
  fs label `nixos` (their init only accepts omamobile-root).

## 2026-12-09 04:00-04:20: firmware, boot-success, Omamobile's module policy

- Firmware: `bash upstream/omamobile/tools/extract-vendor-firmware -d cheetah -o firmware/cp4a`
  from the CP4A factory zip (vendor.img ext4 via debugfs): BCM4389 Wi-Fi 20.101.91 + NVRAM + CLM,
  BT patch BCM4389C1, aoc.bin, cs40l26 (haptics), cs35l41 speaker protection, sensor registry;
  camera HAL apex copied to firmware/cp4a-camera-hal.apex. Packed as
  firmware/cheetah-vendor-firmware-cp4a.tar (sha256-H6Y6HQxS...), `nix-store --add-fixed`,
  used through requireFile in nix/pkgs/firmware.nix (never in git). Mali CSF from nixpkgs
  linux-firmware (arm/mali/arch10.8 -> arch10.10). hardware.firmwareCompression = "none" (kernel
  has no FW_LOADER_COMPRESS). allowUnfreePredicate for linux-firmware + our tar.
- **Fallback to Android**: after 4 boots of slot B ABL booted A: slot-retry-count:b 0,
  successful:b no (unbootable no). Nothing marked slot B successful. `fastboot --set-active=b`
  reset retries to 3.
- nixos/boot-success.nix: Omamobile's omamobile-bootctl.c (Apache-2.0 HAL port) as cheetah-bootctl
  + cheetah-boot-success.service (after cheetah-boot-ok): opens LUN3 rw for the one write, marks the
  running slot successful, relocks. It refused at first: devinfo here is **3.19** (theirs verified
  3.15). Evidence for the same slot layout: Google's gs-common main DevInfo.h (4-byte slot records at
  0x30, HAL checks only >= 3.3), and an ABL change on this phone (set-active b) touched only 0x31/0x35
  (+0x6e/0x6f and the second half 0x1000+) vs the Android-time backup. Built with their hook
  -DOMAMOBILE_DEVINFO_EXTRA_MINOR=19. The write changed exactly one byte: 0x35 04 -> 06
  (logs/devinfo-2026-12-09-{before,after}-mark.img). Reboot: slot b, successful yes.
- Working after firmware: Wi-Fi wlp1s0 (brcmfmac BCM4389/3 fw 20.101.91), GPU (panthor 1.9.0,
  CSF FW v1.5.0, card2 + renderD128), BT hci0 after btbcm patchram_nowait=1.
- **Charging was off**: max77759_charger without options stops charging at probe (battery
  -796 mA on the cable). nixos/hardware.nix links Omamobile's modprobe.d files (acpm, aoc,
  bluetooth, camera, charger, cpif, display, fingerprint, max77759, modem; not wifi). After reboot:
  "temperature guard on", 34.2 C band 20-42 C, +988 mA, input limit 500 mA. GPU cap
  gs201_gpu_max_khz=572000 applied (devfreq still lists up to 848 MHz; the clock clamps).
  `blacklist sg` (SG_IO bypasses the RO guard) and `blacklist tcpci_maxim` now explicit.

## 2026-12-09 04:20: Phosh

- nixos/phosh.nix: services.desktopManager.phosh (user okhsunrog, phoc DSI-1 scale 3.5),
  hardware.graphics.package = nixpkgs mesa 26.3.1 with galliumDrivers [panfrost llvmpipe],
  vulkanDrivers [panfrost swrast] + Omamobile's 0001 (G710 model table, applies with fuzz 2) and
  0002 (non-private image BOs on panthor). Only the driver package is patched: nothing linking
  Mesa is rebuilt.
- Deploy with the phone as build host: the host user isn't trusted and the host requires
  signatures, so outputs built on the phone can't come back; they don't need to:
  `nixos-rebuild switch --flake .#cheetah --build-host root@172.16.42.1 --target-host root@172.16.42.1`.
  x86-cross outputs (kernel) must already be on the phone: `nix copy --to ssh://root@172.16.42.1`
  before a kernel change.
- DRM card numbers change between boots (DSI was card1, then card2-DSI-1): never hardcode.
- Thermal zones: big/mid/little/gpu/isp/tpu ~51-53 C idle, battery 35 C; cpufreq schedutil,
  policies 0/4/6.
- **Phone internet through the host VPN**: host forwards via floppa0 (MTU 1280, policy routing);
  ICMP frag-needed doesn't reach the phone, so >1252-byte DF packets vanish: TLS to
  cache.nixos.org hung, the first Phosh deploy fell back to building glibc etc. from source and
  failed. Fix: usb0 MTUBytes 1280 in systemd-networkd. (ping 1.1.1.1 and small HTTPS worked.)
- ~/.ssh/config: `cheetah` (root@172.16.42.1, known_hosts.cheetah, accept-new) and
  `cheetah-rescue` (dropbear in the initramfs has its own host key: no host key checking).
- Added zellij + rio.terminfo (rio and xterm-rio entries).

## 2026-12-09 05:00-05:15: Phosh on Panfrost; own init without Omamobile branding

- Mesa: nixpkgs' postFixup patchelfs $opencl/lib/libRusticlOpenCL.so unconditionally; with rusticl
  off, drop that path (builtins.replaceStrings on postFixup). Built on the phone (2063 steps).
- Phosh started (phosh.service isn't started by switch; starts at boot). phoc rendered with pixman
  (~50 % CPU each for phoc/phosh): gs-decon (KMS) and panthor (render) are separate DRM devices and
  Mesa's kmsro doesn't know gs-decon. Fix: phosh.service environment
  WLR_RENDER_DRM_DEVICE=/dev/dri/renderD128, WLR_RENDERER=gles2 -> "Mali-G710 MC7 (Panfrost)",
  phoc/phosh ~3 % CPU. phoc holds card2 (DSI-1 1440x3120@120), renderD128, event0 (Synaptics
  touch), event1 (gpio-keys). cs40l26_vibra input device exists (haptics fw loaded).
- Phosh always starts locked unless `--unlocked`; lock-enabled=false (dconf, applied) only covers
  idle locking. User unit mobi.phosh.Shell.service ExecStart overridden (asDropin) to
  `phosh --unlocked`: home screen at start, no password anywhere (owner's choice).
- Screenshots: `sudo -u okhsunrog env XDG_RUNTIME_DIR=/run/user/1000 WAYLAND_DISPLAY=wayland-0
  nix run nixpkgs#grim -- -s 0.35 /tmp/shot.png` (tmp/phosh-*.png).
- Own init: nix/initramfs/init (from Omamobile's, MIT notice kept, LICENSE.omamobile in repo and in
  the initramfs at /etc/cheetah/). Prefix cheetah:, hostname cheetah-rescue, gadget Manufacturer
  NixOS + serial from bootconfig, config /etc/cheetah/*, marker
  /var/lib/cheetah/boot-pending, cmdline flags cheetah.*, root label `nixos`, "root:" messages;
  bootargs without the ufs-probe flag. usbRecovery (crash without a USB host) is a parameter, off:
  with slot B successful it could only panic-loop.
- Migration, with ABL as the safety net (adb on Android A authorized): working vkb saved to
  out/rollback/vendor_kernel_boot_b-working-2026-12-09.img (b9ca7622..., needs label
  omamobile-root); `tune2fs -L nixos /dev/sda32`; new vkb written + read back; `cheetah-bootctl
  set-active /dev/sdd1 b` (retry 3, successful cleared) with LUN3 opened/relocked; reboot -> OK.
- **Bug found and fixed**: replacement order turned /etc/omamobile-root-mode into /etc/nixos-mode
  (and -root-label), so persistent-development and the label check were silently off. Fixed to
  /etc/cheetah/root-{mode,label}; final vkb e1a50ea3...: marker created at handover and cleared by
  cheetah-boot-ok. /var/lib/omamobile removed.

## 2026-12-09 05:15-05:25: OSK, upower, power key, clean boot

- OSK: nixpkgs pairs phoc 0.54 with stevia 0.59; stevia requires ext_data_control_manager_v1
  (pos_wayland_has_wl_protcols), phoc 0.54 offers only zwlr_data_control_manager_v1 -> "Failed to
  find all Wayland globals" restart loop. mobi.phosh.OSK.service ExecStart -> squeekboard 1.43.1
  (same sm.puri.OSK0 interface). dconf screen-keyboard-enabled=true. Verified: gnome-text-editor
  with squeekboard on screen (tmp/phosh-4.png).
- services.upower: battery + charger visible (100 %, charging, 42.2 C).
- Power key: Phosh and gsd-media-keys hold handle-power-key (block); logind HandlePowerKey=ignore,
  HandlePowerKeyLongPress=poweroff as a fallback.
- Cold reboot -> Phosh home screen by itself (tmp/phosh-5.png). systemd-vconsole-setup failed
  (loadkeys EIO, Phosh holds tty1): suppressed. `systemctl is-system-running` = running.

## 2026-12-09 05:30-05:50: Omamobile udev policy, real addresses, deploy tools

- **GPU runtime PM**: 28000000.gpu was runtime-suspended (power/control auto, ~490 s suspended)
  under Phosh. Omamobile: resuming G3D needs a secure SMC the kernel doesn't make; keep it on.
  It resumed fine here, but power/control=on is now a udev rule.
- nixos/hardware.nix udev rules (Omamobile's, NixOS paths): /dev/sda MODE 0000 + UDISKS_IGNORE on
  all sd[a-d]N (udisks/gvfs never touch UFS), GPU always on, dma_heap for libcamera, touchscreen
  wakeup, cs40l26_vibra for feedbackd, BT/Wi-Fi addresses from /chosen/config/{bt_addr,wlan_mac1}
  (cheetah-bt-addr@hciN via btmgmt public-addr; wlan via ip link): both now AC:3E:B1:...
- hardware.bluetooth.enable: controller powered, Name cheetah. Apps: firefox, gnome-calculator.
- nixos-rebuild (python, -ng) re-executes the target's nixos-rebuild: for an aarch64 target it ran
  aarch64 python + nix eval under qemu (10+ min). `--no-reexec`.
- tools/deploy.sh [switch|boot|test|build]: nixos-rebuild --no-reexec, build and target = phone,
  logs/deploy-*.log. ~2 min for a no-op.
- tools/push-boot.sh [image...]: builds .#bootImages, nix copy of the kernel to the phone, writes
  only *_b found by PARTNAME, skips up-to-date ones, verifies by read-back. All five up to date.
- Display power: Phosh blanks DSI-1 on idle (gs-decon drops to 60 Hz, dpms Off). Simulated Power
  (evemu-event KEY_POWER into gpio-keys /dev/input/event1) woke it: dpms On, 120 Hz, backlight
  1023, home screen without a lock (tmp/phosh-6.png). wlopm can't set the mode (Phosh owns it).
- Backlight: writes to /sys/class/backlight/1c2c0000.dsi.0/brightness work (700 -> 1023) with
  gs_dsim_cmd allow_tx=1 (omamobile-display.conf).
- **Face-down phantom touch** (06:10): with the phone lying screen-down, the S3908 reported one
  stationary contact (~x 331, y 1631, major 81, pressure 80) continuously: ~140 touch IRQs/s
  (spi0.0, irq 95), ~445 input events/s, schedutil on policy4 ~185 transitions/s (sugov:4 15 %
  CPU), ~60 C at idle, and the contact kept resetting Phosh's idle timer: the screen stayed lit
  on a static image (OLED burn-in risk). Not a driver bug (the driver does disable the 0xc3 heat
  map at probe). Blanked with a simulated Power press; Phosh doesn't wake on touch, so it stays
  off; touch IRQs drop to ~31/s with the panel asleep. Don't leave it face-down while it runs.

## 2026-12-09 06:15-07:10: rebase onto v7.3.8 (built, not booted)

- Omamobile's base commit "Linux 7.3-rc6" (62b3c79) has exactly the tree of torvalds v7.3-rc6
  (18cdff87...). Stable remote added (git.kernel.org/.../stable/linux.git), v7.3-rc6 and v7.3.8
  fetched with depth 1 (kernel.org ignores blob filters). v7.3-rc6..v7.3.8: 5275 files changed.
- The upstream clone was a blob:none partial clone: lazy blob fetches failed (GitHub "not our ref",
  and the stable remote marked promisor). Fixed by unsetting promisor/filter and
  `git fetch --refetch origin kernel-2026.11.24` (all objects; .git 2.2 GB). A rebase that had died
  on a fetch error left a commit without its files: aborted and restarted.
- Worktree kernel/src-7.3.8, branch cheetah-7.3.8: `git rebase --onto v7.3.8 62b3c79` -> 905/906
  commits, one conflict: 97b97fc589 "phy: exynos5-usbdrd: Balance underlying UTMI PHY
  initialization" (Exynos2200-only error handling, "no hardware test"; v7.3.8 reworked the same code)
  -> skipped (notes/rebase-7.3.8.log). Our AoC float fix applied cleanly.
- Config: rc6 .config + olddefconfig adds only ARM64_ERRATUM_2738461,
  ARM64_WORKAROUND_BROKEN_AMU_CORECNT, HAVE_EXIT_THREAD. Build: kernel/out-7.3.8.

## 2026-12-09 07:05: host laptop powered off (thermal), my fault

- Journal of the previous host boot ends mid-line at 07:05:13 (no shutdown, empty pstore): the
  firmware/EC cut power. The lid had been closed since 04:47 (laptop on AC kept running), the CPU
  sat at the throttling threshold for hours (millions of throttle events per core), and at 07:00
  I started a full -j18 build of the 7.3.8 kernel (its log runs to 07:05:23). Rule from now on:
  no unattended all-core builds; cap -j, nice/CPUQuota, watch temperatures.
- The phone lost its host: USB stayed off the bus after the host came back (MAX77759 data switch
  opened on unplug, nothing closes it). Owner powered it off/on from Phosh; boot re-closed it.

## 2026-12-09 09:50-10:20: usb-rescue, display cutout, flash on blank, app grid, Settings

- cheetah-usb-rescue.service (Omamobile's omamobile-usb-rescue in NixOS): while VBUS is valid
  (charger 0x69 reg 0xb5 bits 6:5 == 3) put TCPC 0x25 USBSW_CTRL 0x93 back to 0x09; i2c-dev
  loaded; bus 1 (10d60000.i2c). Running.
- Cutout: from stock's framework-res RRO (vendor/overlay/framework-res__cheetah__auto_generated
  _rro_vendor.apk, resources.arsc): config_mainBuiltInDisplayCutout
  "M 677,72 a 43,43 0 1 0 86,0 a 43,43 0 1 0 -86,0 Z @left" (86 px circle at 720,72), rect
  approximation "M 653,0 h 145 v 144 h -145 Z", display shape corners ~120 px. gmobile only reads
  built-in gresources: overlay adds data/devices/display-panels/google,gs201-cheetah.json (repo
  nix/data/cheetah-panel.json; Nix paths can't contain commas). Rebuilds gmobile dependents on the
  phone (phoc, phosh, squeekboard, gnome-control-center, feedbackd, stevia). phoc no longer says
  "No panel found"; Phosh's top bar keeps clock/icons clear of the camera.
- **Flash on blank**: owner's 120 fps video: after the black frame, 2-4 frames (~50 ms) of a
  blue wedge / orange-yellow band at the bottom. gs_decon screen_off=2 (Omamobile) = display off +
  sleep in + reset + regulators off (full power-down; panel-samsung-s6e3hc4 display_off changes
  VREG/AMP right after DISPOFF with no frame wait). screen_off=1 (stop frames, panel stays
  powered): no flash (owner confirmed). Pinned in hardware.nix (our own gs_decon/gs_dsim_cmd
  options; omamobile-display.conf no longer linked). TODO kernel: a soft sleep like Android's
  (display off, one frame, sleep in, keep rails and reset).
- Lock screen: Phosh's quick-settings lock asked for a password the user doesn't have (account
  password locked): unlocked over SSH with `loginctl unlock-sessions`; security.pam.services.phosh
  is now pam_permit (any input unlocks).
- **App grid / Settings**: Phosh's adaptive filter shows only X-Purism-FormFactor=Mobile apps;
  app-filter-mode [] and favorites (firefox, Console, TextEditor, Calculator, Settings) in dconf.
  Still only "Extensions": the real cause was PATH. NixOS writes its minimal default PATH
  (coreutils, findutils, grep, sed, systemd) into every unit it generates, including our
  mobi.phosh.Shell drop-in (--unlocked), and GIO drops apps whose Exec isn't in PATH (Extensions has
  an absolute Exec). environment.PATH = mkForce "/run/wrappers/bin:/etc/profiles/per-user/
  okhsunrog/bin:/run/current-system/sw/bin" on the Shell and OSK drop-ins; needs a restart of
  user@1000 to take. Now: favorites row + Extensions, Htop, Tour, Vim, Zellij; Settings opens
  (Wi-Fi page lists networks: NetworkManager + brcmfmac scan works).
- Wi-Fi: owner joined JustANet5 from Settings after a polkit rule (owner allowed everything; the
  NM "modify system" prompt asked for a password that doesn't exist). wlp1s0 10.77.77.139, ping
  ~8 ms. usb0's default route now metric 2000 (Wi-Fi 600): internet over Wi-Fi, USB as fallback.
  OpenWrt router 10.77.77.1: static lease dhcp.@host[4] name cheetah, phone's wlan MAC (from the
  bootloader DT), 10.77.77.139; resolves as cheetah.lan. ~/.ssh/config `cheetah-wifi`.

## 2026-12-09 11:12: booted Linux 7.3.8 (rebase), now the default

- nix build of bootImages-7.3.8 (--cores 12, nice): kernel zca9li1m...-7.3.8, DTB unchanged from rc6
  (same vendor_kernel_boot bytes), only boot_b differed.
- Deploy pitfall: the system needs the kernel's `modules` and `dev` outputs too; copying only
  `out` made the phone try to rebuild the kernel (x86_64 cross drv, "platform mismatch").
  push-boot.sh now copies `<kernel drv>^*`. Attr names with dots need quoting (`.#"a-7.3.8"`).
- Procedure: `FLAKE_ATTR=cheetah-7.3.8 tools/deploy.sh boot` (profile -> 7.3.8 system, modules
  7.3.8-cheetah), push-boot (boot_b written, verified), `cheetah-bootctl set-active /dev/sdd1 b`
  (successful cleared, retry 3: a failed boot falls back to Android), reboot.
- Result: 7.3.8-cheetah, running, no failed units, slot B marked successful by
  cheetah-boot-success; display 120 Hz, touch, Panfrost, Wi-Fi (rejoined), BT patch loaded,
  charger guard, usb-rescue, Phosh. Same warnings as rc6 (brcmfmac "unexpected monitor pkt",
  BT codec caps). BT soft-blocked by rfkill (saved toggle state).
- Flake: `cheetah`/`kernel`/`bootImages` = 7.3.8; rc6 kept as `cheetah-rc6`, `kernel-rc6`,
  `bootImages-rc6`; fastboot rollback set out/rollback/rc6-working-2026-12-09/.

## 2026-12-09 11:15-11:35: soft panel sleep (no flash), back to screen_off=2

- panel-samsung-s6e3hc4: module param soft_sleep (default on): unprepare = sleep in only
  (no reset, supplies stay on; ctx->soft_asleep), prepare after it skips regulator enable and
  reset and resends DSC + init (starts with sleep out); display_off waits 20 ms (one frame) after
  DISPOFF before the VREG/AMP writes. Committed on kernel/src-7.3.8 branch cheetah-7.3.8; the
  flake input is still pinned to the previous rev: for now the change ships as an out-of-tree
  build of the one module (pkgs/panel-module.nix: kernel.src + patches/panel/*.patch, cross-built,
  installed under updates/, which depmod prefers; boot.extraModulePackages via specialArgs
  extraKernelModules). vermagic matches 7.3.8-cheetah. When the input is next updated, drop
  patches/panel (it would no longer apply) and panelModule.
- gs_decon screen_off=2 again. Cycle check via /sys/devices/platform/soc@0/
  1c240000.display-controller/stats: off -> panel_asleep 1, 60 Hz; on -> panel_asleep 0, 120 Hz,
  flip_timeouts 0. Owner: no band on blank, wakes cleanly.
- **Mistake**: ran `grep -rl` over all of debugfs to find a state file; it hung and was killed
  before reaching register-backed files (clk_summary panics gs201). The phone did not crash.
  Never read debugfs recursively on this SoC; look the file up in the source.

## 2026-12-09: charging / Type-C / PD work begins

Hardware (stock DT): MAX77759 (switching charger 0x69, TCPC 0x25, fuel gauge 0x36, GPIOs),
NXP PCA9468 2:1 switched-cap direct charger (0x57, PPS fast charging), IDT P9412 wireless (Qi +
reverse), external VBUS boost (max77759,ext-otg-only, GPIO5 bst-on, TCPC EXTBST 0x92) + OVP input
switch (GPIO6), maxim,max77729pmic, Google's policy layers (google,battery/charger/cpm,
usbc_port_cooling_dev).
Ours today: max77759_charger at a 500 mA input limit with Omamobile's temp guard, gauge OK;
tcpci_maxim blacklisted (Omamobile stopped before their B4: TCPM takeover could cut their only
link, USB; we have Wi-Fi now). No PCA9468/P9412 drivers in mainline.
Plan: (1) read-only register survey; (2) TCPM takes Type-C, PD off (their B4a overlay
usbc-tcpm-test; Type-C current 1.5/3 A, real attach/detach, replaces usb-rescue); (3) dwc3 role
switch (B4b, usbc-role-test); (4) USB PD sink 9 V; (5) PPS + PCA9468 driver (ours, owner wants to
write it); (7) host/OTG via the external boost. Study the live stock system first: Android + PD
charger through the owner's KM003C (tool: ~/code/rust/km003c-rs, `target/release/km003c
watch|record`), root reads of power_supply, logbuffers, TCPM/PD logs, PCA9468 registers.
Sources: Google's GPL bms modules, branch android-gs-pantah-6.1-android16 in
upstream/google-bms/ (pca9468_charger.c 5456 lines, NXP + Google, GPL-2.0, full register map in
pca9468_regs.h; google_dc_pps.c, google_cpm.c, google_charger.c, max77759_usecase.c, p9221_*).
PCA9468 datasheet: not public (NXP links 404, NDA/distributor; part listed obsolete somewhere).
Datasheets, when we have them: OCR with ~/.cargo/bin/mistral_ocr --images separate.

## TODO

- IDT P9412 wireless charging (Qi + reverse "Battery Share"): driver (Google's p9221_charger.c /
  p9221_chip.c as reference). Later.
- Kernel: move patches/panel into the flake input (bump linux-cheetah-738) and drop panelModule.
- Phosh trimming (evolution-data-server, gnome-initial-setup, Tour).
- Audio (AoC), cameras, modem, GNSS, fingerprint: Omamobile's work, to port.

## 2026-12-09 11:40-15:40: stock Android charging study (KM003C + root snapshots)

- **Slot switch**: `cheetah-bootctl set-active a` from Linux did NOT switch: ABL booted B again and
  rewrote the devinfo flags (slot a 03 00, b active). ABL 16466937 / devinfo 3.19 doesn't take the
  active slot from those bytes (or keeps it elsewhere). Use fastboot (`systemctl reboot
  --reboot-argument=bootloader` from NixOS works via nvmem reboot-mode, then
  `fastboot --set-active=a`). mark-successful does stick.
- adb over Wi-Fi: `adb tcpip 5555` while on USB, `adb connect 10.77.77.213:5555` (Android's DHCP
  address). KernelSU root.
- tools/android-charge-snapshot.sh LABEL (power_supply, dumpsys battery, typec, gvotables,
  google_cpm/google_charger debugfs, regmaps of the four I2C chips only, logbuffers tcpm usbpd pca9468
  cpm ttf maxfg bd ssoc wireless, dmesg) -> reference/android-charging/; tools/android-charge-watch.sh
  (every 5 s, incl. PCA9468 regmap) -> reference/android-charging/charge-watch-85to94.log;
  tools/android-drain.sh (stop the load at a target %).
- Stock uses mainline TCPM: tcpm-source-psy-i2c-max77759tcpc, usb_type C [PD] PD_PPS; even the
  laptop's USB-C negotiated PD (5 V 3 A).
- Owner's charger caps: Fixed 5/9/12/15 V @ 3 A, 20 V @ 5 A, PPS 5.0-21.0 V @ 5 A.
- At 100 % (4.39 V): Request Fixed 9 V @ 2.2 A, no DC (dc_state 0, pca9468 log empty); ICL votes
  BC1.2 1.5 A then USB_ICL_PD 2.2 A. Stock DT google,cpm: dc_limit-vbatt 4.35 V (not parsed by this
  google_cpm.c per the notes), vbatt_min 3.4 V, dc_limit-demand 560 mA.
- Drain: debugfs google_charger/input_suspend=1 + 8 busy loops + max brightness: only 0.65-2.1 A
  (thermal throttling), 100 -> 85 % over ~3 h.
- At 85 % (captures/cheetah-android-pps-92.km003c, 20 min, 504 PD msgs): Fixed 9 V @ 2.2 A, then
  0.55 s later PPS PDO#6 9.00 V / 2.20 A (dc_state 4, pps_stage 3), current 1.70 -> 1.20 -> 1.25 A,
  voltage stepped by 20-40 mV 9.06 -> 9.48 V, then CV ("pca9468_charge_cvmode: CV VFLOAT") lowering
  20 mV every 30-60 s (9.42 -> 9.08 V); keep-alive re-request every <= 9 s (timer 9000 ms). Battery
  +1.8-2.1 A at 4.42 V (85-87 %), PCA9468 CONSTANT_CHARGE_CURRENT_MAX 2.46 A, GCPM_FCC CC_MAX
  2.46 A. PCA9468 regs during DC: 03=88 (V_OK, CTRL_LIMIT), 05=10 06=34 07=78 08=d4 ... (snapshot
  151838-02-dc-active).
- DC exit at 94 %, Ibat ~0.5-0.6 A (demand threshold): Request PDO#2 Fixed 9 V 2.2 A (RDO
  0x230370DC), PS_RDY after 281 ms; dc_state 0; main-charger (MAX77759) online again at ~0.4 A
  (captures/cheetah-android-dc-exit.km003c). Raw PPS RDOs: bits 9-19 V (20 mV), 0-6 I (50 mA).
- Note: `pkill -f <pattern>` from a Bash tool call can match the tool's own shell (exit 144); kill
  by PID. SIGTERM to km003c still saved the capture.

## 2026-12-09 15:45: switching slots correctly

- Android's `bootctl` binary talks to the HIDL boot HAL 1.0 ("Error getting bootctrl v1.0 module"):
  it changed nothing, and my chained `reboot` booted Android again. Don't chain a reboot after an
  unverified slot change.
- Why cheetah-bootctl set-active failed: on Tensor the active slot is also which UFS boot LU
  BootROM loads the bootloader from (bBootLunEn); Omamobile's port deliberately leaves that write
  out ("no UFS bBootLunEn write"). devinfo bytes alone are not enough. Only mark-successful is safe.
- **Android -> slot B, no cable**: the AIDL boot HAL through servicemanager. Verified codes
  (declaration order): 1 getActiveBootSlot, 2 getCurrentSlot, 3 getNumberSlots, 5 getSuffix(i32),
  7 isSlotMarkedSuccessful(i32) all matched; then
  `su -c 'service call android.hardware.boot.IBootControl/default 9 i32 1'` (setActiveBootSlot),
  check code 1 returns 1, then reboot. Worked: NixOS on _b.
- **Linux -> slot A**: `systemctl reboot --reboot-argument=bootloader`, `fastboot --set-active=a`,
  `fastboot reboot` (needs the laptop cable).
- Android now has persist.adb.tcp.port=5555: adb over Wi-Fi (10.77.77.213:5555) survives reboots.

## 2026-12-09 15:50-16:05: Type-C through TCPM (Omamobile's B4a + B4b), default now

- B4a overlay alone (usbc-tcpm-test) broke the gadget: "dwc3: failed to get extcon", deferred
  forever. dwc3_get_extcon() (drivers/usb/dwc3/core.c): without usb-role-switch on dwc3 it follows
  the PHY's new OF-graph port to the connector and waits for an extcon that never comes. Phone was
  reachable over Wi-Fi; push-boot.sh now takes PHONE=root@10.77.77.139.
- Both overlays (usbc-tcpm-test + usbc-role-test: dwc3 dr_mode otg, usb-role-switch,
  role-switch-default-mode peripheral): gadget configured at boot, role "device" via
  11210000.usb-role-switch, tcpci_maxim still blacklisted.
- `modprobe tcpci_maxim` under a systemd-run dead-man (3 min: force_vbus_valid=1, rmmod
  tcpci_maxim tcpci tcpm, role device): "Type-C reported orientation 0, VBUS valid follows it",
  port0 [sink], data device, power_operation_mode 1.5A (pd-disable in the DT), tcpm-source-psy-1-0025
  current_max 1.5 A -> max77759-charger INPUT_CURRENT_LIMIT 1500000 (was 500000): battery +466 mA
  with the screen on (it used to discharge on the cable). Confirmed over a fresh USB SSH, timer
  stopped. "Failed to get vbus regulator handle" = source role (host/OTG), not described yet.
- Replug, both orientations (owner): host saw disconnect + re-enumeration twice by itself
  (16:00:13/20, 16:00:30/32); orientation reverse, configured. The replug bug is fixed by TCPM.
- Default now: hardware.nix drops omamobile-max77759.conf (blacklist gpio_max77759 kept), the
  cheetah-usb-rescue service is gone. Cold boot: tcpci_maxim loads, sink/device/1.5A, charging.
- Connector DT matches stock: sink-pdos 5 V 3 A (0x3601912c), 9 V 2.2 A (0x0002d0dc), PPS APDO
  5.0-11.0 V 3 A (0xc0dc323c), op-sink 2.6 W; ours has power-role sink, data-role dual, pd-disable.
  Next: remove pd-disable (fdtput -d in the image build) -> PD 9 V like stock.

## 2026-12-09 16:50-17:00: USB PD on (pd-disable removed)

- boot-images.nix gained dtbEdits (commands on the DTB after the overlays; overlays can't delete
  properties); flake: fdtput -d .../usb-typec@25/connector pd-disable. Sink PDOs = stock's.
- Owner unplugged the laptop cable mid push-boot: nix copy over USB SSH hung; no partition was
  written (kill by PID, rerun). Then no VBUS at all (CHG_DETAILS_00 0x00, no partner): a bad cable
  seat; after a reseat TCPM re-attached by itself.
- Laptop USB-C: PD contract 5 V 3 A, charger INPUT_CURRENT_LIMIT 3000000.
- 100 W charger via KM003C (captures/cheetah-nixos-pd-9v.km003c): Source_Capabilities, Request
  PDO#2 Fixed 9 V @ 2.2 A, Accept, PS_RDY +280 ms, Discover Identity/SVIDs: the same as stock,
  twice. tcpm-source-psy 9000000/2200000, max77759-charger ILIM 2.2 A, charging (98 %, +0.35 A
  taper). This cable: 20 V and PPS only 3 A (no 5 A e-marker), the morning's cable 5 A.
- Next: PPS + the PCA9468 driver (TCPM ONLINE=2/VOLTAGE_NOW/CURRENT_NOW, our own keep-alive,
  max77759_charger to keep the buck off during DC).

## 2026-12-09 17:40-17:50: SysMMU and S2MPU in front of the MFC, survey

Goal: hardware video (MFC v15.6) behind a working IOMMU instead of bypass.

Reference sources: `upstream/google-iommu/` (samsung-iommu.[ch] and the dtsi from
android-gs-pantah-6.1-android16, the pKVM s2mpu driver from android13-5.15; SOURCE.txt there).

- Stock (live.dtb): `sysmmu_mfc0` 0x1c870000 (SPI 507 ns / 508 s), `sysmmu_mfc1` 0x1c8a0000
  (SPI 510/511), both `samsung,sysmmu-v8`, qos 15, default_tlb 0x60 (BL8, no prefetch),
  secure_base 0x1c880000 / 0x1c8b0000; `s2mpu_mfc0` 0x1c890000 (SPI 509), `s2mpu_mfc1`
  0x1c8c0000 (SPI 512); all in `pd_mfc` (PMU 0x18062380). MFC: `iommus = <&sysmmu_mfc0>,
  <&sysmmu_mfc1>`, IOVA 0..0x10000000 reserved, the firmware at the fixed IOVA 0x10000000.
- Live registers on our NixOS (devmem from nixpkgs busybox), `logs/mfc-iommu-regs-*.log`:
  - PMU pd_mfc: CONFIGURATION=1, STATUS=1: ABL leaves the domain on, the block answers.
  - sysmmu_mfc0 = mfc1: VERSION 0x80200001 (v8.1), CTRL 0x24 (MMU off = bypass), CFG 0,
    CAPA0 0x41084800, CAPA1 0xE011 (VCR, no-block-mode, 1 TLB, 1 port), CTRL_VM0 0,
    CFG_VM0 0x20000, FLPT_VM0 0.
  - s2mpu_mfc0: VERSION 0x11000002 ("v8" in the pKVM driver's naming), CTRL0 0 (off, passes
    everything), CTRL1 3, CFG 0, INFO 0x100, STATUS 0.
- The kernel starts at EL2, KVM nVHE, not protected mode: nobody programs the S2MPUs.
- **Fatal register:** reading S2MPU 0x100 (NUM_CONTEXT) here is an instant hard reset with
  nothing in pstore; the context registers exist only on S2MPU v9. Never read 0x100/0x104 on
  gs201. Rule: read registers one at a time, print the name BEFORE the read, log on the laptop.

## 2026-12-09 17:50-18:15: MFC hardware video behind its System MMUs (works)

- **Kernel (branch cheetah-7.3.8, 3 commits on top of the panel soft sleep):**
  - `iommu/exynos: support the System MMU v8.1 of Google gs201` (beb07e8142): mainline
    exynos-iommu already has the v7 VM layout; v8.1 adds no-block mode (never block, flush live,
    keep the other CTRL bits; fault = error response, logged, no panic), a 65536-entry first-level
    table (bits 35:20; domain still 4 GiB, the rest faults), the same table on all 8 VIDs, QoS 15
    + TLB0 0x60. Compatible `google,gs201-sysmmu`: no clocks, and no bypass on runtime suspend
    (pd_mfc never turns off here, CTRL_DISABLE would mean bypass while the MFC is idle).
  - `media: s5p-mfc: put the MFC v15 firmware below the DMA API's buffers behind an IOMMU`
    (53859292db): the firmware rejects buffers below its base and dma-iommu allocates top-down,
    so the 64 MiB firmware/context region is mapped a second time (dma_get_sgtable +
    iommu_map_sg) at the end of an IOMMU_RESV_RESERVED range from the DT (`iommu-addresses`).
    No CMA pool needed any more.
  - DT (6f7a21bc44): `sysmmu_mfc0/1` (SPI 507, 510) in gs201.dtsi **after** the MFC node (else
    "late IOMMU probe at driver bind" WARN: devices are populated before iommu_subsys_init, so
    the master must exist when its System MMUs register), `iommus` in the MFC; cheetah:
    `mfc-firmware-iova { iommu-addresses = <&mfc 0x0 0x14000000>; }`, MFC + both sysmmus okay.
  - Config: CONFIG_EXYNOS_IOMMU=y (nix/pkgs/nixos-kernel.config).
- **Firmware:** `s5p-mfc-v15.fw` = vendor/firmware/mfc_fw.bin of our factory image (722056
  bytes, ARM vector table, version word 0x44250901, the same as Omamobile's panther). Their
  extract script maps it for panther only; run a copy with the map line added for cheetah
  (firmware/cp4a-mfc, new tarball hash in pkgs/firmware.nix).
- **Dev loop:** `tools/push-dev.sh` = kbuild.sh (now LOCALVERSION= so the release is
  7.3.8-cheetah, -j12) + `bootImages-dev` (flake, --impure, Image+DTB from kernel/dev-stage) +
  push-boot. About 3 min per boot. A changed module is copied and insmod'ed by hand; firmware for
  a test: `echo -n DIR > /sys/module/firmware_class/parameters/path`.
- **Results on the dev kernel** (ffmpeg 9.0.2 from nixpkgs on the phone, `-c:v *_v4l2m2m
  -fps_mode passthrough`, md5 of all frames vs. software on the laptop):
  - sysmmu probe: "System MMU v8.1, VM, no block mode" x2; MFC in iommu group 0, type DMA,
    reserved 0x0-0x13ffffff; "preallocated 64 MiB ... at 0x10000000 (IOMMU)".
  - After a session: CTRL 0x25, CFG 0xf80, TLB_CFG0 0x60, CTRL_VM0..7 = 1, FLPT the same on all
    VIDs, INT_STATUS 0 (logs/mfc-iommu-regs-3-enabled.log). Stays enabled while the MFC idles.
  - Bit-exact: H.264 1080p (120 frames), H.264 2160p (60), HEVC 1080p (120), VP9 720p (120),
    H.264 720p mp4. Time for 4 s of 1080p: ~1.3 s including the copy out and NV12->I420.
  - Encode: H.264 720p from testsrc2 gives a stream that decodes (91 frames; the first packet is
    the header alone, FFmpeg complains once: the known v15 "header with the first frame").
  - Without `-fps_mode passthrough` FFmpeg dropped 117 of 120 frames of some clips. Not the
    driver and not the size: those clips were raw .h264/.h265 elementary streams (and an mp4
    remuxed from one), whose packets carry no timestamps, so the V4L2 wrapper returned garbage
    ones and FFmpeg's frame-rate sync dropped the frames. Clips encoded straight into mp4
    (1080p H.264, 2160p HEVC) decode complete and bit-exact with no extra flag, timestamps
    0, 512, 1024... A tried driver change (timestamps for decode-only frames) made no
    difference and was dropped.
- **Negative test** (test-only module param adding 0x40000000 to the stream address, not
  committed): `exynos-sysmmu 1c870000.sysmmu: 1c8d0000.video-codec: [READ] PAGE FAULT occurred at
  0x3bf00000 (VID 0)`, MFC error 0x66, the session fails, the kernel goes on, the next decode is
  bit-exact again (logs/mfc-iommu-negtest-1.log). So: the MFC's reads go through sysmmu_mfc0
  on VID 0 and the page table is enforced.
- **S2MPU: left off.** It is a stage-2 permission filter over physical addresses (1 GiB entries
  + optional 4K/64K bitmaps per VID), made for pKVM: the hypervisor uses it to protect its own
  and the guests' memory from a host kernel that owns the System MMUs. We have no hypervisor
  above the kernel (EL2 nVHE KVM, not protected), so it would guard the kernel against the
  kernel. Worth it only with pKVM, or as a firewall for a master with no usable System MMU.
- Open: BigOcean AV1 (sysmmu_bo 0x1ca40000, no driver); the HSI2 problem (PCIe Wi-Fi and UFS
  both on VID 0) is a different block; other multimedia SysMMUs (DPU, G2D, camera) can now use
  the same driver.

## 2026-12-09 18:40: decisions (owner)

- zram swap (zstd, 50 % of RAM, swappiness 100, page-cluster 0): in configuration.nix, goes out
  with the next deploy. No swap on UFS, no zswap.
- TODO with the next kernel build (PCA9468 or audio work): CONFIG_LRU_GEN=y +
  CONFIG_LRU_GEN_ENABLED=y (MGLRU) in pkgs/nixos-kernel.config.
- KVM: /dev/kvm is there (EL2, nVHE). Not tried with a guest yet; pin -cpu host guests to one
  core type (X1/A78/A55 differ).
- Audio survey: Omamobile has cheetah's speakers, earpiece and microphones working through the
  AoC. Ours lacks: overlays aoc-core-test, audio-amps-test, aoc-sound-test; the AoC start
  (Trusty hwmgr, omamobile-aoc-start + omamobile-aoc.service); packages/omamobile-audio
  (speaker protection service + watchdog, UCM2 Google/cheetah, WirePlumber/PipeWire configs);
  persist:/audio/speaker.cal read access. Kernel modules are already built (GS201_AOC*,
  GS201_AOC_ALSA, SND_SOC_CS35L41_SPI, TRUSTY*), firmware (aoc.bin, cs35l41 protection +
  tunings) is already in our firmware package.

## 2026-12-09 18:50: thermal throttling test, CPU (logs/thermal-test-1-cpu.log)

- Limits before: little 1803, mid 1999 (stock 2348), big 2252 (stock 2850) MHz: the higher OPPs
  are turbo-mode in the DT because there is no BCL (battery voltage droop limiter) driver;
  `echo 1 > /sys/devices/system/cpu/cpufreq/boost` enables them (not persistent). GPU devfreq:
  151-848 MHz, no cap in sysfs on this kernel.
- Test: boost on, 8 busy loops for 200 s, 81 % battery, on battery. 80 C within 8 s; step_wise
  held big/mid/little at 79-82 C (trips 75/85, critical 110) by throttling to about
  1.33/1.33/1.43 GHz (cooling states 4/7/12); battery 4.06 V at 1.4-1.8 A, 37->39 C. Back to
  61 C and state 0 within 20 s after the load. So the SoC zones do protect, and a sustained
  all-core load is thermally limited far below even the non-turbo caps: turbo only matters for
  bursts.
- Missing: skin temperature. Stock: ten NTCs on the S2MPG13 ADC (google,s2mpg13-spmic-thermal:
  neutral, quiet, usb_pwr, disp, qi, rf...), combined into VIRTUAL-SKIN by Android's thermal
  HAL in userspace. BCL on stock: google,google-bcl (IRQs uvlo1/2, batoilo, smpl_warn, OCP from
  both PMICs; throttles by clock dividers and freq QoS).

## 2026-12-09 18:45-19:10: apps took 5+ s to "open" from Phosh (fixed)

- Not the apps: gnome-calculator from a shell in the session maps its window in 0.3-0.5 s, also
  with dropped caches.
- phosh logged "Startup of app 'Calculator' with startup id ... timed out" 5.5 s after every
  launch: it keeps its launch splash until phoc reports the app as started, or that timeout.
- Trace (WAYLAND_DEBUG=server on phosh.service, runtime drop-in): phosh (GTK 3) asks for the
  activation token with `set_serial(0, wl_seat)` after a touch; wlroots' commit handler rejects
  an unknown serial and answers with a token it will not accept; the app's
  `xdg_activation_v1.activate(token)` is then ignored, phoc never sends
  phosh_private_startup_tracker.startup_id. (wlr_seat_client_validate_event_serial only accepts
  an old serial once the client's serial ring is full.) The token does reach the app's
  environment; the first guess, a stripped environment, was wrong.
- Fix: nix/patches/wlroots/0001-xdg-activation-keep-token-with-unknown-serial.patch on phoc's own
  wlroots (overlay in nixos/phosh.nix): an unknown serial drops the token's seat instead of the
  token; phoc already handles seatless tokens. After a reboot: no "timed out", first (cold)
  launch ~1.9 s tap to GDK init, warm 0.55 s.
- Tools that worked: taps injected with evemu-event into /dev/input/event0 (Synaptics, 1440x3120:
  SLOT, TRACKING_ID, POSITION_X/Y, BTN_TOUCH + sync, then TRACKING_ID -1); screenshots with
  `grim` as the user. wtype and wlrctl did not launch anything. G_MESSAGES_DEBUG domains gave no
  phoc output.
- BCL survey: MAX77759 BAT_OILO irq is live (handler only warns), SYS_UVLO1/2 are in the MFD irq
  chip but not requested; S2MPG12 irq table has SMPL and OCP_B*M but the PMIC is not bound in
  our image (Omamobile's suspend-pmic-test overlay). Plan: minimal BCL in the charger driver
  (freq QoS caps 1999/2252 MHz on those irqs) together with the PCA9468 work.

## 2026-12-09 19:10-19:50: PCA9468 direct charging works (dev kernel, modules loaded by hand)

- **New driver** drivers/power/supply/pca9468_charger.c (uncommitted so far; CONFIG_CHARGER_PCA9468
  enabled only in kernel/out-7.3.8/.config via scripts/config, the fragment line comes with the
  flake bump: the config derivation builds from the pinned source, where the option doesn't exist).
  States idle -> preset -> check-active -> ramp -> cc -> pre-cv -> cv, one delayed work; register
  map, enable sequence, steps (20 mV / 50 mA, ramp 40 mV), windows and waits from Google's driver
  (docs/pca9468-google-driver-notes.md). Supplies by phandle: `nxp,usb-pd-source` (TCPM psy:
  ONLINE=2, CURRENT_NOW, VOLTAGE_NOW; request repeated when 6 s old) and `nxp,main-charger`.
  Params: direct (Y), trace, max_input_ua.
- **max77759_charger**: writable CHARGE_BEHAVIOUR auto / force-discharge (mode 0 in hardware while
  set), CONSTANT_CHARGE_CURRENT / _VOLTAGE = the temperature guard's verdict unclamped by the
  buck's own limit (4926 mA / 4450 mV at 39 C below 4.2 V). The PCA driver follows it every tick.
- **EN pin**: first start stayed in standby with no fault (STS_B 0x04, V_OK set), three retries,
  clean fallback to the buck. Cause: stock drives S2MPG12 GPIO1 high (google,dc-en) and that PMIC
  is not bound here, so EN is low. START_CTRL.EN_CFG = 1 (EN active-low) makes the chip start; DT
  property `nxp,enable-active-low`.
- **Run** (100 W charger, 5 A cable, KM003C: captures/cheetah-nixos-dc-1.km003c; logs/pca9468-*.log):
  - 67 %, 4.17 V: PPS 8.84 V 1.5 A (test cap), active 150 ms after enable, ramp 8 steps to 9.08 V
    1.6 A in 3 s, cc. Meter 8.96 V 1.537 A, chip ADC 1.51-1.52 A, battery +2.37 A.
  - cap off: the guard's tier 1 (70 % above 4.2 V) gave 1724 mA: meter 9.12 V 1.734 A (15.8 W),
    battery +2.7..2.8 A, die 60 C, battery 39.7 C.
  - 73 %, gauge 4.305 V: tier 2 (50 %), target 1231 mA (battery 2463 mA: the figure stock had at
    85 %), battery +1.73 A.
- **Battery droop response** (written, built, not loaded yet): BAT_OILO, SYS_UVLO1, SYS_UVLO2 ->
  freq QoS max = highest non-boost frequency on every cpufreq policy for 10 s (the turbo-mode OPPs
  in the DT are exactly stock's BCL caps). `droop_test` attribute triggers it by hand. Thresholds
  untouched: CHG_CNFG_14..17 read 76 8c 88 40 here, 75 8c 88 44 on stock.
- floppa-vpn: its flake exposes lib.mkCli / lib.mkClient { pkgs } and nixosModules.default, so the
  cheetah flake can build it for aarch64 with its own pkgs, no change to that repo needed.

## 2026-12-09 19:50-20:30: direct charging to the end, droop response, commits

- **CV and hand-back** (captures/cheetah-nixos-dc-2.km003c, logs/pca9468-precv-1.log): at 84 % the
  chip's float loop engaged (STS_A 0x20, chip VBAT 4.43 V, gauge 4.39 V) -> pre-cv -> cv; the
  request went 9.76 -> 9.04 V in 20 mV steps over 32 min while the input fell 1.23 -> 0.50 A;
  at 497 mA: "input current below the top-off level", fixed 9 V 2.2 A again, buck back on,
  battery +0.55 A at 95 % (stock handed back at 94 %). Battery 35-41 C all the way.
  First capture (25 min): 530 mAh, 4.81 Wh, peak 9.22 V 1.735 A 16.0 W.
- This charger's caps today: Fixed 5/9/15/20 V 3 A, PPS 5-11 V 3 A and 4.5-21 V 3 A (3 A, not
  the 5 A of the morning: the cable or the port; enough for our 2.5 A input limit).
- The chip's VIN ADC reads about 170 mV under the meter at 1.5 A.
- **CC loop fix**: with the source in current limit the loop kept raising the voltage *setting*
  to 9.8 V (no effect on the current), so when the float loop cut in the input jumped 8.98 ->
  9.46 V for a moment. Now a voltage step that adds no current is taken back and the current
  limit raised instead. Built and loaded, not yet seen in a run (battery too full).
- **Droop test** (new max77759_charger loaded): boost on -> scaling_max_freq 1803000 2348000
  2850000; `echo 1 > .../max77759-charger.1.auto/droop_test` -> 1803000 1999000 2252000; 10 s
  later back. SYS_UVLO1/2 and BAT_OILO are in /proc/interrupts.
- **Kernel commits** (cheetah-7.3.8): 42a5e1d2f9 max77759 (force-discharge, guard verdict, droop),
  68bb022973 pca9468 driver + binding, f8d2983f81 DT. Flake input bumped; fragment:
  CHARGER_PCA9468=m, LRU_GEN=y, LRU_GEN_ENABLED=y; hardware.nix: tmpfiles enables cpufreq boost.
- Still to test: unplugging during direct charging, the CC fix, a real droop; a skin/battery
  temperature trip (the gauge's thermal zone has no DT node to hang trips on).
- floppa-vpn: flake input + nixos/floppa.nix (service, GUI via lib.mkClient with our pkgs;
  nixpkgs.config.allowUnsupportedSystem because its packages list x86_64-linux only). Building
  on the phone (logs/deploy-floppa.log).

## 2026-12-09 20:30-23:00: final kernel, floppa-vpn, unplug test, PPS start-up race

- **Final kernel booted** (Nix build of f8d2983f81 + fragment): both charger modules autoload,
  lru_gen 0x0003, zram up, MFC decodes behind its SysMMUs, floppa-vpn active, no failed units.
- **cpufreq boost**: the tmpfiles rule ran before cpufreq created `boost`, so boost stayed off.
  Replaced by `cheetah-cpu-boost.service` (waits for `cpufreq/boost` and the droop guard's
  `droop_test`, then writes 1). Checked by a manual restart only; a
  reboot still to check.
- **RAM: 11.2 GiB instead of 12**: MemTotal 11734400 kB vs 12582912 kB physical. About 600 MiB
  go to `nomap` carveouts (sec_dram 142 MiB, dss 95 MiB, sec_pt 56 MiB, aoc 48 MiB, cp-rmem 40 MiB,
  tpu 34 MiB, splash 17 MiB, abl 16 MiB, ...), the rest to the kernel image and memmap. The
  `reusable` pools (camera 128 MiB, display 92 MiB) are CMA and do count in MemTotal.
- **floppa-vpn** built on the phone (~40 min; logs/deploy-floppa.log), connects over amneziawg,
  GUI adaptive. Gotchas: deploy exit 4 from systemd-networkd-wait-online (usb0 unplugged, pulled
  in by the service) -> `systemd.network.wait-online.enable = false`; the running session had no
  `floppa` group yet (GUI said "unavailable") and a stale icon cache (placeholder icon) ->
  restart user@1000 + phosh. Agent changes in ~/code/floppa-vpn (uncommitted, for the user's
  review): explicit window-frame setting (native/borderless, gui-settings.json, Wayland applies
  on next launch) and a `not_permitted` error for EACCES on the service socket. Not yet tested on
  the phone.
- **km003c-rs** (agent changes, uncommitted): `--time meter|elapsed|local|utc`, `export
  --unix-time`, `inspect` summary per contract, `--type/--from/--to/--collapse/--header-every`,
  clean stop on SIGTERM/SIGHUP. Using `--time local` now.
- **Unplug test: direct charging did not start** (another charger, cable without e-marker;
  captures/cheetah-nixos-dc-unplug.km003c). Our PPS Request went out 0.5 s after attach while the
  source was still doing cable discovery (SOP' Discover Identity retries, no e-marker to answer);
  no reply -> Hard Reset 63 ms later -> the driver saw the fixed 9 V 2.2 A contract, logged "PPS
  range ... not enough" and went to `failed`. Note: the user changes both chargers and cables
  between runs, so runs are not comparable to each other unless stated.
- **Start-up fix** (pca9468_charger.c, not committed yet): wait 3 s (PCA9468_SRC_SETTLE_MS) after
  the source appears, check the TCPM psy reports ONLINE=2 (PPS) after the request, up to 3 tries
  (PCA9468_START_TRIES) before `failed`; counters reset when the source goes away.
- e-marker: km003c decodes SOP' replies when the cable has one (morning cable: Joinsoon, 5 A);
  a cable without one gives no replies and the source advertises 3 A.
- Planned: charger x cable matrix (2 chargers x 4 cables at 50-70 %): PPS entry, requested vs
  measured V/I, cable drop, unplug.
- **Cause of "3 A cables" and the start-up race found (23:00)**: under NixOS the *phone* sent the
  GoodCRC to the source's SOP' Discover Identity ("from port" in every NixOS capture; on Android
  the cable plug answers with its 5 A identity). Mainline tcpci enabled SOP' receive for any
  cable_comm_capable TCPC whenever PD was on, VCONN source or not. Fix 67b636b2dc (SOP' only while
  supplying VCONN); pca9468 settle/tries committed as 99e6eb6d7d. Not tested with a charger yet.
- **Out-of-tree module path** (pkgs/kernel-modules.nix, nix/kmods/list.nix, tools/kmods-pack.sh):
  listed modules rebuilt from a newer branch commit against the installed kernel, under
  updates/. Input is a path: export of just those dirs (a git+file input of the whole tree took
  ~5 min per new rev to copy into the store). Pack + build ~1.5 min, deploy ~5 min, no kernel
  rebuild. deploy.sh builds and copies .#kernelModules first. NixOS: /lib/modules follows
  booted-system, so new modules load after a reboot (or insmod from /run/current-system/...).
  After the reboot: tcpci and pca9468 from updates/, boost on by itself (cpu-boost service OK).
- tcpm WARN on rmmod tcpci_maxim: devm_kfree in tcpm_port_unregister_pd (mainline, TODO).
- Next: KM003C on the laptop, same charger + e-marked cable: expect the cable to answer SOP',
  5 A advertised, no hard reset, PPS entry; then CC fix and unplug test.
- **Power off reboots instead** (23:31): systemd reached "Shutting down" cleanly, then the phone
  restarted (no charger). Mainline poweroff on gs201 (PSCI SYSTEM_OFF / PMIC) not working - TODO.
  Workaround: reboot to the bootloader and choose "Power off" there.

## 2026-12-11 18:25-19:35: charger x cable matrix, tcpm discovery bug, power bank

Setup per run: tools/dc-run.sh LABEL (KM003C record + phone dmesg, charger drivers reloaded so
the guard's tier starts at 0), tools/dc-report.sh LABEL, tools/dc-setpoint.sh LABEL (PPS request
in force next to the meter, decodes raw RDOs). Files: captures/matrix/, logs/matrix/.
Battery 48 -> ~72 % over the session, 33-39 C, so the guard's 4.2 V tier cut in within ~10-25 s
of cc in every run: peaks are comparable, steady states are not.

- **SOP' fix confirmed** (67b636b2dc): cables with an e-marker now answer the source's Discover
  Identity themselves (one request, one reply, ~3 ms), sources offer PPS at 5 A; no hard reset.
- Chargers: A = Anker 140 W (5/9/15 V 3 A, 20 V 5 A, PPS 5-11 V and 4.5-21 V); B = Ugreen 500 W
  (5/9/12/15 V 3 A, 20 V 5 A, PPS 5-21 V "limited"). Cables (by e-marker): 1 USB 2.0 5 A 50 V
  ~2 m EPR; 2 USB 3.2 Gen 2 5 A 20 V ~1 m; 3 no e-marker (sources cap everything at 3 A);
  4 USB4 Gen 3 5 A 20 V ~1 m, VID 0x20C2 PID 0x080D.

| run | attach -> cc | peak 1 s (meter, phone side) |
|---|---|---|
| A1 | 13.5 s | 9.34 V 2.51 A 23.5 W |
| A2 | 12.8 s | 9.24 V 2.39 A 22.1 W |
| A3 | 11.8 s | 9.43 V 2.51 A 23.7 W |
| A4 | 11.4 s | 9.48 V 2.51 A 23.8 W |
| B1 | 9.0 s | 9.51 V 2.50 A 23.7 W |
| B2 | 8.6 s | 9.29 V 2.16 A 20.1 W (at the 9.8 V ceiling) |
| B3 | 8.8 s | 9.46 V 2.42 A 22.9 W |
| B4 | 8.5 s | 9.52 V 2.47 A 23.5 W |

- **Ugreen + tcpm bug**: Ugreen answers Discover SVIDs with Not_Supported. tcpm closed the VDM
  but left discovery at PARTNER_IDENT, so it sent Discover SVIDs again on every SNK_READY, i.e.
  3 ms after each PPS PS_RDY; our next Request went out before the answer, took the
  Not_Supported for its own -> Soft_Reset -> Hard Reset, every ~5 s (B1-tcpm-loop). Anker
  answers NAK, so it never showed. Fix c88091eb35: Not_Supported (and no answer to SVIDs /
  Modes) ends discovery. First version read vdo_data[0], which tcpm clears once the VDM is
  sent; now uses port->ams.
- pca9468 restarted for ever in that loop: a failed first request did not count, and the hard
  reset's VBUS drop reset the count. Fix 83ef87188b: every start counts, 3 max, count reset at cc
  or after the source has been gone > 2.5 s.
- **KM003C on the charger side** (CS-A2, CS-B2, cable 2): both chargers run the cc phase in
  current limit: Ugreen holds exactly the requested 1.750 A, Anker 1.752 A for 1.80 A requested,
  output 9.44-9.55 V under a 9.64-9.78 V request. So the request sitting near 9.8 V is the
  ceiling of a current-limited source, as Google's driver does it; not a bug (dropped from TODO).
  Cable 2: 0.60 V from charger to the chip's VIN at 1.73 A, of which ~0.26 V is inside the phone
  (connector, OVP switch, ADC offset; from phone-side runs) -> ~0.2 ohm for cable 2 (+ meter);
  cables 1/3/4 ~0.1-0.14 ohm (estimated against the 9.8 V request, Ugreen).
- **Power bank** (built-in cable, e-marker 5 A 50 V EPR; 5/9/12/15 V 3 A, 20 V 5 A, PPS 5-21 V
  5 A; PD 2.0-style SVDM 1.0): direct charging starts first try (peak 9.30 V 2.05 A 19 W at
  72 %). It does not current-limit: asked 1.00 A it gives 1.31 A, its output ~0.15-0.3 V above
  the request; the driver's voltage steps handle it. It ignores Discover SVIDs: tcpm sent it
  94 times in 40 s (+ a WARN in tcpm_queue_vdm, also seen once with Ugreen before the fix).
  Same fix extended to timeouts (PB2: one Discover SVIDs, "unanswered: discovery done"). At 4.22 V
  it went ramp -> pre-cv -> cv.
- Unplug in cc (A1): chip stops with "input not valid / undervoltage", MAX77759 back to auto,
  idle; but the driver noticed ~3.7 s late (4 s cc poll).
- km003c: when the capture misses Source_Capabilities (attach right after start, charger side),
  PPS RDOs show as raw (PDO#6 Raw=...): could be decoded by RDO format alone (user's repo).
- tcpm also WARNs on rmmod tcpci_maxim (devm_kfree in tcpm_port_unregister_pd), mainline.
- TODO: guard tier reset on unplug (max77759_charger: tiers only rise until module reload);
  pca9468 reacting to the TCPM psy's change notification instead of the 4 s poll; send the tcpci
  and tcpm fixes upstream; poweroff reboots instead; no RTC (clock starts at last shutdown time
  until NTP, `uptime` shows nonsense).

## 2026-12-11 19:35-20:00: stock-like step charging, RTC

- **Why 11 W at 76 %**: our guard switched tiers the moment the gauge read the tier voltage
  *under charge current* (~0.1 V above rest), with the float at 4.45 V all along, and never
  went back down without a module reload. Stock (google_battery.c msc_logic, DT google,battery:
  cv-limits 4.2/4.3/4.45 V, same cc table, cv-tier-switch-cnt 3, cv-range-accuracy 20 mV,
  cv-otv-margin 12 mV) charges each tier with the tier voltage as float, lets the charger taper,
  and moves on when ibatt < next tier's cc for 3 readings; reseeds the tier by voltage on
  connect/discharge. Ported (3c4463c73d): float = tier voltage, switch on current (window
  100 mV: gauge 4.17 V while the PCA9468 regulates its own VBAT sense at 4.20 V), 10 s period
  while tapering, reseed when not charging (fixes "tier never resets").
  CONSTANT_CHARGE_VOLTAGE_MAX of max77759-charger = last tier's float (with the guard on).
- pca9468 (2ff31c13f9): float rising in pre-cv/cv -> back to cc; top-off ends the charge only
  at the final float (first try ended DC at 77 % at tier 0: TIER1-early-finish); a running
  converter is woken by the TCPM psy notifier when the source is gone; source checked before
  the chip state (unplug = stop, not fault).
- TIER2 run (Ugreen + cable 4, KM003C charger side, 78 %): 4.2 V cv after 1.5 s -> tier 4.3 V
  at +20 s (back to cc, input 0.7 -> 1.2 A) -> tier 4.45 V at +54 s -> cc at 1.23 A input.
  The gain is for 50-80 %: to be measured from a lower charge.
- **RTC** (agent research): S2MPG12 RTC via ACPM ch 2, rtc-s5m already supports it, config has
  RTC_DRV_S5M/MFD_SEC_ACPM/RTC_HCTOSYS; only pmic-1 is status = "disabled" in the cheetah DT
  (Omamobile, all branches). Omamobile's overlay suspend-pmic-test enables it (proven in their
  S3b stage on rc6). rtc-s5m's shutdown hook clears SMPL/WTSR/COLDRST, likely the reason poweroff
  reboots. Added the overlay to bootImages (vendor_kernel_boot_b written), kmods now also carry
  max77759_charger. To verify after reboot: rtc0 + "setting system clock", rtcwake, poweroff.
- Thermal policy to do with the thermistor work (decided 2026-12-11): stock lets the SoC zones
  run to ~100 C (power allocator target; hot 120) and throttles on VIRTUAL-SKIN (41 C target);
  ours is 75/85/110 with no skin input. Final variant once the S2MPG13 zones exist: SoC passive
  ~85/95 C, skin target 43-45 C, battery as a backstop. Not the interim battery-as-skin hack.

## 2026-12-11 20:00-20:35: audio through the AoC works (speakers, stereo, volume keys)

- Overlays aoc-core-test, audio-amps-test, aoc-sound-test added to bootImages. AoC start:
  Omamobile's hang-safe omamobile-aoc-start (writeShellScriptBin, no errexit, firmware from
  /run/current-system/firmware), service at boot: Services 82, aoc-snd-card, /dev/acd-*.
- pkgs/omamobile-audio.nix: their install script into $out, /usr flattened, default paths
  patched (firmware dir, lib dir, verified list, units' /usr/bin), PATH wrappers, ctypes
  libasound path (no ldconfig on NixOS), requiredLadspaPackages = swh (the filter's limiter).
  nixos/audio.nix: systemd.packages, udev, modprobe (blacklists snd_soc_cs35l41_spi: the
  service loads it), /etc/omamobile/speaker.conf, pipewire/wireplumber configPackages,
  ALSA_CONFIG_UCM2 = alsa-ucm-conf + their profiles (env for pipewire/wireplumber/session).
- Speaker protection: our protection firmware digest 5d457a3d... is in their verified list;
  calibration from persist (debugfs, read-only) valid, written and read back; stage c9 (Top
  817/11, Bottom 817/14), first-stream check passed 20:29. PipeWire: Built-in Audio Speaker,
  Microphone, filter omamobile_speaker_loudness. Test: NEFFEX "Grateful" (SoundCloud, FLAC,
  ~/Music) played, both speakers, stereo (top = left), volume keys work.
- Notes: YouTube downloads need more than browser cookies now (PO token); SoundCloud works.
- Next: omamobile-sensors (accelerometer through the AoC: Phosh auto-rotate, and
  omamobile-speaker-orient for stereo in landscape); microphones test; later a Rust rewrite of
  the protection service/watchdog (agent, Opus 5.5) against recorded states.

## 2026-12-11 20:35-22:00: mics, sensors, browser video, agents

- Microphones: laptop played 1 kHz + sweep 100 Hz-12 kHz, phone recorded (HiFi: Mic, 2 ch, two
  of the three PDM mics): tone at -35 dBFS, sweep followed to 7.8 kHz, R ch 4-6 dB louder and
  noisier (-44 vs -57 dBFS idle; nearest the laptop?), clipped at 7-12 kHz at that distance.
- Sensors: pkgs/omamobile-sensors.nix + nixos/sensors.nix. AoC sensor registry (Google's, from
  vendor/etc/sensors/registry) as a requireFile tarball (firmware/cheetah-sensor-registry-cp4a.tar,
  sha256-MuugyRlX...; must be nix-copied to the phone's store too), persist calibrations loaded
  (lsm6dsv accel/gyro, tmd3719 als/prox, mag, baro). net.hadess.SensorProxy: Phosh auto-rotate
  and auto-brightness work. Accelerometer face-up / orientation; light 32 lux.
- Browser video (research agent, then fixes): nixpkgs Chromium on aarch64 has use_v4l2_codec;
  needs --enable-features=AcceleratedVideoDecoder (nixos/browser.nix, plus Wayland flags and the
  codec filter extension pkgs/yt-codec-filter, which now hides AV1 only). Firefox needs an FFmpeg
  with v4l2-drmprime (agent working); Epiphany/GStreamer picks v4l2 decoders but untested in-session.
- s5p-mfc fixes (cheetah-7.3.8):
  - 92b1c32b3c: buffers without a sequence header during header parsing (Chromium's AUD-only
    first buffer, MFC error 102) are returned as used instead of failing the instance;
    V4L2_DEC_CMD_START + TRY_DECODER_CMD.
  - 810b9015ba (Fable agent): VP9 on v15 ignores the DPB stride registers unless
    D_INIT_BUFFER_OPTIONS bits 8:7 = 2 (Google's vp9_stride_align): VP9 at widths not a multiple
    of 64 (YouTube 854x480) was tilted stripes; now bit-exact at all tested sizes.
  - 00f815c608 (Fable agent): dynamic resolution change per dev-decoder.rst (event before one
    LAST buffer, header re-parse at once), drain returns one LAST, EOS mark cleared on re-queue,
    consumed_stream reset on OUTPUT stop, EPOLLPRI. Spec client (/tmp/bt/v4l2dec.py) bit-exact
    across changes/seeks/drains; Chromium through changes and seeks. FFmpeg CLI across a change:
    crop not re-applied after reinit / hang waiting for AVBufferRefs (FFmpeg side).
  - User: YouTube VP9 plays, quality switches and seeks fine.
- km003c-rs (agent, 7 commits on main, not pushed): record survives USB loss, RDO decoding without
  caps, reply attribution, --from/--to/--every stats, markers (SIGUSR1/stdin), export --force.
- Thermistors (agent, branch cheetah-7.3.8-thermal, 7 commits, not run): s2mpg13 meter/mt_trim
  regmaps, IIO s2mpg13-adc, 8 NTC zones, charger cooling device (27 levels, stock tables),
  quiet-based policy; staged test plan T0-T3 in the agent's report (kernel/thermal-artefacts).

## 2026-12-12: charge limit, full-cycle telemetry, research

- Charge limit (eaa569160c): max77759-charger CHARGE_CONTROL_START/END_THRESHOLD (writable, end 100
  = off) checked by the guard; hold = buck on, charger off, CONSTANT_CHARGE_CURRENT 0,
  CHARGE_BEHAVIOUR inhibit-charge (also settable by hand); pca9468 treats it as a pause.
  Tested at 58 %: hold -> battery -4.7 mA (system on the input), DC stopped; end 100 -> DC back
  in 20 s. NixOS udev rule 75/80 committed, to deploy after the full-cycle run.
- Android TODO: KernelSU module writing /sys/devices/platform/google,charger/charge_stop_level 80
  and charge_start_level 75 (google_charger "retail, userspace bd config"); check whether
  Android 16 Settings already offers an 80 % limit.
- Full-cycle telemetry from 17 % (2026-12-11 23:22): /root/chg-log/full-1211-2322.csv (+dmesg),
  captures/full/full-1211-2322.km003c. Battery hit 46 C at 32 % (band 46-48: input 1.97 ->
  1.23 A); the heat is the charging itself (CPU 1 % busy, display off; isp-thermal hottest).
  23:53 the user unplugged/replugged (DISCONNECT in the capture); 00:29 module reload + hold test.
- Mesa: no patch needed: GBM/EGL on /dev/dri/card2 (gs-decon) gives Mali-G710 via kmsro
  fallback (Mesa 26.3); only wlroots needs WLR_RENDER_DRM_DEVICE (it wants a render node).
- Boot manager: U-Boot route researched (fork u-boot-gs101; gs201 UFS port is the risk;
  8-12 days); preferred: pocketboot, a Rust kexec boot manager (like ~/code/zbm-rs, no ZFS):
  NixOS generations from Bootspec on ext4, Android entry = switch slot A + reboot (KernelSU
  module flips back to B). First: a kexec self-test on the phone.
- Shells: survey (Phosh, Plasma Mobile, GNOME Mobile, Sxmo, Lomiri, Sailfish, Denial,
  Omamobile, Luma, Marathon, cheip-os, buntOS, Flick, Weirdfish, Penumbra); decision: own
  Smithay+Slint shell, phase 1 handed to Codex (docs/shell-phase1-codex-prompt.md).
- Full cycle result (logs/chg/full-1211-2322.{csv,png}, `uv run tools/chg-report.py`): 21 -> 100 %
  in 164 min (80 % at 82 min, 90 % at 121, 100 % at 164; charger off at 165, 0.23 A). Minutes
  0-10 at 3.1 A / 12.7 W until the battery hit 46 C (band 46-48); 31-40 main charger only
  (unplug at 23:53); 46-49 my module reload. Two defects found:
  - Early last tier (fixed, 6a1120af7d): at 58 % (4.226 V, 2.25 A) the guard switched 4.3 ->
    4.45 V because the current was under the next tier's 2.47 A, but the direct charger was in
    cc at its input target with the system's load on its output, not tapering; 58-80 % then
    ran at 1.7 A. Now a tier switch (and the float compensation) counts only in taper:
    pca9468 charge_type adaptive (pre-cv/cv) while it feeds the battery, else CHG_DTLS
    CV/top-off/done (new param guard_dc_psy).
  - IR drop (7eaff42d52): float 4.45 V at the charger, 4.42 V at the gauge (0.53 A: ~57 mOhm),
    the cell tapered 30 mV under the tier. Stock-like loop (msc_logic_irdrop): +20 mV steps
    while the gauge is >12.5 mV under the tier for 2 readings in taper, -20 mV at once when
    over (hold ~20 s), at most tier +2 % (CHG_CV_PRM tops at 4.5 V, so +50 mV on the main
    charger). Loaded at 89 %: float 4.47, gauge 4.439 V, 0.41 -> 0.57 A. Direct charger:
    still uncompensated (next).
  - Both modules in /root/chg-dev (insmod by hand); deploy with the charge limit.
- pocketboot (~/code/rust/pocketboot 666e0c3; nix 8b98353 wires it into the initramfs, boot images
  built, NOT flashed): v1 is a step in the shell init after the root is mounted. On the phone:
  list, initrd (= the Nix initramfs byte for byte + a valid bootconfig block), kexec load/unload.
- kexec self-test from the running system (`pocketboot kexec --generation 48 && systemctl
  kexec`, 02:23): back over Wi-Fi in 28 s; bootconfig (84 keys, slot _b) and
  pocketboot.boot arrived; UFS, Wi-Fi, display (DSI connected), charging fine. Broken:
  - panthor: "Failed to boot MCU", probe -110: no GPU, so phosh fails. The first kernel had
    the Mali powered and running (runtime PM kept on; repowering G3D needs a secure SMC).
  - trusty: SMC_FCZ_FFA_RXTX_MAP -> DENIED (-6): the first kernel's FF-A RX/TX buffers are
    still mapped (no unmap on shutdown), so no trusty-ipc, no AoC (audio, sensors).
  Both come from the first kernel having started them. From the initramfs (pocketboot's real
  path) neither has run yet (modules of the system); test that next. Fixes for a kexec from
  a running system: trusty .shutdown -> FFA_RXTX_UNMAP (or unmap and retry on DENIED);
  panthor: stop the MCU and keep G3D powered across the jump, or the SMC restore.
  Normal reboot restored everything.
- Color management research (agent): docs/color-management-research.md. Today: no color
  management (sRGB shown in native gamut, wider than P3). Per-unit calibration found read-only
  in persist:/display/factory_cal0.pb (17^3 P3->native 3D LUTs, 65-pt regamma, measured
  colorimetry: native R .6836/.3161 G .2346/.7160 B .1359/.0557, white .311/.328, ~2.2 gamma,
  505 nits full white at DBV 1706, 1003 nits HBM); schema recovered from libdisplaycolor.so
  (tmp/colorscripts). DQE0 at 0x1c2a0000 (degamma 65 pt -> linear 3x3 -> CGC 17^3 -> regamma
  65 pt -> dither), latched with the flip; per-plane HDR blocks (EOTF/matrix/OETF/tone map).
  Plan: kernel DEGAMMA/CTM/GAMMA_LUT on DQE, then CRTC colorop pipeline (Collabora series);
  compositor: per-surface image descriptions -> blend space -> output transform (shader
  reference path, KMS offload when exact), HDR later with fp16 blending and headroom.
- Device module (nix 8bd5470, ideas from Mobile NixOS's device/family/options layout):
  nixos/device.nix with cheetah.* (compatible, display, boot.*, initramfs.*); boot images
  and the initramfs are system.build.cheetahBootImages/cheetahInitramfs, built from the
  configuration with the laptop's tools (specialArgs buildPkgs/crossMusl). bootargs =
  cheetah.boot.bootargs ++ boot.kernelParams (loglevel=6, lsm=landlock,yama,bpf: only
  landlock built). Initramfs records /etc/pocketboot/{kernel,kernel-params}; pocketboot
  a7ef27b swaps the params on kexec. Only vendor_kernel_boot differs from before. Not
  flashed/deployed yet. bootImages-rc6 was already broken (rc6 kernel config lacks
  CHARGER_PCA9468/S2MPG13_ADC).

## 2026-12-12: pocketboot on slot B, charge limit verification

- Normal boot through the shell init and pocketboot took about 29 s. The profile's init
  ran directly with loglevel=6, lsm=landlock,yama,bpf and cma=0. The timed menu booted
  the default. Its first frame (/var/lib/pocketboot/menu.ppm) matched the live BGRX
  framebuffer (stride 5760). pocketboot a3f6dc7 uses KD_GRAPHICS to hide the fbcon cursor
  while the menu is up and writes each kmsg record in one write.
- The running-system kexec test above failed on Panthor and Trusty. Forcing a kexec from
  the initramfs with boot-next --generation 55 --kexec worked for Panthor, Trusty, AoC
  (82 services), Wi-Fi, gs-decon and Cheetah Shell. The first kernel never loaded those
  system modules. The second kernel received the chosen toplevel in pocketboot.boot.
- Under ABL the default 384 MiB CMA reservation failed. After kexec it succeeded at
  0x9d000000 and gs-decon logged "swiotlb buffer is full". nix 0c41d0b keeps cma=0 in
  the board bootargs across generation changes. That fixed the display. Dedicated CMA
  pools remain (CmaTotal 225280 kB). USB data still failed independently.
- USB after kexec: descriptor read/64 errors -110/-71, UDC "not attached" despite the
  Type-C partner, device role and USBSW_CTRL 0x93 = 0x09. Replug, soft_connect and role
  changes did not help. Over Wi-Fi, clearing g1/UDC, unbinding and binding 11210000.usb
  in /sys/bus/platform/drivers/dwc3, then restoring g1/UDC brought cdc_ncm back. Wait for
  /sys/class/udc/11210000.usb to reappear first (immediate gadget bind can return EBUSY).
- Charge limit: the old udev rule could run on the device_add uevent before the power
  supply core incremented use_cnt, so set_property returned -ENODEV. Kernel ec680c3846
  sets the thresholds before registration. nix a0fa348 passes charge_start_threshold=75
  and charge_end_threshold=80 to max77759_charger instead of using udev. On generation 55
  at 93%, sysfs reported 75/80 and dmesg said "charge limit: holding at the end threshold".
  The deployed modules also include the IR-drop and taper changes above (7eaff42d52,
  6a1120af7d).
- tools/deploy.sh now runs tools/cross-parts.py on the NixOS toplevel derivation. It finds
  x86_64-linux inputs of aarch64-linux derivations (kernel, modules, phone shell, pocketboot),
  builds all their outputs on the laptop and copies them first. nixos-rebuild still uses the
  phone as build host and target.
- USB kexec experiments, same cable and laptop:
  - pocketboot 7333fb7 disconnected the gadget and released its DWC3 platform device before
    jumping. The host still timed out reading the first device descriptor. Reprobing DWC3 in
    the second initramfs before gadget setup recovered after two -110 errors (~23 s lost).
  - A one-second pause in the first initramfs let the host finish binding before disconnect.
    Both kernels then enumerated cleanly without a second probe. Waiting only for UDC
    "configured" (ede1aa6) still interrupted NCM setup: cdc_ncm bind() failed twice in
    repeated boots. SET_CONFIGURATION precedes the NCM data interface's SET_INTERFACE.
  - pocketboot 656ee27 waits for the NCM interface's carrier (gether_connect in u_ether.c),
    up to 40 x 25 ms, with a 100 ms grace period on success. Then it clears the gadget's UDC
    and unbinds that controller from dwc3. No second probe. Verified USB SSH to cheetah-rescue
    with pocketboot.boot=, UDC configured and carrier 1, using a temporary 10 s observation
    window after the jump. Removed the diagnostic delay for the final images.
  - nix 7073e35 pins pocketboot 50c9f12 (includes DESIGN.md). Only vendor_kernel_boot_b
    changed, verified SHA256 569f257773ccbf1ff6b07737784d7ebfd1346b54c48875124cb7a00698b81e7e.
    Final image: forced kexec to 55 and automatic kexec to 45 both registered cdc_ncm
    before and after the jump without descriptor errors or manual recovery. USB SSH to
    NixOS returned in ~25 s and ~24 s respectively.
- boot-next --generation 45 without --kexec booted mbdqz4rb (Phosh, loglevel=4, cma=0).
  The GNU build ID from /sys/kernel/notes matched only 1qjj4lv1/Image (67f46dd22006...).
  Both kernels report 7.3.8-cheetah. The system profile stayed on 55. Phoc held DRM master
  on gs-decon and used Panthor's render node. DSI-1 was connected and active at 1440x3120
  120 Hz, Trusty IPC was online and AoC had 82 services. This older generation lacks the
  charge threshold attributes.
- Normal reboot returned to 55 (8r5c56f9, kz59377x/Image, GNU build ID 3730df6c7c4c...).
  No pocketboot.boot or one-shot flag remained. USB and Wi-Fi SSH, Cheetah Shell, Panthor,
  active DSI, Trusty, AoC and the 75/80 charge hold were back. systemd reached running
  with zero failed units. Slot B was already marked successful. Only the initramfs copy of
  pocketboot was updated on the phone, leaving the system generation and its CLI intact.
- Thermal bring-up (nix 'Thermal T1 and T2a pass'): T1 gnss-pmic-test: pmic-2 binds
  (sec-pmic-acpm), S2MPG13 LDOs register (vdd_gnss_core/rf/aux off, no users), nothing
  else changed (warnings 212 -> 169). T2a thermal-ntc-readonly-test now in the boot images:
  7 report-only zones. At rest (battery 33-34 C, SoC ~51 C): disp 34.5, usb-pwr 34.4,
  usb-pwr2 34.2, quiet 35.6, neutral 35.9, qi 40.1, gnss-tcxo 42.2. Raw ADC codes ~2000-2350;
  channel 6 (batt-side) 4093/4095 = not fitted on cheetah (stock HAL has no batt_side),
  removed from the T2 overlays. Stock VIRTUAL-SKIN (vendor/etc/thermal_info_config.json) =
  MAXIMUM of weighted pairs with offsets: GNSS-DISP .58/.42 -0.45, USB2-QUIET .559/.441
  -1.771, QUIET-USB2 .9/.1 -1.2, NEUTRAL-QUIET .378/.622 -0.453 (C); = 37.6 C at rest.
  Trips: SKIN 39/43/45/46.5/52/55, SKIN-CPU 37/39/41/46.5, SKIN-CHARGE (.35 qi + .65 quiet)
  35/41/45/47/51/55. Our T3 uses quiet-thermal alone: approximate; a VIRTUAL-SKIN needs
  aggregation (kernel or userspace).
- T2b (thermal-ntc-test): s2mpg13-adc programs NTC1 (quiet) hardware shutdown at code
  0x50e (59 C); quiet-thermal critical 57 C. Fine at rest.
- thermal-virtual (kernel 3cd2e658e4, drivers/thermal/thermal-virtual.c, kmods): DT virtual
  sensor = weighted sum (per mille + offset) or maximum of other zones (by zone node name,
  -EPROBE_DEFER until they exist, device links). Overlay thermal-virtual-skin (after
  thermal-ntc-test): skin-gnss-disp/usb2-quiet/quiet-usb2/neutral-quiet, virtual-skin (max),
  virtual-skin-charge, report only. At rest: virtual-skin 38.75 C (= skin-gnss-disp, matches
  .58*42.532+.42*34.598-.45), skin-charge 36.79. Zone names < 20 chars (THERMAL_NAME_LENGTH).
  nix 164f9d2. kernel-modules.nix writes empty .ko.cer files: nixpkgs aggregateModules cats
  <mod>.ko.cer for modules not in modules.order (kernel has no MODULE_SIG).
- Next: T3 on virtual-skin (CPU 37/39/41/46.5, SKIN 39/43/45/46.5/52/55) and
  virtual-skin-charge (charger cdev 41/45/47) instead of quiet alone; then SoC 85/95.
- Android reference measurements (slot A, CP4A, unplugged, KM003C on OTG, adb over Wi-Fi;
  2026-12-12). Note: Pixel battery current_now < 0 = discharge; Android shell math is 32-bit
  (multiply mA by mV, not uV). Stock renders at 1080x2340. Slot switch: fastboot
  --set-active (cheetah-bootctl alone is reverted by ABL: the HAL also sets UFS bBootLunEn).
  - Battery power: home idle 1.20 W, screen off awake (wakelock, Dozing) 0.78 W, km003c-slint
    chart at 120 fps 2.28-2.37 W. Static screen: 0 DECON frames/s (panel_idle 1); idle devfreq
    MIF 421-546, INT 200, DISP 134, BO 95, CAM/TNR 67, MFC 100 MHz; GPU policy adaptive.
  - Rails (IPowerStats, mW, 30 s): home idle 933 (display 317, LLDO1 140, GPU 102, CPU 64,
    DDR 61, MIF 35, Wi-Fi 43); screen off 283 (CPU 34, MIF 17, DDR 22, Wi-Fi 31); km003c app
    1329 (GPU 293, CPU 198, DDR 106, MIF 70); 8 CPU spinners 3743 (CPU 3140: big 1245,
    mid 1409, little 486).
  - Stress (60 s each): CPU 8.8 W peak -> 3.9 W; big cap 2704 -> 1106 MHz, mid 2348 -> ~1.3 GHz
    in ~30 s; SoC held ~60-65 C, skin (quiet) 35-39 C: stock throttles on SoC temperature.
    glmark2 terrain (F-Droid org.linaro.glmark2, 100 % GPU): GPU 762 -> 400 MHz in ~10 s,
    120 fps (vsync), rails 3.08 W (GPU 742, display 450, DDR 422, MIF 247), battery ~3.9 W,
    SoC ~68-70 C, quiet 38 -> 42 C.
  - Reports: docs/idle-power-research.md, docs/usb-host-research.md, docs/odpm-research.md,
    docs/color-management-review.md. Implementation agents: ODPM (branch odpm, worktree
    kernel/wt-odpm), USB host stage 2 (branch usb-host, kernel/wt-usbhost).
- USB host, stage 2 (kernel branch usb-host -> next; nix ad53276, 89efb36): internal OTG boost
  (chgin-otg regulator, otg_ilim_ua 1 A), overlay usb-host-internal (dual, Try.SNK, source PDO
  5 V/0.9 A), KM003C udev rule (71-, uaccess). Tested 2026-12-13 over Wi-Fi: source -> host,
  xHCI up (it claims USB 3.1), KM003C enumerates and km003c-cli (cross-built aarch64-musl)
  reads it as okhsunrog; unplug drops the boost and VBUS (~75 mV); replug re-enters host; in
  dual a KM003C makes the phone source/host and the laptop makes it sink/device on their own.
  Straight to dual at boot broke the laptop link (PD laptop port hard-reset right after
  Source_Capabilities mid-enumeration; dwc3 stuck "not attached" until unbind/bind of
  11210000.usb). Now: sink at boot (udev), cheetah-usb-dual sets dual 15 s later; sink -> dual
  with the link up keeps it. TODO: why the laptop hard-resets a DRP sink at boot.
- Other branches ready (need a kernel rebuild: built-in MFD/PHY): odpm (S2MPG12/13 meter hwmon
  driver from Omamobile PR #278 + fixes, overlays/odpm.dtso, tools/odpm.py), usb3 (gs201 PHY
  19.2 MHz SuperSpeed tables, orientation re-program, fallback to USB 2, overlays/usb3.dtso).
  Thermal T3 (nix cc258d7): thermal-skin-policy on virtual-skin / virtual-skin-charge;
  'performance' needs THERMAL_WRITABLE_TRIPS (disabling a zone keeps its cooling votes).
- 2026-12-13 kernel 9d9d2d9f8d (+ kmods a037ba0b38): USB 3 works in device mode (laptop: SuperSpeed
  Plus Gen 2x1, udc super-speed-plus; the laptop's NCM interface moves to enp0s13f0u4, NM profile
  cheetah-usb follows). ODPM: hwmon s2mpg13/s2mpg12, tools/odpm.py; NTC engine kept running.
  Power profiles: power-profiles-daemon with the fake driver (all three) + cheetah-power-profile
  (performance: virtual-skin off, released thanks to thermal core fix 1f7e58760c; power-saver:
  trips -3 C, mid 1.7/big 1.8 GHz, GPU 572 MHz caps). Trip temps are writable in 7.3 (no
  THERMAL_WRITABLE_TRIPS option any more).
- Idle power, screen on static, ODPM rails (mW): before idle-power 1516 (Wi-Fi 225, PLL/MIPI 146,
  INT 137, MIF 128, DDR 168, CAM 86, display 280, LLDO1 135); after idle-power (frames on change:
  0 frame-starts/s; MIF 421 MHz idle via gs201-mif-devfreq) ~1148 (MIF 16, DDR 25, INT 76, PLL 136,
  CAM 64). Android same state: 933. Remaining: Wi-Fi +170 (power_save on already; off = 305;
  PCIe root port advertises no L1 substates, endpoint does; clkpm write ignored; agent on
  branch wifi-power), PLL/MIPI +107 (DSI ULPS), INT +60 (533 MHz, csis conflict), CAM +48 (PD).
- Wi-Fi power (kernel wifi-power f335a2dc26 via kmods; nix overlays wifi-power, wifi-power-odpm):
  L1.1/L1.2 now on both ends of the Wi-Fi link (root port advertises L1SS); WLAN_BT rail
  200-225 -> 118 mW; PCIe PHY rails L3S/L18S ~3.5 mW. pm2_sleep_ret: 2000 ms -> 150 mW, 200 ms or
  firmware default (-1, the new default) -> 118. brcmfmac deep_sleep=1 114, =2 112 mW (inband
  device wake works: acks = enters, 0 exit timeouts); not made default yet. Rails, screen on static:
  939 mW (CAM channel replaced by the PCIe rails in this overlay; ~1000 with it) vs 1516 before
  today's work; Android 933. Left: PLL/MIPI 136 vs 28 (DSI ULPS), Wi-Fi 116 vs 43 (D3 + PHY off on
  idle not done), INT 63 vs 16, camera PD.

## 2026-12-14 generation 103

Pixel 7 Pro, NixOS slot B, 7.3.8-cheetah. Verified system-103-link, running
system, balanced, gs201_pm=2, schedutil=2000 µs, powerd policy 80 5 1 1 1.
The workspace root has separate kernel, Nix and shell histories.

- Nix `4877756`, shell `79299ac`, kernel module export `e3988c630`. Check the
  actual kernel image, DT and module build IDs separately. The last switch
  from 102 to 103 updated userspace. TCPM discovery was booted on 102.
- Bootspec extension org.pocketboot.dtb.v1 (`fac7172`) carries the overlaid DTB.
  The installed early loader still uses the slot kernel and DT on normal boot.
  The physical 91 test prepared and unloaded kexec. Do not claim a hardware
  jump to the new DT from the early menu. No boot partition flash in this series.
- Android A used fastboot from the laptop. For the return, root ADB over
  Wi-Fi and the AIDL boot HAL selected B. Active slot was checked before
  reboot and the booted slot afterwards. See the 9 December slot notes.
- Fixed TMU readback after deep sleep, SensorProxy reacquisition and taps
  through fullscreen insets. Generation 93 disabled autosleep. From 94 use
  Sleep in the shade. Power only blanks and unblanks. Manual sleep and
  RTC resume were verified. No system sleep after waiting with display off.
- Qi EPP reached 10 W. 97 → 98 replaced die-based throttling with charging
  skin policy and retained hardware OVT/OVV handling. 99 fixed USB priority,
  100 enabled Qi at boot, 101 added RDO, receiver telemetry and whole M5
  cycles. 102 obtained cable identity on the phone and 103 fixed the power
  service and cable details. See [measurements](../docs/gs201-charging.md).
- Battery settings use Rust/zbus and the standard power-profile service.
  68 shell and 3 service tests passed. Tested profiles, thresholds, pause,
  disconnect, Qi, PPS preference, temporary 100% and restoration, PD and
  marker data, English and Russian on the phone. Returned to system language,
  balanced, 75/80%, Qi and PPS enabled. No forced overtemperature test.
- Next: [CPUFreq and task placement](../docs/gs201-dvfs.md), then the
  [remaining power work](../docs/gs201-power-roadmap.md). The 2 ms setting
  reduces worker load. ACPM transaction cost and scheduler placement are open.

## 2026-12-14 · Pocketboot and the GS201 deferred CMU probe

- Pocketboot c181a3b compares the generation kernel path, requested DTB and
  ordered parameters on ordinary boot, menu selection and boot-next. Only
  vendor_kernel_boot_b was updated and read back, retaining the installed
  slot DTB, kernel identity and parameters. The ramdisk diff contained just
  pocketboot and the static kexec helper. The slot has no DTB identity
  marker, so a generation specifying a DTB always takes early kexec.
  The written image SHA-256 is
  413a37d01ad617fba3c6bf1bab0d13f4b523d992d381c087c184109294c3c25c.
- Booting 103 with its real DTB exposed an undefined instruction at
  gs201_cmu_probe+0 in deferred_probe_work_func during free_initmem.
  The second kernel reached systemd without a UDC or working shell.
  USB SSH in the first-stage menu allowed recovery and journal inspection.
  Kernel a400a05fa keeps GS201 platform CMU data, parent names and the
  registration path resident. First verified using a one-shot incremental
  Image with generation 103's DTB and userspace.
- Generation 104 passed two ordinary boots around a one-shot boot of 89.
  Kernel build ID 64b7d7390ca5a0994b6e49feed9fc20d8ccce3d6, DTB SHA-256
  94ab0d34f480551fa7290c98c633f6abeb8960f8e7873abbe1234579677f12d4.
  Both boots had the correct pocketboot.boot, cma=0, HSI0 supplies, P9412,
  configured UDC, Wi-Fi, shell, powerd and untainted kernel. The four
  charging modules now come from the pinned kernel. The 89 fallback
  used the original kernel c0967e481770281632a2e31f2208730d60bd83c9 without
  kexec and retained 104 as default. The older profile has a known systemd
  ordering cycle affecting cheetah-power-profile. See nix/README.md.
- Nix b1dcc88 pins both changes. Removed generations 1–88 and 90–103 from
  the phone's system profile. Nix GC reported 8,351 deleted paths and
  37.0 GiB reclaimed. Verified both retained kernels and the 104 tree.
