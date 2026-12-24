# The keys of the encrypted directories (../../keys), cross-built on the laptop like the shell.
{ lib, rustPlatform }:

rustPlatform.buildRustPackage {
  pname = "cheetah-keys";
  version = "0.1.0";
  src = lib.fileset.toSource {
    root = ../../keys;
    fileset = lib.fileset.unions [ ../../keys/Cargo.toml ../../keys/Cargo.lock ../../keys/src ];
  };
  cargoLock.lockFile = ../../keys/Cargo.lock;
  meta = {
    description = "The keys of the phone's encrypted directories, guarded by the Titan M2";
    license = lib.licenses.mit;
    mainProgram = "cheetah-keys";
  };
}
