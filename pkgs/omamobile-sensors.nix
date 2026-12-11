# Omamobile's omamobile-sensors (packages/omamobile-sensors): the AoC's sensors (accelerometer,
# gyroscope, light, proximity, compass) through its sensor framework (/dev/acd-com.google.usf),
# served as iio-sensor-proxy's D-Bus API (net.hadess.SensorProxy), which Phosh rotates with.
# The AoC's sensor registry is Google's (vendor/etc/sensors/registry of the owner's factory
# image), brought in as a fixed-output file, never in git. The Hyprland autorotate client is
# left out (Phosh does its own rotation from the proxy).
{ lib, stdenvNoCC, makeWrapper, requireFile, python3, glib, gobject-introspection, e2fsprogs
, omamobile }:

let
  registry = requireFile {
    name = "cheetah-sensor-registry-cp4a.tar";
    hash = "sha256-MuugyRlXLC0ZyA68F6M4ZvfFY3b68fOBbKgcmHAVdIA=";
    message = ''
      The AoC sensor registry from your factory image (Omamobile's tools/extract-vendor-firmware
      puts it in usr/share/omamobile/sensors/registry):
        tar --sort=name --owner=0 --group=0 --numeric-owner --mtime=@1 \
          -C firmware/cp4a/usr/share/omamobile/sensors -cf firmware/cheetah-sensor-registry-cp4a.tar registry
        nix-store --add-fixed sha256 firmware/cheetah-sensor-registry-cp4a.tar
      (paths relative to ~/cheetah_dev; copy it to the phone's store too: nix copy --to ssh://...).
    '';
  };
  py = python3.withPackages (ps: [ ps.pygobject3 ]);
in
stdenvNoCC.mkDerivation {
  pname = "omamobile-sensors";
  version = lib.fileContents "${omamobile}/packages/omamobile-sensors/version";
  src = "${omamobile}/packages/omamobile-sensors";
  nativeBuildInputs = [ makeWrapper ];
  dontBuild = true;

  installPhase = ''
    runHook preInstall
    mkdir -p $out/lib/omamobile-sensors $out/share/omamobile/sensors $out/bin
    cp lib/*.py $out/lib/omamobile-sensors/
    tar -C $out/share/omamobile/sensors -xf ${registry}
    substituteInPlace $out/lib/omamobile-sensors/usf_backend.py \
      --replace-fail "'/usr/share/omamobile/sensors/registry'" "'$out/share/omamobile/sensors/registry'" \
      --replace-fail "'/usr/share/omamobile/sensors/registry/append'" "'$out/share/omamobile/sensors/registry/append'"

    for b in omamobile-sensor-proxy omamobile-usf omamobile-gyro; do
      m=$(sed -n 's|.*/usr/lib/omamobile-sensors/\([a-z_]*\.py\).*|\1|p' bin/$b)
      makeWrapper ${py}/bin/python3 $out/bin/$b \
        --add-flags "$out/lib/omamobile-sensors/$m" \
        --prefix PATH : ${lib.makeBinPath [ e2fsprogs ]} \
        --prefix GI_TYPELIB_PATH : ${lib.makeSearchPath "lib/girepository-1.0" [ glib.out gobject-introspection ]}
    done

    install -Dm644 dbus/net.hadess.SensorProxy.conf $out/share/dbus-1/system.d/net.hadess.SensorProxy.conf
    install -Dm644 systemd/omamobile-sensor-proxy.service $out/lib/systemd/system/omamobile-sensor-proxy.service
    substituteInPlace $out/lib/systemd/system/omamobile-sensor-proxy.service \
      --replace-fail /usr/bin/ $out/bin/
    runHook postInstall
  '';

  meta = {
    description = "Omamobile's AoC sensor proxy (net.hadess.SensorProxy) for Pixel phones";
    license = lib.licenses.mit;
    platforms = lib.platforms.linux;
  };
}
