# Encrypted directories (../../docs/encryption.md): their keys, the device's and the user's, open at
# boot with secrets from the Titan M2, without a PIN. `cheetah-keys init` makes them; until then
# nothing here happens.
{ config, lib, pkgs, cheetah-keys, ... }:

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

  # The lock screen asks here whether a PIN is right: a connection is one question, answered by a
  # process of its own (keys/src/serve.rs). Only the session's user gets in. The Titan M2 makes
  # everybody wait who guesses.
  systemd.sockets.cheetah-keys-pin = {
    description = "PIN of the lock screen";
    wantedBy = [ "sockets.target" ];
    socketConfig = {
      ListenStream = "/run/cheetah-keys/pin.sock";
      SocketUser = config.services.cheetah-shell.user;
      SocketMode = "0600";
      Accept = true;
      MaxConnections = 4;
    };
  };
  systemd.services."cheetah-keys-pin@" = {
    description = "PIN of the lock screen";
    unitConfig.CollectMode = "inactive-or-failed";
    serviceConfig = {
      ExecStart = "${lib.getExe cheetah-keys} serve";
      StandardInput = "socket";
      StandardOutput = "socket";
      StandardError = "journal";
      # Errors only, not a line for every unlocking.
      SyslogLevel = "err";
      LogLevelMax = "notice";
      RuntimeMaxSec = 20;
      ReadWritePaths = [ "/var/lib/cheetah-keys" "/run/cheetah-keys" ];
      ProtectSystem = "strict";
      ProtectHome = "read-only";
      PrivateTmp = true;
      PrivateNetwork = true;
      RestrictAddressFamilies = [ "AF_UNIX" ];
      NoNewPrivileges = true;
      ProtectKernelModules = true;
      ProtectControlGroups = true;
      DevicePolicy = "closed";
      DeviceAllow = [ "/dev/gsc0 rw" ];
    };
  };
}
