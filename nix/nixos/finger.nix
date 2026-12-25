# The fingerprint sensor under the panel (../../docs/fingerprint.md): Google's programs in a chroot of their own, which talk to
# the sensor's application in Trusty. The secure world owns the sensor, no picture of a finger ever reaches Linux.
{ config, lib, pkgs, buildPkgs, omamobile, cheetah-finger, ... }:

let
  # Its two programs are for Android's C library and come from the build machine. The runner's shebangs are the phone's.
  laptop = import buildPkgs.path { inherit (buildPkgs.stdenv.hostPlatform) system; inherit (config.nixpkgs) config; };
  onLaptop = laptop.callPackage ../pkgs/fingerprint { inherit omamobile; };
  fingerprint = pkgs.callPackage ../pkgs/fingerprint {
    inherit omamobile;
    prebuilt = { inherit (onLaptop) programs; };
  };
in
{
  options.cheetah.finger.stage = lib.mkOption {
    type = lib.types.nullOr (lib.types.enum [ "storage" "apploader" "keys" "hal" "bridge" ]);
    default = null;
    description = "How far to start at boot; null leaves it to `systemctl start cheetah-finger-hal`.";
  };

  config = {
    cheetah.boot.dtbOverlays = lib.mkAfter [ "fingerprint-sensor" ];

    # The panel draws the bright circle that the sensor sees by. Only root can ask for it.
    boot.extraModprobeConfig = "options panel_samsung_s6e3hc4 allow_lhbm=1";
    boot.blacklistedKernelModules = [ "sg" "goodix_fp" ];

    environment.systemPackages = [ cheetah-finger fingerprint.runner ];

    systemd.services.cheetah-finger-hal = {
      description = "Fingerprint sensor (Google's programs and the bridge to them)";
      # Trusty's drivers come with the audio DSP.
      after = [ "omamobile-aoc.service" "cheetah-keys.service" ];
      wantedBy = lib.optional (config.cheetah.finger.stage != null) "multi-user.target";
      # Trusty keeps the state of its storage for the whole boot. A second start of the proxy in one boot can halt it, and with
      # it sound and sensors: never restart, not even for an update. The runner refuses too.
      restartIfChanged = false;
      stopIfChanged = false;
      path = [ cheetah-finger ] ++ (with pkgs; [ bash coreutils diffutils e2fsprogs gawk gnugrep gnused kmod systemd util-linux ]);
      serviceConfig = {
        # The nodes of SCSI generic reach past every guard of the partitions. Only that of the RPMB stays.
        ExecStartPre = pkgs.writeShellScript "finger-nodes" ''
          modprobe -a goodix_fp sg; udevadm settle -t 5
          for d in /sys/class/scsi_generic/sg*; do
            case $(basename "$(readlink -f "$d/device")") in *:49476) ;; *) rm -f "/dev/$(basename "$d")" ;; esac
          done
        '';
        ExecStart = "${fingerprint.runner}/bin/cheetah-finger-hal start ${if config.cheetah.finger.stage == null then "bridge" else config.cheetah.finger.stage}";
        # The runner stops its children in order, the storage proxy last.
        KillMode = "mixed";
        TimeoutStopSec = 30;
        Restart = "no";
      };
    };
  };
}
