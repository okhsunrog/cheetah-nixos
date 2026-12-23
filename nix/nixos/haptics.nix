# The haptic driver (CS40L26) for applications, through feedbackd (docs/haptics.md). The shell plays
# its own clicks directly and only follows feedbackd's profile.
{ pkgs, ... }:

let
  # Ready effects of the driver: the VibraEffect feedback type for themes and PlayEffect on D-Bus.
  feedbackd = pkgs.feedbackd.overrideAttrs (old: {
    patches = (old.patches or [ ]) ++ [ ../patches/feedbackd/0001-vibra-effects.patch ];
  });

  # feedbackd looks for a device theme by the DT compatible (google,gs201-cheetah). Presses are the
  # stock click at a low level, releases a fainter tick; the default theme buzzes for both.
  effect = name: effect: magnitude: { event-name = name; type = "VibraEffect"; inherit effect magnitude; };
  theme = pkgs.writeTextDir "share/feedbackd/themes/google,gs201-cheetah.json" (builtins.toJSON {
    name = "$device";
    parent-name = "default";
    profiles = [ {
      name = "quiet";
      feedbacks = [
        (effect "button-pressed" "click" 0.45)
        (effect "button-released" "tick" 0.2)
        (effect "key-pressed" "click" 0.45)
        (effect "key-released" "tick" 0.2)
        (effect "window-close" "click" 0.6)
      ];
    } ];
  });
  themes = pkgs.symlinkJoin {
    name = "feedbackd-themes-cheetah";
    paths = [ theme pkgs.feedbackd-device-themes ];
  };
in
{
  programs.feedbackd = { enable = true; package = feedbackd; theme-package = themes; };

  # The waveforms of the stock cs40l26.bin, name:bank:index:ms. The lengths are those of Google's
  # vibrator HAL plus 6 ms for the start, and the click's 17 ms of braking.
  # Before 73-seat-late, which turns uaccess into an ACL.
  services.udev.packages = [ (pkgs.writeTextDir "lib/udev/rules.d/72-cheetah-haptics.rules" ''
    ACTION!="remove", SUBSYSTEM=="input", KERNEL=="event*", ENV{ID_INPUT}=="1", SUBSYSTEMS=="input", ATTRS{name}=="cs40l26_vibra", TAG+="uaccess", ENV{FEEDBACKD_TYPE}="vibra", ENV{FEEDBACKD_VIBRA_EFFECTS}="click:0:2:32 tick:0:9:11 low-tick:0:10:18 thud:0:4:306 spin:0:5:136 quick-rise:0:6:156 slow-rise:0:7:506 quick-fall:0:8:106"
  '') ];
}
