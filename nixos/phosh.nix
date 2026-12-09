# Phosh (GNOME's phone shell on the phoc compositor), with Mesa's Panfrost for the Mali-G710.
{ config, lib, pkgs, omamobile, ... }:

let
  mesaPatches = "${omamobile}/packages/mesa";
  # Only the drivers this phone uses, plus Omamobile's two G710 patches: the model table entry
  # (without it Panfrost/PanVK refuse the GPU) and non-private image BOs on Panthor.
  # Set as the system graphics driver only, so nothing that links Mesa gets rebuilt.
  mesaCheetah = (pkgs.mesa.override {
    galliumDrivers = [ "panfrost" "llvmpipe" ];
    vulkanDrivers = [ "panfrost" "swrast" ];
  }).overrideAttrs (old: {
    # nixpkgs builds Mesa with auto_features=enabled for every driver; with only panfrost and
    # llvmpipe these features have nothing to build on (VA needs radeonsi/nouveau/virgl...), and
    # OpenCL/teflon/codecs only cost build time on the phone. Later -D wins in meson.
    mesonFlags = (old.mesonFlags or [ ]) ++ [
      "-Dgallium-va=disabled"
      "-Dgallium-rusticl=false"
      "-Dteflon=false"
      "-Dintel-rt=disabled"
      "-Damdgpu-virtio=false"
      "-Dvideo-codecs="
      "-Dtools=panfrost"
      "-Dvulkan-layers=device-select,overlay"
    ];
    # Without rusticl there is no libRusticlOpenCL.so for the recipe's rpath fix to patch.
    postFixup = builtins.replaceStrings [ " $opencl/lib/libRusticlOpenCL.so" ] [ "" ] old.postFixup;
    patches = (old.patches or [ ]) ++ [
      "${mesaPatches}/0001-panfrost-add-Mali-G710-to-the-model-table.patch"
      "${mesaPatches}/0002-panfrost-don-t-make-image-BOs-private-on-panthor.patch"
    ];
  });
in
{
  hardware.graphics.enable = true;
  hardware.graphics.package = mesaCheetah;

  services.desktopManager.phosh = {
    enable = true;
    user = "okhsunrog";
    group = "users";
    phocConfig.outputs."DSI-1".scale = 3.5;
  };
  # Display (gs-decon, KMS only) and GPU (panthor, render only) are separate DRM devices, and
  # Mesa's kmsro doesn't know gs-decon: without this wlroots finds no renderer for the KMS
  # device and falls back to pixman (~50 % CPU). Render on panthor, scan out on gs-decon.
  systemd.services.phosh.environment = {
    WLR_RENDER_DRM_DEVICE = "/dev/dri/renderD128";
    WLR_RENDERER = "gles2";
  };

  environment.systemPackages = with pkgs; [
    squeekboard
    gnome-console
    gnome-text-editor
    gnome-calculator
    firefox
    mesa-demos
    vulkan-tools
  ];

  # A development phone without passwords: no lock screen at all (Phosh would ask for the
  # user's password to unlock it). The screen still blanks and wakes. Phosh always starts
  # locked unless run with --unlocked; lock-enabled=false covers locking on idle.
  systemd.user.services."mobi.phosh.Shell" = {
    overrideStrategy = "asDropin";
    serviceConfig.ExecStart = [ "" "${pkgs.phosh}/libexec/phosh --unlocked" ];
  };
  # The on-screen keyboard: nixpkgs pairs phoc 0.54 with stevia 0.59, which needs
  # ext_data_control_manager_v1 that this phoc doesn't offer ("Failed to find all Wayland
  # globals", restart loop). squeekboard serves the same sm.puri.OSK0 interface phosh asks for.
  systemd.user.services."mobi.phosh.OSK" = {
    overrideStrategy = "asDropin";
    serviceConfig.ExecStart = [ "" "${pkgs.squeekboard}/bin/squeekboard" ];
  };
  programs.dconf.profiles.user.databases = [{
    settings."org/gnome/desktop/screensaver".lock-enabled = false;
    # Phosh shows the OSK for text fields only with this on.
    settings."org/gnome/desktop/a11y/applications".screen-keyboard-enabled = true;
  }];

  # BCM4389 Bluetooth (hci0 comes up with btbcm patchram_nowait=1, nixos/hardware.nix).
  hardware.bluetooth.enable = true;

  # Battery level and charging state for Phosh's status bar and gsd-power.
  services.upower.enable = true;

  # Phosh blanks/unblanks on Power (it holds the handle-power-key inhibitor); if it isn't
  # running, a short press must not power the phone off. A long press still does.
  services.logind.settings.Login = {
    HandlePowerKey = "ignore";
    HandlePowerKeyLongPress = "poweroff";
  };
}
