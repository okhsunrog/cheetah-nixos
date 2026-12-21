#!/usr/bin/env bash
# Export the directories of the modules in nix/kmods/list.nix from a kernel branch commit into
# kernel/kmods-src, and lock the flake's linux-cheetah-mods input to it (a path: input of a few
# MB instead of the whole kernel tree, which takes minutes to copy into the store).
# Usage: tools/kmods-pack.sh [REV]   (default: the cheetah-7.3.8 branch head; must be committed)
# Then: PHONE=root@10.77.77.139 tools/deploy.sh switch
set -euo pipefail
D=$(cd "$(dirname "$0")/.." && pwd)
REPO=$D/upstream/linux-omamobile
REV=$(git -C "$REPO" rev-parse "${1:-cheetah-7.3.8}")
OUT=$D/kernel/kmods-src
mapfile -t dirs < <(nix eval --json --file "$D/nix/kmods/list.nix" | jq -r '.[].dir' | sort -u)
rm -rf "$OUT"; mkdir -p "$OUT"
[ ${#dirs[@]} -eq 0 ] || git -C "$REPO" archive "$REV" -- "${dirs[@]}" | tar -x -C "$OUT"
git -C "$REPO" log -1 --format='%H %s' "$REV" > "$OUT/REV"
echo "kmods-src at $(cut -c1-12 "$OUT/REV"): ${dirs[*]}"
cd "$D/nix" && nix flake update linux-cheetah-mods 2>&1 | grep -v "Git tree .* is dirty" || true
