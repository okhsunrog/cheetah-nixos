# The phone's other system, stock Android on slot A (../../docs/two-systems.md). Settings of the shell starts the service.
# Android gives the choice back at its start (../../android/ksu-two-systems), so this is a visit and not a move.
{ config, lib, cheetah-slot, ... }:

{
  environment.systemPackages = [ cheetah-slot ];

  systemd.services.cheetah-other-system = {
    description = "Restart into the phone's other system";
    unitConfig.ConditionPathExists = "/proc/bootconfig";
    restartIfChanged = false;
    serviceConfig = {
      Type = "oneshot";
      ExecStart = "${lib.getExe cheetah-slot} next other";
      # Only if both of its writes have been read back.
      ExecStartPost = "${config.systemd.package}/bin/systemctl --no-block reboot";
    };
  };

  security.polkit.extraConfig = ''
    polkit.addRule(function(action, subject) {
      if (action.id == "org.freedesktop.systemd1.manage-units" &&
          action.lookup("unit") == "cheetah-other-system.service" && action.lookup("verb") == "start" &&
          subject.user == "${config.services.cheetah-shell.user}")
        return polkit.Result.YES;
    });
  '';
}
