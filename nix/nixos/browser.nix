# Chromium with the MFC (s5p-mfc, V4L2 stateful) as its video decoder: nixpkgs builds Chromium on
# aarch64 with use_v4l2_codec; AcceleratedVideoDecoder is off by default without VA-API. VP9 and
# H.264 are decoded in hardware (s5p-mfc fixes 92b1c32b3c, 810b9015ba, 00f815c608: AUD-only
# buffers, VP9 stride, resolution change); AV1 has no decoder: the codec filter extension hides
# it from YouTube (pkgs/yt-codec-filter).
# Firefox and mpv use the MFC through FFmpeg with the v4l2-drmprime patches (pkgs/ffmpeg-v4l2.nix:
# zero-copy DRM PRIME frames; tested H.264 and HEVC in Firefox 161, H.264/HEVC/VP9 in mpv). Only
# Firefox's wrapper is rebuilt; VP9 in Firefox stays software (its bundled FFmpeg is tried first).
{ lib, pkgs, ... }:

let
  ffmpeg-v4l2 = pkgs.callPackage ../pkgs/ffmpeg-v4l2.nix { };
  # Desktop Firefox reserves a 500 CSS px window even when its controls fit
  # on the 411 dp panel. Set the two chrome width tokens in the phone build.
  # Keep ordinary Firefox profiles, policies, extensions and Gecko binaries.
  phoneBrowserChrome = pkgs.runCommand "firefox-phone-browser-omni.ja" {
    nativeBuildInputs = [ pkgs.zip pkgs.unzip ];
  } ''
    # Mozilla puts its ZIP directory first. Normalize the index before
    # replacing one stylesheet; zip -FF copies the existing compressed data.
    cp ${pkgs.firefox-unwrapped}/lib/firefox/browser/omni.ja original.zip
    zip -FF original.zip --out browser.zip > /dev/null
    css=chrome/browser/skin/classic/browser/browser-shared.css
    mkdir -p "$(dirname "$css")"
    unzip -p browser.zip "$css" > "$css"
    grep -q -- '--window-min-width:' "$css"
    cat >> "$css" <<'CSS'
    @media (max-width: 720px) {
      :root {
        --window-min-width: 320px !important;
        --urlbar-container-min-width: 140px !important;
      }
    }
CSS
    # The new tab page keeps an empty column of 150 px on each side.
    newtab=chrome/browser/builtin-addons/newtab/data/css/activity-stream.css
    mkdir -p "$(dirname "$newtab")"
    unzip -p browser.zip "$newtab" > "$newtab"
    grep -q -- '--side-col-width:' "$newtab"
    cat >> "$newtab" <<'CSS'
    @media (max-width: 720px) {
      .nova-enabled.container {
        grid-template-columns: 0 minmax(0, 1fr) 0;
        column-gap: 0;
        padding-inline: 12px;
      }
      .nova-enabled :is(.sidebar-inline-start, .sidebar-inline-end) { display: none; }
      .nova-enabled .top-sites-list { grid-template-columns: repeat(3, auto); }
    }
CSS
    zip -q -X browser.zip "$css" "$newtab"
    unzip -tq browser.zip
    mv browser.zip "$out"
  '';
  firefox = ((pkgs.wrapFirefox.override { ffmpeg_9 = ffmpeg-v4l2; }) pkgs.firefox-unwrapped {
    # A file dialog that fits the screen (desktop.nix).
    extraPrefs = ''
      defaultPref("widget.use-xdg-desktop-portal.file-picker", 1);
    '';
  }).overrideAttrs (old: {
    buildCommand = old.buildCommand + ''
      rm "$out/lib/firefox/browser/omni.ja"
      cp ${phoneBrowserChrome} "$out/lib/firefox/browser/omni.ja"
    '';
  });
  # mpv pairs a decoder with an output by FFmpeg's device type, and has none for v4l2request:
  # mpv PR 14690 (open, by mpv's hwdec maintainer) adds it. Built against our FFmpeg for the enum.
  mpvCommit = rev: hash: pkgs.fetchpatch {
    url = "https://github.com/mpv-player/mpv/commit/${rev}.patch";
    inherit hash;
  };
  mpv = pkgs.mpv.override {
    # The shell's media card and the keys of headphones reach it over MPRIS.
    scripts = [ pkgs.mpvScripts.mpris ];
    mpv-unwrapped = (pkgs.mpv-unwrapped.override { ffmpeg = ffmpeg-v4l2; }).overrideAttrs (old: {
      patches = (old.patches or [ ]) ++ [
        (mpvCommit "1800573999b29a145de3eb303a0b51d840a6b3de" "sha256-3Ov78qB+37/UWGaWrlHmZt4Bxj9YDxb1DkW4cEw2+EU=")
        (mpvCommit "beb3771179b45096702c0b15704bf5b0ca5f9d61" "sha256-z/R+G1FRyRjN99uB7DRfda1rQWR6lVMO8/cVo0DVmqU=")
      ];
      mesonFlags = old.mesonFlags ++ [ (lib.mesonEnable "v4l2request" true) ];
    });
  };
  mpvConf = pkgs.writeText "mpv.conf" ''
    # the MFC through FFmpeg's V4L2 M2M decoders and BigOcean (AV1) through the V4L2 Request API,
    # frames straight to the compositor (zero-copy)
    hwdec=v4l2m2m,v4l2request
    vo=dmabuf-wayland
  '';
  codecFilter = pkgs.runCommand "yt-codec-filter" { } ''
    mkdir -p $out && cp ${../pkgs/yt-codec-filter}/* $out/
  '';
  chromium = pkgs.chromium.override {
    commandLineArgs = [
      "--ozone-platform=wayland"
      # one list: of several --enable-features the last one wins
      "--enable-features=AcceleratedVideoDecoder,WaylandWindowDecorations"
      "--load-extension=${codecFilter}"
    ];
  };
in
{
  environment.systemPackages = [ chromium firefox mpv ffmpeg-v4l2.bin ];
  environment.etc."mpv/mpv.conf".source = mpvConf;

}
