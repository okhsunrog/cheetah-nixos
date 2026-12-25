# Switches to the phone's other system (../../slot), cross-built on the laptop like the shell.
{ lib, rustPlatform }:

rustPlatform.buildRustPackage {
  pname = "cheetah-slot";
  version = "0.1.0";
  src = lib.fileset.toSource {
    root = ../../slot;
    fileset = lib.fileset.unions [ ../../slot/Cargo.toml ../../slot/Cargo.lock ../../slot/src ];
  };
  cargoLock.lockFile = ../../slot/Cargo.lock;
  meta = {
    description = "Which of the phone's two systems the bootloader starts next";
    license = lib.licenses.mit;
    mainProgram = "cheetah-slot";
  };
}
