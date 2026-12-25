# What runs the fingerprint sensor under the panel (../../../docs/fingerprint.md): Google's programs from the phone's own factory
# image, and two small ones of Omamobile that stand in for the rest of Android, built against Android's C library.
{ lib, runCommand, requireFile, fetchgit, llvmPackages, omamobile, bash, python3, prebuilt ? { } }:

let
  files = requireFile {
    name = "cheetah-fingerprint-cp4a.tar";
    hash = "sha256-YMyQ39eFuzZMaQ0yp2noEXo4PDw1z5EkIyyMZwSu4As=";
    message = ''
      Google's programs for the fingerprint sensor are made from your own factory image:
        nix shell nixpkgs#e2fsprogs nixpkgs#binutils nixpkgs#unzip -c tools/extract-fingerprint-files.sh \
          factory/cp4a/*/image-cheetah-*.zip firmware/cheetah-fingerprint-cp4a.tar
        nix-store --add-fixed sha256 firmware/cheetah-fingerprint-cp4a.tar
    '';
  };
  # The headers only
  bionic = fetchgit {
    url = "https://android.googlesource.com/platform/bionic";
    rev = "1e1721d77f0129d8c097bc7a745c65cece499ae1"; # android-17.0.0_r2
    sparseCheckout = [ "libc/include" "libc/kernel" ];
    hash = "sha256-xpykz3Vu9VlZvdDu8rIGeGuLYL5tWq5Q13kFFPIng98=";
  };
in
rec {
  # Proprietary: never in a binary cache.
  root = runCommand "cheetah-fingerprint-root" {
    preferLocalBuild = true;
    allowSubstitutes = false;
    meta.license = lib.licenses.unfree;
  } "mkdir $out; tar -C $out -xf ${files}";

  programs = prebuilt.programs or (runCommand "cheetah-fingerprint-programs" {
    nativeBuildInputs = [ llvmPackages.clang-unwrapped llvmPackages.lld ];
    src = "${omamobile}/fingerprint";
    patches = [ ../../patches/fingerprint/0001-bridge-a-finger-lands-and-rests.patch ];
    meta.license = lib.licenses.mit;
  } ''
    cp -r $src fingerprint; chmod -R u+w fingerprint
    for p in $patches; do patch -p1 < $p; done
    # `inline` and the like: the compiler's own headers come last
    make -C fingerprint CHROOT=${root} BIONIC=${bionic}/libc CLANG=clang OUT=$out \
      WARN="-Wall -Wextra -Werror -isystem ${lib.getLib llvmPackages.clang-unwrapped}/lib/clang/${lib.versions.major llvmPackages.clang-unwrapped.version}/include"
  '');

  # Omamobile's runner: namespaces, checks, start and stop order. What it guards against is in its header.
  runner = runCommand "cheetah-fingerprint-runner" { buildInputs = [ bash python3 ]; meta.license = lib.licenses.mit; } ''
    mkdir -p $out/bin $out/lib
    cp ${omamobile}/packages/omamobile-fingerprint/lib/props{,-cheetah}.conf $out/lib/
    install -m755 ${omamobile}/packages/omamobile-fingerprint/lib/omamobile-tipc-probe $out/lib/tipc-probe
    install -m755 ${omamobile}/packages/omamobile-fingerprint/lib/omamobile-fp-ctl $out/bin/cheetah-finger-ctl
    install -m755 ${omamobile}/packages/omamobile-fingerprint/lib/omamobile-fp-chroot $out/bin/cheetah-finger-hal
    substituteInPlace $out/bin/cheetah-finger-hal \
      --replace-fail "PATH=/usr/bin:/bin:/usr/sbin:/sbin command -v chroot" "command -v chroot" \
      --replace-fail /var/lib/omamobile-fp /var/lib/cheetah-finger \
      --replace-fail /run/omamobile-fp /run/cheetah-finger-hal \
      --replace-fail "null zero full random urandom kmsg" "null zero full random urandom" \
      --replace-fail 'mount -t binder binder "$dev/binderfs"' \
        'mount -t binder binder "$dev/binderfs"; cheetah-finger binderfs "$dev/binderfs" binder hwbinder vndbinder' \
      --replace-fail '  bind "$STATE/data" "$ROOT/data"' \
        '  mkdir -p "$STATE/data/vendor/ss/0" # Android has the main store, this is not one (docs/fingerprint.md)
      bind "$STATE/data" "$ROOT/data"' \
      --replace-fail /usr/lib/omamobile-fp/root ${root} \
      --replace-fail /usr/lib/omamobile-fp/omamobile-fp-shim.so ${programs}/omamobile-fp-shim.so \
      --replace-fail /usr/lib/omamobile-fp/omamobile-fp-bridge ${programs}/omamobile-fp-bridge \
      --replace-fail /usr/lib/omamobile-fp/omamobile-tipc-probe $out/lib/tipc-probe \
      --replace-fail /usr/lib/omamobile-fp/props $out/lib/props \
      --replace-fail 'sed -u "s/^/[$name] /"' 'sed -u "/^$/d; /ld.so: object/d; /linker: Warning/d; /FingerprintPerf/d; s/^/[$name] /"'
    substituteInPlace $out/bin/cheetah-finger-ctl --replace-fail /run/omamobile-fp /run/cheetah-finger-hal
    patchShebangs $out
    ! grep -n "/usr/\|/var/lib/omamobile\|/run/omamobile" $out/bin/cheetah-finger-hal | grep -v "^[0-9]*:#"
  '';
}
