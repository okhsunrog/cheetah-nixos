# Omamobile's omamobile-audio (packages/omamobile-audio, their install script) for NixOS: speaker
# protection (CS35L41 protection firmware + factory calibration, watchdog), the speakers' PipeWire
# filter, UCM2 for the AoC sound card, WirePlumber rules. Logic unchanged; only the default paths
# (/usr/lib/firmware, /usr/lib/omamobile-audio, /usr/share/omamobile-audio, /usr/bin in units)
# point into the store, and the tools come from PATH.
{ lib, stdenvNoCC, makeWrapper, python3, bash, omamobile
, alsa-utils, e2fsprogs, util-linux, coreutils, gnused, gawk, gnugrep, kmod, systemd, findutils
, pipewire, wireplumber, glib, ladspaPlugins, alsa-lib }:

stdenvNoCC.mkDerivation {
  pname = "omamobile-audio";
  version = lib.fileContents "${omamobile}/packages/omamobile-audio/version";
  src = "${omamobile}/packages/omamobile-audio";
  nativeBuildInputs = [ makeWrapper ];
  buildInputs = [ python3 bash ];

  dontBuild = true;
  installPhase = ''
    runHook preInstall
    bash ./install $out
    # their tree is laid out for / with /usr; flatten /usr into $out
    cp -r $out/usr/. $out/ && rm -rf $out/usr
    if [ -d $out/share/systemd/user ]; then
      mkdir -p $out/lib/systemd && mv $out/share/systemd/user $out/lib/systemd/user && rmdir $out/share/systemd
    fi

    substituteInPlace $out/bin/omamobile-speaker-protection \
      --replace-fail '/usr/lib/firmware/updates /usr/lib/firmware' '/run/current-system/firmware' \
      --replace-fail '/usr/lib/omamobile-audio' "$out/lib/omamobile-audio" \
      --replace-fail 'verified_list=/usr/share/omamobile-audio/verified-firmware' "verified_list=$out/share/omamobile-audio/verified-firmware"
    substituteInPlace $out/bin/omamobile-speaker-eq \
      --replace-fail '/usr/lib/omamobile-audio' "$out/lib/omamobile-audio" \
      --replace-fail '/usr/share/pipewire/pipewire.conf.d/60-omamobile-speaker-loudness.conf' "$out/share/pipewire/pipewire.conf.d/60-omamobile-speaker-loudness.conf"
    # no ldconfig on NixOS: ctypes.util.find_library finds nothing
    substituteInPlace $out/lib/omamobile-audio/speaker_dsp.py \
      --replace-fail "ctypes.util.find_library('asound') or 'libasound.so.2'" "'${alsa-lib}/lib/libasound.so.2'"
    for u in $out/lib/systemd/system/*.service $out/lib/systemd/user/*.service; do
      substituteInPlace $u --replace-quiet '/usr/bin/' "$out/bin/"
    done
    patchShebangs $out/bin

    wrapProgram $out/bin/omamobile-speaker-protection --prefix PATH : ${lib.makeBinPath [
      alsa-utils e2fsprogs util-linux coreutils gnused gawk gnugrep kmod systemd findutils python3 ]}
    wrapProgram $out/bin/omamobile-speaker-eq --prefix PATH : ${lib.makeBinPath [
      pipewire wireplumber glib coreutils ]}
    runHook postInstall
  '';

  # the speakers' filter uses swh-plugins' fast_lookahead_limiter (NixOS adds it to PipeWire's
  # LADSPA path from configPackages)
  passthru.requiredLadspaPackages = [ ladspaPlugins ];

  meta = {
    description = "Omamobile's audio for Pixel phones with an AoC: speaker protection, filter, UCM2";
    license = lib.licenses.mit;
    platforms = lib.platforms.linux;
  };
}
