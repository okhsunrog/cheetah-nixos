#!/usr/bin/env bash
# Deploy the NixOS configuration to the phone over USB, building on the phone itself.
# Usage: [FLAKE_ATTR=cheetah] [PHONE=root@10.77.77.139] tools/deploy.sh [switch|boot|test|build] [extra nixos-rebuild args...]
#  - --build-host: aarch64 builds and cache downloads happen on the phone (the host user isn't
#    trusted, so outputs built there couldn't be imported here anyway)
#  - --no-reexec: otherwise nixos-rebuild re-executes the target's (aarch64) nixos-rebuild and
#    evaluates under qemu
# x86-cross outputs are built here and copied first (SKIP_CROSS=1 skips that).
set -euo pipefail
D=$(cd "$(dirname "$0")/.." && pwd)
action=${1:-switch}; shift || true
LOG="$D/logs/deploy-$(date +%Y%m%d-%H%M%S).log"
cd "$D/nix"
# Everything the phone can't build itself (x86_64-built: the kernel, our modules, the phone
# shell, pocketboot): build it here and copy it over first (tools/cross-parts.py finds them).
if [ -z "${SKIP_CROSS:-}" ]; then
  T=$(nix eval --raw ".#nixosConfigurations.${FLAKE_ATTR:-cheetah}.config.system.build.toplevel.drvPath")
  mapfile -t parts < <(uv run "$D/tools/cross-parts.py" "$T")
  if [ ${#parts[@]} -gt 0 ]; then
    echo "cross-built here: ${#parts[@]} derivations"
    out=$(nix build --no-link --print-out-paths "${parts[@]}")
    # shellcheck disable=SC2086
    NIX_SSHOPTS="-o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null" \
      nix copy --to "ssh://${PHONE:-root@172.16.42.1}" $out
  fi
fi
NIX_SSHOPTS="-o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null" \
  nixos-rebuild "$action" --flake ".#${FLAKE_ATTR:-cheetah}" --no-reexec \
  --build-host "${PHONE:-root@172.16.42.1}" --target-host "${PHONE:-root@172.16.42.1}" "$@" 2>&1 | tee "$LOG" \
  | grep --line-buffered -vE "Permanently added|^copying path"
exit "${PIPESTATUS[0]}"
