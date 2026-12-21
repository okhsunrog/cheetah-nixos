#!/usr/bin/env bash
# USB host bring-up: one read-only snapshot of the Type-C port, the VBUS regulator, the USB
# roles and the MAX77759 charger/TCPC registers (docs/usb-host-implementation.md).
# Runs on the phone, from the laptop over Wi-Fi:
#   mkdir -p logs/usb-host
#   ssh cheetah-wifi bash -s -- LABEL < tools/usb-host-state.sh | tee logs/usb-host/LABEL.txt
# Only reads. Never the charger's CHG_INT/CHG_INT2 (0xB0/0xB1: clear on read). The TCPM log in
# debugfs is drained by reading it: each snapshot shows what happened since the previous one.
set -u
label=${1:-state}
echo "=== $label $(date -Is) uptime $(cut -d' ' -f1 /proc/uptime) $(uname -r)"

p=/sys/class/typec/port0
echo "--- typec"
for f in port_type power_role data_role power_operation_mode orientation vconn_source preferred_role; do
  printf '%-22s %s\n' "$f" "$(cat "$p/$f" 2>&1)"
done
if [ -d /sys/class/typec/port0-partner ]; then
  q=/sys/class/typec/port0-partner
  echo "partner: pd $(cat $q/supports_usb_power_delivery 2>/dev/null) rev $(cat $q/usb_power_delivery_revision 2>/dev/null) accessory $(cat $q/accessory_mode 2>/dev/null)"
else
  echo "partner: none"
fi
for r in /sys/class/usb_role/*; do [ -e "$r" ] && echo "usb_role $(basename "$r"): $(cat "$r/role")"; done

echo "--- regulator"
found=""
for r in /sys/class/regulator/regulator.*; do
  n=$(cat "$r/name" 2>/dev/null)
  case $n in chgin-otg*) ;; *) continue ;; esac
  found=1
  echo "$n: state $(cat "$r/state" 2>&1), num_users $(cat "$r/num_users" 2>&1), consumers: $(ls "$r" | grep -- '-vbus' | tr '\n' ' ')"
done
[ -n "$found" ] || echo "no chgin-otg regulator (overlay not applied, or max77759_charger not bound)"

echo "--- power supplies"
for s in /sys/class/power_supply/tcpm-source-psy-* /sys/class/power_supply/max77759-charger; do
  [ -d "$s" ] || continue
  echo "$(basename "$s"): online $(cat "$s/online" 2>&1) present $(cat "$s/present" 2>/dev/null) status $(cat "$s/status" 2>/dev/null) current_max $(cat "$s/current_max" 2>/dev/null) voltage_now $(cat "$s/voltage_now" 2>/dev/null)"
done
for s in /sys/class/power_supply/max170xx_battery /sys/class/power_supply/*battery*; do
  [ -d "$s" ] || continue
  echo "$(basename "$s"): capacity $(cat "$s/capacity" 2>/dev/null) % voltage_now $(cat "$s/voltage_now" 2>/dev/null) current_now $(cat "$s/current_now" 2>/dev/null)"
  break
done
echo "otg_ilim_ua $(cat /sys/module/max77759_charger/parameters/otg_ilim_ua 2>&1)  default_ilim_ua $(cat /sys/module/max77759_charger/parameters/default_ilim_ua 2>&1)"

echo "--- usb device side"
for u in /sys/class/udc/*; do [ -e "$u" ] && echo "udc $(basename "$u"): $(cat "$u/state")"; done
ls /sys/class/udc 2>/dev/null | grep -q . || echo "udc: none (host role, or dwc3 down)"
echo "gadget g1 UDC: '$(cat /sys/kernel/config/usb_gadget/g1/UDC 2>&1)'"
echo "usb0 carrier: $(cat /sys/class/net/usb0/carrier 2>&1)"

echo "--- usb host side"
if command -v lsusb >/dev/null; then lsusb; lsusb -t 2>&1; else ls /sys/bus/usb/devices; fi

echo "--- registers"
bus=""
for d in /sys/bus/i2c/devices/*-0025; do [ -e "$d" ] && { b=$(basename "$d"); bus=${b%-0025}; }; done
if [ -z "$bus" ] || ! command -v i2cget >/dev/null; then
  echo "no TCPC i2c device or no i2cget"
else
  rd() { i2cget -f -y "$bus" "$1" "$2" ${3:-} 2>&1; }
  m=$(rd 0x69 0xb9)
  echo "charger CHG_CNFG_00 0xB9 $m  mode $(printf '%#x' $((m & 0xf))) (0 off, 4 buck, 5 charge, 0xa OTG boost)"
  v=$(rd 0x69 0xb4); echo "charger CHG_INT_OK  0xB4 $v  CHGIN ok $(( (v >> 6) & 1 ))"
  v=$(rd 0x69 0xb5); echo "charger DETAILS_00  0xB5 $v  CHGIN_DTLS $(( (v >> 5) & 3 )) (3 valid)"
  echo "charger DETAILS_01  0xB6 $(rd 0x69 0xb6)   DETAILS_02 0xB7 $(rd 0x69 0xb7)"
  v=$(rd 0x69 0xbe); c=$((v & 0xf))
  echo "charger CHG_CNFG_05 0xBE $v  OTG_ILIM $c = $([ $c = 0 ] && echo 'no limit' || echo "$((500 + (c - 1) * 100)) mA")"
  echo "charger CHG_CNFG_09 0xC2 $(rd 0x69 0xc2)  CHG_CNFG_11 0xC4 (VBYPSET) $(rd 0x69 0xc4)"
  v=$(rd 0x69 0xcb); echo "charger CHG_CNFG_18 0xCB $v  OTG_V_PGM $(( (v >> 3) & 1 ))"
  echo "tcpc ROLE_CTRL 0x1A $(rd 0x25 0x1a)  POWER_CTRL 0x1C $(rd 0x25 0x1c)  CC_STATUS 0x1D $(rd 0x25 0x1d)"
  v=$(rd 0x25 0x1e); echo "tcpc POWER_STATUS 0x1E $v  vbus_present $(( (v >> 2) & 1 )) sourcing_vbus $(( (v >> 4) & 1 ))"
  v=$(rd 0x25 0x20); echo "tcpc EXTENDED_STATUS 0x20 $v  vSafe0V $((v & 1))   FAULT_STATUS 0x1F $(rd 0x25 0x1f)"
  echo "tcpc EXTBST_CTRL 0x92 $(rd 0x25 0x92) (stage 2: 0x00)  USBSW_CTRL 0x93 $(rd 0x25 0x93) (0x09 connected)"
  w=$(rd 0x25 0x70 w)
  case $w in 0x*) echo "tcpc VBUS_VOLTAGE 0x70 $w = $(( (w & 0x3ff) * 25 << ((w >> 10) & 3) )) mV" ;; *) echo "tcpc VBUS_VOLTAGE: $w" ;; esac
fi

echo "--- tcpm log (drained)"
for t in /sys/kernel/debug/usb/tcpm-*; do [ -f "$t" ] && tail -n 80 "$t"; done
echo "--- dmesg"
dmesg | grep -E 'tcpm|tcpci|maxtcpc|max77759-charger|chgin|xhci|dwc3|usb [0-9]|usb-host-deadman|regulator' | tail -n 50
