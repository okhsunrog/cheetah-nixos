# The four cameras (docs/camera.md), after Omamobile (device/cheetah/CAMERA-PLAN.md there): raw frames
# from the CSIS receiver to memory, past Google's ISP, and libcamera's software ISP on the GPU.
# The device tree overlays are in configuration.nix (camera-*), the sensors' register lists in
# pkgs/firmware.nix. omamobile-camera.conf (hardware.nix) keeps the drivers from loading by
# themselves: omamobile-camera-start does it 40 s into the boot, and leaves them alone on the boot
# after one that hung there (omamobile-camera-start --retry).
{ lib, pkgs, omamobile, ... }:

let
  dir = "${omamobile}/packages/omamobile-device-cheetah";

  # Omamobile's script as it is (no errexit, on purpose)
  cameraStart = pkgs.writeShellScriptBin "omamobile-camera-start" (''
    export PATH=${lib.makeBinPath (with pkgs; [ coreutils kmod systemd ])}:$PATH
  '' + builtins.readFile "${dir}/bin/omamobile-camera-start");

  libcamera = pkgs.callPackage ../pkgs/libcamera.nix { inherit omamobile; };

  # Only the session's PipeWire and WirePlumber, not an overlay: everything that plays sound links
  # PipeWire. WirePlumber runs the libcamera plugin itself and takes it from the PipeWire it was
  # built with.
  pipewire = pkgs.pipewire.override { inherit libcamera; };
  wireplumber = (pkgs.wireplumber.override {
    inherit pipewire; enableDocs = false; enableGI = false;
  }).overrideAttrs (old: {
    # for the translations; nixpkgs has it only with the documentation or GI
    nativeBuildInputs = old.nativeBuildInputs ++ [ pkgs.python3 ];
  });

  # Works with libcamera directly: full-size stills, all controls
  omacam = pkgs.callPackage ../pkgs/omacam.nix { inherit libcamera pipewire; };

  # Names and order of the cameras; hides the receiver's raw video nodes
  names = pkgs.runCommand "wireplumber-cheetah-cameras" { } ''
    install -Dm644 ${dir}/wireplumber/50-omamobile-cameras.conf \
      $out/share/wireplumber/wireplumber.conf.d/50-omamobile-cameras.conf
  '';
in
{
  services.pipewire.package = pipewire;
  services.pipewire.wireplumber.package = wireplumber;
  services.pipewire.wireplumber.configPackages = [ names ];

  # `cam` (libcamera) lists the cameras and takes frames.
  environment.systemPackages = [ cameraStart libcamera omacam ];

  systemd.services.omamobile-camera = {
    description = "Load the camera drivers (hang-safe)";
    after = [ "multi-user.target" "omamobile-aoc.service" ];
    unitConfig.ConditionPathExists = "/sys/bus/platform/devices/1a460000.csis";
    serviceConfig = {
      Type = "oneshot";
      ExecStart = lib.getExe cameraStart;
      RemainAfterExit = true;
    };
  };
  # After the regulator core has switched off unused supplies (about 30 s), with the session up
  systemd.timers.omamobile-camera = {
    description = "Load the camera drivers after the boot has settled";
    wantedBy = [ "timers.target" ];
    timerConfig = { OnBootSec = "40s"; AccuracySec = "1s"; };
  };
}
