# NixOS on cheetah, booted by our initramfs (pkgs/initramfs.nix): it mounts the ext4 labelled
# nixos on the `linux` partition and execs /nix/var/nix/profiles/system/init.
# So NixOS builds no initrd and installs no boot loader; boot images come from the flake.
{ config, lib, pkgs, modulesPath, kernel, extraKernelModules ? [ ], ... }:

let
  keys = lib.splitString "\n" (lib.removeSuffix "\n" (builtins.readFile ../keys/authorized_keys));
in
{
  imports = [ ./rootfs-image.nix ./boot-success.nix ./hardware.nix ./phosh.nix ./audio.nix ./sensors.nix ./browser.nix ];

  system.stateVersion = "26.05";
  nixpkgs.hostPlatform = "aarch64-linux";

  # --- Kernel and boot ---
  boot.kernelPackages = pkgs.linuxPackagesFor kernel;
  # Out-of-tree rebuilds of in-tree drivers being worked on (pkgs/kernel-modules.nix), cross-built.
  boot.extraModulePackages = extraKernelModules;
  boot.initrd.enable = false;
  boot.loader.grub.enable = false;
  boot.loader.initScript.enable = false;
  # bootargs live in the DTB (pkgs/boot-images.nix); this only documents what stage 2 sees.
  boot.kernelParams = [ ];
  hardware.enableRedistributableFirmware = false;
  hardware.firmware = [ (pkgs.callPackage ../pkgs/firmware.nix { }) ];
  # The kernel has no FW_LOADER_COMPRESS: keep the files uncompressed.
  hardware.firmwareCompression = "none";
  nixpkgs.config.allowUnfreePredicate = pkg:
    builtins.elem (lib.getName pkg) [ "linux-firmware" "cheetah-vendor-firmware-cp4a.tar" "cheetah-sensor-registry-cp4a.tar" ];
  # gs-decon takes the panel over from simpledrm and draws nothing until a KMS client commits;
  # fbdev=1 gives it the text console (Omamobile leaves it off: Plymouth/Hyprland start at once).
  boot.extraModprobeConfig = ''
    options gs_decon fbdev=1
  '';
  # The panel's backlight refuses writes from systemd-backlight (EPERM); nothing to restore.
  systemd.suppressedSystemUnits = [
    "systemd-backlight@.service"
    # loadkeys gets EIO once Phosh holds tty1 in graphics mode; no text console keymap needed.
    "systemd-vconsole-setup.service"
  ];

  fileSystems."/" = {
    device = "/dev/disk/by-label/nixos";
    fsType = "ext4";
    options = [ "relatime" ];
  };

  # --- Access: the initramfs's USB gadget (NCM usb0 + ACM ttyGS0) survives switch_root ---
  networking.hostName = "cheetah";
  networking.useNetworkd = true;
  networking.useDHCP = false;
  systemd.network.networks."10-usb0" = {
    matchConfig.Name = "usb0";
    address = [ "172.16.42.1/24" ];
    # Internet through the laptop only when nothing better is up (Wi-Fi via NetworkManager has
    # metric 600).
    routes = [ { Gateway = "172.16.42.2"; Metric = 2000; } ];
    dns = [ "1.1.1.1" "9.9.9.9" ];
    # The host forwards through its VPN (floppa0, MTU 1280) and PMTU discovery doesn't make it back:
    # anything bigger than 1280 is dropped silently (TLS to cache.nixos.org hung).
    linkConfig.MTUBytes = "1280";
    linkConfig.RequiredForOnline = "no";
  };
  networking.firewall.enable = false;

  services.openssh = {
    enable = true;
    settings.PermitRootLogin = "prohibit-password";
    settings.PasswordAuthentication = false;
  };
  users.users.root.openssh.authorizedKeys.keys = keys;
  users.users.okhsunrog = {
    isNormalUser = true;
    extraGroups = [ "wheel" "video" "input" "dialout" ];
    openssh.authorizedKeys.keys = keys;
  };
  security.sudo.wheelNeedsPassword = false;
  # No passwords on this development phone: polkit allows the owner everything without asking
  # (NetworkManager's "modify system settings" prompt for Wi-Fi asked for a password that doesn't
  # exist), as sudo does.
  security.polkit.extraConfig = ''
    polkit.addRule(function(action, subject) {
      if (subject.user == "okhsunrog") return polkit.Result.YES;
    });
  '';

  systemd.services."serial-getty@ttyGS0" = {
    enable = true;
    wantedBy = [ "getty.target" ];
  };

  # The initramfs's persistent-development handover writes this marker before it switches root
  # and holds the next boot in its RAM rescue if the marker is still there. Clear it once sshd
  # is up, i.e. once we can reach the phone. (The old path is Omamobile's init's.)
  systemd.services.cheetah-boot-ok = {
    description = "Clear the initramfs boot-pending marker once SSH is up";
    wantedBy = [ "multi-user.target" ];
    after = [ "sshd.service" "network.target" ];
    requires = [ "sshd.service" ];
    serviceConfig.Type = "oneshot";
    script = "rm -f /var/lib/cheetah/boot-pending /var/lib/omamobile/root-boot-pending";
  };

  # --- Base system ---
  time.timeZone = "Europe/Moscow";
  nix.settings.experimental-features = [ "nix-command" "flakes" ];
  nix.settings.trusted-users = [ "root" "@wheel" ];
  documentation.enable = false;
  services.logrotate.enable = false;
  # The hardware watchdog and suspend are Omamobile's later work; keep them out of the first boots.
  systemd.sleep.settings.Sleep = {
    AllowSuspend = "no";
    AllowHibernation = "no";
  };
  environment.systemPackages = with pkgs; [
    vim htop usbutils pciutils i2c-tools evtest dtc e2fsprogs file lsof strace tmux git
    zellij rio.terminfo
    # debugging and measuring on the phone itself
    binutils psmisc jq grim wl-clipboard iw sqlite ripgrep powertop stress-ng bc libinput
    (python3.withPackages (p: [ p.numpy ]))
  ];

  # Swap in compressed RAM only (no swap on the UFS). The sysctls are the usual ones for zram:
  # compressing is cheaper than dropping file cache, and readahead from it only costs.
  zramSwap = { enable = true; algorithm = "zstd"; memoryPercent = 50; };
  boot.kernel.sysctl = { "vm.swappiness" = 100; "vm.page-cluster" = 0; };
}
