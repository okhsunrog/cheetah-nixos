#!/usr/bin/env bash
# Watch the drain started by hand (input_suspend=1 + busy loops); stop the load at TARGET % or
# when the battery passes MAXTEMP (tenths of a degree). Logs to logs/android-drain.log.
DEV=${ADB_DEV:-10.77.77.213:5555}; TARGET=${1:-85}; MAXTEMP=${2:-440}
LOG=$(cd "$(dirname "$0")/.." && pwd)/logs/android-drain.log
while :; do
  r=$(adb -s "$DEV" shell 'su -c "cat /sys/class/power_supply/battery/capacity /sys/class/power_supply/battery/voltage_now /sys/class/power_supply/battery/current_now /sys/class/power_supply/battery/temp"' 2>/dev/null | tr -d '\r' | tr '\n' ' ')
  set -- $r
  echo "$(date +%T) cap=$1 vbat=$2 ibat=$3 temp=$4" >> "$LOG"
  if [ -n "${1:-}" ] && { [ "$1" -le "$TARGET" ] || [ "$4" -ge "$MAXTEMP" ]; }; then
    adb -s "$DEV" shell 'su -c "pkill -f \"while :; do :; done\""' >/dev/null 2>&1
    echo "$(date +%T) load stopped (cap=$1 temp=$4)" >> "$LOG"; exit 0
  fi
  sleep 30
done
