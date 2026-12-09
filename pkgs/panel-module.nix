# The S6E3HC4 panel driver alone, built out of tree against our kernel with patches/panel/*
# (none now; patches/panel-applied/ keeps what went into the kernel branch).
# Installed under updates/, it overrides the in-tree module: a quick way to try panel changes
# without rebuilding the kernel. Cross-built like the kernel (its dev output carries x86 tools).
{ lib, stdenv, kernel }:

stdenv.mkDerivation {
  pname = "panel-samsung-s6e3hc4-cheetah";
  version = kernel.version;
  inherit (kernel) src;
  patches = lib.optionals (builtins.pathExists ../patches/panel) (lib.filesystem.listFilesRecursive ../patches/panel);
  nativeBuildInputs = kernel.moduleBuildDependencies;

  postPatch = ''
    mkdir -p mod
    cp drivers/gpu/drm/panel/panel-samsung-s6e3hc4.c mod/
    echo 'obj-m += panel-samsung-s6e3hc4.o' > mod/Makefile
  '';
  dontConfigure = true;
  buildPhase = ''
    runHook preBuild
    make -C ${kernel.dev}/lib/modules/${kernel.modDirVersion}/build \
      M=$PWD/mod ARCH=arm64 CROSS_COMPILE=${stdenv.cc.targetPrefix} modules
    runHook postBuild
  '';
  installPhase = ''
    install -Dm644 mod/panel-samsung-s6e3hc4.ko \
      $out/lib/modules/${kernel.modDirVersion}/updates/panel-samsung-s6e3hc4.ko
  '';
}
