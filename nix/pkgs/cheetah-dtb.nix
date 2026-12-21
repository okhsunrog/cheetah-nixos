# A generation carries the same board tree used by the boot image builder.
# Bootargs, the board ID variants and private ABL data are added at handover.
{ lib, runCommand, dtc, kernel, omamobile, dtbEdits, dtbOverlays }:
let
  ovDir = "${omamobile}/device/cheetah/overlays";
  ourOvDir = ../overlays;
in
runCommand "gs201-cheetah.dtb" { nativeBuildInputs = [ dtc ]; } ''
  set -euo pipefail
  mkdir work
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
  cp work/base.dtb "$out"
''
