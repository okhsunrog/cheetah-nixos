# ext4 root image for the `linux` partition (label omamobile-root, as the initramfs wants).
# The system profile is created inside the image, since the initramfs execs
# /nix/var/nix/profiles/system/init directly; the Nix database is loaded on first boot.
{ config, lib, pkgs, modulesPath, ... }:

let
  toplevel = config.system.build.toplevel;
in
{
  system.build.cheetahRootfs = pkgs.callPackage "${modulesPath}/../lib/make-ext4-fs.nix" {
    storePaths = [ toplevel ];
    volumeLabel = "omamobile-root";
    compressImage = false;
    populateImageCommands = ''
      mkdir -p ./files/nix/var/nix/profiles ./files/var/lib/omamobile ./files/etc
      ln -s ${toplevel} ./files/nix/var/nix/profiles/system-1-link
      ln -s system-1-link ./files/nix/var/nix/profiles/system
      touch ./files/etc/NIXOS
    '';
  };

  # First boot: register the store paths that came in the image.
  boot.postBootCommands = ''
    if [ -f /nix-path-registration ]; then
      ${config.nix.package.out}/bin/nix-store --load-db < /nix-path-registration
      rm -f /nix-path-registration
    fi
  '';
}
