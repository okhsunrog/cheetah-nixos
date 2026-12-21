#!/usr/bin/env bash
# Build the flake's boot images and write them to slot B on the running phone (no reboot).
# Usage: [BOOT_ATTR=bootImages-7.3.8 KERNEL_ATTR=kernel-7.3.8] tools/push-boot.sh [image ...]
# Also copies the kernel into the phone's store, so tools/deploy.sh finds it there
# (NO_KERNEL_COPY=1 skips that; NIX_FLAGS adds flags to the image build, see push-dev.sh).
# Writes only *_b partitions, found by PARTNAME in sysfs (no /dev/disk/by-partlabel for sda:
# the initramfs guard removes /dev/sda), each read back and compared by sha256.
set -euo pipefail
D=$(cd "$(dirname "$0")/.." && pwd)
PHONE=${PHONE:-root@172.16.42.1}   # PHONE=root@10.77.77.139 over Wi-Fi
SSH=(ssh -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o LogLevel=ERROR "$PHONE")
cd "$D/nix"
# shellcheck disable=SC2086
B=$(nix build ${NIX_FLAGS:-} ".#\"${BOOT_ATTR:-bootImages}\"" --no-link --print-out-paths)
echo "images: $B"; cat "$B/BUILDINFO"
if [ -z "${NO_KERNEL_COPY:-}" ]; then
  K="$(nix eval --raw ".#\"${KERNEL_ATTR:-kernel}\".drvPath")^*"   # every output: out, modules, dev
  NIX_SSHOPTS="-o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null" nix copy --to "ssh://$PHONE" "$K"
fi

images=("$@")
[ ${#images[@]} -gt 0 ] || images=(boot init_boot vendor_boot vendor_kernel_boot dtbo)
for name in "${images[@]}"; do
  case "$name" in boot|init_boot|vendor_boot|vendor_kernel_boot|dtbo) ;; *) echo "not a boot image: $name" >&2; exit 1 ;; esac
  img="$B/$name.img"; size=$(stat -c%s "$img"); want=$(sha256sum < "$img" | cut -d' ' -f1)
  dev=$("${SSH[@]}" "for s in /sys/block/sda/sda*; do grep -qx PARTNAME=${name}_b \$s/uevent && echo /dev/\${s##*/}; done; true")
  [ -n "$dev" ] || { echo "no ${name}_b on the phone" >&2; exit 1; }
  have=$("${SSH[@]}" "[ -b $dev ] && head -c $size $dev | sha256sum | cut -d' ' -f1")
  if [ "$have" = "$want" ]; then echo "${name}_b ($dev): up to date"; continue; fi
  "${SSH[@]}" "cat > /tmp/$name.img" < "$img"
  got=$("${SSH[@]}" "set -e; [ -b $dev ]; [ \$(cat /sys/class/block/${dev#/dev/}/ro) = 0 ]
    [ \$(sha256sum < /tmp/$name.img | cut -d' ' -f1) = $want ]
    dd if=/tmp/$name.img of=$dev bs=4096 conv=fsync status=none; rm /tmp/$name.img; sync
    echo 3 > /proc/sys/vm/drop_caches; head -c $size $dev | sha256sum | cut -d' ' -f1")
  [ "$got" = "$want" ] || { echo "${name}_b: read back $got, want $want" >&2; exit 1; }
  echo "${name}_b ($dev): written, verified $want"
done
