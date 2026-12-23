# GPS: the receiver's own engine through cheetah-gnssd (../../gnss). GeoClue reads its NMEA socket
# and gives positions to applications; droidloom reads org.dmail.Location1.
{ config, lib, pkgs, gnssd, ... }:

{
  hardware.firmware = [ (pkgs.callPackage ../pkgs/gnss-firmware.nix { }) ];

  services.geoclue2 = {
    enable = true;
    # Nothing about the surroundings goes to an online service.
    enableWifi = false;
  };
  environment.etc."geoclue/conf.d/90-cheetah-gnss.conf".text = ''
    [network-nmea]
    enable=true
    nmea-socket=/run/cheetah-gnss/nmea.sock
  '';

  services.dbus.packages = [ (pkgs.writeTextDir "share/dbus-1/system.d/org.dmail.conf" ''
    <!DOCTYPE busconfig PUBLIC "-//freedesktop//DTD D-BUS Bus Configuration 1.0//EN"
     "http://www.freedesktop.org/standards/dbus/1.0/busconfig.dtd">
    <busconfig>
      <policy user="root">
        <allow own="org.dmail"/>
        <allow send_destination="org.dmail"/>
      </policy>
      <!-- Where the phone is: only for its user. -->
      <policy user="${config.services.cheetah-shell.user}">
        <allow send_destination="org.dmail"/>
      </policy>
    </busconfig>
  '') ];

  systemd.services.cheetah-gnssd = {
    description = "GPS receiver";
    after = [ "dbus.service" ];
    wantedBy = [ "dev-gnss0.device" ];
    bindsTo = [ "dev-gnss0.device" ];
    serviceConfig = {
      ExecStart = lib.getExe gnssd;
      Restart = "on-failure";
      RestartSec = 5;
      RuntimeDirectory = "cheetah-gnss";
      RuntimeDirectoryMode = "0755";
      NoNewPrivileges = true;
      ProtectSystem = "strict";
      ProtectHome = true;
      PrivateTmp = true;
      PrivateNetwork = true;
      ProtectKernelModules = true;
      ProtectKernelLogs = true;
      ProtectControlGroups = true;
      RestrictAddressFamilies = [ "AF_UNIX" ];
      RestrictSUIDSGID = true;
      LockPersonality = true;
      CapabilityBoundingSet = [ "CAP_CHOWN" "CAP_FOWNER" ];
      DevicePolicy = "closed";
      DeviceAllow = [ "char-gnss rw" ];
    };
  };
  # systemd follows the receiver's device.
  services.udev.extraRules = ''
    SUBSYSTEM=="gnss", TAG+="systemd"
  '';
}
