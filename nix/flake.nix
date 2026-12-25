{
  description = "Mainline Linux + NixOS on Pixel 7 Pro (cheetah, gs201), on Omamobile's hardware layer";

  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";
    # Omamobile: device descriptor, overlays, initramfs init, firmware tools.
    omamobile = {
      url = "github:derekross/omamobile/e30fb65eeb5e807c1b8040c3f3f63adc77339f75";
      flake = false;
    };
    # Omamobile and Cheetah changes rebased on the upstream v7.4 tag.
    linux-cheetah-74 = {
      url = "git+https://github.com/okhsunrog/linux-cheetah?ref=cheetah-7.4&shallow=1";
      flake = false;
    };
    # Sources of the modules in kmods/list.nix at a newer commit of the branch, exported by
    # tools/kmods-pack.sh (which also updates this lock), rebuilt against kernel74.
    linux-cheetah-mods = {
      url = "git+https://github.com/okhsunrog/linux-cheetah?ref=cheetah-7.4&shallow=1";
      flake = false;
    };
    # Boot menu in the initramfs: NixOS generations, kexec into other kernels.
    pocketboot = {
      url = "github:okhsunrog/pocketboot";
      flake = false;
    };
    cheetah-shell.url = "github:okhsunrog/cheetah-shell";
    # The KM003C meter app (pkgs/km003c-slint.nix).
    km003c-rs = {
      url = "github:okhsunrog/km003c-rs";
      flake = false;
    };
    # The owner's VPN client (CLI service + Tauri GUI); its packages are built with our pkgs.
    floppa-vpn = {
      url = "github:okhsunrog/floppa-vpn";
      inputs.nixpkgs.follows = "nixpkgs";
    };
  };

  outputs = { self, nixpkgs, omamobile, linux-cheetah-74, linux-cheetah-mods, floppa-vpn, pocketboot, cheetah-shell, km003c-rs }:
    let
      build = "x86_64-linux";
      pkgs = nixpkgs.legacyPackages.${build};
      cross = pkgs.pkgsCross.aarch64-multiplatform;
      crossMusl = pkgs.pkgsCross.aarch64-multiplatform-musl;

      kernel74 = cross.callPackage ./pkgs/kernel.nix {
        src = linux-cheetah-74; inherit omamobile; version = "7.4.0";
      };
      pocketbootPkg = crossMusl.pkgsStatic.callPackage ./pkgs/pocketboot.nix { src = pocketboot; };
      km003cSlint = cross.callPackage ./pkgs/km003c-slint.nix {
        target = nixpkgs.legacyPackages.aarch64-linux; src = km003c-rs;
      };

      # Driver fixes ahead of kernel74, installed under updates/ (pkgs/kernel-modules.nix).
      kernelModules74 = cross.callPackage ./pkgs/kernel-modules.nix {
        kernel = kernel74;
        src = linux-cheetah-mods;
        modules = import ./kmods/list.nix;
      };

      # Development loop (tools/push-dev.sh): boot images around the Image and DTB of the
      # incremental build in kernel/out-7.4, staged in $CHEETAH_KDEV. Needs --impure. The
      # root's modules stay the Nix-built kernel's, so only for changes that keep them loadable.
      kernelDev =
        let dir = builtins.getEnv "CHEETAH_KDEV";
        in pkgs.runCommand "cheetah-kernel-dev" { passthru.modDirVersion = "${kernel74.modDirVersion}-dev"; } ''
          mkdir -p $out/dtbs/exynos/google
          cp ${builtins.path { path = dir + "/Image"; name = "Image"; }} $out/Image
          cp ${builtins.path { path = dir + "/gs201-cheetah.dtb"; name = "gs201-cheetah.dtb"; }} \
            $out/dtbs/exynos/google/gs201-cheetah.dtb
        '';

      mkSystem = kernel: extraKernelModules: nixpkgs.lib.nixosSystem {
        system = "aarch64-linux";
        specialArgs = {
          inherit kernel omamobile floppa-vpn crossMusl cross;
          # Boot images and the initramfs are built with the build machine's tools
          # (nixos/device.nix); pocketboot is static for the initramfs.
          buildPkgs = pkgs;
          km003c-slint = km003cSlint;
          pocketboot = pocketbootPkg;
          inherit extraKernelModules;
          gnssd = cross.callPackage ./pkgs/cheetah-gnssd.nix { };
          cheetah-keys = cross.callPackage ./pkgs/cheetah-keys.nix { };
          cheetah-slot = cross.callPackage ./pkgs/cheetah-slot.nix { };
          cheetah-finger = cross.callPackage ./pkgs/cheetah-finger.nix { };
        };
        modules = [
          ./nixos/configuration.nix
          floppa-vpn.nixosModules.default
          ./nixos/floppa.nix
          ./nixos/android.nix
          ./nixos/gnss.nix
          ./nixos/keys.nix
          ./nixos/slot.nix
          ./nixos/finger.nix
          cheetah-shell.nixosModules.default
          {
            services.cheetah-shell = {
              enable = true;
              user = "okhsunrog";
              package = cheetah-shell.packages.${build}.phone;
              # Checked by cheetah-keys (nixos/keys.nix).
              pinSocket = "/run/cheetah-keys/pin.sock";
              # nixos/slot.nix
              otherSystem = { name = "Android"; service = "cheetah-other-system.service"; };
            };
            systemd.services.cheetah-shell.serviceConfig.WorkingDirectory = "~";
          }
        ];
      };
      nixosSystem = mkSystem kernel74 (nixpkgs.lib.optional (import ./kmods/list.nix != [ ]) kernelModules74);
      # Boot images are built from the system (nixos/device.nix, cheetah.boot.*): its kernel,
      # its boot.kernelParams, an initramfs that knows both.
      bootImages74 = nixosSystem.config.system.build.cheetahBootImages;
      bootImagesDev = bootImages74.override {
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
        kernel = kernel74;
        bootImages = bootImages74;
        bootImages-dev = bootImagesDev;
        kernelModules = kernelModules74;
        kernelConfig = kernel74.configfile;
        rootfs = nixosSystem.config.system.build.cheetahRootfs;
        default = bootImages74;
      };
      nixosConfigurations.cheetah = nixosSystem;
      checks.${build} = import ./pkgs/cheetah-sleep/checks.nix {
        inherit pkgs;
        system = nixosSystem;
        kernel = kernel74;
      };

      # Incremental kernel work outside the sandbox: same cross toolchain and .config as the
      # Nix build. make ARCH=arm64 CROSS_COMPILE=$CROSS_COMPILE O=../out ...
      devShells.${build}.kernel = pkgs.mkShell {
        packages = [ cross.stdenv.cc pkgs.gnumake pkgs.bison pkgs.flex pkgs.bc pkgs.perl
                     pkgs.python3 pkgs.dtc pkgs.lz4 pkgs.cpio pkgs.kmod pkgs.ncurses pkgs.pkg-config
                     pkgs.openssl pkgs.elfutils pkgs.zlib ];
        CROSS_COMPILE = cross.stdenv.cc.targetPrefix;
        ARCH = "arm64";
        KCONFIG_NIX = "${kernel74.configfile}";
      };
    };
}
