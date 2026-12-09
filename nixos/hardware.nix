# Module policy for cheetah's drivers: Omamobile's modprobe.d files, used as they are.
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
{ lib, omamobile, ... }:

let
  dir = "${omamobile}/packages/omamobile-device-cheetah/vendor/modprobe.d";
  files = [ "acpm" "aoc" "bluetooth" "camera" "charger" "cpif" "display" "fingerprint"
            "max77759" "modem" ];
in
{
  environment.etc = lib.listToAttrs (map (n: {
    name = "modprobe.d/omamobile-${n}.conf";
    value.source = "${dir}/omamobile-${n}.conf";
  }) files);
}
