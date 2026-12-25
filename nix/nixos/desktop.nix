# What an ordinary phone has beside its shell: programs for files, and defaults for applications.
{ lib, pkgs, ... }:

let
  # Entries of other packages that are of no use among a phone's applications.
  hidden = ids: pkgs.runCommand "hidden-applications" { } (lib.concatMapStrings (id: ''
    mkdir -p $out/share/applications
    printf '[Desktop Entry]\nType=Application\nName=${id}\nNoDisplay=true\n' > $out/share/applications/${id}.desktop
  '') ids);
in
{
  environment.systemPackages = with pkgs; [
    nautilus # files
    loupe # pictures
    papers # PDF
    amberol # music
    gnome-clocks # alarms ring while the phone is awake only
    (lib.hiPrio (hidden [ "org.freedesktop.IBus.Setup" "qv4l2" "qvidcap" "rygel-preferences" ]))
  ];
  xdg.mime.defaultApplications =
    lib.genAttrs [ "image/jpeg" "image/png" "image/webp" "image/gif" "image/heic" "image/avif" "image/svg+xml" ] (_: "org.gnome.Loupe.desktop")
    // lib.genAttrs [ "audio/flac" "audio/mpeg" "audio/mp4" "audio/ogg" "audio/opus" "audio/x-opus+ogg" "audio/x-vorbis+ogg" "audio/x-wav" "audio/aac" ] (_: "io.bassi.Amberol.desktop")
    // lib.genAttrs [ "video/mp4" "video/webm" "video/x-matroska" "video/quicktime" "video/mpeg" ] (_: "mpv.desktop")
    // {
      "application/pdf" = "org.gnome.Papers.desktop";
      "inode/directory" = "org.gnome.Nautilus.desktop";
      "text/plain" = "org.gnome.TextEditor.desktop";
    };

  # The shell is dark. Applications, Android's too, ask the portal, which has it from here.
  programs.dconf.profiles.user.databases = [ {
    settings."org/gnome/desktop/interface".color-scheme = "prefer-dark";
  } ];
  # GTK 3, and with it Firefox, does not ask.
  environment.etc."xdg/gtk-3.0/settings.ini".text = ''
    [Settings]
    gtk-application-prefer-dark-theme=1
  '';
  # GTK's own file dialog is wider than the screen; Phosh's is made for one.
  xdg.portal.config.cheetah."org.freedesktop.impl.portal.FileChooser" = [ "phosh" ];

  # For applications in Russian: LANG stays English.
  i18n.extraLocales = [ "ru_RU.UTF-8/UTF-8" ];

  # The flashlight of the shade is the group's (udev rules of feedbackd).
  users.users.okhsunrog.extraGroups = [ "feedbackd" ];
}
