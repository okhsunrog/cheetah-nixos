# The compositor owns screen power. System sleep is a separate policy.
{ lib, config, pkgs, crossMusl, ... }:
let
  cfg = config.cheetah.sleep;
  deep = cfg.mode == "deep";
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
    sleep_mode=${lib.escapeShellArg cfg.mode}
    panel=${lib.escapeShellArg panel}
    seat_user=${lib.escapeShellArg config.services.cheetah-shell.user}
    ${builtins.readFile ../pkgs/cheetah-sleep/guard.sh}
  '';
in {
  options.cheetah.sleep = {
    mode = lib.mkOption {
      type = lib.types.enum [ "s2idle" "deep" ];
      default = "s2idle";
      description = "System suspend mode for logind. Deep sleep requires GS201 platform support.";
    };
    wakeOnTouch = lib.mkEnableOption "waking the system with the touchscreen";
    automatic = lib.mkEnableOption "automatic suspend after the panel turns off";
    delaySeconds = lib.mkOption {
      type = lib.types.ints.between 1 3600;
      default = 30;
      description = "Seconds the panel must stay asleep before automatic suspend.";
    };
  };

  config = {
    systemd.sleep.settings.Sleep = {
      AllowSuspend = "yes";
      SuspendState = if deep then "mem" else "freeze";
      AllowHibernation = "no";
      AllowHybridSleep = "no";
      AllowSuspendThenHibernate = "no";
    } // lib.optionalAttrs deep { MemorySleepMode = "deep"; };

    # PSCI alone also advertises deep on older kernels. Require the board
    # coordinator even for an explicit logind request outside the watcher.
    systemd.services.systemd-suspend = lib.mkIf deep {
      unitConfig.AssertPathExists = "/sys/devices/gs201-sleep";
    };
    services.udev.extraRules = ''
      ACTION=="add|bind", SUBSYSTEM=="spi", DRIVER=="synaptics-tcm", TEST=="power/wakeup", ATTR{power/wakeup}="${if cfg.wakeOnTouch then "enabled" else "disabled"}"
    '' + lib.optionalString deep ''
      # The BCM4389 enables PCI PME during firmware loading. The link goes
      # to L2 during SYS_SLEEP and this board has no out-of-band wake driver.
      ACTION=="add", SUBSYSTEM=="net", DRIVERS=="brcmfmac", ATTRS{vendor}=="0x14e4", ATTRS{device}=="0x4441", TEST=="device/power/wakeup", ATTR{device/power/wakeup}="disabled"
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
