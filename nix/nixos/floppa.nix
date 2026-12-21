# Floppa VPN (the owner's client): the socket-activated tunnel service and the Tauri GUI.
# Cross-built on the laptop like the shell and km003c-slint: the compiler and build scripts run
# there, while the libraries and tools (runtime = this system's pkgs) are the phone's own cached
# store paths. Built on the phone they took tens of minutes per update.
{ pkgs, cross, floppa-vpn, ... }:
{
  # Its autostart unit wants network-online.target. networkd only has usb0 here (Wi-Fi is
  # NetworkManager's), and waiting for it fails after 2 min whenever the cable is out.
  systemd.network.wait-online.enable = false;

  services.floppa-vpn = {
    enable = true;
    package = floppa-vpn.lib.mkCli { pkgs = cross; runtime = pkgs; };
    autostart = true;
    users = [ "okhsunrog" ];
    # The pinned client predates gui-settings.json. Set the Tauri window
    # hint at creation so GTK never allocates a client-side title bar.
    # Only the phone GUI changes. Keep the existing dependency artifacts.
    guiPackage = (floppa-vpn.lib.mkClient { pkgs = cross; runtime = pkgs; }).override (old: {
      src = cross.applyPatches {
        name = "floppa-phone-source";
        inherit (old) src;
        postPatch = ''
          substituteInPlace floppa-client/src-tauri/tauri.conf.json5 \
            --replace-fail 'fullscreen: false,' 'fullscreen: false, decorations: false,'
        '';
      };
    });
  };
}
