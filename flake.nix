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
  };

  outputs = { self, nixpkgs, omamobile, linux-omamobile, linux-cheetah-738 }:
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
      };

      panelModule738 = cross.callPackage ./pkgs/panel-module.nix { kernel = kernel738; };

      mkSystem = kernel: nixpkgs.lib.nixosSystem {
        system = "aarch64-linux";
        specialArgs = {
          inherit kernel omamobile;
          extraKernelModules = nixpkgs.lib.optional (kernel == kernel738) panelModule738;
        };
        modules = [ ./nixos/configuration.nix ];
      };
      # Default: the 7.3.8 rebase (booted 2026-12-09); rc6 kept as cheetah-rc6.
      nixosSystem = mkSystem kernel738;
    in {
      packages.${build} = {
        inherit initramfs;
        kernel = kernel738;
        bootImages = bootImages738;
        panelModule = panelModule738;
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
