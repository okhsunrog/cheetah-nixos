#!/usr/bin/env bash
# Grow the flake's ext4 root image to the whole `linux` partition and make a sparse image of it
# (ext2simg: allocated blocks only) for `fastboot flash linux`.
# Usage: tools/prep-rootfs.sh ROOTFS_IMG OUT_SPARSE_IMG
set -euo pipefail
SRC=${1:?usage: $0 ROOTFS_IMG OUT_SPARSE_IMG}
OUT=${2:?usage: $0 ROOTFS_IMG OUT_SPARSE_IMG}
PART_BYTES=177257558016          # fastboot partition-size:linux 0x29455fb000
tmp="$OUT.raw"
cp --reflink=auto "$SRC" "$tmp"; chmod u+w "$tmp"
[ "$(dumpe2fs -h "$tmp" 2>/dev/null | sed -n 's/^Filesystem volume name: *//p')" = omamobile-root ]
[ "$(dumpe2fs -h "$tmp" 2>/dev/null | sed -n 's/^Block size: *//p')" = 4096 ] || echo "note: block size is not 4096"
e2fsck -fy "$tmp" >/dev/null || [ $? -le 1 ]
truncate -s $PART_BYTES "$tmp"
resize2fs "$tmp" >/dev/null
e2fsck -fn "$tmp" >/dev/null
ext2simg "$tmp" "$OUT"
rm -f "$tmp"
ls -la "$OUT"
