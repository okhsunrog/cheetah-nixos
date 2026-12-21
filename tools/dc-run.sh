#!/usr/bin/env bash
# One charger/cable combination: KM003C recording + the phone's kernel log, until stopped.
# Usage: tools/dc-run.sh start LABEL | tools/dc-run.sh stop
# Files: captures/matrix/LABEL.km003c (+ .log), logs/matrix/LABEL-dmesg.log
set -euo pipefail
D=$(cd "$(dirname "$0")/.." && pwd)
RUN=/tmp/dc-run; mkdir -p "$RUN" "$D/captures/matrix" "$D/logs/matrix"
case "$1" in
start)
  L=${2:?label}
  [ ! -e "$D/captures/matrix/$L.km003c" ] || { echo "exists: $L" >&2; exit 1; }
  # Fresh charger drivers (the temperature guard's tier only rises until reloaded), unplugged only
  ssh cheetah-wifi 'set -e; [ "$(cat /sys/class/power_supply/tcpm-source-psy-1-0025/online)" = 0 ]
    rmmod pca9468_charger max77759_charger
    if [ -f /root/chg-dev/max77759_charger.ko ]; then insmod /root/chg-dev/max77759_charger.ko default_ilim_ua=500000 temp_guard=1; else modprobe max77759_charger; fi; sleep 1
    if [ -f /root/chg-dev/pca9468_charger.ko ]; then insmod /root/chg-dev/pca9468_charger.ko; else modprobe pca9468_charger; fi
    echo Y > /sys/module/pca9468_charger/parameters/trace; dmesg | grep "max77759-charger.*band" | tail -1'
  nohup ~/code/rust/km003c-rs/target/release/km003c record --time local --good-crc -d 1800 \
    "$D/captures/matrix/$L.km003c" > "$D/captures/matrix/$L.log" 2>&1 &
  echo $! > "$RUN/km"
  nohup ssh cheetah-wifi 'dmesg -W' \
    > "$D/logs/matrix/$L-dmesg.log" 2>&1 &
  echo $! > "$RUN/dm"
  echo "$L" > "$RUN/label"
  sleep 3; tail -2 "$D/captures/matrix/$L.log" ;;
stop)
  for p in km dm; do [ -f "$RUN/$p" ] && kill -TERM "$(cat "$RUN/$p")" 2>/dev/null || true; rm -f "$RUN/$p"; done
  echo "stopped $(cat "$RUN/label" 2>/dev/null)" ;;
esac
