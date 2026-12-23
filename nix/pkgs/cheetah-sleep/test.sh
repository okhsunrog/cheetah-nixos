#!/usr/bin/env bash
# The guard sees only fixtures and mock commands, including busctl and systemctl.
set -euo pipefail
cd "$(dirname "$0")"
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
export panel=$work/asleep sys=$work/sys proc=$work/proc devices=$work/dev seat_user=test
export sleep_mode=s2idle
bin=$work/bin
mkdir -p "$sys"/{power,class/power_supply/{max77759-charger,pca9468-charger},class/typec,class/udc/ctrl,class/usb_role/port} "$proc" "$devices" "$bin"
export PATH="$bin:$PATH" record=$work/requests
cat > "$bin/cmd" <<'STUB'
#!/usr/bin/env bash
case "${0##*/}" in
    systemctl)
        if [[ $1 == is-active ]]; then
            [[ $3 == cheetah-shell.service || ${reason:-} == call ]]
        else exit 2
        fi ;;
    loginctl)
        if [[ ${reason:-} == other ]]; then
            echo '[{"class":"user","user":"test","seat":"seat0"},{"class":"user","user":"guest"}]'
        else
            echo '[{"class":"user","user":"test","seat":"seat0"},{"class":"manager","user":"root"}]'
        fi ;;
    systemd-inhibit)
        if [[ ${reason:-} == block ]]; then
            echo '[{"mode":"block","what":"idle:sleep"}]'
        else
            echo '[{"mode":"delay","what":"sleep"},{"mode":"block","what":"idle"}]'
        fi ;;
    ss)
        [[ ${reason:-} != query ]] || exit 1
        if [[ ${reason:-} == ssh ]]; then echo active; fi ;;
    busctl)
        if [[ "$*" == "--system call org.freedesktop.login1 /org/freedesktop/login1 org.freedesktop.login1.Manager SuspendWithFlags t 1" ]]; then
            echo requested >>"$record"
        else
            echo '{"data":[{"/call":{"org.freedesktop.ModemManager1.Call":{}}}]}'
        fi ;;
    id) echo 1000 ;;
    setpriv)
        if [[ ${reason:-} == lit ]]; then echo 0 >"$panel"; fi
        if [[ ${reason:-} == pme ]]; then echo enabled >"$sys/bus/pci/devices/0000:01:00.0/power/wakeup"; fi
        if [[ ${reason:-} == plugged ]]; then echo 1 >"$sys/class/power_supply/max77759-charger/online"; fi
        if [[ ${reason:-} == audio ]]; then
            echo '[{"type":"PipeWire:Interface:Node","info":{"state":"running","props":{"media.class":"Stream/Output/Audio"}}}]'
        elif [[ ${reason:-} == unavailable ]]; then
            exit 1
        else
            echo '[{"type":"PipeWire:Interface:Node","info":{"state":"suspended"}}]'
        fi ;;
    # The camera receivers' nodes are always open: asking about them would keep the phone awake.
    fuser) [[ ${reason:-} == camera || " $* " == */video3\ * || " $* " == */media1\ * ]] ;;
    pgrep) [[ ${reason:-} == update ]] ;;
    *) exit 2 ;;
esac
STUB
chmod +x "$bin/cmd"
for name in systemctl loginctl systemd-inhibit ss id setpriv busctl fuser pgrep; do
    ln -s cmd "$bin/$name"
done
test "$(command -v systemctl)" = "$bin/systemctl"
test "$(command -v busctl)" = "$bin/busctl"
echo '[s2idle] deep' >"$sys/power/mem_sleep"
echo '[none] devices' >"$sys/power/pm_test"
echo 'not attached' >"$sys/class/udc/ctrl/state"
echo device >"$sys/class/usb_role/port/role"
echo 0 >"$sys/class/power_supply/max77759-charger/online"
echo 0 >"$sys/class/power_supply/pca9468-charger/online"
touch "$devices"/{video0,media0,video3,media1}
codec=$sys/devices/codec csis=$sys/devices/csis
mkdir -p "$sys"/{class/video4linux/video{0,3},bus/media/devices,drivers/{s5p-mfc,gs201-csis}} \
    "$codec"/{media0,power} "$csis"/{media1,power}
