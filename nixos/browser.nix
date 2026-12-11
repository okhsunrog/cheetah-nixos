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
  firefox = (pkgs.wrapFirefox.override { ffmpeg_9 = ffmpeg-v4l2; }) pkgs.firefox-unwrapped { };
  mpv = pkgs.mpv.override {
    extraMakeWrapperArgs = [ "--prefix" "LD_LIBRARY_PATH" ":" "${ffmpeg-v4l2.lib}/lib" ];
  };
  mpvConf = pkgs.writeText "mpv.conf" ''
    # the MFC through FFmpeg's V4L2 M2M decoders, frames straight to the compositor (zero-copy)
    hwdec=v4l2m2m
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
