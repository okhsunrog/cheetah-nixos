{
  description = "Mainline Linux + NixOS on Pixel 7 Pro (cheetah, gs201), on Omamobile's hardware layer";

  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";
    # Omamobile: device descriptor, overlays, initramfs init, firmware tools.
    omamobile = {
      url = "github:derekross/omamobile/e30fb65eeb5e807c1b8040c3f3f63adc77339f75";
      flake = false;
    };
    # The same 905 commits (+ our AoC fix) rebased onto stable v7.3.8 (NOTES 2026-12-09).
    linux-cheetah-738 = {
      url = "git+file:///home/okhsunrog/cheetah_dev/upstream/linux-omamobile?ref=cheetah-7.3.8&shallow=1";
      flake = false;
    };
    # Trial kernel. Keep the 7.3.8 generation available for rollback.
    linux-cheetah-74 = {
      url = "git+file:///home/okhsunrog/cheetah_dev/upstream/linux-omamobile?ref=cheetah-7.4&shallow=1";
      flake = false;
    };
    # Sources of the modules in kmods/list.nix at a newer commit of the branch, exported by
    # tools/kmods-pack.sh (which also updates this lock), rebuilt against kernel738.
    linux-cheetah-mods = {
      url = "path:/home/okhsunrog/cheetah_dev/kernel/kmods-src";
      flake = false;
    };
    # Boot menu in the initramfs: NixOS generations, kexec into other kernels.
    pocketboot = {
      url = "git+file:///home/okhsunrog/code/rust/pocketboot";
      flake = false;
    };
    cheetah-shell.url = "git+file:///home/okhsunrog/cheetah_dev/cheetah-shell";
    # The KM003C meter app (pkgs/km003c-slint.nix).
    km003c-rs = {
      url = "git+file:///home/okhsunrog/code/rust/km003c-rs";
      flake = false;
    };
    # The owner's VPN client (CLI service + Tauri GUI); its packages are built with our pkgs.
    floppa-vpn = {
      url = "git+file:///home/okhsunrog/code/floppa-vpn";
      inputs.nixpkgs.follows = "nixpkgs";
    };
  };

  outputs = { self, nixpkgs, omamobile, linux-cheetah-738, linux-cheetah-74, linux-cheetah-mods, floppa-vpn, pocketboot, cheetah-shell, km003c-rs }:
    let
      build = "x86_64-linux";
      pkgs = nixpkgs.legacyPackages.${build};
      cross = pkgs.pkgsCross.aarch64-multiplatform;
      crossMusl = pkgs.pkgsCross.aarch64-multiplatform-musl;

      kernel738 = cross.callPackage ./pkgs/kernel.nix {
        src = linux-cheetah-738; inherit omamobile; version = "7.3.8";
      };
      kernel74 = cross.callPackage ./pkgs/kernel.nix {
        src = linux-cheetah-74; inherit omamobile; version = "7.4.0";
      };
      pocketbootPkg = crossMusl.pkgsStatic.callPackage ./pkgs/pocketboot.nix { src = pocketboot; };
      km003cSlint = cross.callPackage ./pkgs/km003c-slint.nix {
        target = nixpkgs.legacyPackages.aarch64-linux; src = km003c-rs;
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

      mkSystem = kernel: extraKernelModules: nixpkgs.lib.nixosSystem {
        system = "aarch64-linux";
        specialArgs = {
          inherit kernel omamobile floppa-vpn crossMusl;
          # Boot images and the initramfs are built with the build machine's tools
          # (nixos/device.nix); pocketboot is static for the initramfs.
          buildPkgs = pkgs;
          km003c-slint = km003cSlint;
          pocketboot = pocketbootPkg;
          inherit extraKernelModules;
        };
        modules = [
          ./nixos/configuration.nix
          floppa-vpn.nixosModules.default
          ./nixos/floppa.nix
          cheetah-shell.nixosModules.default
          {
            services.cheetah-shell = {
              enable = true;
              user = "okhsunrog";
              package = cheetah-shell.packages.${build}.phone;
            };
            systemd.services.cheetah-shell.serviceConfig.WorkingDirectory = "~";
          }
        ];
      };
      nixosSystem = mkSystem kernel738 (nixpkgs.lib.optional (import ./kmods/list.nix != [ ]) kernelModules738);
      # The 7.4 tree includes the driver fixes. Never load 7.3.8 updates here.
      nixosSystem74 = mkSystem kernel74 [ ];
      # Boot images are built from the system (nixos/device.nix, cheetah.boot.*): its kernel,
      # its boot.kernelParams, an initramfs that knows both.
      bootImages738 = nixosSystem.config.system.build.cheetahBootImages;
      bootImagesDev = bootImages738.override {
        kernel = kernelDev;
        # A development pair must never advertise the release image identity.
        initramfs = nixosSystem.config.system.build.cheetahInitramfs.override {
          runningKernel = "${kernelDev}/Image";
          runningDtb = null;
        };
      };
    in {
      packages.${build} = {
        initramfs = nixosSystem.config.system.build.cheetahInitramfs;
        pocketboot = pocketbootPkg;
        km003c-slint = km003cSlint;
        kernel = kernel738;
        bootImages = bootImages738;
        "kernel-7.4" = kernel74;
        "kernelConfig-7.4" = kernel74.configfile;
        "bootImages-7.4" = nixosSystem74.config.system.build.cheetahBootImages;
        bootImages-dev = bootImagesDev;
        kernelModules = kernelModules738;
        kernelConfig = kernel738.configfile;
        rootfs = nixosSystem.config.system.build.cheetahRootfs;
        default = bootImages738;
      };
      nixosConfigurations.cheetah = nixosSystem;
      nixosConfigurations.cheetah-74 = nixosSystem74;
      checks.${build} = import ./pkgs/cheetah-sleep/checks.nix {
        inherit pkgs;
        system = nixosSystem;
        kernel = kernel738;
      } // (nixpkgs.lib.mapAttrs'
        (name: value: nixpkgs.lib.nameValuePair "${name}-74" value)
        (import ./pkgs/cheetah-sleep/checks.nix {
          inherit pkgs;
          system = nixosSystem74;
          kernel = kernel74;
        }));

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
