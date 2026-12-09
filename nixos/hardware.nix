# Driver policy for cheetah, mostly Omamobile's (packages/omamobile-device-cheetah/vendor):
# their modprobe.d files as they are, and their udev rules rewritten for NixOS paths.
{ lib, pkgs, omamobile, ... }:

let
  dir = "${omamobile}/packages/omamobile-device-cheetah/vendor/modprobe.d";
  # Each file explains itself; the ones that matter most here:
  #  - charger: max77759_charger default_ilim_ua + temp_guard (without them the driver stops
  #    charging at probe; with them it charges at 500 mA under stock's temperature bands)
  #  - fingerprint: blacklist sg (SCSI generic nodes bypass the block layer's read-only guard)
  #  - max77759: blacklist tcpci_maxim (it would take the USB-C port we use for SSH)
  #  - acpm: cap the GPU at 572 MHz until there is GPU thermal throttling
  #  - bluetooth: btbcm patchram_nowait=1 (the BCM4389 doesn't ack each patch record in time)
  #  - aoc/camera/cpif/modem: those stacks load only from their own start services
  # Left out: omamobile-wifi.conf (it blacklists brcmfmac for their hang-marker start service;
  # Wi-Fi loads at boot here).
  # Not omamobile-display.conf: its screen_off=2 sleeps and powers the panel down on every
  # blank, and that shows a ~50 ms stripe of garbage (see boot.extraModprobeConfig below).
  files = [ "acpm" "aoc" "bluetooth" "camera" "charger" "cpif" "fingerprint"
            "max77759" "modem" ];

  # The bootloader puts this phone's addresses in the DT: /chosen/config/{bt_addr,wlan_mac1}.
  # Applied only if they look like real unicast, globally administered addresses.
  btAddr = pkgs.writeShellScript "cheetah-bt-addr" ''
    set -eu
    PATH=${lib.makeBinPath [ pkgs.bluez pkgs.coreutils pkgs.gnugrep ]}
    index=''${1#hci}
    src=/proc/device-tree/chosen/config/bt_addr
    [ -s "$src" ] || exit 0
    addr=$(tr -d '\0' < "$src" | tr a-f A-F)
    echo "$addr" | grep -Eqx '[0-9A-F]{2}(:[0-9A-F]{2}){5}' || exit 0
    [ $(( 0x''${addr%%:*} & 3 )) = 0 ] || exit 0
    for _ in $(seq 60); do
      info=$(btmgmt --index "$index" info 2>/dev/null || true)
      case "$info" in *"current settings:"*) break ;; esac
      sleep 0.5
    done
    case "$info" in *"current settings:"*) ;; *) echo "hci$index never finished its setup" >&2; exit 1 ;; esac
    echo "$info" | grep -q 'current settings:.*powered' || btmgmt --index "$index" power on >/dev/null
    btmgmt --index "$index" power off >/dev/null
    btmgmt --index "$index" public-addr "$addr" >/dev/null
    btmgmt --index "$index" power on >/dev/null
  '';
  wlanMac = pkgs.writeShellScript "cheetah-wlan-mac" ''
    set -eu
    PATH=${lib.makeBinPath [ pkgs.iproute2 pkgs.coreutils pkgs.gnugrep ]}
    src=/proc/device-tree/chosen/config/wlan_mac1
    [ -s "$src" ] || exit 0
    mac=$(tr -d '\0' < "$src" | tr A-F a-f)
    echo "$mac" | grep -Eqx '[0-9a-f]{2}(:[0-9a-f]{2}){5}' || exit 0
    [ $(( 0x''${mac%%:*} & 3 )) = 0 ] || exit 0
    ip link set dev "$1" down
    ip link set dev "$1" address "$mac"
  '';
