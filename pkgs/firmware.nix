# Firmware for cheetah's chips, for hardware.firmware.
#  - From the owner's own factory image (proprietary, never in git): Wi-Fi/BT (BCM4389), AoC,
#    haptics (CS40L26), speaker protection (CS35L41), renamed for the mainline drivers by
#    Omamobile's tools/extract-vendor-firmware. Brought in as a fixed-output file.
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
in
runCommand "cheetah-firmware" { } ''
  mkdir -p $out/lib/firmware/arm/mali
  tar -C $out/lib/firmware -xf ${vendor}
  cp -rL ${linux-firmware}/lib/firmware/arm/mali/arch10.8 $out/lib/firmware/arm/mali/
  test -s $out/lib/firmware/arm/mali/arch10.8/mali_csffw.bin
  test -s "$out/lib/firmware/brcm/brcmfmac4389c1-pcie.google,gs201-cheetah.bin"
''
