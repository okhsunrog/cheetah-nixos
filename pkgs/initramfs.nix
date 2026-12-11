# The cheetah initramfs: our init (initramfs/init, based on Omamobile's first-light init:
# storage guard, USB NCM + SSH rescue, handover to NixOS on the `linux` partition), with static
# aarch64 busybox, dropbear and e2fsprogs from nixpkgs and Omamobile's small C helpers.
{ lib, runCommand, cpio, lz4, omamobile, crossMusl, authorizedKeys
, usbProduct ? "Pixel 7 Pro (NixOS)"
, rootMode ? "persistent-development"
  # Crash (so ABL counts a failed boot) when no USB host configures the gadget within ~65 s.
  # Useful only while the slot isn't marked successful; otherwise it can only panic-loop.
, usbRecovery ? false
  # Boot menu run before the handover (pkgs/pocketboot.nix), and the store path of the kernel
  # the boot images carry (/etc/pocketboot/kernel: generations with it boot without kexec).
, pocketboot ? null
, runningKernel ? null
}:

let
  st = crossMusl.pkgsStatic;
  busybox = st.busybox;
  dropbear = st.dropbear;
  e2fsprogs = st.e2fsprogs;

  # Omamobile's helpers (MIT), static against musl: devmem for the simplefb trigger and the
  # bring-up probe, reboot-to for `reboot-to bootloader`.
  helpers = st.stdenv.mkDerivation {
    pname = "cheetah-initramfs-helpers";
    version = "0";
    dontUnpack = true;
    buildPhase = ''
      $CC -static -O2 -o devmem ${omamobile}/tools/devmem.c
      $CC -static -O2 -o reboot-to ${omamobile}/packages/omamobile-device-cheetah/src/reboot-to.c
    '';
    installPhase = "install -Dm755 -t $out/bin devmem reboot-to";
  };
in
runCommand "cheetah-initramfs.cpio.lz4" { nativeBuildInputs = [ cpio lz4 ]; } ''
  r=$PWD/root
  mkdir -p $r/{bin,dev,proc,sys,run,tmp,newroot,etc/dropbear,etc/cheetah,root/.ssh,usr/local/bin,lib/modules}
  ln -s bin $r/sbin
  mkdir -p $r/usr && ln -s ../bin $r/usr/bin && ln -s ../bin $r/usr/sbin

  cp ${busybox}/bin/busybox $r/bin/
  for a in ${busybox}/bin/*; do
    n=$(basename $a); [ $n = busybox ] || ln -s busybox $r/bin/$n
  done
  # The real tools replace busybox's applets of the same name.
  cp --remove-destination ${dropbear}/bin/dropbear ${dropbear}/bin/dropbearkey $r/bin/
  for t in e2fsck resize2fs dumpe2fs mke2fs tune2fs; do cp --remove-destination ${e2fsprogs}/bin/$t $r/bin/; done
  cp ${helpers}/bin/* $r/usr/local/bin/
  ${lib.optionalString (pocketboot != null) ''
    cp ${lib.getExe pocketboot} $r/usr/local/bin/pocketboot
  ''}
  ${lib.optionalString (runningKernel != null) ''
    mkdir -p $r/etc/pocketboot
    echo ${runningKernel} > $r/etc/pocketboot/kernel
  ''}
  install -m755 ${../initramfs/init} $r/init
  install -m644 ${../LICENSE.omamobile} $r/etc/cheetah/LICENSE.omamobile

  # Accounts for dropbear: root, key login only.
  echo 'root:x:0:0:root:/root:/bin/sh' > $r/etc/passwd
  echo 'root:x:0:' > $r/etc/group
  echo 'root:*:19000:0:99999:7:::' > $r/etc/shadow
  printf '/bin/sh\n/bin/ash\n' > $r/etc/shells
  install -m600 ${authorizedKeys} $r/root/.ssh/authorized_keys
  chmod 700 $r/root $r/root/.ssh
  chmod 600 $r/etc/shadow

  # The init's per-device settings (Omamobile's device/cheetah/device.conf values).
  e=$r/etc/cheetah
  echo 'google,gs201-cheetah' > $e/compatible
  echo '0x1c240030 0x3061' > $e/simplefb-trig          # DECON0 TRIG_CON: unmask the hw trigger
  : > $e/bringup-probe
  # Writable on the UFS: the running slot's boot images (X_b = X of the running slot) and our
  # root. Android's userdata and everything else stay read-only.
  echo 'boot_b init_boot_b vendor_boot_b vendor_kernel_boot_b dtbo_b linux' > $e/ufs-rw
  echo running > $e/ufs-rw-slot
  echo ${lib.escapeShellArg usbProduct} > $e/usb-product
  echo nixos > $e/root-label
  ${lib.optionalString (rootMode != null) "echo ${rootMode} > $e/root-mode"}
  ${lib.optionalString (!usbRecovery) "echo no > $e/usb-recovery"}

  # Reproducible: sorted names, owner 0, fixed mtimes, legacy lz4.
  find $r -exec touch -h -d @1 {} +
  (cd $r && find . | LC_ALL=C sort | cpio -o -H newc --owner=0:0 --reproducible --quiet) | lz4 -l -9 -q > $out
''