in
{
  environment.etc = lib.listToAttrs (map (n: {
    name = "modprobe.d/omamobile-${n}.conf";
    value.source = "${dir}/omamobile-${n}.conf";
  }) files);

  # Display: the DSI host may send DCS to the panel (brightness 0x51; proven in Omamobile's
  # DISPLAY-PLAN D2). Screen off: stop DECON's frames and sleep the panel (screen_off=2). Their
  # panel driver also held it in reset and removed its supplies, a full power-down that flashed an
  # orange/blue band at the bottom for 2-4 frames; ours (patches/panel, soft_sleep) waits a frame
  # after display off and keeps the supplies, as Android does on a normal blank.
  boot.extraModprobeConfig = ''
    options gs_dsim_cmd allow_tx=1
    options gs_decon screen_off=2
  '';

  services.udev.extraRules = ''
    # Storage guard, continued after the initramfs: the main LUN's whole-disk node stays
    # inaccessible, and desktop tools (udisks, gvfs) never touch any UFS partition.
    SUBSYSTEM=="block", KERNEL=="sda", MODE="0000", ENV{UDISKS_IGNORE}="1"
    SUBSYSTEM=="block", KERNEL=="sd[a-d][0-9]*", ENV{UDISKS_IGNORE}="1"

    # Keep the Mali-G710 powered while Panthor drives it: powering G3D back up needs a secure
    # restore call (SMC) the kernel doesn't make yet (Omamobile GPU-PLAN), so no runtime suspend.
    ACTION=="add|bind", SUBSYSTEM=="platform", KERNEL=="28000000.gpu", ATTR{power/control}="on"

    # DMA-BUF heaps for libcamera's software ISP in the user session.
    SUBSYSTEM=="dma_heap", KERNEL=="system|reserved|default_cma_region", GROUP="video", MODE="0660", TAG+="uaccess"

    # Double tap to wake from s2idle once the touchscreen driver is wakeup capable.
    ACTION=="add|bind", SUBSYSTEM=="spi", DRIVER=="synaptics-tcm", TEST=="power/wakeup", ATTR{power/wakeup}="enabled"

    # feedbackd drives the CS40L26 haptics (before 73-seat-late turns uaccess into an ACL).
    ACTION!="remove", SUBSYSTEM=="input", KERNEL=="event*", ENV{ID_INPUT}=="1", SUBSYSTEMS=="input", ATTRS{name}=="cs40l26_vibra", TAG+="uaccess", ENV{FEEDBACKD_TYPE}="vibra"

    # The phone's own Bluetooth and Wi-Fi addresses (the chips come up with placeholders).
    ACTION=="add", SUBSYSTEM=="bluetooth", KERNEL=="hci[0-9]*", DRIVERS=="hci_uart_bcm", TAG+="systemd", ENV{SYSTEMD_WANTS}+="cheetah-bt-addr@%k.service"
    ACTION=="add", SUBSYSTEM=="net", DRIVERS=="brcmfmac", RUN+="${wlanMac} $name"
  '';

  # Keep USB working across unplugs (Omamobile's omamobile-usb-rescue): the MAX77759's Type-C
  # side opens its USB2 data switch (TCPC USBSW_CTRL, 0x93 at 0x25) on unplug, and with no Type-C
  # driver yet (tcpci_maxim stays blacklisted) nothing closes it, so the phone stays off the bus
  # until the next boot. While VBUS is valid (charger 0x69 CHG_DETAILS_00 bits 6:5 == 3), put the
  # switch back to 0x09 (D+/D- connected), as the bootloader leaves it. Reads two registers,
  # writes that one; stands aside once a Type-C driver owns the chip.
  boot.kernelModules = [ "i2c-dev" ];
  systemd.services.cheetah-usb-rescue = {
    description = "Reconnect USB after a replug (MAX77759 data switch)";
    wantedBy = [ "multi-user.target" ];
    after = [ "systemd-modules-load.service" ];
    path = [ pkgs.i2c-tools pkgs.coreutils pkgs.gnugrep ];
    serviceConfig = { Restart = "on-failure"; RestartSec = 5; };
    script = ''
      chg=0x69 tcpc=0x25 bus=""
      for d in /sys/bus/i2c/devices/i2c-*; do
        readlink -f "$d" | grep -q 10d60000.i2c && { bus=''${d##*-}; break; }
      done
      [ -n "$bus" ] || { echo "no I2C bus for 10d60000.i2c"; exit 0; }
      echo "watching the USB data switch on I2C bus $bus"
      while :; do
        if [ -e /sys/bus/i2c/devices/$bus-0025/driver ]; then
          echo "a Type-C driver owns the chip; nothing to do"; exit 0
        fi
        v=$(i2cget -f -y "$bus" $chg 0xb5 2>/dev/null) || v=""
        if [ -n "$v" ] && [ $(( (v >> 5) & 3 )) = 3 ]; then
          sw=$(i2cget -f -y "$bus" $tcpc 0x93 2>/dev/null) || sw=""
          if [ -n "$sw" ] && [ "$sw" != 0x09 ]; then
            echo "VBUS valid, USBSW_CTRL $sw: closing the data switch"
            i2cset -f -y "$bus" $tcpc 0x93 0x09
          fi
        fi
        sleep 2
      done
    '';
  };

  systemd.services."cheetah-bt-addr@" = {
    description = "Set the Bluetooth address of %i from the bootloader";
    before = [ "bluetooth.service" ];
    serviceConfig = {
      Type = "oneshot";
      ExecStart = "${btAddr} %i";
    };
  };
}
