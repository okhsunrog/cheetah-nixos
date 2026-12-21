#!/usr/bin/env bash
# USB host on demand with a dead-man timer (docs/usb-host-implementation.md). Runs on the
# phone, over Wi-Fi ssh only: the host role takes the USB gadget (and USB networking) away.
#   ssh cheetah-wifi bash -s -- source 300 < tools/usb-host-session.sh   host for at most 300 s
#   ssh cheetah-wifi bash -s -- dual 600 < tools/usb-host-session.sh     DRP (try-sink) for 600 s
#   ssh cheetah-wifi bash -s -- sink < tools/usb-host-session.sh         back to sink now, disarm
#   ssh cheetah-wifi bash -s -- status < tools/usb-host-session.sh
# The dead-man is a transient systemd timer: it writes port_type sink after SECONDS whatever
# happens to the ssh session or the Wi-Fi. Arming again restarts it.
set -eu
P=/sys/class/typec/port0/port_type
U=usb-host-deadman
disarm() {
  systemctl stop "$U.timer" "$U.service" 2>/dev/null || true
  systemctl reset-failed "$U.timer" "$U.service" 2>/dev/null || true
}
[ -w "$P" ] || { echo "$P not writable: the port is not dual role (overlay missing?)" >&2; exit 1; }
case "${1:-status}" in
source|dual)
  t=${2:-300}
  disarm
  systemd-run --quiet --unit="$U" --on-active="${t}s" --timer-property=AccuracySec=1s \
    /bin/sh -c "echo sink > $P; echo '$U: port_type back to sink' > /dev/kmsg"
  systemctl is-active --quiet "$U.timer" || { echo "dead-man timer did not start: not switching" >&2; exit 1; }
  echo "$U: port_type $1 for ${t}s" > /dev/kmsg
  echo "$1" > "$P"
  echo "port_type: $(cat "$P"); dead-man: sink in ${t}s" ;;
sink)
  echo sink > "$P"
  disarm
  echo "$U: port_type sink by hand" > /dev/kmsg
  echo "port_type: $(cat "$P"); dead-man off" ;;
status)
  echo "port_type: $(cat "$P")"
  systemctl list-timers "$U.timer" --all --no-pager 2>/dev/null | head -n 3 ;;
*)
  echo "usage: $0 source|dual [SECONDS] | sink | status" >&2; exit 1 ;;
esac
