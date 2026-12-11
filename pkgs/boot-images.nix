# Slot B boot images for cheetah, laid out as Omamobile's bin/omamobile images does:
#   boot               header v4, the kernel (Image.lz4)
#   init_boot          header v4, empty ramdisk + OS version / patch level
#   vendor_boot        header v4, the command line only
#   vendor_kernel_boot header v4, dtb.img (one DTB per soc_id) + our initramfs
#   dtbo               an empty board overlay matching board_id/board_rev
# boot and init_boot get AVB hash footers (AOSP test key): stock vbmeta_b chains them, and an
# unlocked ABL refuses a chained partition with no footer at all.
{ lib, runCommand, fetchurl, dtc, lz4, cpio, android-tools, python3, openssl
, kernel, initramfs, omamobile
, dtbEdits ? [ ]          # extra commands on work/base.dtb after the overlays (overlays can't delete)
, dtbOverlays ? [ ]       # bring-up overlays: ours (nix/overlays/<name>.dtso) first, else Omamobile's
                          # (device/cheetah/overlays/<name>.dtso)
, bootargs ? "console=tty0 fbcon=font:TER16x32 panic=10 clk_ignore_unused pd_ignore_unused rdinit=/init mem_sleep_default=s2idle loglevel=6 systemd.gpt_auto=0"
, socIds ? [ "b0:0x9855001" "a0:0x9855000" ]
, dtboBoardId ? "0x30306"
, dtboBoardRev ? "0x10000"
, vendorCmdline ? "console=tty0 earlycon=exynos4210,0x10A00000 clk_ignore_unused pd_ignore_unused printk.devkmsg=on bootconfig"
, vendorPagesize ? "0x800"
  # Footer and header values of the stock build on slot A (CP4A.261205.008.B2): equal to the
  # rollback index ABL stores, so nothing is raised and nothing reads as a rollback.
, osVersion ? "17.0.0"
, osPatchLevel ? "2026-12"
, avbRollbackIndex ? "1796428800"
, avbSecurityPatch ? "2026-12-05"
}:

let
  avbTestKeyB64 = fetchurl {
    url = "https://android.googlesource.com/platform/external/avb/+/ba2dec4b035b0a3b61c5f8f8a74d86bcd450b1ee/test/data/testkey_rsa4096.pem?format=TEXT";
    hash = "sha256-5qt2JnvmWaLN1QclfuLxm4oKynyxPAjnBp2tiirUaiA=";
  };
  avbTestKey = runCommand "avb-testkey_rsa4096.pem" { } ''
    base64 -d ${avbTestKeyB64} > $out
    echo "6a224754880a57ab9cbd308267cd157d94cf05a1c8cb851aec4090e045d24121  $out" | sha256sum -c --quiet
  '';
  ovDir = "${omamobile}/device/cheetah/overlays";
  ourOvDir = ../overlays;
