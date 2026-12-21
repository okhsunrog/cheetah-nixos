# The compositor is unprivileged. Only the local session owner and root
# can call the small board-specific system bus interface.
{ config, lib, pkgs, ... }:
let
  shell = config.services.cheetah-shell;
  policy = pkgs.writeTextDir "share/dbus-1/system.d/org.cheetah.Power1.conf" ''
    <!DOCTYPE busconfig PUBLIC "-//freedesktop//DTD D-BUS Bus Configuration 1.0//EN"
      "http://www.freedesktop.org/standards/dbus/1.0/busconfig.dtd">
    <busconfig>
      <policy context="default">
        <deny send_destination="org.cheetah.Power1"/>
      </policy>
      <policy user="root">
        <allow own="org.cheetah.Power1"/>
        <allow send_destination="org.cheetah.Power1"/>
      </policy>
      <policy user="${shell.user}">
        <allow send_destination="org.cheetah.Power1" send_interface="org.cheetah.Power1"/>
        <allow send_destination="org.cheetah.Power1" send_interface="org.freedesktop.DBus.Introspectable"/>
        <allow send_destination="org.cheetah.Power1" send_interface="org.freedesktop.DBus.Properties"/>
      </policy>
    </busconfig>
  '';
in lib.mkIf shell.enable {
  services.dbus.packages = [ policy ];
  systemd.services.cheetah-powerd = {
    description = "Cheetah power telemetry and charging preferences";
    wantedBy = [ "graphical.target" ];
    wants = [ "power-profiles-daemon.service" ];
    requires = [ "cheetah-qi-auto.service" ];
    after = [ "cheetah-qi-auto.service" "dbus.service" "power-profiles-daemon.service" ];
    serviceConfig = {
      Type = "dbus";
      BusName = "org.cheetah.Power1";
      ExecStart = "${shell.package}/bin/cheetah-powerd";
      Restart = "on-failure";
      RestartSec = 3;
      StateDirectory = "cheetah-powerd";
      StateDirectoryMode = "0700";
      NoNewPrivileges = true;
      ProtectSystem = "strict";
      ProtectHome = true;
      ProtectKernelModules = true;
      ProtectControlGroups = true;
      PrivateDevices = true;
      PrivateTmp = true;
      RestrictAddressFamilies = [ "AF_UNIX" ];
      CapabilityBoundingSet = "";
      UMask = "0077";
    };
  };
}
