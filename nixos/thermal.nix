# Thermal mode: "balanced" throttles the CPUs and the GPU on the skin estimate (the
# virtual-skin zone of overlays/thermal-skin-policy.dtso, stock's thresholds);
# "performance" turns that zone off and lets the phone run hotter. Charging keeps its
# own skin zone (virtual-skin-charge), and the hard limits stay (SoC trips, quiet-thermal
# 57 C critical, the NTC ADC's 59 C shutdown).
#
#   cheetah-thermal-mode                       show the mode
#   cheetah-thermal-mode balanced|performance  set it (root); kept across boots
#
# The shell may flip the zone itself: the video group can write its `mode`.
{ lib, pkgs, ... }:

let
  state = "/var/lib/cheetah/thermal-mode";
  modeTool = pkgs.writeShellScriptBin "cheetah-thermal-mode" ''
    set -eu
    PATH=${lib.makeBinPath [ pkgs.coreutils ]}
    zone=""
    for z in /sys/class/thermal/thermal_zone*; do
      [ "$(cat "$z/type")" = virtual-skin ] && zone=$z
    done
    [ -n "$zone" ] || { echo "no virtual-skin thermal zone" >&2; exit 1; }
    case "''${1:-}" in
      "")
        case "$(cat "$zone/mode")" in enabled) echo balanced ;; *) echo performance ;; esac ;;
      balanced|performance)
        if [ "$1" = balanced ]; then echo enabled > "$zone/mode"; else echo disabled > "$zone/mode"; fi
        mkdir -p "$(dirname ${state})"
        echo "$1" > ${state}
        echo "$1" ;;
      restore)
        m=balanced
        [ -s ${state} ] && m=$(cat ${state})
        [ "$m" = performance ] && echo disabled > "$zone/mode" || echo enabled > "$zone/mode"
        echo "$m" ;;
      *) echo "usage: cheetah-thermal-mode [balanced|performance]" >&2; exit 2 ;;
    esac
  '';
in
{
  environment.systemPackages = [ modeTool ];

  services.udev.extraRules = ''
    ACTION=="add", SUBSYSTEM=="thermal", KERNEL=="thermal_zone*", ATTR{type}=="virtual-skin", RUN+="${pkgs.coreutils}/bin/chgrp video /sys%p/mode", RUN+="${pkgs.coreutils}/bin/chmod g+w /sys%p/mode"
  '';

  systemd.services.cheetah-thermal-mode = {
    description = "Restore the thermal mode (balanced or performance)";
    wantedBy = [ "multi-user.target" ];
    serviceConfig = {
      Type = "oneshot";
      RemainAfterExit = true;
      # The virtual sensors come with their modules; give them a moment
      ExecStart = pkgs.writeShellScript "cheetah-thermal-restore" ''
        for i in $(${pkgs.coreutils}/bin/seq 30); do
          ${modeTool}/bin/cheetah-thermal-mode restore && exit 0
          ${pkgs.coreutils}/bin/sleep 1
        done
        exit 1
      '';
    };
  };
}
