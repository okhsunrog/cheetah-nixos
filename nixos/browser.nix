# Chromium with the MFC (s5p-mfc, V4L2 stateful) as its video decoder: nixpkgs builds Chromium on
# aarch64 with use_v4l2_codec; AcceleratedVideoDecoder is off by default without VA-API. VP9 and
# H.264 are decoded in hardware (s5p-mfc fixes 92b1c32b3c, 810b9015ba, 00f815c608: AUD-only
# buffers, VP9 stride, resolution change); AV1 has no decoder: the codec filter extension hides
# it from YouTube (pkgs/yt-codec-filter).
{ pkgs, ... }:

let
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
  environment.systemPackages = [ chromium ];
}
