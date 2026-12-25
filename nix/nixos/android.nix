# Android applications in Wayland windows, with droidloom: a whole Android 17 userspace (ART,
# system_server) in its own namespaces. Needs binder in the kernel (pkgs/nixos-kernel.config) and a
# root service. Why not apklayer: docs/android-apps.md.
{ pkgs, cross, ... }:

let
  loom = pkgs.callPackage ../pkgs/droidloom {
    droidloom-wayland = cross.callPackage ../pkgs/droidloom/wayland.nix { };
  };
in
{
  # packaging/nixos/module.nix of droidloom, without its NVIDIA part and the automatic start: no
  # Android in the background after boot while it is being tested.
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
  systemd.user.services.droidloom = { enableDefaultPath = false; restartIfChanged = false; };
  # Only wanted by droidloom upstream: without Android, also after a failed start of it, it asks for
  # the list of applications every two seconds and logs each refusal.
  systemd.user.services.droidloom-applications = {
    overrideStrategy = "asDropin";
    bindsTo = [ "droidloom.service" ];
  };
  systemd.services.droidloomd = { path = [ "/run/current-system/sw" ]; restartIfChanged = false; };
}
