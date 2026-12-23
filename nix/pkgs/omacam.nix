# omacam, Omamobile's camera application (GTK 4, Rust): one zoom over the three back cameras, stills
# in the sensors' full modes, Night and HDR from raw bursts, video. It uses libcamera without
# PipeWire, so it is built against the phone's (pkgs/libcamera.nix). main, not v0.3.3: it records
# with the MFC (v4l2h264enc) and has fixes for bursts.
{ lib, rustPlatform, fetchFromGitHub, pkg-config, wrapGAppsHook4, gtk4, libadwaita, gst_all_1
, libjpeg_turbo, libcamera, pipewire, sound-theme-freedesktop }:

rustPlatform.buildRustPackage {
  pname = "omacam";
  version = "0.3.3-unstable-2026-12-23";
  src = fetchFromGitHub {
    owner = "omamobile";
    repo = "omacam";
    rev = "768e65925796d6f754348bcf2df2fc09cbcbe9b0";
    hash = "sha256-nMoEv1VHgWp+zz7n8H9ZzsJdK+EbmA1zFPfP85DBJWU=";
  };
  cargoHash = "sha256-CiIJLqCckVwR8oREZiaewW+Xu6h8k9rBUnekJyuRoas=";

  # HDR: the first frame of a burst could still have the old exposure
  patches = [ ../patches/omacam/0001-burst-margin.patch ];

  # The raw merge finishes a picture with the tuning of libcamera's IPA.
  postPatch = ''
    substituteInPlace crates/omacam/src/photo.rs \
      --replace-fail /usr/share/libcamera/ipa/simple ${libcamera}/share/libcamera/ipa/simple
    substituteInPlace crates/omacam/src/app.rs \
      --replace-fail /usr/share/sounds ${sound-theme-freedesktop}/share/sounds
  '';

  nativeBuildInputs = [ pkg-config wrapGAppsHook4 rustPlatform.bindgenHook ];
  buildInputs = [ gtk4 libadwaita libjpeg_turbo libcamera pipewire ] ++ (with gst_all_1; [
    gstreamer gst-plugins-base gst-plugins-good gst-plugins-bad gst-plugins-ugly
  ]);
  cargoBuildFlags = [ "-p" "omacam" ];
  buildFeatures = [ "libcamera" ];
  cargoTestFlags = [ "-p" "omacam-core" ];
  checkFeatures = [ ];

  postInstall = ''
    install -Dm644 pkgbuild/omacam.desktop $out/share/applications/omacam.desktop
    install -Dm644 pkgbuild/omacam.svg $out/share/icons/hicolor/scalable/apps/omacam.svg
  '';

  meta = {
    description = "Phone camera on libcamera with lens switching by zoom";
    homepage = "https://github.com/omamobile/omacam";
    license = lib.licenses.gpl3Plus;
    mainProgram = "omacam";
  };
}
