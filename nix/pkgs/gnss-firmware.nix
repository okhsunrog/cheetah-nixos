# The two files the GNSS receiver boots from (Broadcom's, proprietary, never in git).
{ runCommand, requireFile }:

let
  files = requireFile {
    name = "cheetah-gnss-firmware-cp4a.tar";
    hash = "sha256-KbjKxTHzv/OhmIq13o0Aw/LJBvU9MNxto7s/EW0Y5kE=";
    message = ''
      The GNSS receiver's firmware is made from the vendor image in your own factory image:
        unzip factory/cp4a/*/image-cheetah-*.zip vendor.img
        uv run --no-project python tools/extract-gnss-firmware.py vendor.img gnss-firmware
        tar --sort=name --owner=0 --group=0 --numeric-owner --mtime=@1 \
          -C gnss-firmware -cf firmware/cheetah-gnss-firmware-cp4a.tar .
        nix-store --add-fixed sha256 firmware/cheetah-gnss-firmware-cp4a.tar
        nix copy --to ssh://root@172.16.42.1 <the store path>
    '';
  };
in
runCommand "cheetah-gnss-firmware" { } ''
  mkdir -p $out/lib/firmware
  tar -C $out/lib/firmware -xf ${files}
  test -s $out/lib/firmware/brcm/bcm4776/SensorHub.patch
''
