# GPS without vendor daemons (../../gnss), cross-built on the laptop like the shell.
{ lib, rustPlatform }:

rustPlatform.buildRustPackage {
  pname = "cheetah-gnssd";
  version = "0.1.0";
  src = lib.fileset.toSource {
    root = ../../gnss;
    fileset = lib.fileset.unions [ ../../gnss/Cargo.toml ../../gnss/Cargo.lock ../../gnss/src ];
  };
  cargoLock.lockFile = ../../gnss/Cargo.lock;
  meta = {
    description = "GPS for phones with a Broadcom BCM47765, without vendor daemons";
    license = lib.licenses.mit;
    mainProgram = "cheetah-gnssd";
  };
}
