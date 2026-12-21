# In-tree drivers rebuilt out of tree against the installed kernel, from a newer commit of the
# kernel branch (src: the kernel tree at that commit, or the dirs tools/kmods-pack.sh exports
# with a REV file). A driver fix
# reaches the phone in a couple of minutes, without rebuilding the kernel (which stays at its
# own pinned input) or rewriting the boot partitions.
# Installed under updates/, which depmod prefers over the kernel's own copy.
#
# Only for changes inside the listed modules: a change to a header that other code includes
# (struct layout, inline functions, exported prototypes) needs a full kernel build. No
# MODVERSIONS here, so a mismatch would not be caught at load time.
#
# modules: [ { dir = "drivers/usb/typec/tcpm"; obj = "tcpci"; kbuild ? "obj-m += tcpci.o"; } ]
# Each dir is copied whole (local headers), its Makefile replaced by the kbuild lines.
{ lib, stdenv, kernel, src, modules }:

let
  byDir = lib.groupBy (m: m.dir) modules;
  kbuildFor = ms: lib.concatMapStringsSep "\n" (m: m.kbuild or "obj-m += ${m.obj}.o") ms;
  dirs = lib.attrNames byDir;
  name = d: lib.replaceStrings [ "/" ] [ "_" ] d;
in
stdenv.mkDerivation {
  pname = "cheetah-kernel-modules";
  version = "${kernel.version}-${builtins.substring 0 10 (src.rev or (builtins.readFile "${src}/REV"))}";
  inherit src;
  nativeBuildInputs = kernel.moduleBuildDependencies;
  dontConfigure = true;

  postPatch = lib.concatMapStrings (d: ''
    mkdir -p mod/${name d}
    cp -r ${d}/. mod/${name d}/
    rm -f mod/${name d}/Makefile mod/${name d}/Kbuild
    cat > mod/${name d}/Kbuild <<'EOF'
    ${kbuildFor byDir.${d}}
    EOF
  '') dirs;

  buildPhase = ''
    runHook preBuild
    for d in mod/*; do
      [ -d "$d" ] || continue
      make -C ${kernel.dev}/lib/modules/${kernel.modDirVersion}/build \
        M=$PWD/$d ARCH=arm64 CROSS_COMPILE=${stdenv.cc.targetPrefix} \
        -j$NIX_BUILD_CORES modules
    done
    runHook postBuild
  '';

  installPhase = ''
    runHook preInstall
    mkdir -p $out
    ${lib.concatMapStrings (m: ''
      install -Dm644 mod/${name m.dir}/${m.obj}.ko \
        $out/lib/modules/${kernel.modDirVersion}/updates/${m.obj}.ko
      # nixpkgs' aggregateModules appends <module>.ko.cer of every module not in the kernel's
      # modules.order to modules.cer; the kernel has no MODULE_SIG: an empty one.
      : > $out/lib/modules/${kernel.modDirVersion}/updates/${m.obj}.ko.cer
    '') modules}
    runHook postInstall
  '';

  meta.description = "Out-of-tree rebuilds of: ${lib.concatMapStringsSep ", " (m: m.obj) modules}";
}
