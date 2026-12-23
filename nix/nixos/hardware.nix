# Driver policy for cheetah, mostly Omamobile's (packages/omamobile-device-cheetah/vendor):
# their modprobe.d files as they are, and their udev rules rewritten for NixOS paths.
{ lib, pkgs, omamobile, ... }:

let
  dir = "${omamobile}/packages/omamobile-device-cheetah/vendor/modprobe.d";
  # Each file explains itself; the ones that matter most here:
  #  - charger: max77759_charger default_ilim_ua + temp_guard (without them the driver stops
  #    charging at probe; with them it charges at 500 mA under stock's temperature bands)
  #  - fingerprint: blacklist sg (SCSI generic nodes bypass the block layer's read-only guard)
  #  - bluetooth: btbcm patchram_nowait=1 (the BCM4389 doesn't ack each patch record in time)
  #  - aoc/camera/cpif/modem: those stacks load only from their own start services
  # Left out: omamobile-wifi.conf (it blacklists brcmfmac for their hang-marker start service;
  # Wi-Fi loads at boot here).
  # Display policy is set below for this board and kernel.
  # Not omamobile-acpm.conf: it caps the GPU at 572 MHz, for want of thermal throttling and of a
  # battery current limiter. Both are here (overlays/thermal-*.dtso and battery-limiter.dtso).
  # Not omamobile-max77759.conf either: it blacklists tcpci_maxim, and Type-C runs through TCPM
  # here (DT overlays usbc-tcpm-test + usbc-role-test); gpio_max77759 stays blacklisted below.
  files = [ "aoc" "bluetooth" "camera" "charger" "cpif" "fingerprint" "modem" ];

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

  # Keep factory calibration mutable and specific to the installed panel.
  systemd.tmpfiles.rules = [
    "d /var/lib/cheetah-color 0750 root video -"
  ];

  # Park DECON and put the HC4 to sleep. Hold reset during blanking to
  # clear retained shadow loss and reduce display power during the first
  # sleep. The board keeps both display LDOs and shared BUCKA enabled.
  # soft_sleep=1 defers the pulse until wake if a panel flashes on blank.
  boot.extraModprobeConfig = ''
    options gs_dsim_cmd allow_tx=1
    options gs_decon screen_off=2 dqe=3
    options panel_samsung_s6e3hc4 soft_sleep=0
    # Omamobile's MAX77759 bring-up list minus tcpci_maxim: the GPIO cell drives the external
    # VBUS boost and the input switch (host mode), not described yet.
    blacklist gpio_max77759
    # The GPU's top level, as on stock. The clock is read-only without this option.
    options clk_acpm gs201_gpu_max_khz=848000
    # The governor has to be there when the GPU's devfreq device appears (udev rule below).
    softdep panthor pre: governor_gpu_load
    # MIF DVFS waits for the display's floor, so it can't drop under the boot splash.
    softdep gs201_mif_devfreq pre: gs_decon
    # Charge limit: hold at 80 %, charge again from 75 % (the system runs from the input
    # meanwhile, direct charging pauses). Module parameters, not a udev rule: writes on the
    # add uevent race the power supply registration. Change at runtime through
    # /sys/class/power_supply/max77759-charger/charge_control_*_threshold (end 100: full).
    options max77759_charger charge_start_threshold=75 charge_end_threshold=80
    # Deep sleep leaves all six ACPM thermal zones reading 10 C. AP_RESUME
    # alone is insufficient. Re-enable the registered zones on wake.
    options gs101_acpm_tmu gs201_pm=2
  '';

  services.udev.extraRules = ''
    # The shell asks for higher CPU clocks while an application starts.
    KERNEL=="cpu-burst", GROUP="video", MODE="0660"
    # The GPU aims at being busy for 65 % of the time, looked at every 25 ms. Panthor's own
    # choice jumps to 848 MHz at 45 %, and the memory clock follows.
    ACTION=="add", SUBSYSTEM=="devfreq", KERNEL=="28000000.gpu", ATTR{governor}="gpu_load", ATTR{polling_interval}="25"
    ACTION=="add", SUBSYSTEM=="backlight", KERNEL=="1c2c0000.dsi.0", RUN+="${pkgs.coreutils}/bin/chgrp video /sys%p/brightness", RUN+="${pkgs.coreutils}/bin/chmod g+w /sys%p/brightness"
    ACTION=="add", SUBSYSTEM=="backlight", KERNEL=="1c2c0000.dsi.0", TEST=="sunlight_boost", RUN+="${pkgs.coreutils}/bin/chgrp video /sys%p/sunlight_boost", RUN+="${pkgs.coreutils}/bin/chmod g+w /sys%p/sunlight_boost"
    # Storage guard, continued after the initramfs: the main LUN's whole-disk node stays
    # inaccessible, and desktop tools (udisks, gvfs) never touch any UFS partition.
    SUBSYSTEM=="block", KERNEL=="sda", MODE="0000", ENV{UDISKS_IGNORE}="1"
    SUBSYSTEM=="block", KERNEL=="sd[a-d][0-9]*", ENV{UDISKS_IGNORE}="1"

    # DMA-BUF heaps for libcamera's software ISP in the user session.
    SUBSYSTEM=="dma_heap", KERNEL=="system|reserved|default_cma_region", GROUP="video", MODE="0660", TAG+="uaccess"

    # feedbackd drives the CS40L26 haptics (before 73-seat-late turns uaccess into an ACL).
    ACTION!="remove", SUBSYSTEM=="input", KERNEL=="event*", ENV{ID_INPUT}=="1", SUBSYSTEMS=="input", ATTRS{name}=="cs40l26_vibra", TAG+="uaccess", ENV{FEEDBACKD_TYPE}="vibra"

    # USB host (overlays/usb-host-internal): the port starts as a sink and turns dual-role with
    # Try.SNK once the system is up (cheetah-usb-dual below), as on Android: a device (Rd) makes
    # the phone a source and host, a charger or a laptop a sink and device. Straight to dual at
    # boot broke the laptop link: a PD laptop port hard-resets right after its
    # Source_Capabilities, mid-enumeration, and dwc3 stayed stuck until rebound. Switching
    # sink -> dual later keeps an attached link. Force a role with port_type (sink|source).
    ACTION=="add", SUBSYSTEM=="typec", KERNEL=="port0", ATTR{port_type}="sink"

    # The phone's own Bluetooth and Wi-Fi addresses (the chips come up with placeholders).
    ACTION=="add", SUBSYSTEM=="bluetooth", KERNEL=="hci[0-9]*", DRIVERS=="hci_uart_bcm", TAG+="systemd", ENV{SYSTEMD_WANTS}+="cheetah-bt-addr@%k.service"
    ACTION=="add", SUBSYSTEM=="net", DRIVERS=="brcmfmac", RUN+="${wlanMac} $name"
  '';

  # USB across unplugs: TCPM (tcpci_maxim) connects the MAX77759's USB2 data switch on every
  # attach; Omamobile's polling usb-rescue workaround is gone (it could race TCPM for 0x93).
  boot.kernelModules = [ "i2c-dev" "cpu-burst" ];
  # Older slot-B device trees enable USI15 for the flash LED but omit the
  # wireless receiver. Do not instantiate it twice with a generation DTB.
  systemd.services.cheetah-qi = {
    description = "Register the Cheetah Qi receiver on legacy device trees";
    wantedBy = [ "multi-user.target" ];
    serviceConfig = { Type = "oneshot"; RemainAfterExit = true; };
    path = [ pkgs.kmod ];
    script = ''
      grep -Fxqz google,gs201-cheetah /sys/firmware/devicetree/base/compatible
      modprobe p9412_charger
      for i in $(seq 30); do
        for bus in /sys/bus/platform/devices/10da0000.i2c/i2c-*; do
          [ -w "$bus/new_device" ] || continue
          client="/sys/bus/i2c/devices/''${bus##*i2c-}-003c"
          if [ ! -e "$client" ]; then
            echo p9412 0x3c > "$bus/new_device"
          fi
          if [ "$client/driver" -ef /sys/bus/i2c/drivers/p9412 ]; then
            exit 0
          fi
        done
        sleep 1
      done
      echo "P9412 did not bind on USI15" >&2
      exit 1
    '';
  };
  # Let the kernel select a verified EPP link, yield to USB and enforce
  # the battery profile. Stopping this unit also drops an active WCIN load.
  systemd.services.cheetah-qi-auto = {
    description = "Enable supervised wireless charging on Cheetah";
    wantedBy = [ "multi-user.target" ];
    requires = [ "cheetah-qi.service" ];
    after = [ "cheetah-qi.service" ];
    serviceConfig = { Type = "oneshot"; RemainAfterExit = true; };
    script = ''
      control=/sys/class/power_supply/max77759-charger/device/wcin_auto
      for i in $(seq 30); do
        if [ -w "$control" ] && [ -e /sys/class/power_supply/p9412-wireless/present ] &&
           grep -qx Y /sys/module/max77759_charger/parameters/temp_guard; then
          if [ -f /var/lib/cheetah-powerd/policy ]; then
            read -r _ _ _ qi _ < /var/lib/cheetah-powerd/policy
            if [ "$qi" = 0 ]; then
              echo 0 > "$control"
              exit 0
            fi
          fi
          echo 1 > "$control"
          grep -qx 1 "$control"
          exit 0
        fi
        sleep 1
      done
      echo "Qi receiver or supervised MAX77759 input unavailable" >&2
      exit 1
    '';
    preStop = ''
      control=/sys/class/power_supply/max77759-charger/device/wcin_auto
      if [ -e "$control" ]; then
        echo 0 > "$control"
      fi
    '';
  };
  # POWER-Z KM003C: an early (71-) rule so uaccess gives the seat's user the device.
  services.udev.packages = [ (pkgs.callPackage ../pkgs/km003c-udev { }) ];

  systemd.services.cheetah-usb-dual = {
    description = "Turn the USB-C port dual-role once the system is up";
    wantedBy = [ "multi-user.target" ];
    serviceConfig = { Type = "oneshot"; RemainAfterExit = true; };
    script = ''
      sleep 15
      p=/sys/class/typec/port0/port_type
      [ -w "$p" ] && echo dual > "$p"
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

  # The mid and big clusters' top frequencies (2348 and 2850 MHz) are turbo-mode in the device
  # tree: stock caps them when the battery droops. max77759_charger does the same on the
  # charger's droop interrupts, so the boost is turned on once that driver is there, and only
  # then. (Not a tmpfiles rule: that runs before the cpufreq driver has made the file.)
  systemd.services.cheetah-cpu-boost = {
    description = "Enable the CPU boost frequencies once the battery droop guard is loaded";
    wantedBy = [ "multi-user.target" ];
    serviceConfig = { Type = "oneshot"; RemainAfterExit = true; };
    script = ''
      for i in $(seq 60); do
        if [ -e /sys/devices/system/cpu/cpufreq/boost ] &&
           ls /sys/bus/platform/devices/max77759-charger*/droop_test >/dev/null 2>&1; then
          # ACPM frequency transitions take hundreds of microseconds. Coalesce
          # short bursts without changing boost or the thermal frequency caps.
          rate=/sys/devices/system/cpu/cpufreq/schedutil/rate_limit_us
          if [ -w "$rate" ]; then
            echo 2000 > "$rate"
          fi
          echo 1 > /sys/devices/system/cpu/cpufreq/boost
          exit 0
        fi
        sleep 1
      done
      echo "no droop guard or no cpufreq boost: boost stays off" >&2
      exit 1
    '';
  };
}
