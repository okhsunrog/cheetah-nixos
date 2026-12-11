# pocketboot (~/code/rust/pocketboot): the boot menu the initramfs runs before handing over.
# Static (musl) for the initramfs.
{ rustPlatform, src }:

rustPlatform.buildRustPackage {
  pname = "pocketboot";
  version = "0.1.0";
  inherit src;
  cargoLock.lockFile = src + "/Cargo.lock";
  cargoBuildFlags = [ "-p" "pocketboot" ];
  doCheck = false;  # cross build; the tests run on the laptop (cargo test)
  meta.mainProgram = "pocketboot";
}
