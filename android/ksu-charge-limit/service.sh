#!/system/bin/sh
# Charge limit for Pixel phones (google_charger): stop charging at STOP %, resume at START %.
# The system runs from the charger meanwhile. Settings in /data/adb/charge-limit.conf:
#   STOP=80
#   START=75
# Re-applied every minute in case something (Settings, a vendor service) resets the levels.
D=/sys/devices/platform/google,charger
CONF=/data/adb/charge-limit.conf
[ -f "$CONF" ] || printf 'STOP=80\nSTART=75\n' > "$CONF"

apply() {
    . "$CONF"
    cur_stop=$(cat $D/charge_stop_level 2>/dev/null) || return 1
    cur_start=$(cat $D/charge_start_level 2>/dev/null) || return 1
    [ "$cur_stop" = "$STOP" ] && [ "$cur_start" = "$START" ] && return 0
    # The driver wants stop > start at every step: widen first, then narrow
    echo 0 > $D/charge_start_level 2>/dev/null
    echo "$STOP" > $D/charge_stop_level || return 1
    echo "$START" > $D/charge_start_level || return 1
    log -t charge-limit "levels $START..$STOP %"
}

# The battery supply comes up some time after boot (ENODATA until then)
until apply; do sleep 5; done
while true; do sleep 60; apply; done
