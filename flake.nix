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
  };

  outputs = { self, nixpkgs, omamobile, linux-omamobile }:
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

      nixosSystem = nixpkgs.lib.nixosSystem {
        system = "aarch64-linux";
        specialArgs = { inherit kernel omamobile; };
        modules = [ ./nixos/configuration.nix ];
      };
    in {
      packages.${build} = {
        inherit kernel initramfs bootImages;
        kernelConfig = kernel.configfile;
        rootfs = nixosSystem.config.system.build.cheetahRootfs;
        default = bootImages;
      };
      nixosConfigurations.cheetah = nixosSystem;

      # Incremental kernel work outside the sandbox: same cross toolchain and .config as the
      # Nix build. make ARCH=arm64 CROSS_COMPILE=$CROSS_COMPILE O=../out ...
      devShells.${build}.kernel = pkgs.mkShell {
        packages = [ cross.stdenv.cc pkgs.gnumake pkgs.bison pkgs.flex pkgs.bc pkgs.perl
                     pkgs.python3 pkgs.dtc pkgs.lz4 pkgs.cpio pkgs.kmod pkgs.ncurses pkgs.pkg-config
                     pkgs.openssl pkgs.elfutils pkgs.zlib ];
        CROSS_COMPILE = cross.stdenv.cc.targetPrefix;
        ARCH = "arm64";
        KCONFIG_NIX = "${kernel.configfile}";
      };
    };
}
