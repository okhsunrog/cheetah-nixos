#!/usr/bin/env bash
# Incremental kernel build in kernel/out with the flake's cross toolchain and .config.
# Usage: tools/kbuild.sh [make targets...]   (default: Image dtbs modules)
set -euo pipefail
D=$(cd "$(dirname "$0")/.." && pwd)
SRC=${SRC:-$D/kernel/src-7.3.8} OUT=${OUT:-$D/kernel/out-7.3.8}
mkdir -p "$OUT" "$D/logs"
targets=${*:-Image dtbs modules}
nix develop "$D/nix#kernel" -c bash -euo pipefail -c '
  cd "'"$SRC"'"
  if ! cmp -s "$KCONFIG_NIX" "'"$OUT"'/.config.nix"; then
    install -m644 "$KCONFIG_NIX" "'"$OUT"'/.config"; install -m644 "$KCONFIG_NIX" "'"$OUT"'/.config.nix"
    chmod u+w "'"$OUT"'/.config"
    make O="'"$OUT"'" olddefconfig
  fi
  make O="'"$OUT"'" -j${KBUILD_JOBS:-12} LOCALVERSION= KBUILD_BUILD_VERSION=1-NixOS '"$targets"'
' > "$D/logs/kbuild-last.log" 2>&1 && rc=0 || rc=$?
grep -nE "error:|Error [0-9]|\*\*\*" "$D/logs/kbuild-last.log" | head -40 || true
echo "kbuild: exit $rc, log $D/logs/kbuild-last.log"
exit $rc
