# Phosh (GNOME's phone shell on the phoc compositor), with Mesa's Panfrost for the Mali-G710.
{ config, lib, pkgs, omamobile, ... }:

let
  # gmobile knows display panels (rounded corners, cutouts) only from its built-in resources,
  # keyed by the DT compatible. Add the Pixel 7 Pro: from stock's framework overlay
  # (config_mainBuiltInDisplayCutout "M 677,72 a 43,43 ... @left", corner radius ~120 px in
  # config_mainDisplayShape), physical size from DRM (71x155 mm).
  gmobileCheetah = prev: prev.gmobile.overrideAttrs (old: {
    postPatch = (old.postPatch or "") + ''
      cp ${../data/cheetah-panel.json} "data/devices/display-panels/google,gs201-cheetah.json"
      sed -i 's|<file preprocess="json-stripblanks">devices/display-panels/google,gs101-bluejay.json</file>|&\n    <file preprocess="json-stripblanks">devices/display-panels/google,gs201-cheetah.json</file>|' data/gmobile.gresources.xml
      grep -q gs201-cheetah data/gmobile.gresources.xml
    '';
  });

  sessionPath = "/run/wrappers/bin:/etc/profiles/per-user/okhsunrog/bin:/run/current-system/sw/bin";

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
  nixpkgs.overlays = [ (final: prev: {
    gmobile = gmobileCheetah prev;
    # phosh asks phoc for an app's launch token with serial 0 after a touch; wlroots answers
    # with a token it will not accept, phoc never reports the app as started, and phosh keeps
    # its launch splash up until a 5 s timeout. phoc's own wlroots keeps such a token.
    phoc = prev.phoc.overrideAttrs (old: {
      wlroots = old.wlroots.overrideAttrs (o: {
        patches = (o.patches or [ ])
          ++ [ ../patches/wlroots/0001-xdg-activation-keep-token-with-unknown-serial.patch ];
      });
    });
  }) ];

  hardware.graphics.enable = true;
  hardware.graphics.package = mesaCheetah;

  services.desktopManager.phosh = {
    enable = true;
    user = "okhsunrog";
    group = "users";
    phocConfig.outputs."DSI-1".scale = 3.5;
  };
  # Display (gs-decon, KMS only) and GPU (panthor, render only) are separate DRM devices.
  # wlroots renders through the KMS device's render node, and gs-decon has none, so without
  # this it falls back to pixman (~50 % CPU). Mesa itself pairs them fine: GBM/EGL on
  # /dev/dri/card2 gives "Mali-G710 MC7 (Panfrost)" through its kmsro fallback (Mesa 26.3),
  # so compositors that render through GBM on the primary node (KWin, Mutter) need nothing.
  systemd.services.phosh.environment = {
    WLR_RENDER_DRM_DEVICE = "/dev/dri/renderD128";
    WLR_RENDERER = "gles2";
  };

  environment.systemPackages = with pkgs; [
    squeekboard
    gnome-console
    gnome-text-editor
    gnome-calculator
    epiphany          # GNOME Web: the adaptive browser Phosh users usually run
    xdg-user-dirs     # ~/Pictures etc. (Phosh saves screenshots to Pictures/Screenshots)
    mesa-demos
    vulkan-tools
    glmark2
    vkmark
    v4l-utils
    gst_all_1.gstreamer gst_all_1.gst-plugins-base gst_all_1.gst-plugins-good
  ];

  # A development phone without passwords: no lock screen at all (Phosh would ask for the
  # user's password to unlock it). The screen still blanks and wakes. Phosh always starts
  # locked unless run with --unlocked; lock-enabled=false covers locking on idle.
  systemd.user.services."mobi.phosh.Shell" = {
    overrideStrategy = "asDropin";
    # NixOS gives every unit it writes, drop-ins too, its minimal default PATH (coreutils, grep,
    # sed, systemd). GIO drops every app whose Exec isn't found in PATH, so Phosh showed only apps
    # with an absolute Exec (Extensions) and couldn't start Settings from the quick settings.
    environment.PATH = lib.mkForce sessionPath;
    serviceConfig.ExecStart = [ "" "${pkgs.phosh}/libexec/phosh --unlocked" ];
  };
  # The on-screen keyboard: nixpkgs pairs phoc 0.54 with stevia 0.59, which needs
  # ext_data_control_manager_v1 that this phoc doesn't offer ("Failed to find all Wayland
  # globals", restart loop). squeekboard serves the same sm.puri.OSK0 interface phosh asks for.
  systemd.user.services."mobi.phosh.OSK" = {
    overrideStrategy = "asDropin";
    environment.PATH = lib.mkForce sessionPath;
    serviceConfig.ExecStart = [ "" "${pkgs.squeekboard}/bin/squeekboard" ];
  };
  programs.dconf.profiles.user.databases = [{
    settings."org/gnome/desktop/screensaver".lock-enabled = false;
    # Development phone on the desk: never blank or sleep on idle (the power key still blanks).
    settings."org/gnome/desktop/session".idle-delay = lib.gvariant.mkUint32 0;
    settings."org/gnome/settings-daemon/plugins/power".sleep-inactive-ac-type = "nothing";
    settings."org/gnome/settings-daemon/plugins/power".sleep-inactive-battery-type = "nothing";
    settings."org/gnome/settings-daemon/plugins/power".idle-dim = false;
    # Desktop apps (Chromium, Firefox) have a minimum width above the screen's 411 logical px:
    # phoc shrinks windows that don't fit instead of letting them run off the right edge.
    settings."sm/puri/phoc".scale-to-fit = true;
    # Phosh shows the OSK for text fields only with this on.
    settings."org/gnome/desktop/a11y/applications".screen-keyboard-enabled = true;
    # Show every app in the grid, not only the ones tagged X-Purism-FormFactor=Mobile.
    settings."sm/puri/phosh".app-filter-mode = lib.gvariant.mkEmptyArray lib.gvariant.type.string;
    settings."sm/puri/phosh".favorites = [
      "firefox.desktop" "org.gnome.Console.desktop" "org.gnome.TextEditor.desktop"
      "org.gnome.Calculator.desktop" "org.gnome.Settings.desktop"
    ];
  }];

  # BCM4389 Bluetooth (hci0 comes up with btbcm patchram_nowait=1, nixos/hardware.nix).
  hardware.bluetooth.enable = true;

  # No passwords on this phone: Phosh's lock screen (from the quick settings button) unlocks with
  # any input. Without this the user, who has no password, could only unlock over SSH
  # (`loginctl unlock-sessions`).
  security.pam.services.phosh.text = ''
    auth     sufficient pam_permit.so
    account  sufficient pam_permit.so
    password required   pam_deny.so
    session  required   pam_permit.so
  '';

  # Battery level and charging state for Phosh's status bar and gsd-power.
  services.upower.enable = true;

  # Phosh blanks/unblanks on Power (it holds the handle-power-key inhibitor); if it isn't
  # running, a short press must not power the phone off. A long press still does.
  services.logind.settings.Login = {
    IdleAction = "ignore";
    HandlePowerKey = "ignore";
    HandlePowerKeyLongPress = "poweroff";
  };
}
