# km003c-slint (~/code/rust/km003c-rs), the KM003C meter app, for the phone's session.
#
# Cross-built on the laptop like cheetah-shell's `phone` package: the compiler and Cargo's build
# scripts run here, the libraries it loads are the phone's own (target = the native aarch64 set,
# so they're the same store paths as the rest of the system).
#
# The renderer is FemtoVG on wgpu (the app's desktop-femtovg feature), not the default Skia:
# skia-bindings would download a prebuilt Skia, which the sandbox can't, or build Skia itself
# with gn and ninja for aarch64. The chart draws with wgpu either way; the About tile says
# which renderer runs.
{ lib, rustPlatform, pkg-config, makeWrapper, target, src }:

let
  # winit, wgpu and fontique open these at run time (dlopen), so they only need to be found.
  runtime = with target; [ wayland libxkbcommon vulkan-loader libglvnd fontconfig freetype ];
in
rustPlatform.buildRustPackage {
  pname = "km003c-slint";
  version = (builtins.fromTOML (builtins.readFile (src + "/Cargo.toml"))).workspace.package.version;
  inherit src;

  cargoLock = {
    lockFile = src + "/Cargo.lock";
    # Slint, usbpd and nusb come from git at the revisions in the lock.
    allowBuiltinFetchGit = true;
  };

  cargoBuildFlags = [ "-p" "km003c-slint" ];
  buildNoDefaultFeatures = true;
  buildFeatures = [ "desktop-femtovg" "plot-compute" ];
  # The workspace's tests need captures and a GPU; they run in the repository's CI.
  doCheck = false;

  nativeBuildInputs = [ pkg-config makeWrapper ];
  # Nixpkgs's Cargo hook has -sys crates link system libraries instead of building their bundled
  # copies: AWS-LC for rustls (ureq: sharing captures, the firmware catalog), zstd and lz4 for
  # polars (Parquet captures).
  buildInputs = runtime ++ (with target; [ aws-lc zstd lz4 ]);

  postInstall = ''
    # The crate is also a cdylib, for the Android build
    rm -rf $out/lib
    install -Dm644 assets/km003c-logo.svg $out/share/icons/hicolor/scalable/apps/km003c-slint.svg
    install -Dm644 /dev/stdin $out/share/applications/km003c-slint.desktop <<EOF
    [Desktop Entry]
    Type=Application
    Name=KM003C
    Comment=ChargerLAB POWER-Z KM003C monitor
    Exec=km003c-slint
    Icon=km003c-slint
    Categories=Utility;Electronics;
    EOF
  '';

  postFixup = ''
    wrapProgram $out/bin/km003c-slint --prefix LD_LIBRARY_PATH : ${lib.makeLibraryPath runtime}
  '';

  meta = {
    description = "Monitor for the ChargerLAB POWER-Z KM003C";
    license = with lib.licenses; [ mit asl20 ];
    mainProgram = "km003c-slint";
  };
}
