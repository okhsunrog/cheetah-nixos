# Firmware for cheetah's chips, for hardware.firmware.
#  - From the owner's own factory image (proprietary, never in git): Wi-Fi/BT (BCM4389), AoC,
#    haptics (CS40L26), speaker protection (CS35L41), renamed for the mainline drivers by
#    Omamobile's tools/extract-vendor-firmware. Brought in as a fixed-output file.
#  - From the same image's camera HAL: the sensors' register lists and the receive settings of the
#    D-PHY/C-PHY, for the drivers imx386, s5kgn1 and phy-gs201-mipi-dcphy-rx.
#  - From linux-firmware: the Mali-G710 CSF firmware Panthor loads (arm/mali/arch10.8).
{ lib, runCommand, requireFile, linux-firmware }:

let
  vendor = requireFile {
    name = "cheetah-vendor-firmware-cp4a.tar";
    hash = "sha256-uhqDvcBySULbMTdv8bu7TyzD1ec6aabtsjVCwxnoC7w=";
    message = ''
      The vendor firmware tarball is made from your own factory image:
        bash upstream/omamobile/tools/extract-vendor-firmware -d cheetah -o firmware/cp4a-mfc \
          factory/cheetah-cp4a.261205.008.b2-factory-862d8cbe.zip
        tar --sort=name --owner=0 --group=0 --numeric-owner --mtime=@1 \
          -C firmware/cp4a-mfc/usr/lib/firmware/updates -cf firmware/cheetah-vendor-firmware-cp4a.tar .
        nix-store --add-fixed sha256 firmware/cheetah-vendor-firmware-cp4a.tar
      (paths relative to ~/cheetah_dev).
    '';
  };
  camera = requireFile {
    name = "cheetah-camera-firmware-cp4a.tar";
    hash = "sha256-PJGnp4MHScDzEhAS0or4JvWs7VSRmAU7YpUUD5P7nTg=";
    message = ''
      The camera data is made from the camera HAL in your own factory image, with
      tools/extract-camera-data of Omamobile's main (since 2026-12-09 it knows CP4A's HAL):
        uv run --no-project --with unicorn==2.1.4 --with pyelftools python extract-camera-data \
          --hal liblyric_hwl.so -d camera-data/omamobile/camera
        tar --sort=name --owner=0 --group=0 --numeric-owner --mtime=@1 \
          -C camera-data -cf firmware/cheetah-camera-firmware-cp4a.tar .
        nix-store --add-fixed sha256 firmware/cheetah-camera-firmware-cp4a.tar
      The phone builds its system itself and needs the file too:
        nix copy --to ssh://root@172.16.42.1 <the store path>
      (liblyric_hwl.so is in firmware/cp4a-camera-hal.apex: apex_payload.img, lib64/).
    '';
  };
in
runCommand "cheetah-firmware" { } ''
  mkdir -p $out/lib/firmware/arm/mali
  tar -C $out/lib/firmware -xf ${vendor}
  tar -C $out/lib/firmware -xf ${camera}
  cp -rL ${linux-firmware}/lib/firmware/arm/mali/arch10.8 $out/lib/firmware/arm/mali/
  test -s $out/lib/firmware/arm/mali/arch10.8/mali_csffw.bin
  test -s "$out/lib/firmware/brcm/brcmfmac4389c1-pcie.google,gs201-cheetah.bin"
  for f in gs201-dcphy imx386-uw s5kgn1-main s5k3j1-front s5kgm5-tele; do
    test -s $out/lib/firmware/omamobile/camera/$f.bin
  done
''
