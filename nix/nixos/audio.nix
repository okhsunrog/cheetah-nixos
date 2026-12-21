# Audio through the AoC (Google's audio/sensor DSP), after Omamobile (device/cheetah/AOC-PLAN.md,
# AUDIO-PLAN.md; packages omamobile-device-cheetah and omamobile-audio).
# Stage 1: the AoC start (passed 2026-12-11: 82 services, aoc-snd-card). The DT overlays
# aoc-core-test, audio-amps-test and aoc-sound-test are in the flake (bootImages);
# omamobile-aoc.conf (hardware.nix) blacklists the AoC modules so only this hang-safe script
# loads them, in order, and starts aoc.bin through Trusty.
# Stage 2: omamobile-audio (pkgs/omamobile-audio.nix): speaker protection, UCM2, PipeWire filter,
# WirePlumber rules. Passed 2026-12-11: protection firmware digest in Omamobile's verified list,
# factory calibration from persist, stage c9 (Top 817/11, Bottom 817/14), first-stream check ok.
{ lib, pkgs, omamobile, ... }:

let
  # Omamobile's script as it is, with NixOS paths: firmware from /run/current-system/firmware
  # (writeShellScriptBin, not writeShellApplication: the script runs without errexit on purpose)
  aocStart = pkgs.writeShellScriptBin "omamobile-aoc-start" (''
    export PATH=${lib.makeBinPath (with pkgs; [ coreutils gnugrep kmod ])}:$PATH
  '' + builtins.replaceStrings
    [ "for d in /usr/lib/firmware/updates /usr/lib/firmware; do" ]
    [ "for d in /run/current-system/firmware; do" ]
    (builtins.readFile "${omamobile}/packages/omamobile-device-cheetah/bin/omamobile-aoc-start"));
  audio = pkgs.callPackage ../pkgs/omamobile-audio.nix { inherit omamobile; };
  # alsa-lib reads UCM2 from one directory: the stock set plus the AoC card's profiles
  ucm2 = pkgs.symlinkJoin {
    name = "alsa-ucm2-cheetah";
    paths = [ "${pkgs.alsa-ucm-conf}/share/alsa/ucm2" "${audio}/share/alsa/ucm2" ];
  };
in
{
  environment.systemPackages = [ aocStart audio pkgs.alsa-utils ];

  systemd.packages = [ audio ];
  # At boot, as on Omamobile after their C8: the amplifiers with protection (the watchdog comes
  # with it; omamobile-audio-mics only runs when this one is not enabled)
  systemd.services.omamobile-speaker-protection.wantedBy = [ "multi-user.target" ];
  services.udev.packages = [ audio ];
  # blacklists snd_soc_cs35l41_spi: the speaker protection service loads it with its options
  environment.etc."modprobe.d/omamobile-audio.conf".source = "${audio}/lib/modprobe.d/omamobile-audio.conf";
  environment.etc."omamobile/speaker.conf".source = "${audio}/etc/omamobile/speaker.conf";
  services.pipewire.configPackages = [ audio ];
  services.pipewire.wireplumber.configPackages = [ audio ];
  environment.sessionVariables.ALSA_CONFIG_UCM2 = "${ucm2}";
  systemd.user.services.pipewire.environment.ALSA_CONFIG_UCM2 = "${ucm2}";
  systemd.user.services.wireplumber.environment.ALSA_CONFIG_UCM2 = "${ucm2}";

  # At every boot, as Omamobile does (their stage C6c)
  systemd.services.omamobile-aoc = {
    wantedBy = [ "multi-user.target" ];
    description = "Boot the AoC audio and sensor DSP (hang-safe)";
    after = [ "local-fs.target" "systemd-modules-load.service" ];
    unitConfig.ConditionPathExists = "/sys/bus/platform/devices/181d0000.aoc";
    serviceConfig = {
      Type = "oneshot";
      ExecStart = lib.getExe aocStart;
      RemainAfterExit = true;
    };
  };
}
