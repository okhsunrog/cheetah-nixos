#!/usr/bin/env bash
# SPDX-License-Identifier: MIT
# Google's programs for the fingerprint sensor, from the phone's own factory image, for nix/pkgs/fingerprint. After
# tools/extract-fingerprint-vendor of Omamobile (Copyright its contributors, MIT), for this phone only.
#
#   tools/extract-fingerprint-files.sh image-cheetah-BUILD.zip OUT.tar
#
# What the chroot needs and nothing else: the HALs, storageproxyd, the app loader, the sensor's trusted application, the service
# managers, build.prop, the VINTF manifests, bionic, and the libraries that these name. They are proprietary: OUT.tar stays in
# firmware/, never in git and in no binary cache.
set -euo pipefail

VENDOR_BINS=(
  bin/hw/android.hardware.biometrics.fingerprint-service.goodix
  bin/hw/android.hardware.gatekeeper-service.trusty
  bin/hw/android.hardware.security.keymint-service.trusty
  bin/storageproxyd
  bin/trusty_apploader
  bin/vndservicemanager
)
VENDOR_FILES=(firmware/g7.app build.prop)
RUNTIME=com.android.runtime
BIONIC=(libc.so libm.so libdl.so libdl_android.so)

die() { echo "error: $*" >&2; exit 1; }
[ $# = 2 ] || { sed -n '5p' "$0" | cut -c3-; exit 2; }
image=$(realpath "$1"); out=$(realpath -m "$2")
for tool in unzip debugfs readelf tar; do command -v $tool > /dev/null || die "no $tool"; done
work=$(mktemp -d "${TMPDIR:-/tmp}/fingerprint.XXXXXX"); trap 'rm -rf "$work"' EXIT
cd "$work"; mkdir v s r root

ext4() { [ "$(od -An -tx2 -j 1080 -N2 "$1" | tr -d ' ')" = ef53 ]; }
# IMAGE PATH DIR: a directory out of an ext4 image, which is only read
take() { mkdir -p "$3"; debugfs -R "rdump /$2 $3" "$1" 2>&1 | grep -v -e '^debugfs ' -e 'changing ownership' >&2 || true; }

unzip -q "$image" vendor.img system.img
for i in vendor.img system.img; do ext4 $i || die "$i is not a plain ext4 image"; done
for d in bin lib64 firmware etc; do take vendor.img $d v; done
for d in bin lib64 etc; do take system.img system/$d s/system; done
debugfs -R "dump /build.prop v/build.prop" vendor.img 2> /dev/null
debugfs -R "dump /system/build.prop s/system/build.prop" system.img 2> /dev/null
grep -qx ro.product.vendor.device=cheetah v/build.prop || die "not an image of the Pixel 7 Pro"
debugfs -R "dump /system/apex/$RUNTIME.apex runtime.apex" system.img 2> /dev/null
unzip -p runtime.apex apex_payload.img > runtime.img
ext4 runtime.img || die "$RUNTIME is not ext4"
for d in bin lib64; do take runtime.img $d r; done

# SONAME KIND -> the staged file and its path in the chroot. Programs of the vendor look into /vendor first, those of the system
# into /system, as LD_LIBRARY_PATH in the chroot has it. Bionic is always that of the runtime.
find_lib() {
  local tree where
  for where in "${BIONIC[@]}"; do
    [ "$1" != "$where" ] || { echo "r/lib64/bionic/$1 apex/$RUNTIME/lib64/bionic/$1"; return; }
  done
  [ "$2" = vendor ] && where="v/lib64 v/lib64/hw s/system/lib64" || where="s/system/lib64 v/lib64"
  for tree in $where; do
    [ -e "$tree/$1" ] || [ -L "$tree/$1" ] || continue
    case $tree in v/*) echo "$tree/$1 vendor/${tree#v/}/$1" ;; *) echo "$tree/$1 ${tree#s/}/$1" ;; esac
    return
  done
}
# A staged link, followed as it goes in the chroot
target() {
  local f=$1 to
  while [ -L "$f" ]; do
    to=$(readlink "$f")
    case $to in
      /apex/$RUNTIME/*) f=r/${to#/apex/"$RUNTIME"/} ;;
      /system/*) f=s$to ;;
      /vendor/*) f=v/${to#/vendor/} ;;
      /*) die "$f points out of the chroot: $to" ;;
      *) f=$(dirname "$f")/$to ;;
    esac
  done
  echo "$f"
}
put() { mkdir -p "root/$(dirname "$2")"; cp -P "$1" "root/$2"; }

declare -A seen=()
walk() { # FILE KIND
  local name found
  while read -r name; do
    [ -z "${seen[$2:$name]:-}" ] || continue
    seen[$2:$name]=1
    found=$(find_lib "$name" "$2")
    [ -n "$found" ] || die "no library $name"
    put "${found% *}" "${found#* }"
    walk "$(target "${found% *}")" "$2"
  done < <(readelf -d "$1" 2> /dev/null | sed -n 's/.*(NEEDED).*\[\(.*\)\]/\1/p')
}
for f in "${VENDOR_BINS[@]}"; do put "v/$f" "vendor/$f"; walk "v/$f" vendor; done
for f in "${VENDOR_FILES[@]}"; do put "v/$f" "vendor/$f"; done
put s/system/bin/servicemanager system/bin/servicemanager; walk s/system/bin/servicemanager system
put s/system/build.prop system/build.prop
mkdir -p root/vendor/etc root/system/etc root/system/lib64 root/system/bin/bootstrap
cp -a v/etc/vintf root/vendor/etc/; cp -a s/system/etc/vintf root/system/etc/
put r/bin/linker64 apex/$RUNTIME/bin/linker64
for f in "${BIONIC[@]}"; do
  put "r/lib64/bionic/$f" "apex/$RUNTIME/lib64/bionic/$f"
  ln -sfn "/apex/$RUNTIME/lib64/bionic/$f" "root/system/lib64/$f"
done
# servicemanager starts before the runtime on Android, with a linker of its own. Here there is one.
ln -sfn /apex/$RUNTIME/bin/linker64 root/system/bin/linker64
ln -sfn /apex/$RUNTIME/bin/linker64 root/system/bin/bootstrap/linker64
chmod -R u+w,go-w root

while read -r link; do
  to=$(readlink "$link"); case $to in /*) to=root$to ;; *) to=$(dirname "$link")/$to ;; esac
  [ -e "$to" ] || [ -L "$to" ] || die "${link#root/} points nowhere"
done < <(find root -type l)
head -c 64 root/vendor/firmware/g7.app | grep -aq TrustyApp || die "g7.app is not an application of Trusty"

grep ^ro.vendor.build.fingerprint= v/build.prop | cut -d= -f2 > root/SOURCE
tar --sort=name --owner=0 --group=0 --numeric-owner --mtime=@1 -C root -cf "$out" .
echo "$(find root -type f | wc -l) files, $(du -sh --apparent-size root | cut -f1), from $(cat root/SOURCE)"
echo "nix-store --add-fixed sha256 $out"
