#!/usr/bin/env bash
# Every N seconds: stock's charging state while plugged (power supplies, CPM, PCA9468 regs).
DEV=${ADB_DEV:-10.77.77.213:5555}; N=${1:-5}
LOG=$(cd "$(dirname "$0")/.." && pwd)/logs/android-charge-watch.log
while :; do
  { echo "=== $(date +%T.%3N)"
    adb -s "$DEV" shell 'su -c "for p in battery usb main-charger dc pca94xx-mains tcpm-source-psy-i2c-max77759tcpc gcpm_pps; do printf \"%s: \" \$p; grep -E \"ONLINE|STATUS|VOLTAGE_NOW|CURRENT_NOW|CURRENT_MAX|VOLTAGE_MAX|CAPACITY=\" /sys/class/power_supply/\$p/uevent | sed s/POWER_SUPPLY_// | tr \"\n\" \" \"; echo; done; cd /sys/kernel/debug/google_cpm; echo cpm: dc_state=\$(cat dc_state) pps_stage=\$(cat pps_stage) pps_out_uv=\$(cat pps_out_uv) pps_out_ua=\$(cat pps_out_ua) active=\$(cat active); echo pca9468_regs: \$(cat /sys/kernel/debug/regmap/13-0057-pca94xx-mains/registers | tr \"\n\" \" \")"' 2>/dev/null
  } >> "$LOG"
  sleep "$N"
done
