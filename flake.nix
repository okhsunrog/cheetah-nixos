{
  description = "Mainline Linux + NixOS on Pixel 7 Pro (cheetah, gs201), on Omamobile's hardware layer";

  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";
    # Omamobile: device descriptor, overlays, initramfs init, firmware tools.
    omamobile = {
      url = "github:derekross/omamobile/e30fb65eeb5e807c1b8040c3f3f63adc77339f75";
      flake = false;
    };
    # Omamobile's kernel: mainline v7.3-rc6 + gs201/cheetah drivers.
    linux-omamobile = {
      url = "github:derekross/linux-omamobile/kernel-2026.11.24";
      flake = false;
    };
    # The same 905 commits (+ our AoC fix) rebased onto stable v7.3.8 (NOTES 2026-12-09).
    linux-cheetah-738 = {
      url = "git+file:///home/okhsunrog/cheetah_dev/upstream/linux-omamobile?ref=cheetah-7.3.8&shallow=1";
      flake = false;
    };
    # Sources of the modules in kmods/list.nix at a newer commit of the branch, exported by
    # tools/kmods-pack.sh (which also updates this lock), rebuilt against kernel738.
    linux-cheetah-mods = {
      url = "path:/home/okhsunrog/cheetah_dev/kernel/kmods-src";
      flake = false;
    };
    # The owner's VPN client (CLI service + Tauri GUI); its packages are built with our pkgs.
    floppa-vpn = {
      url = "git+file:///home/okhsunrog/code/floppa-vpn";
      inputs.nixpkgs.follows = "nixpkgs";
    };
  };

  outputs = { self, nixpkgs, omamobile, linux-omamobile, linux-cheetah-738, linux-cheetah-mods, floppa-vpn }:
    let
      build = "x86_64-linux";
      pkgs = nixpkgs.legacyPackages.${build};
      cross = pkgs.pkgsCross.aarch64-multiplatform;
      crossMusl = pkgs.pkgsCross.aarch64-multiplatform-musl;

      kernel = cross.callPackage ./pkgs/kernel.nix { src = linux-omamobile; inherit omamobile; };
      initramfs = pkgs.callPackage ./pkgs/initramfs.nix {
        inherit omamobile crossMusl;
        authorizedKeys = ./keys/authorized_keys;
      };
      bootImages = pkgs.callPackage ./pkgs/boot-images.nix { inherit kernel initramfs omamobile; };

      kernel738 = cross.callPackage ./pkgs/kernel.nix {
        src = linux-cheetah-738; inherit omamobile; version = "7.3.8"; patchDir = null;
      };
      bootImages738 = pkgs.callPackage ./pkgs/boot-images.nix {
        kernel = kernel738; inherit initramfs omamobile;
        # Omamobile's Type-C bring-up overlays (USB-C-PLAN B4a + B4b): the MAX77759 TCPC node on, the
        # connector linked to the USB PHY (orientation switch) and to dwc3 (role switch, default
        # peripheral). B4a alone breaks the gadget here: with a port on the PHY and no
        # usb-role-switch, dwc3_get_extcon() follows the graph to the connector and defers forever.
        # tcpci_maxim stays blacklisted until loaded by hand; until then the PHY keeps VBUS forced
        # valid and dwc3 starts as a peripheral, as before.
        # suspend-pmic-test: the S2MPG12 main PMIC node on, for its RTC (rtc-s5m: battery-backed
        # time at boot, alarm wake; its shutdown hook clears the PMIC's restart bits, which
        # turned poweroff into a reboot). Omamobile ships cheetah with it disabled.
        # aoc-core-test, audio-amps-test, aoc-sound-test: the AoC (Trusty, GSA, its SysMMU and
        # mailboxes), the CS35L41 amplifiers on SPI and the AoC sound card (nixos/audio.nix).
        dtbOverlays = [ "usbc-tcpm-test" "usbc-role-test" "suspend-pmic-test"
                        "aoc-core-test" "audio-amps-test" "aoc-sound-test" ];
        # USB PD on: the connector's sink PDOs already match stock (5 V 3 A, 9 V 2.2 A, PPS 5-11 V 3 A).
        dtbEdits = [ "fdtput -d work/base.dtb /soc@0/usi@10d600c0/i2c@10d60000/usb-typec@25/connector pd-disable" ];
      };

      # Driver fixes ahead of kernel738, installed under updates/ (pkgs/kernel-modules.nix).
      kernelModules738 = cross.callPackage ./pkgs/kernel-modules.nix {
        kernel = kernel738;
        src = linux-cheetah-mods;
        modules = import ./kmods/list.nix;
      };

      # Development loop (tools/push-dev.sh): boot images around the Image and DTB of the
      # incremental build in kernel/out-7.3.8, staged in $CHEETAH_KDEV. Needs --impure. The
      # root's modules stay the Nix-built kernel's, so only for changes that keep them loadable.
      kernelDev =
        let dir = builtins.getEnv "CHEETAH_KDEV";
        in pkgs.runCommand "cheetah-kernel-dev" { passthru.modDirVersion = "7.3.8-cheetah-dev"; } ''
          mkdir -p $out/dtbs/exynos/google
          cp ${builtins.path { path = dir + "/Image"; name = "Image"; }} $out/Image
          cp ${builtins.path { path = dir + "/gs201-cheetah.dtb"; name = "gs201-cheetah.dtb"; }} \
            $out/dtbs/exynos/google/gs201-cheetah.dtb
        '';
      bootImagesDev = bootImages738.override { kernel = kernelDev; };

      mkSystem = kernel: nixpkgs.lib.nixosSystem {
        system = "aarch64-linux";
        specialArgs = {
          inherit kernel omamobile floppa-vpn;
          extraKernelModules = [ kernelModules738 ];
        };
        modules = [ ./nixos/configuration.nix floppa-vpn.nixosModules.default ./nixos/floppa.nix ];
      };
      # Default: the 7.3.8 rebase (booted 2026-12-09); rc6 kept as cheetah-rc6.
      nixosSystem = mkSystem kernel738;
    in {
      packages.${build} = {
        inherit initramfs;
        kernel = kernel738;
        bootImages = bootImages738;
        bootImages-dev = bootImagesDev;
        kernelModules = kernelModules738;
        kernel-rc6 = kernel;
        bootImages-rc6 = bootImages;
        kernelConfig = kernel.configfile;
        rootfs = nixosSystem.config.system.build.cheetahRootfs;
        default = bootImages738;
      };
      nixosConfigurations.cheetah = nixosSystem;
      nixosConfigurations.cheetah-rc6 = mkSystem kernel;

      # Incremental kernel work outside the sandbox: same cross toolchain and .config as the
      # Nix build. make ARCH=arm64 CROSS_COMPILE=$CROSS_COMPILE O=../out ...
      devShells.${build}.kernel = pkgs.mkShell {
        packages = [ cross.stdenv.cc pkgs.gnumake pkgs.bison pkgs.flex pkgs.bc pkgs.perl
                     pkgs.python3 pkgs.dtc pkgs.lz4 pkgs.cpio pkgs.kmod pkgs.ncurses pkgs.pkg-config
                     pkgs.openssl pkgs.elfutils pkgs.zlib ];
        CROSS_COMPILE = cross.stdenv.cc.targetPrefix;
        ARCH = "arm64";
        KCONFIG_NIX = "${kernel738.configfile}";
      };
    };
}
