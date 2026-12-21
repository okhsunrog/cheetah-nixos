# Mark the running A/B slot successful in devinfo once the system is up, so ABL stops counting
# down its retries and doesn't fall back to slot A (stock Android) after a few boots.
# Same scheme as Omamobile's omamobile-boot-success, with their omamobile-bootctl (a C port of
# Google's Pixel boot-control HAL, Apache-2.0): only the slot bytes change, verified by re-reading.
{ config, lib, pkgs, omamobile, ... }:

let
  bootctl = pkgs.stdenv.mkDerivation {
    pname = "cheetah-bootctl";
    version = "0";
    src = "${omamobile}/packages/omamobile-device-cheetah/src";
    dontConfigure = true;
    # The CP4A bootloader keeps devinfo 3.19 (theirs was checked on 3.15). Google's HAL on main
    # uses the same 4-byte slot records at 0x30 for any 3.3+, and an ABL-made change on this
    # phone (set-active b) touched only 0x31/0x35 in the first 128 bytes (NOTES 2026-12-09).
    buildPhase = "$CC -O2 -Wall -DOMAMOBILE_DEVINFO_EXTRA_MINOR=19 -o cheetah-bootctl omamobile-bootctl.c";
    installPhase = "install -Dm755 cheetah-bootctl $out/bin/cheetah-bootctl";
    meta.license = lib.licenses.asl20;
  };
in
{
  environment.systemPackages = [ bootctl ];

  systemd.services.cheetah-boot-success = {
    description = "Mark this boot slot successful for the bootloader";
    wantedBy = [ "multi-user.target" ];
    after = [ "cheetah-boot-ok.service" "multi-user.target" ];
    requires = [ "cheetah-boot-ok.service" ];
    unitConfig.ConditionPathExists = "/proc/bootconfig";
    path = [ bootctl pkgs.util-linux pkgs.gnused pkgs.gnugrep pkgs.coreutils ];
    serviceConfig.Type = "oneshot";
    script = ''
      slot=$(sed -n 's/^androidboot.slot_suffix = "_\([ab]\)"$/\1/p' /proc/bootconfig)
      [ "$slot" = a ] || [ "$slot" = b ] || { echo "unknown boot slot"; exit 1; }
      dev=""
      for s in /sys/block/sd*/sd*; do
        grep -qx PARTNAME=devinfo "$s/uevent" 2>/dev/null && dev=/dev/''${s##*/}
      done
      [ -b "$dev" ] || { echo "devinfo partition not found"; exit 1; }
      disk=/dev/$(basename "$(dirname "$(readlink -f "/sys/class/block/''${dev#/dev/}")")")
      [ -b "$disk" ] || { echo "devinfo's disk not found"; exit 1; }
      if cheetah-bootctl dump "$dev" | sed -n "/^slot $slot /,/retry-count/p" | grep -q 'successful:  yes'; then
        echo "slot $slot already marked successful"
        exit 0
      fi
      # The initramfs guard keeps LUN3 read-only; open it for this one write only.
      relock() { blockdev --setro "$dev"; blockdev --setro "$disk"; }
      trap relock EXIT
      blockdev --setrw "$disk"
      blockdev --setrw "$dev"
      cheetah-bootctl mark-successful "$dev" "$slot" --i-understand
      echo "slot $slot marked successful"
    '';
  };
}
