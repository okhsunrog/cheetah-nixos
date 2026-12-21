#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-2.0-only
# Exercise ordinary DTB selection and forced boot-next with two arm64 kernels.
# No host storage, passthrough device or network is exposed to the guest.
set -euo pipefail
umask 077
if [[ $# != 3 && ! ( $# == 4 && $4 == --generation-dtb ) ]]; then
    echo "Usage: $0 first-Image second-Image cheetah-initramfs.cpio.lz4 [--generation-dtb]" >&2
    exit 2
fi
first=$(realpath "$1")
second=$(realpath "$2")
ramdisk=$(realpath "$3")
for path in "$first" "$second" "$ramdisk"; do
    test -s "$path"
done
work=$(mktemp -d)
trap 'rm -rf -- "$work"' EXIT
cd "$work"
qemu=(qemu-system-aarch64 -nodefaults -cpu max -smp 4 -accel "tcg,thread=multi"
      -m 1536 -nographic -serial stdio -monitor none -net none -no-reboot)
machine=virt,gic-version=3
extra=()
if [[ ${4:-} == --generation-dtb ]]; then
    # Cheetah has no ITS. Its live LPI tables on virt can overlap the
    # Image chosen by the classic loader and corrupt the second kernel.
    machine+=,its=off
    extra+=(usr/local/bin/kexec)
fi
# Mark an otherwise ordinary virt DT as Cheetah. It lacks the real PMU and
# ACPM, so the built-in coordinator must fail closed and let Linux boot.
"${qemu[@]}" -machine "$machine,dumpdtb=virt.dtb"
fdtput -t s virt.dtb / compatible google,gs201-cheetah linux,dummy-virt
if [[ ${4:-} == --generation-dtb ]]; then
    # Model Cheetah's two address cells and one size cell. Only direct
    # children of the root need their reg tuples converted.
    dtc -q -I dtb -O dts virt.dtb | awk '
        /^\t\treg = </ {
            gsub(/[<>;]/, "")
            printf "\t\treg = <"
            for (i = 3; i <= NF; i += 4) {
                if ($(i+2) != "0x00") exit 1
                printf "%s %s %s ", $i, $(i+1), $(i+3)
            }
            print ">;"
            next
        }
        { print }
    ' | dtc -q -I dts -O dtb -o board.dtb
    fdtput -t s board.dtb / compatible google,gs201-cheetah google,gs201
    fdtput -t i board.dtb / '#size-cells' 1
    fdtput -t x board.dtb / soc_id 9855001 0
    fdtput -cp board.dtb /reserved-memory
    fdtput -t i board.dtb /reserved-memory '#address-cells' 2
    fdtput -t i board.dtb /reserved-memory '#size-cells' 1
    fdtput board.dtb /reserved-memory ranges
    cp board.dtb virt.dtb
    fdtput -r board.dtb /memory@40000000
    fdtput -t s board.dtb /chosen pocketboot-test selected
    for path in /chosen/config /chosen/plat /ect /avf/reference/avf; do
        fdtput -p -t s virt.dtb "$path" test inherited
    done
    i=0
    for node in sec_pt sec_dram abl@f8800000; do
        fdtput -p -t x virt.dtb /reserved-memory/$node reg 0 "$(printf '%x' $((0x10000000+i*4096)))" 1000
        fdtput virt.dtb /reserved-memory/$node no-map
        i=$((i+1))
    done
fi

mkdir base
(
    cd base
    lz4 -dc "$ramdisk" | cpio -id --quiet --no-absolute-filenames \
        bin/busybox usr/local/bin/pocketboot "${extra[@]}"
    chmod 755 bin/busybox usr/local/bin/pocketboot
    ln -s busybox bin/sh
    mkdir -p proc sys dev run tmp newroot/{nix/var/nix/profiles,var/lib/pocketboot}
    for os in old new; do
        mkdir "newroot/$os"
        jq -n --arg os "/$os" '{
          "org.nixos.bootspec.v1": {
              init: ($os+"/init"), toplevel: $os, kernel: ($os+"/Image"),
              label: "test", system: "aarch64-linux",
              kernelParams: ["panic=10","oops=panic","watchdog.open_timeout=180"]
          }
        }' >"newroot/$os/boot.json"
    done
    if [[ ${4:-} == --generation-dtb ]]; then
        chmod 755 usr/local/bin/kexec
        cp ../board.dtb newroot/new/
        jq '.["org.pocketboot.dtb.v1"] = {path:"/new/board.dtb"}' newroot/new/boot.json >spec
        mv spec newroot/new/boot.json
    fi
    ln -s /old newroot/nix/var/nix/profiles/system-1-link
    ln -s system-1-link newroot/nix/var/nix/profiles/system
    cat >init <<'GUEST'
#!/bin/sh
set -eu
export PATH=/bin:/usr/local/bin
busybox mount -t devtmpfs devtmpfs /dev
busybox mount -t proc proc /proc
busybox mount -t sysfs sys /sys
if busybox grep -Fq 'pocketboot.boot=/new' /proc/cmdline; then
    echo "Second kernel reached"
    busybox touch /newroot/var/lib/pocketboot/kexec-pending
    if test -f /newroot/new/board.dtb; then
        test "$(busybox cat /proc/device-tree/chosen/pocketboot-test)" = selected
        test "$(busybox cat /proc/device-tree/chosen/config/test)" = inherited
        echo "Selected DTB and inherited board data"
    fi
    test ! -d /sys/devices/gs201-sleep
    test "$(busybox cat /sys/module/watchdog/parameters/open_timeout)" = 180
    test "$(pocketboot boot --root /newroot)" = /new/init
    test ! -f /newroot/var/lib/pocketboot/kexec-pending
    echo "Selected the new init"
    busybox poweroff -f
else
    echo "First kernel reached"
    busybox touch /newroot/var/lib/pocketboot/kexec-pending
    rc=0
    pocketboot boot --root /newroot || rc=$?
    test "$rc" = 3
    test ! -f /newroot/var/lib/pocketboot/kexec-pending
    busybox mkdir -p /etc/pocketboot
    echo /old/Image >/etc/pocketboot/kernel
    printf "%s\n" panic=10 oops=panic watchdog.open_timeout=180 >/etc/pocketboot/kernel-params
    test "$(pocketboot boot --root /newroot)" = /old/init
    if test -f /newroot/new/board.dtb; then
        busybox ln -s /new /newroot/nix/var/nix/profiles/system-2-link
        busybox ln -sfn system-2-link /newroot/nix/var/nix/profiles/system
        echo /new/Image >/etc/pocketboot/kernel
        echo /new/board.dtb >/etc/pocketboot/dtb
        test "$(pocketboot boot --root /newroot)" = /new/init
        echo /other/board.dtb >/etc/pocketboot/dtb
    else
        pocketboot boot-next --root /newroot --toplevel /new --kexec
        busybox grep -qx kexec /newroot/var/lib/pocketboot/next
    fi
    pocketboot boot --root /newroot --initrd /selected.cpio --with-params
    exit 1
fi
GUEST
    chmod 755 init
)
pack() { (cd base; find . -print0 | cpio --null -o -H newc --quiet); }
pack >selected.cpio
mv selected.cpio base/
cp "$second" base/newroot/new/Image
pack >first.cpio
run_guest() {
    timeout 420 "${qemu[@]}" -machine "$machine" -dtb virt.dtb -kernel "$first" \
        -initrd first.cpio -append 'console=ttyAMA0 rdinit=/init loglevel=6 panic=10 mem_sleep_default=s2idle' \
        >guest.log 2>&1 || return 1
    if [[ -f base/newroot/new/board.dtb ]]; then
        grep -q "^Selected DTB and inherited board data" guest.log || return 1
    fi
    grep -q '^First kernel reached' guest.log &&
        grep -q '^Second kernel reached' guest.log &&
        grep -q 'gs201-sleep: platform sleep disabled: -19' guest.log &&
        grep -q '^Selected the new init' guest.log &&
        ! grep -Eq 'Oops:|panic -|WARNING: CPU' guest.log
}
if ! run_guest; then
    tail -40 guest.log >&2
    exit 1
fi
echo "QEMU arm64 kexec, missing board support and init selection passed"
