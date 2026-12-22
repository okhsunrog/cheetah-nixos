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
#  - patches/ffmpeg-v4l2/0001 (ours): keep timestamps when the caller sets no time base.
#  - patches/ffmpeg-v4l2/0002 (ours): reopen the decoder when flushed after a drain if the driver
#    lacks V4L2_DEC_CMD_START (s5p-mfc without the linux-media "s5p-mfc-seek" series).
#  - patches/ffmpeg-v4l2/0003 (ours): after a flush, drop the frames of packets queued before it.
#  - v4l2-request/0001: Jonas Karlman's V4L2 Request API hwaccels, for the stateless AV1 decoder
#    (BigOcean). Adds the hwdevice type v4l2request at the end of the enum.
#  - patches/ffmpeg-v4l2/0004 (ours): AV1 streams with several tiles.
#
# The MFC decoder lists NV12M first, but FFmpeg maps AV NV12 to single-plane V4L2 NV12, so the
# frames are one dmabuf object (Y at 0, UV at bytesperline * 16-aligned height): the layout
# Firefox's importer assumes (it ignores a second object, NV12M would come out garbled).
#
# Same variant as nixpkgs' ffmpeg_9 ("small"), the one Firefox's wrapper puts on its library
# path; only FFmpeg itself is rebuilt.
{ lib, fetchurl, ffmpeg_9, udev }:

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
    # Ours: Firefox sets no time base on its V4L2 decoder, which turned every output pts into
    # AV_NOPTS_VALUE (Firefox then shows none of the frames). Raspberry Pi's fork avoids this
    # with its own pts tracking.
    ../patches/ffmpeg-v4l2/0001-v4l2m2m-pass-pts-through-without-a-time-base.patch
    # Ours: s5p-mfc has no V4L2_DEC_CMD_START, so after a drain (end of stream) it never decodes
    # again: looping/replaying stalled. Reopen the decoder in that case.
    ../patches/ffmpeg-v4l2/0002-v4l2m2m-reopen-the-decoder-after-a-drain-without-DEC_CMD_START.patch
    # Ours: after a seek the MFC still returns frames of the old position; Firefox then froze
    # ~3 s after a backward seek. Drop frames of packets queued before the flush.
    ../patches/ffmpeg-v4l2/0003-v4l2m2m-drop-frames-decoded-before-a-flush.patch
    (le "v4l2-request/0001-v4l2-request.patch"
      "sha256-r9BMICwnCBw1XY00tYpSxBQd4mQzAH4n7W4NIJPRDTw=")
    # Ours: mi_col_starts/mi_row_starts were in superblocks, and each tile group moved the tiles of
    # the ones before it: such streams gave wrong frames or none.
    ../patches/ffmpeg-v4l2/0004-v4l2_request_av1-fix-streams-with-several-tiles.patch
  ];
  buildInputs = (old.buildInputs or [ ]) ++ [ udev ];
  configureFlags = (old.configureFlags or [ ]) ++ [ "--enable-libudev" "--enable-v4l2-request" ];
  # FATE takes longer on the phone than the build; the patches only touch the v4l2m2m wrapper,
  # which FATE does not exercise.
  doCheck = false;
})
