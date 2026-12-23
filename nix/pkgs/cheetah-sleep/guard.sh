# Sourced by the Nix wrapper. Only an explicit "request" can suspend.
set -euo pipefail
shopt -s nullglob
sleep_mode=${sleep_mode:-s2idle}
deny() {
    echo "Keeping awake: $*"
    exit 1
}
require_value() {
    local value
    read -r value <"$1" || deny "cannot read $1"
    [[ "$value" == "$2" ]] || deny "$1 is $value"
}
hardware_ready() {
    require_value "$panel" 1
    require_value "$sys/class/power_supply/max77759-charger/online" 0
    require_value "$sys/class/power_supply/pca9468-charger/online" 0
    for port in "$sys"/class/typec/port*-partner; do
        deny "USB-C partner attached ($port)"
    done
    for port in "$sys"/class/udc/*/state; do
        require_value "$port" 'not attached'
    done
    for port in "$sys"/class/usb_role/*/role; do
        read -r role <"$port" || deny "cannot read USB role"
        [[ "$role" == none || "$role" == device ]] || deny "USB host"
    done
    case "$sleep_mode" in
        s2idle) grep -Fq '[s2idle]' "$sys/power/mem_sleep" || deny "s2idle unavailable" ;;
        deep)
            [[ -d "$sys/devices/gs201-sleep" ]] || deny "missing GS201 sleep driver"
            grep -Eq '(^|[[:space:]])(deep|\[deep\])($|[[:space:]])' "$sys/power/mem_sleep" ||
                deny "deep unavailable"
            local radio=$sys/bus/pci/devices/0000:01:00.0
            if [[ -d "$radio" ]]; then
                require_value "$radio/vendor" 0x14e4
                require_value "$radio/device" 0x4441
                require_value "$radio/power/wakeup" disabled
            fi ;;
        *) deny "unrecognized sleep mode" ;;
    esac
    grep -Fq '[none]' "$sys/power/pm_test" || deny "PM debug test active"
}

case "${1:-check}" in
    check|request) ;;
    *) echo "Usage: cheetah-sleep [check|request]" >&2; exit 2 ;;
esac
hardware_ready
systemctl is-active --quiet cheetah-shell.service || deny "no active Cheetah session"
peers=$(ss -Htn state established '( sport = :22 )') || deny "cannot check SSH"
[[ -z "$peers" ]] || deny "active SSH connection"
sessions=$(loginctl list-sessions --json=short) || deny "cannot check sessions"
jq -e --arg user "$seat_user" '
    type == "array" and
    any(.[]; .user == $user and .seat == "seat0" and .class == "user") and
    all(.[]; ((.class // "") | startswith("user") | not) or
        (.user == $user and .seat == "seat0"))' \
    <<<"$sessions" >/dev/null || deny "another login or missing local session"
inhibitors=$(systemd-inhibit --list --json=short) || deny "cannot read inhibitors"
jq -e 'type == "array" and all(.[];
    .mode == "delay" or ((.what | split(":") | index("sleep")) == null))' \
    <<<"$inhibitors" >/dev/null || deny "logind sleep inhibitor"

# A call can be ringing without a running audio stream. Fail closed if
# ModemManager is active but cannot report its managed objects.
if systemctl is-active --quiet ModemManager.service; then
    objects=$(busctl --timeout=3s --json=short call org.freedesktop.ModemManager1 \
        /org/freedesktop/ModemManager1 org.freedesktop.DBus.ObjectManager GetManagedObjects) \
        || deny "cannot check calls"
    jq -e '(.data[0] | type) == "object" and all(.data[0][]; has("org.freedesktop.ModemManager1.Call") | not)' \
        <<<"$objects" >/dev/null || deny "call present"
fi

uid=$(id -u "$seat_user") || deny "unknown session user"
audio=$(timeout 4s setpriv --reuid="$uid" --regid="$(id -g "$seat_user")" --init-groups \
    env XDG_RUNTIME_DIR="/run/user/$uid" pw-dump) || deny "cannot query PipeWire"
jq -e 'type == "array" and any(.[]; .type == "PipeWire:Interface:Node") and
    all(.[]; .type != "PipeWire:Interface:Node" or .info.state != "running" or
    ((.info.props["media.class"] // "") | test("Audio|Video") | not))' \
    <<<"$audio" >/dev/null || deny "media playing or recording"

for stream in "$proc"/asound/card*/pcm*/sub*/status; do
    if grep -Eq '^state: (RUNNING|DRAINING)' "$stream"; then deny "ALSA stream"; fi
done
# WirePlumber (libcamera) keeps the nodes of the camera receivers open all the time. The receivers
# have power only while a camera streams.
nodes=()
for node in "$devices"/video* "$devices"/media*; do
    name=${node##*/}
    case "$name" in
        video*) parent=$sys/class/video4linux/$name/device ;;
        *) parent=$(readlink -m "$sys/bus/media/devices/$name")/.. ;;
    esac
    driver=$(readlink -m "$parent/driver")
    if [[ "${driver##*/}" == gs201-csis ]]; then
        require_value "$parent/power/runtime_status" suspended
    else
        nodes+=("$node")
    fi
done
if (( ${#nodes[@]} )) && fuser -s "${nodes[@]}"; then deny "camera or codec in use"; fi
if pgrep -x 'nixos-rebuild|switch-to-syste|nix-collect-gar|fwupdtool|flashrom' >/dev/null; then
    deny "system maintenance"
fi
# Recheck the panel and power inputs after the potentially slow IPC.
hardware_ready
if [[ "${1:-check}" == check ]]; then
    echo "Ready for $sleep_mode"
    exit 0
fi
# The watcher runs as root, outside the local session. systemctl's client
# check would reject the seat owner. Ask logind to honour both block and
# block-weak locks even for root (SD_LOGIND_ROOT_CHECK_INHIBITORS).
exec busctl --system call org.freedesktop.login1 /org/freedesktop/login1 \
    org.freedesktop.login1.Manager SuspendWithFlags t 1
