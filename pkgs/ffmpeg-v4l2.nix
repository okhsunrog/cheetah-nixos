# FFmpeg 9 with the v4l2-drmprime patches, so the V4L2 M2M decoders (h264/hevc/vp9_v4l2m2m on the
# MFC, s5p-mfc) can output DRM PRIME (dmabuf) frames: Firefox's V4L2 decode path requires them
# (Mozilla bug 1852765), mpv's --hwdec=drm-copy/drm and `ffmpeg -hwaccel drm` use them.
#
# Patches from LibreELEC.tv (commit below), the set it applies to its Samsung (Exynos, s5p-mfc)
# project on FFmpeg 9.0.x; all three apply cleanly to nixpkgs' 9.0.2:
#  - v4l2-drmprime/0001: Lukas Rusak's drmprime series (9 commits; rebased onto 9.0.2 in
#    LibreELEC PR 11896). Only libavcodec/v4l2_* and configure change: the public ABI is
#    upstream's, so the libraries can stand in for nixpkgs' ffmpeg_9 at run time.
#  - v4l2-exynos/0001: skip the decoder for H.264 profiles it does not report (no-op until
#    s5p-mfc reports V4L2_CID_MPEG_VIDEO_H264_PROFILE on the decoder).
#  - v4l2-exynos/0002: requeue the empty capture buffer after a drain (stalls after seeks on MFC).
#
# Same variant as nixpkgs' ffmpeg_9 ("small"), the one Firefox's wrapper puts on its library
# path; only FFmpeg itself is rebuilt.
{ lib, fetchurl, ffmpeg_9 }:

let
  rev = "e5bcf0982d66f82e8ce08b1626993810268c8a57";
  le = path: hash: fetchurl {
    name = "libreelec-ffmpeg-" + baseNameOf path;
    url = "https://raw.githubusercontent.com/LibreELEC/LibreELEC.tv/${rev}/packages/multimedia/ffmpeg/patches/${path}";
    inherit hash;
  };
in
ffmpeg_9.overrideAttrs (old: {
  pname = old.pname + "-v4l2";
  patches = (old.patches or [ ]) ++ [
    (le "v4l2-drmprime/0001-v4l2-drmprime.patch"
      "sha256-NAbLTsoaovRNYhAqmaOT4TVFvZKmS9lam00g+67at64=")
    (le "v4l2-exynos/0001-avcodec-v4l2_m2m-check-the-H.264-profile-supported-by-the-decoder.patch"
      "sha256-TZCErnUcxCFFTUGL22GPNhLOXZZ4kQu4sOmy95f9bL8=")
    (le "v4l2-exynos/0002-libavcodec-v4l2m2m-queue-the-empty-capture-buffer-again-after-a-drain.patch"
      "sha256-7YEnvQl52mH1vrAhoQg/g8/BzG4Dfk7LLDC7VMagsGg=")
  ];
  # FATE takes longer on the phone than the build; the patches only touch the v4l2m2m wrapper,
  # which FATE does not exercise.
  doCheck = false;
})
