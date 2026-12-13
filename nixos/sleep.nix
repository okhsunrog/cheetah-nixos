# The compositor owns screen power. System sleep is a separate policy.
{ lib, config, pkgs, crossMusl, ... }:
let
  cfg = config.cheetah.sleep;
  panel = "/sys/bus/platform/devices/1c240000.display-controller/panel_asleep";
  watcher = crossMusl.pkgsStatic.stdenv.mkDerivation {
    pname = "cheetah-sleep-watch";
    version = "1";
    src = ../pkgs/cheetah-sleep/watch.c;
    dontUnpack = true;
    dontConfigure = true;
    buildPhase = ''
      $CC -std=gnu11 -Wall -Wextra -Werror -O2 -static "$src" -o watch
    '';
    installPhase = ''
      install -Dm755 watch "$out/bin/cheetah-sleep-watch"
    '';
  };
  guard = pkgs.writeShellScriptBin "cheetah-sleep" ''
    export PATH=${lib.makeBinPath [ pkgs.coreutils pkgs.gnugrep pkgs.systemd pkgs.jq pkgs.iproute2 pkgs.util-linux pkgs.pipewire pkgs.psmisc pkgs.procps ]}
    sys=/sys
    proc=/proc
    devices=/dev
    panel=${lib.escapeShellArg panel}
    seat_user=${lib.escapeShellArg config.services.cheetah-shell.user}
    ${builtins.readFile ../pkgs/cheetah-sleep/guard.sh}
  '';
in {
  options.cheetah.sleep = {
    wakeOnTouch = lib.mkEnableOption "waking the system from s2idle with the touchscreen";
    automatic = lib.mkEnableOption "automatic s2idle after the panel turns off";
    delaySeconds = lib.mkOption {
      type = lib.types.ints.between 1 3600;
      default = 30;
      description = "Seconds the panel must stay asleep before automatic suspend.";
    };
  };

  config = {
    # Never ask firmware to enter deep sleep on this board.
    systemd.sleep.settings.Sleep = {
      AllowSuspend = "yes";
      SuspendState = "freeze";
      AllowHibernation = "no";
      AllowHybridSleep = "no";
      AllowSuspendThenHibernate = "no";
    };
    services.udev.extraRules = ''
      ACTION=="add|bind", SUBSYSTEM=="spi", DRIVER=="synaptics-tcm", TEST=="power/wakeup", ATTR{power/wakeup}="${if cfg.wakeOnTouch then "enabled" else "disabled"}"
    '';
    environment.systemPackages = [ guard ];
    systemd.services.cheetah-auto-sleep = {
      description = "Suspend Cheetah on battery after panel blanking";
      wantedBy = lib.optional cfg.automatic "multi-user.target";
      after = [ "systemd-logind.service" "cheetah-shell.service" ];
      serviceConfig = {
        ExecStart = "${watcher}/bin/cheetah-sleep-watch ${panel} ${toString cfg.delaySeconds} ${guard}/bin/cheetah-sleep";
        Restart = "on-failure";
        RestartSec = 10;
        NoNewPrivileges = true;
        ProtectSystem = "strict";
        ProtectHome = "read-only";
        PrivateTmp = true;
      };
    };
  };
}
