# Omamobile's first-light initramfs (storage guard, USB NCM + SSH rescue, root handover),
# rebuilt from nixpkgs static aarch64 tools instead of Alpine, with the init handing over to
# NixOS on the `linux` partition instead of Arch on userdata.
{ lib, runCommand, cpio, lz4, omamobile, crossMusl, authorizedKeys
, usbProduct ? "Pixel 7 Pro (NixOS)"
, rootMode ? "persistent-development"
}:

let
  st = crossMusl.pkgsStatic;
  busybox = st.busybox;
  dropbear = st.dropbear;
  e2fsprogs = st.e2fsprogs;

  # Omamobile's small helpers, static against musl.
  helpers = st.stdenv.mkDerivation {
    pname = "omamobile-initramfs-helpers";
    version = "0";
    dontUnpack = true;
    buildPhase = ''
      $CC -static -O2 -o devmem ${omamobile}/tools/devmem.c
      $CC -static -O2 -o reboot-to ${omamobile}/packages/omamobile-device-cheetah/src/reboot-to.c
    '';
    installPhase = "install -Dm755 -t $out/bin devmem reboot-to";
  };

  # Their init, four changes: root on `linux` (not Android's userdata), the guard's allowlist
  # may name `linux`, the handover goes to NixOS stage 2, and the "is there a system" check
  # runs inside the new root: the profile links are absolute (/nix/store/...), so testing
  # /newroot/nix/var/nix/profiles/system/init from the initramfs resolves them wrongly.
  init = runCommand "omamobile-init-nixos" { } ''
    sed -e 's/userdata/linux/g' \
        -e 's|\[ ! -x /newroot/usr/lib/systemd/systemd \]|! chroot /newroot /nix/var/nix/profiles/system/sw/bin/test -x /nix/var/nix/profiles/system/init|' \
        -e 's|no systemd on|no NixOS system on|' \
        -e 's|Arch Linux|NixOS|g' \
        -e 's|/usr/lib/systemd/systemd|/nix/var/nix/profiles/system/init|g' \
        ${omamobile}/initramfs/init > $out
    grep -q 'dtbo_b|linux) ;;' $out
    grep -q 'PARTNAME=linux' $out
    [ "$(grep -c 'exec switch_root /newroot /nix/var/nix/profiles/system/init' $out)" = 2 ]
    [ "$(grep -c 'if ! chroot /newroot /nix/var/nix/profiles/system/sw/bin/test -x /nix/var/nix/profiles/system/init; then' $out)" = 2 ]
    ! grep -q '/usr/lib/systemd' $out
    ! grep -q -- '-x /newroot/' $out
    chmod 755 $out
  '';
in
runCommand "cheetah-initramfs.cpio.lz4" { nativeBuildInputs = [ cpio lz4 ]; } ''
  r=$PWD/root
  mkdir -p $r/{bin,dev,proc,sys,run,tmp,newroot,etc/dropbear,root/.ssh,usr/local/bin,lib/modules}
  ln -s bin $r/sbin
  mkdir -p $r/usr && ln -s ../bin $r/usr/bin && ln -s ../bin $r/usr/sbin

  cp ${busybox}/bin/busybox $r/bin/
  for a in ${busybox}/bin/*; do
    n=$(basename $a); [ $n = busybox ] || ln -s busybox $r/bin/$n
  done
  cp --remove-destination ${dropbear}/bin/dropbear ${dropbear}/bin/dropbearkey $r/bin/
  for t in e2fsck resize2fs dumpe2fs mke2fs tune2fs; do cp --remove-destination ${e2fsprogs}/bin/$t $r/bin/; done
  cp ${helpers}/bin/* $r/usr/local/bin/
  install -m755 ${init} $r/init

  # Accounts for dropbear: root, key login only.
  echo 'root:x:0:0:root:/root:/bin/sh' > $r/etc/passwd
  echo 'root:x:0:' > $r/etc/group
  echo 'root:*:19000:0:99999:7:::' > $r/etc/shadow
  printf '/bin/sh\n/bin/ash\n' > $r/etc/shells
  install -m600 ${authorizedKeys} $r/root/.ssh/authorized_keys
  chmod 700 $r/root $r/root/.ssh
  chmod 600 $r/etc/shadow

  # What Omamobile's initramfs_config packs for cheetah (device/cheetah/device.conf).
  e=$r/etc
  echo 'google,gs201-cheetah' > $e/omamobile-compatible
  echo '0x1c240030 0x3061' > $e/omamobile-simplefb-trig
  : > $e/omamobile-bringup-probe
  echo 'boot_b init_boot_b vendor_boot_b vendor_kernel_boot_b dtbo_b linux' > $e/omamobile-ufs-rw
  echo running > $e/omamobile-ufs-rw-slot
  echo ${lib.escapeShellArg usbProduct} > $e/omamobile-usb-product
  echo omamobile-root > $e/omamobile-root-label
  ${lib.optionalString (rootMode != null) "echo ${rootMode} > $e/omamobile-root-mode"}

  # Their initramfs-pack: sorted names, owner 0, fixed mtimes, legacy lz4.
  find $r -exec touch -h -d @1 {} +
  (cd $r && find . | LC_ALL=C sort | cpio -o -H newc --owner=0:0 --reproducible --quiet) | lz4 -l -9 -q > $out
''
