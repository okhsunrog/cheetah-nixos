# Android applications in Wayland windows: two projects side by side, to compare them.
#  - apklayer: Android's native libraries and framework as host processes, dex code on a JVM, its
#    own userspace binder. Runs as the user, needs nothing from the system.
#  - droidloom: a whole Android 17 userspace (ART, system_server) in its own namespaces. Needs binder
#    in the kernel (pkgs/nixos-kernel.config) and a root service.
{ lib, pkgs, cross, apklayer, ... }:

let
  layer = (pkgs.callPackage "${apklayer}/nix/package.nix" { }).overrideAttrs (old: {
    patches = (old.patches or [ ]) ++ [
      ../patches/apklayer/0001-network-security-config-before-oncreate.patch
      ../patches/apklayer/0002-install-confirmation-by-session.patch
      ../patches/apklayer/0003-fortified-fwrite-stream.patch
      ../patches/apklayer/0004-density-before-oncreate.patch
    ];
  });
  loom = pkgs.callPackage ../pkgs/droidloom {
    droidloom-wayland = cross.callPackage ../pkgs/droidloom/wayland.nix { };
  };
in
{
  imports = [ "${apklayer}/nix/nixos-module.nix" ];

  # Both start by hand while they are being tested: no Android in the background after boot.
  programs.apklayer = {
    enable = true;
    package = layer;
    manager = null;
    daemon = false;
    # Settings, the WebView and the content providers: apps look for them (a store
    # opens the "install unknown apps" screen of Settings, and gives up without it).
    systemApps = true;
    # Each app is its own user, with an empty home and its own data. Without it an app can read
    # everything the phone's user can.
    sandbox = { enable = true; users = [ "okhsunrog" ]; };
  };

  # packaging/nixos/module.nix of droidloom, without its NVIDIA part and the automatic start.
  environment.systemPackages = [ loom pkgs.android-tools pkgs.e2fsprogs pkgs.iproute2 pkgs.iptables pkgs.nftables ];
  systemd.packages = [ loom ];
  services.udev.packages = [ loom ];
  systemd.mounts = [ {
    what = "${loom}/lib/droidloom";
    where = "/usr/lib/droidloom";
    type = "none";
    options = "bind,ro";
    wantedBy = [ "local-fs.target" ];
    # A running Android keeps the files it started with.
    mountConfig.LazyUnmount = true;
  } ];
  systemd.tmpfiles.rules = [ "L+ /usr/share/droidloom - - - - ${loom}/share/droidloom" ]
    ++ map (name: "L+ /usr/bin/${name} - - - - ${loom}/bin/${name}")
      [ "droidloom-applications" "droidloom-supervisor" "droidloom-wayland" "droidloomctl" ];
  # It needs the session's compositor, and has nothing to do for root's logins.
  systemd.user.services.apklayer-system-apps = {
    wantedBy = lib.mkForce [ "graphical-session.target" ];
    after = [ "graphical-session.target" ];
    unitConfig.ConditionUser = "!@system";
  };
  systemd.user.services.droidloom = { enableDefaultPath = false; restartIfChanged = false; };
  systemd.services.droidloomd = { path = [ "/run/current-system/sw" ]; restartIfChanged = false; };
}
