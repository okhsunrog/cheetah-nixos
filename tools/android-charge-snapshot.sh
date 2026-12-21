#!/usr/bin/env bash
# Snapshot of what stock Android sees while charging, read-only, over adb (root via KernelSU).
# Usage: tools/android-charge-snapshot.sh LABEL   -> reference/android-charging/<time>-LABEL/
# Reads only named files (never walks debugfs: register-backed files there can crash gs201).
set -euo pipefail
LABEL=${1:?usage: $0 LABEL}
D=$(cd "$(dirname "$0")/.." && pwd)
DEV=${ADB_DEV:-10.77.77.213:5555}
OUT="$D/reference/android-charging/$(date +%H%M%S)-$LABEL"
mkdir -p "$OUT"
A() { adb -s "$DEV" shell "su -c '$1'"; }

A 'mount | grep -q " /sys/kernel/debug " || mount -t debugfs debugfs /sys/kernel/debug' || true
A 'for p in /sys/class/power_supply/*; do echo "== $p"; cat $p/uevent; done' > "$OUT/power_supply.txt" 2>&1
A 'dumpsys battery' > "$OUT/dumpsys-battery.txt" 2>&1
A 'for p in /sys/class/typec/*; do echo "== $p"; for f in $p/*; do [ -f $f ] && [ -r $f ] && echo "$(basename $f): $(cat $f 2>/dev/null)"; done; done' > "$OUT/typec.txt" 2>&1
A 'cd /sys/kernel/debug/gvotables; for v in *; do [ -d $v ] || continue; for f in $v/*; do [ -f $f ] && echo "$v/$(basename $f): $(cat $f 2>/dev/null | tr "\n" " ")"; done; done' > "$OUT/gvotables.txt" 2>&1
A 'cd /sys/kernel/debug/google_cpm; for f in *; do [ -f $f ] && echo "$f: $(cat $f 2>/dev/null | tr "\n" " ")"; done' > "$OUT/google_cpm.txt" 2>&1
A 'cd /sys/kernel/debug/google_charger; for f in *; do [ -f $f ] && echo "$f: $(cat $f 2>/dev/null | tr "\n" " ")"; done' > "$OUT/google_charger.txt" 2>&1
A 'cd /sys/kernel/debug/charger-pca9468; for f in adc_chan debug_level ftm_mode iin_cc_comp_offset iin_max_offset pps_index ta_vol_max; do echo "$f: $(cat $f 2>/dev/null | tr "\n" " ")"; done' > "$OUT/pca9468-debugfs.txt" 2>&1
# Register dumps through the drivers' regmap debugfs (address/data pairs the driver exposes).
A 'for r in $(ls /sys/kernel/debug/regmap/ | grep -E "^(13-0057-pca94xx-mains|13-0069-max77759_charger|i2c-max77759tcpc|i2c-max77759_fg)$"); do echo "== $r"; cat /sys/kernel/debug/regmap/$r/registers 2>/dev/null; done' > "$OUT/regmaps.txt" 2>&1
for lb in tcpm usbpd pca9468 cpm ttf maxfg bd ssoc wireless; do
  A "cat /dev/logbuffer_$lb" > "$OUT/logbuffer_$lb.txt" 2>&1 || true
done
A 'dmesg' > "$OUT/dmesg.txt" 2>&1 || true
echo "$OUT"; ls "$OUT" | tr '\n' ' '; echo
