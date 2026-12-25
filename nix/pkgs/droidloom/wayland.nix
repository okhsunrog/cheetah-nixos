# droidloom-wayland (droidloom's windows on the host) from source, with our patches. The rest of the
# project comes from its released packages: default.nix.
{ lib, rustPlatform, fetchFromGitHub, pkg-config, libgbm, libxkbcommon, wayland }:

let
  rev = "e5746b5f399f56400b50ef8250396c2a86cbbc8f"; # as release.json
  src = fetchFromGitHub {
    owner = "denialwm";
    repo = "droidloom";
    inherit rev;
    hash = "sha256-4rKOIQ1yaIbwTapTVYND5KpEyXgv/yzQ/1t4+bmHvLo=";
  };
in
rustPlatform.buildRustPackage {
  pname = "droidloom-wayland";
  version = "0-unstable-2026-12-24";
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