in
runCommand "cheetah-boot-images-${kernel.modDirVersion}" {
  nativeBuildInputs = [ dtc lz4 cpio android-tools python3 openssl ];
  passthru = { inherit kernel initramfs; };
} ''
  set -euo pipefail
  mkdir -p $out work
  dtb=${kernel}/dtbs/exynos/google/gs201-cheetah.dtb
  [ -f $dtb ]

  # Bring-up overlays, in order.
  cp $dtb work/base.dtb; chmod u+w work/base.dtb
  ${lib.optionalString (dtbOverlays != [ ]) ''
    ovs=""
    for ov in ${lib.escapeShellArgs dtbOverlays}; do
      src=${ourOvDir}/$ov.dtso; [ -f $src ] || src=${ovDir}/$ov.dtso
      dtc -q -@ -I dts -O dtb -o work/$ov.dtbo $src
      ovs="$ovs work/$ov.dtbo"
    done
    fdtoverlay -i work/base.dtb -o work/overlaid.dtb $ovs
    mv work/overlaid.dtb work/base.dtb
  ''}
  ${lib.concatMapStrings (c: c + "\n") dtbEdits}
  # Our command line in /chosen/bootargs (ABL appends its own after it).
  fdtput -t s work/base.dtb /chosen bootargs ${lib.escapeShellArg bootargs}
  [ "$(fdtget work/base.dtb /chosen bootargs)" = ${lib.escapeShellArg bootargs} ]

  # One DTB per soc_id: the first as built, the others rewritten from it.
  base=""; dtbs=""
  for entry in ${lib.escapeShellArgs socIds}; do
    label=''${entry%%:*}; id=''${entry#*:}
    o=work/cheetah-$label.dtb
    if [ -z "$base" ]; then
      base=$id
      dtc -q -I dtb -O dts work/base.dtb | grep -c "soc_id = <$base " >/dev/null
      cp work/base.dtb $o
    else
      dtc -q -I dtb -O dts work/base.dtb | sed "s/soc_id = <$base /soc_id = <$id /" | dtc -q -I dts -O dtb -o $o -
      dtc -q -I dtb -O dts $o | grep -c "soc_id = <$id " >/dev/null
    fi
    dtbs="$dtbs $o"
  done
  cat $dtbs > work/dtb.img
  cp work/base.dtb $out/gs201-cheetah.dtb

  # Empty board overlay.
  grep -q "board_id = <${dtboBoardId}>;" ${omamobile}/device/cheetah/cheetah-m1-overlay.dts
  grep -q "board_rev = <${dtboBoardRev}>;" ${omamobile}/device/cheetah/cheetah-m1-overlay.dts
  dtc -q -@ -I dts -O dtb -o work/board.dtbo ${omamobile}/device/cheetah/cheetah-m1-overlay.dts
  mkdtboimg create $out/dtbo.img --page_size=4096 --id=${dtboBoardId} --rev=${dtboBoardRev} work/board.dtbo

  lz4 -l -9 -f -q ${kernel}/Image work/Image.lz4
  : | cpio -o -H newc --quiet > work/empty.cpio

  mkbootimg --header_version 4 --kernel work/Image.lz4 --cmdline "" --output $out/boot.img
  mkbootimg --header_version 4 --ramdisk work/empty.cpio \
    --os_version ${osVersion} --os_patch_level ${osPatchLevel} --output $out/init_boot.img
  mkbootimg --header_version 4 --pagesize ${vendorPagesize} --vendor_cmdline ${lib.escapeShellArg vendorCmdline} \
    --ramdisk_type 1 --ramdisk_name "" --vendor_ramdisk_fragment work/empty.cpio --vendor_boot $out/vendor_boot.img
  mkbootimg --header_version 4 --pagesize ${vendorPagesize} --vendor_cmdline "" \
    --dtb work/dtb.img --ramdisk_type 1 --ramdisk_name "" --vendor_ramdisk_fragment ${initramfs} \
    --vendor_boot $out/vendor_kernel_boot.img

  for entry in boot:0x4000000 init_boot:0x800000; do
    name=''${entry%%:*}; size=$((''${entry#*:}))
    salt=$(sha256sum $out/$name.img | cut -d' ' -f1)
    avbtool add_hash_footer --image $out/$name.img --partition_name $name \
      --partition_size $size --algorithm SHA256_RSA4096 --key ${avbTestKey} --salt $salt \
      --rollback_index ${avbRollbackIndex} \
      --prop com.android.build.$name.os_version:${lib.versions.major osVersion} \
      --prop com.android.build.$name.security_patch:${avbSecurityPatch}
  done

  { echo "kernel: ${kernel.modDirVersion} (${kernel})"
    echo "dtb edits: ${lib.concatStringsSep "; " dtbEdits}"
    echo "initramfs: ${initramfs}"
    echo "overlays: ${lib.concatStringsSep " " dtbOverlays}"
    echo "bootargs: ${bootargs}"
    echo "avb: rollback ${avbRollbackIndex}, spl ${avbSecurityPatch}, $(avbtool version)"
  } > $out/BUILDINFO
  (cd $out && sha256sum *.img > SHA256SUMS)
''
