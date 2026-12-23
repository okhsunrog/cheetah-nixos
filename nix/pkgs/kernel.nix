# Our kernel: Omamobile's gs201 work rebased onto stable Linux with our commits (branch
# cheetah-7.4 of ../upstream/linux-omamobile), cross-built for aarch64.
# Config: arm64 defconfig + Omamobile's fragment + ours, as their bin/omamobile kernel does.
{ lib, stdenv, buildPackages, linuxManualConfig, src, omamobile, version
  # Patches on top of the source, if a branch doesn't carry them (git format-patch files).
, patchDir ? null
, ... }:

let
  modDirVersion = "${version}-cheetah";
  fragment = ./nixos-kernel.config;

  configfile = stdenv.mkDerivation {
    pname = "cheetah-kernel-config";
    inherit version src;
    depsBuildBuild = [ buildPackages.stdenv.cc ];
    nativeBuildInputs = with buildPackages; [ bison flex perl bc rustc-unwrapped rust-bindgen-unwrapped ];
    # Kconfig offers RUST only with a toolchain that passes scripts/rust_is_available.sh.
    # linuxManualConfig adds the same toolchain once the config has RUST=y.
    RUST_LIB_SRC = buildPackages.rustPlatform.rustLibSrc;
    dontConfigure = true;
    buildPhase = ''
      runHook preBuild
      patchShebangs scripts
      export ARCH=arm64 CROSS_COMPILE=${stdenv.cc.targetPrefix}
      make O=build defconfig
      bash scripts/kconfig/merge_config.sh -m -O build build/.config \
        ${omamobile}/kernel/configs/omamobile.config ${fragment}
      make O=build olddefconfig
      # Every line of our fragment must have survived olddefconfig.
      fail=0
      while IFS= read -r line; do
        case "$line" in ""|"#"[!\ ]*|"# "[!C]*) continue ;; esac
        grep -qxF "$line" build/.config || { echo "config: missing '$line'"; fail=1; }
      done < ${fragment}
      [ $fail = 0 ]
      runHook postBuild
    '';
    installPhase = "cp build/.config $out";
  };
in
(linuxManualConfig {
  inherit src version modDirVersion configfile;
  allowImportFromDerivation = true;
  kernelPatches = lib.optionals (patchDir != null)
    (map (p: { name = baseNameOf p; patch = p; }) (lib.filesystem.listFilesRecursive patchDir));
}).overrideAttrs (old: {
  passthru = (old.passthru or { }) // { inherit configfile; };
})
