# Droidloom's released aarch64 packages (Arch Linux ARM), with their programs linked to Nix's
# libraries: packaging/nixos/package.nix of the project, which covers x86_64 only.
# release.json: the packages of its commit e5746b5f3 ("Package release 73"). They were checked
# against the project's signing key AE4108FA5E91E26BE0EE331E0F5B3AD16E023091.
{ lib, stdenv, fetchurl, autoPatchelfHook, coreutils, libarchive, libdrm, libgbm, libgcc
, libxkbcommon, pipewire, systemd, vulkan-loader, wayland, droidloom-wayland }:

let
  release = lib.importJSON ./release.json;
  fetch = name: fetchurl {
    url = "https://github.com/denialwm/droidloom/releases/download/packages/droidloom-${name}-${release.${name}.version}-aarch64.pkg.tar.zst";
    inherit (release.${name}) hash;
  };
  # Android's partitions: 850 MB that change far less often than the rest
  base = stdenv.mkDerivation {
    pname = "droidloom-base";
    inherit (release.base) version;
    src = fetch "base";
    nativeBuildInputs = [ libarchive ];
    dontUnpack = true;
    dontFixup = true;
    installPhase = ''
      mkdir $out
      bsdtar -xf $src -C $out --strip-components=1 usr
    '';
  };
in
stdenv.mkDerivation {
  pname = "droidloom";
  inherit (release.runtime) version;
  srcs = map fetch [ "runtime" "image" ];
  nativeBuildInputs = [ libarchive autoPatchelfHook ];
  buildInputs = [ libdrm libgbm libgcc libxkbcommon pipewire wayland ];
  # Opened while running.
  runtimeDependencies = [ vulkan-loader wayland ];
  dontUnpack = true;
  # Android's programs are finished and are not for this system.
  dontStrip = true;
  dontPatchELF = true;
  dontPatchShebangs = true;
  dontAutoPatchelf = true;
  installPhase = ''
    runHook preInstall
    mkdir $out
    for archive in $srcs; do
      bsdtar -xf $archive -C $out --strip-components=1 usr
    done
    rm -rf $out/share/libalpm
    # ours, from source with patches: wayland.nix
    install -m755 ${droidloom-wayland}/bin/droidloom-wayland $out/bin/droidloom-wayland
    ln -s ${base}/lib/droidloom/images/images/*.img $out/lib/droidloom/images/images/
    for f in $out/lib/systemd/*/*.service $out/share/denial/widget-providers/droidloom/provider.json; do
      [ -f "$f" ] || continue
      sed -i "s|/usr/bin/systemctl|${systemd}/bin/systemctl|g; s|/usr/bin/env|${coreutils}/bin/env|g; s|/usr/bin/|$out/bin/|g" "$f"
    done
    # Windows of a phone: they open over the whole work area, and an application that hides the bars
    # goes full screen. The file is where `droidloomctl start` puts its own default, "desktop".
    substituteInPlace $out/lib/systemd/user/droidloom.service \
      --replace-fail DROIDLOOM_MODE=desktop DROIDLOOM_MODE=mobile \
      --replace-fail "EnvironmentFile=-%t/droidloom/session.env" ""
    runHook postInstall
  '';
  postFixup = ''
    autoPatchelf $out/bin
    [ ! -e $out/lib/droidloom/droidloom-package-helper ] || autoPatchelf $out/lib/droidloom/droidloom-package-helper
  '';
  passthru = { inherit base; };
  meta = {
    description = "Android applications in native Wayland windows";
    homepage = "https://github.com/denialwm/droidloom";
    license = lib.licenses.gpl3Plus;
    platforms = [ "aarch64-linux" ];
    mainProgram = "droidloomctl";
  };
}