ln -s "$sys/drivers/s5p-mfc" "$codec/driver"
ln -s "$sys/drivers/gs201-csis" "$csis/driver"
ln -s "$codec" "$sys/class/video4linux/video0/device"
ln -s "$csis" "$sys/class/video4linux/video3/device"
ln -s "$codec/media0" "$sys/bus/media/devices/media0"
ln -s "$csis/media1" "$sys/bus/media/devices/media1"
echo suspended >"$csis/power/runtime_status"
refuse() {
    if bash guard.sh request >"$work/status" 2>&1 || [[ -e "$record" ]]; then
        echo "Unexpected suspend while testing $1" >&2
        exit 1
    fi
    grep -Fq "$2" "$work/status" || { cat "$work/status"; exit 1; }
}
echo 0 >"$panel"
refuse awake 'is 0'
echo 1 >"$panel"
echo 1 >"$sys/class/power_supply/max77759-charger/online"
refuse charger 'online is 1'
echo 0 >"$sys/class/power_supply/max77759-charger/online"
echo host >"$sys/class/usb_role/port/role"
refuse otg 'USB host'
echo device >"$sys/class/usb_role/port/role"
mkdir "$sys/class/typec/port0-partner"
refuse cable 'USB-C partner'
rmdir "$sys/class/typec/port0-partner"
echo configured >"$sys/class/udc/ctrl/state"
refuse gadget 'is configured'
echo 'not attached' >"$sys/class/udc/ctrl/state"
echo 's2idle [deep]' >"$sys/power/mem_sleep"
refuse deep 's2idle unavailable'
sleep_mode=unknown refuse badmode 'unrecognized sleep mode'
sleep_mode=deep refuse old-kernel 'missing GS201 sleep driver'
mkdir -p "$sys/devices/gs201-sleep"
echo '[s2idle]' >"$sys/power/mem_sleep"
sleep_mode=deep refuse no-deep 'deep unavailable'
echo '[s2idle] deep' >"$sys/power/mem_sleep"
sleep_mode=deep bash guard.sh check | grep -qx 'Ready for deep'
radio=$sys/bus/pci/devices/0000:01:00.0
mkdir -p "$radio/power"
echo 0x14e4 >"$radio/vendor"
echo 0x4441 >"$radio/device"
echo enabled >"$radio/power/wakeup"
sleep_mode=deep refuse pci-wake 'power/wakeup is enabled'
echo disabled >"$radio/power/wakeup"
echo 's2idle [deep]' >"$sys/power/mem_sleep"
sleep_mode=deep bash guard.sh check | grep -qx 'Ready for deep'
sleep_mode=deep reason=ssh refuse deep-ssh 'active SSH connection'
sleep_mode=deep reason=pme refuse late-pme 'power/wakeup is enabled'
echo disabled >"$radio/power/wakeup"
sleep_mode=deep reason=plugged refuse late-power 'online is 1'
echo 0 >"$sys/class/power_supply/max77759-charger/online"
echo 'none [core]' >"$sys/power/pm_test"
sleep_mode=deep refuse debug 'PM debug test active'
echo '[none] core' >"$sys/power/pm_test"
sleep_mode=deep bash guard.sh request
test "$(cat "$record")" = requested
rm "$record"
echo 1 >"$sys/class/power_supply/max77759-charger/online"
sleep_mode=deep refuse deep-charger 'online is 1'
echo 0 >"$sys/class/power_supply/max77759-charger/online"
echo '[s2idle] deep' >"$sys/power/mem_sleep"
reason=other refuse login 'another login'
reason=ssh refuse ssh 'SSH connection'
reason=query refuse unknown 'cannot check SSH'
reason=audio refuse stream 'media playing'
reason=unavailable refuse unknown 'cannot query PipeWire'
reason=block refuse inhibitor 'sleep inhibitor'
reason=call refuse call 'call present'
reason=camera refuse camera 'camera or codec'
echo active >"$csis/power/runtime_status"
refuse stream 'runtime_status is active'
# a receiver driver without runtime PM
echo unsupported >"$csis/power/runtime_status"
refuse receiver 'runtime_status is unsupported'
echo suspended >"$csis/power/runtime_status"
reason=update refuse maintenance 'system maintenance'
reason=lit refuse race 'is 0'
echo 1 >"$panel"
bash guard.sh check
test ! -e "$record"
bash guard.sh request
grep -qx requested "$record"
echo "Sleep guards passed"
