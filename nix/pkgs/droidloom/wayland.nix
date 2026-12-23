# droidloom-wayland (droidloom's windows on the host) from source, with our patches. The rest of the
# project comes from its released packages: default.nix.
{ lib, rustPlatform, fetchFromGitHub, pkg-config, libgbm, libxkbcommon, wayland }:

let
  rev = "d2ceea0fa630261c8dfeb95ca2d2813c90ba8593"; # as release.json
  src = fetchFromGitHub {
    owner = "denialwm";
    repo = "droidloom";
    inherit rev;
    hash = "sha256-O8iFderkoSaF9kcfyxmCgegQupFu3Hk8QQ9iW5VHdk0=";
  };
in
rustPlatform.buildRustPackage {
  pname = "droidloom-wayland";
  version = "0-unstable-2026-12-23";
  inherit src;
  patches = [ ../../patches/droidloom/0001-unmapped-refresh.patch ];
  cargoLock.lockFile = "${src}/Cargo.lock";
  cargoBuildFlags = [ "-p" "droidloom-wayland" ];
  doCheck = false; # a cross build; its tests ran on the build machine
  nativeBuildInputs = [ pkg-config ];
  buildInputs = [ libgbm libxkbcommon wayland ];
  meta = {
    description = "Wayland windows of droidloom's Android tasks";
    homepage = "https://github.com/denialwm/droidloom";
    license = lib.licenses.gpl3Plus;
  };
}
