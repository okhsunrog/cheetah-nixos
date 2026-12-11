# The AoC's sensors as net.hadess.SensorProxy (pkgs/omamobile-sensors.nix): Phosh's auto-rotate,
# light/proximity, and later omamobile-speaker-orient (stereo channels follow the orientation).
# Needs the AoC (nixos/audio.nix: omamobile-aoc.service). Replaces iio-sensor-proxy (off).
{ pkgs, omamobile, ... }:

let
  sensors = pkgs.callPackage ../pkgs/omamobile-sensors.nix { inherit omamobile; };
in
{
  environment.systemPackages = [ sensors ];
  systemd.packages = [ sensors ];
  services.dbus.packages = [ sensors ];
  hardware.sensor.iio.enable = false;
  systemd.services.omamobile-sensor-proxy.wantedBy = [ "multi-user.target" ];
}
