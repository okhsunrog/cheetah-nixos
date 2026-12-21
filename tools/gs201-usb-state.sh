#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-2.0-only
# Read-only Cheetah USB status. Example from a host with Wi-Fi SSH:
# ssh cheetah-wifi bash -s -- detached < tools/gs201-usb-state.sh
# Avoid clock summaries here. CCF can wake an idle clock provider to inspect it.
set -euo pipefail
shopt -s nullglob
sys=${SYSROOT:-/sys}
expect=${1:-report}
case "$expect" in
    report|detached|configured|high-speed|super-speed-plus) ;;
    *) echo "usage: $0 [report|detached|configured|high-speed|super-speed-plus]" >&2; exit 2 ;;
esac
usb=$sys/bus/platform/devices/11210000.usb
cmu=$sys/bus/platform/devices/11000000.clock-controller
udc=$sys/class/udc/11210000.usb
tc=$sys/class/typec/port0
test -r "$usb/power/runtime_status" && test -r "$cmu/power/runtime_status" || {
    echo "Missing GS201 USB or HSI0 platform device" >&2
    exit 2
}
bad=0
want() {
    if [[ $2 != "$3" ]]; then
        printf 'FAIL %s expected %s, got %s\n' "$1" "$3" "$2" >&2
        bad=1
    fi
}
read -r state <"$udc/state"
read -r speed <"$udc/current_speed"
read -r role <"$sys/class/usb_role/11210000.usb-role-switch/role"
read -r plugged <"$sys/class/power_supply/max77759-charger/online"
read -r panel <"$sys/bus/platform/devices/1c240000.display-controller/panel_asleep"
partner=no
if [[ -d $tc-partner ]]; then partner=yes; fi
printf 'partner=%s charger=%s panel_asleep=%s role=%s state=%s speed=%s\n' \
    "$partner" "$plugged" "$panel" "$role" "$state" "$speed"
if [[ $partner == yes ]]; then
    printf 'orientation=%s power=%s data=%s\n' \
        "$(cat "$tc/orientation")" "$(cat "$tc/power_role")" "$(cat "$tc/data_role")"
fi
if [[ $expect == detached ]]; then
    want partner "$partner" no
    want charger "$plugged" 0
    want role "$role" none
    want udc "$state" 'not attached'
elif [[ $expect != report ]]; then
    want partner "$partner" yes
    want role "$role" device
    want udc "$state" configured
    if [[ $expect != configured ]]; then want speed "$speed" "$expect"; fi
fi
managed=no
if [[ -e $cmu/of_node/vdd-supply && -e $cmu/of_node/pll-supply ]]; then managed=yes; fi
for node in "$usb" "$cmu"; do
    name=${node##*/}
    read -r status <"$node/power/runtime_status"
    read -r control <"$node/power/control"
    printf '%s policy=%s state=%s' "$name" "$control" "$status"
    if [[ -r $node/power/runtime_usage ]]; then
        read -r users <"$node/power/runtime_usage"
        printf ' refs=%s' "$users"
    fi
    printf '\n'
    if [[ $node == "$cmu" && $managed == no ]]; then continue; fi
    if [[ $expect == detached ]]; then
        want "$name" "$status" suspended
        want "$name/control" "$control" auto
    elif [[ $expect != report ]]; then
        want "$name" "$status" active
    fi
done
declare -A rail
for f in "$sys"/class/regulator/regulator.*/name; do
    read -r name <"$f"
    case "$name" in ldo[789]m|ldo10m) rail[$name]=${f%/name} ;; esac
done
for name in ldo{7,8,9,10}m; do
    path=${rail[$name]:-}
    if [[ -z $path ]]; then echo "Missing regulator $name" >&2; exit 2; fi
    read -r status <"$path/state"
    read -r users <"$path/num_users"
    printf '%s state=%s users=%s selector_uV=%s\n' \
        "$name" "$status" "$users" "$(cat "$path/microvolts")"
    if [[ $name == ldo7m && $managed == no ]]; then continue; fi
    if [[ $expect == detached ]]; then
        want "$name" "$status" disabled
        want "$name/users" "$users" 0
    elif [[ $expect != report ]]; then
        want "$name" "$status" enabled
        if ((users < 1)); then echo "FAIL no consumer for $name" >&2; bad=1; fi
    fi
done
for f in "$sys"/class/hwmon/*/energy*_label; do
    read -r label <"$f"
    case "$label" in
        L7M_VDD_HSI|L[89]M_USB|L10M_USB)
            printf 'energy %s %s uJ\n' "$label" "$(cat "${f%label}input")" ;;
    esac
done
if [[ $expect != report ]]; then
    want "UDC at end" "$(cat "$udc/state")" "$state"
fi
exit "$bad"
