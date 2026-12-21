#!/bin/sh
# Compare the register builder with every captured frame.
cd "$(dirname "$0")" && D=../reference/bigocean-av1 && cargo build --release --bin regcheck -q || exit 1
for r in "runs vectors" "runs3 vectors/v3" "runs5 vectors/v5" "runs_afbc vectors/v3"; do set -- $r; echo "== $1"; ./target/release/regcheck $D/$1 $D/$2; done
