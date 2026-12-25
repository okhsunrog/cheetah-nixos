# The fingerprint sensor for the lock screen (../../finger), cross-built on the laptop like the shell.
{ lib, rustPlatform }:

rustPlatform.buildRustPackage {
  pname = "cheetah-finger";
  version = "0.1.0";
  src = lib.fileset.toSource {
    root = ../../finger;
    fileset = lib.fileset.unions [ ../../finger/Cargo.toml ../../finger/Cargo.lock ../../finger/src ];
  };
  cargoLock.lockFile = ../../finger/Cargo.lock;
  meta = {
    description = "The fingerprint sensor for the lock screen";
    license = lib.licenses.mit;
    mainProgram = "cheetah-finger";
  };
}
