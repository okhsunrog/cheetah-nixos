# Chromium with the MFC (s5p-mfc, V4L2 stateful) as its video decoder: nixpkgs builds Chromium on
# aarch64 with use_v4l2_codec; AcceleratedVideoDecoder is off by default without VA-API. VP9 is
# decoded in hardware (tested 90/90 frames, zero-copy); H.264 waits for an s5p-mfc fix, AV1 has
# no decoder: the codec filter extension hides both from YouTube (pkgs/yt-codec-filter).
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
