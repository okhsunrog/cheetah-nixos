# Floppa VPN (the owner's client): the socket-activated tunnel service and the Tauri GUI, both
# built for aarch64 with this system's pkgs through the constructors its flake exports.
{ pkgs, floppa-vpn, ... }:
{
  # Its packages (and the unwrapped ones inside them) declare x86_64-linux only, which is all
  # they were tried on. Until that repo lists aarch64-linux, nothing narrower than this works.
  nixpkgs.config.allowUnsupportedSystem = true;

  # Its autostart unit wants network-online.target. networkd only has usb0 here (Wi-Fi is
  # NetworkManager's), and waiting for it fails after 2 min whenever the cable is out.
  systemd.network.wait-online.enable = false;

  services.floppa-vpn = {
    enable = true;
    autostart = true;
    users = [ "okhsunrog" ];
    guiPackage = floppa-vpn.lib.mkClient { inherit pkgs; };
  };
}
