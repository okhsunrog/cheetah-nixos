#!/usr/bin/env bash
# Development loop for the kernel: incremental build of kernel/src-7.3.8 (tools/kbuild.sh), then
# boot images around its Image and DTB written to slot B (tools/push-boot.sh). No reboot.
# Usage: [PHONE=root@10.77.77.139] [NO_BUILD=1] tools/push-dev.sh [image ...]
# The root keeps the modules of the Nix-built kernel (same release string, 7.3.8-cheetah): fine
# for built-in code and DTB changes; a changed module is copied and loaded by hand.
set -euo pipefail
D=$(cd "$(dirname "$0")/.." && pwd)
OUT=${OUT:-$D/kernel/out-7.3.8}
[ -n "${NO_BUILD:-}" ] || "$D/tools/kbuild.sh"
[ "$(cat "$OUT/include/config/kernel.release")" = 7.3.8-cheetah ] || { echo "kernel.release differs from the root's modules" >&2; exit 1; }
STAGE=$D/kernel/dev-stage; mkdir -p "$STAGE"
cp "$OUT/arch/arm64/boot/Image" "$OUT/arch/arm64/boot/dts/exynos/google/gs201-cheetah.dtb" "$STAGE/"
CHEETAH_KDEV=$STAGE NIX_FLAGS=--impure BOOT_ATTR=bootImages-dev NO_KERNEL_COPY=1 "$D/tools/push-boot.sh" "$@"
