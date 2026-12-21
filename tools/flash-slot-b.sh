#!/usr/bin/env bash
# Flash our slot B boot images (and optionally the NixOS root) from fastboot, then boot slot B.
# Usage: tools/flash-slot-b.sh IMAGES_DIR [ROOTFS_SPARSE_IMG] [--no-reboot]
# Writes only boot_b, init_boot_b, vendor_boot_b, vendor_kernel_boot_b, dtbo_b and (if given) linux.
set -euo pipefail
IMG="" ROOTFS="" REBOOT=1
for a in "$@"; do
  case "$a" in
    --no-reboot) REBOOT=0 ;;
    *) if [ -z "$IMG" ]; then IMG=$a; else ROOTFS=$a; fi ;;
  esac
done
[ -n "$IMG" ] || { echo "usage: $0 IMAGES_DIR [ROOTFS_SPARSE_IMG] [--no-reboot]" >&2; exit 1; }
# The phone this checkout belongs to: one line in tools/.serial, kept out of git.
SERIAL=${SERIAL:-$(cat "$(dirname "$0")/.serial" 2>/dev/null || true)}
: "${SERIAL:?set SERIAL or write the serial number of the phone to tools/.serial}"
F=(fastboot -s "$SERIAL")

var() { "${F[@]}" getvar "$1" 2>&1 | sed -n "s/^$1: //p" | head -1; }
[ "$(var product)" = cheetah ] || { echo "not a cheetah in fastboot" >&2; exit 1; }
[ "$(var serialno)" = "$SERIAL" ] || { echo "serial mismatch" >&2; exit 1; }
[ "$(var unlocked)" = yes ] || { echo "bootloader locked" >&2; exit 1; }
echo "current slot: $(var current-slot), bootloader $(var version-bootloader), battery $(var battery-voltage) mV"
(cd "$IMG" && sha256sum -c --quiet SHA256SUMS)
cat "$IMG/BUILDINFO"

for p in boot init_boot vendor_boot vendor_kernel_boot dtbo; do
  "${F[@]}" flash "${p}_b" "$IMG/$p.img"
done
if [ -n "$ROOTFS" ]; then
  [ "$(var partition-size:linux)" = 0x29455fb000 ] || { echo "no linux partition of the expected size" >&2; exit 1; }
  "${F[@]}" flash linux "$ROOTFS"
fi
"${F[@]}" --set-active=b
echo "slot b active: $(var current-slot)"
[ $REBOOT = 1 ] && "${F[@]}" reboot
