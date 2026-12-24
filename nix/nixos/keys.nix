# Encrypted directories (../../docs/encryption.md): their key opens at boot with a secret from the
# Titan M2, without a PIN. `cheetah-keys init` makes the key; until then nothing here happens.
{ lib, pkgs, cheetah-keys, ... }:

{
  # The UFS controller encrypts, not the CPU. The files are the same either way.
  fileSystems."/".options = [ "inlinecrypt" ];

  environment.systemPackages = [ cheetah-keys ];

  systemd.services.cheetah-keys = {
    description = "Open the encrypted directories";
    unitConfig = {
      DefaultDependencies = false;
      ConditionPathExistsGlob = "/var/lib/cheetah-keys/vault*.json";
    };
    # Before anything that looks for files in them, tmpfiles included.
    after = [ "systemd-remount-fs.service" ];
    before = [ "local-fs.target" "systemd-tmpfiles-setup.service" "shutdown.target" ];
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
