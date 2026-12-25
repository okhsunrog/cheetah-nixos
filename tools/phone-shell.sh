#!/usr/bin/env bash
# Work on cheetah-shell with the phone as the build machine and the screen. An incremental release build takes 2-5 minutes there,
# the cross build of tools/deploy.sh starts from nothing each time.
#   tools/phone-shell.sh build            build the working tree of cheetah-shell/ (or $TREE) on the phone
#   tools/phone-shell.sh run              run that build instead of the installed shell until the phone restarts
#   tools/phone-shell.sh test [FILTER]    cargo test, and `clippy` for cargo clippy
#   tools/phone-shell.sh look OUT.png [ACTION[, ACTION]...]
#                                         act with tools/phone-touch.py, then fetch the picture on the screen (after `run`)
#   tools/phone-shell.sh clean            delete the build directory, which grows to 25 GB
# Sources go one way, uncommitted changes too. The phone throttles at 45 C of its skin: one build at a time.
set -euo pipefail
D=$(cd "$(dirname "$0")/.." && pwd); TREE=${TREE:-$D/cheetah-shell}; PHONE=${PHONE:-root@172.16.42.1}
SSH=(ssh -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o LogLevel=ERROR -o ConnectTimeout=5)
on() { "${SSH[@]}" "$PHONE" "$@"; }
cargo_there() {
  cd "$TREE"
  on 'mkdir -p /root/build/shell'
  # --checksum: with the times of git worktrees cargo would miss changes
  git ls-files -z --cached --others --exclude-standard | rsync -rlp --checksum --files-from=- --from0 \
    --ignore-missing-args -e "${SSH[*]}" ./ "$PHONE:/root/build/shell/"
  git ls-files --deleted | while read -r f; do on "rm -f '/root/build/shell/$f'" </dev/null; done
  # A unit of its own survives a lost connection and leaves the memory and the processors to the session.
  on 'cat > /root/build/run.sh; systemd-run --quiet --collect --pipe --wait --unit=shell-build \
    -p CPUWeight=20 -p Nice=10 -p MemoryHigh=7G /run/current-system/sw/bin/bash /root/build/run.sh' <<RUN
export PATH=/run/current-system/sw/bin HOME=/root CARGO_TARGET_DIR=/root/build/target
export CARGO_PROFILE_RELEASE_INCREMENTAL=true CARGO_PROFILE_RELEASE_LTO=off CARGO_PROFILE_RELEASE_CODEGEN_UNITS=64
cd /root/build/shell; [ -d .git ] || git init -q .; git add -A
nix develop -c cargo $*
RUN
}
command=${1:-help}; shift || true
case $command in
  build) cargo_there build --locked --release --features phone --bin cheetah-shell ;;
  test) cargo_there test --locked --features phone --bin cheetah-shell -- "$@" ;;
  clippy) cargo_there clippy --locked --all-targets --features phone ;;
  run)
    on 'bash -se' <<'RUN'
drop=/run/systemd/system/cheetah-shell.service.d; mkdir -p $drop /run/dev
install -m755 /root/build/target/release/cheetah-shell /run/dev/new
start=$(grep ^ExecStart= /etc/systemd/system/cheetah-shell.service)
wrapper=$(grep -oE '/nix/store/[^ ]*/bin/cheetah-shell' <<<"$start" | tail -1)
sed 's|"\?/nix/store/[^ "]*/\.cheetah-shell-wrapped"\?|/run/dev/cheetah-shell|' "$wrapper" > /run/dev/wrap
grep -q /run/dev/cheetah-shell /run/dev/wrap; chmod 755 /run/dev/wrap
printf '[Service]\nEnvironment=CHEETAH_SHOT=/run/user/1000/shot.png CHEETAH_SHOT_EVERY=1\nExecStart=\n%s\n' \
  "${start/"$wrapper"//run/dev/wrap}" > $drop/dev.conf
systemctl daemon-reload; systemctl stop cheetah-shell; mv /run/dev/new /run/dev/cheetah-shell
systemctl start cheetah-shell; sleep 5; systemctl is-active cheetah-shell
RUN
    ;;
  look)
    out=${1:?a file for the picture}; shift
    on 'cat > /run/phone-touch.py' < "$D/tools/phone-touch.py"
    on "python3 /run/phone-touch.py wait 0.1${*:+, $*}; sleep 1.2; cat /run/user/1000/shot.png" > "$out"
    ;;
  clean) on 'rm -rf /root/build' ;;
  *) sed -n '2,/^set/{/^set/!s/^# \{0,1\}//p}' "$0" ;;
esac
