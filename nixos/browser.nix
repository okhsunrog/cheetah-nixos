# Chromium with the MFC (s5p-mfc, V4L2 stateful) as its video decoder: nixpkgs builds Chromium on
# aarch64 with use_v4l2_codec; AcceleratedVideoDecoder is off by default without VA-API. H.264 is
# decoded in hardware (s5p-mfc skips the AUD-only buffers Chromium sends first); VP9 is wrong at
# widths not a multiple of 64 and AV1 has no decoder: the codec filter extension hides both from
# YouTube (pkgs/yt-codec-filter).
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
