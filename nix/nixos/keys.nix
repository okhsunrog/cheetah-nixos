# Encrypted directories (../../docs/encryption.md): their keys, the device's and the user's, open at
# boot with secrets from the Titan M2, without a PIN. `cheetah-keys init` makes them; until then
# nothing here happens.
{ lib, pkgs, cheetah-keys, ... }:

{
  # The UFS controller encrypts, not the CPU. The files are the same either way.
  fileSystems."/".options = [ "inlinecrypt" ];

  # Programs leave copies of the user's files there. /var/tmp stays on the disk and is not encrypted:
  # services with a private /tmp make a directory in it, and must start with the keys closed too.
  boot.tmp.useTmpfs = true;

  environment.systemPackages = [ cheetah-keys ];

  systemd.services.cheetah-keys = {
    description = "Open the encrypted directories";
    unitConfig = {
      DefaultDependencies = false;
      ConditionPathExistsGlob = "/var/lib/cheetah-keys/*.json";
    };
    # Before anything that looks for files in them, the journal and tmpfiles included.
    after = [ "systemd-remount-fs.service" ];
    before = [ "local-fs.target" "systemd-journal-flush.service" "systemd-tmpfiles-setup.service" "shutdown.target" ];
    conflicts = [ "shutdown.target" ];
    wantedBy = [ "local-fs.target" ];
    # A new system must not touch keys in use.
    restartIfChanged = false;
    serviceConfig = {
      Type = "oneshot";
      RemainAfterExit = true;
      # The chip's driver, which otherwise comes with the audio DSP (audio.nix), much later. In that
      # script's order.
      ExecStartPre = "-${pkgs.kmod}/bin/modprobe -a trusty_core trusty_log trusty_ipc gsa";
      ExecStart = "${lib.getExe cheetah-keys} unlock";
      TimeoutStartSec = 60;
    };
  };
}
