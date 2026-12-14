# What this phone is, in one place: facts and boot settings for cheetah (Pixel 7 Pro), read by
# the initramfs, the boot images and the rest of the system. The boot images are built from
# this configuration (system.build.cheetahBootImages), so their command line is this
# generation's boot.kernelParams and their kernel is its kernel.
#
# The tools that build them (mkbootimg, avbtool, dtc) and the static initramfs come from the
# build machine's packages (specialArgs buildPkgs, crossMusl): the system itself is aarch64.
{ config, lib, buildPkgs, crossMusl, omamobile, pocketboot ? null, ... }:

let
  inherit (lib) mkOption types;
  cfg = config.cheetah;
  kernel = config.boot.kernelPackages.kernel;
  kernelImage = "${kernel}/${config.system.boot.loader.kernelFile}";
in
{
  options.cheetah = {
    compatible = mkOption {
      type = types.str;
      default = "google,gs201-cheetah";
      description = "The board's first compatible string; initramfs steps that touch hardware check it.";
    };

    display = {
      width = mkOption { type = types.int; default = 1440; };
      height = mkOption { type = types.int; default = 3120; };
      refreshRates = mkOption { type = types.listOf types.int; default = [ 60 120 ]; };
      scale = mkOption {
        type = types.float;
        default = 3.5;
        description = "UI scale (about Android's 411 dp width).";
      };
      panel = mkOption {
        type = types.attrs;
        default = lib.importJSON ../data/cheetah-panel.json;
        description = "Cutout and corner geometry from the stock framework overlay (data/cheetah-panel.json).";
      };
    };

    boot = {
      bootargs = mkOption {
        type = types.listOf types.str;
        default = [
          "console=tty0" "fbcon=font:TER16x32" "panic=10" "clk_ignore_unused" "pd_ignore_unused"
          "rdinit=/init" "mem_sleep_default=s2idle" "systemd.gpt_auto=0"
          # No default CMA area: under ABL's layout reserving its 384 MiB fails anyway; after a
          # kexec it succeeds at 0x9d000000 and gs-decon runs out of swiotlb bounce buffers.
          # Keep the default area disabled on both paths. Device-specific pools remain.
          "cma=0"
        ];
        description = ''
          The DTB's /chosen/bootargs before boot.kernelParams (ABL appends the vendor command
          line and its own words after them).
        '';
      };
      vendorCmdline = mkOption {
        type = types.str;
        default = "console=tty0 earlycon=exynos4210,0x10A00000 clk_ignore_unused pd_ignore_unused printk.devkmsg=on bootconfig";
      };
      socIds = mkOption {
        type = types.listOf types.str;
        default = [ "b0:0x9855001" "a0:0x9855000" ];
        description = "One DTB per soc_id in dtb.img, label:id; the first is the DTB as built.";
      };
      dtboBoardId = mkOption { type = types.str; default = "0x30306"; };
      dtboBoardRev = mkOption { type = types.str; default = "0x10000"; };
      vendorPagesize = mkOption { type = types.str; default = "0x800"; };
      dtbOverlays = mkOption {
        type = types.listOf types.str;
        default = [ ];
        description = "Bring-up overlays: ours (overlays/<name>.dtso) first, else Omamobile's.";
      };
      dtbEdits = mkOption {
        type = types.listOf types.str;
        default = [ ];
        description = "Extra commands on work/base.dtb after the overlays (overlays can't delete).";
      };
      # Footer and header values of the stock build on slot A (CP4A.261205.008.B2): equal to the
      # rollback index ABL stores, so nothing is raised and nothing reads as a rollback.
      osVersion = mkOption { type = types.str; default = "17.0.0"; };
      osPatchLevel = mkOption { type = types.str; default = "2026-12"; };
      avbRollbackIndex = mkOption { type = types.str; default = "1796428800"; };
      avbSecurityPatch = mkOption { type = types.str; default = "2026-12-05"; };
    };

    initramfs = {
      usbProduct = mkOption { type = types.str; default = "Pixel 7 Pro (NixOS)"; };
      rootMode = mkOption {
        type = types.nullOr (types.enum [ "persistent-development" "ram-rescue" ]);
        default = "persistent-development";
      };
      usbRecovery = mkOption {
        type = types.bool;
        default = false;
        description = ''
          Crash (so ABL counts a failed boot) when no USB host configures the gadget within
          ~65 s. Useful only while the slot isn't marked successful; otherwise it can only
          panic-loop.
        '';
      };
      writablePartitions = mkOption {
        type = types.listOf (types.enum [ "boot_b" "init_boot_b" "vendor_boot_b" "vendor_kernel_boot_b" "dtbo_b" "linux" ]);
        default = [ "boot_b" "init_boot_b" "vendor_boot_b" "vendor_kernel_boot_b" "dtbo_b" "linux" ];
        description = ''
          The storage guard's allowlist, in slot form (X_b = X of the running slot). Everything
          else on the UFS stays read-only.
        '';
      };
      simplefbTrigger = mkOption {
        type = types.listOf (types.listOf types.str);
        default = [ [ "0x1c240030" "0x3061" ] ];
        description = "address/value pairs written before the first frame (DECON0 TRIG_CON: unmask the hw trigger).";
      };
      pocketboot = mkOption {
        type = types.bool;
        default = pocketboot != null;
        description = "Run pocketboot before the handover (generation menu, kexec).";
      };
    };
  };

  config = {
    # The boot images carry these (cheetah.boot.bootargs ++ boot.kernelParams).
    boot.consoleLogLevel = lib.mkDefault 6;

    # pocketboot list / boot-next / menu-next-boot / kexec on the running system.
    environment.systemPackages = lib.optional (cfg.initramfs.pocketboot && pocketboot != null) pocketboot;

    system.build.cheetahDtb = buildPkgs.callPackage ../pkgs/cheetah-dtb.nix {
      inherit kernel omamobile;
      inherit (cfg.boot) dtbEdits dtbOverlays;
    };
    boot.bootspec.extensions."org.pocketboot.dtb.v1" = lib.mkIf cfg.initramfs.pocketboot {
      path = toString config.system.build.cheetahDtb;
    };

    system.build.cheetahInitramfs = buildPkgs.callPackage ../pkgs/initramfs.nix {
      inherit omamobile crossMusl;
      authorizedKeys = ../keys/authorized_keys;
      inherit (cfg) compatible;
      inherit (cfg.initramfs) usbProduct rootMode usbRecovery writablePartitions simplefbTrigger;
      pocketboot = if cfg.initramfs.pocketboot then pocketboot else null;
      runningKernel = kernelImage;
      runningDtb = config.system.build.cheetahDtb;
      kernelParams = config.boot.kernelParams;
    };

    system.build.cheetahBootImages = buildPkgs.callPackage ../pkgs/boot-images.nix {
      inherit kernel omamobile;
      initramfs = config.system.build.cheetahInitramfs;
      bootargs = lib.concatStringsSep " " (cfg.boot.bootargs ++ config.boot.kernelParams);
      inherit (cfg.boot) vendorCmdline socIds dtboBoardId dtboBoardRev vendorPagesize dtbOverlays
        dtbEdits osVersion osPatchLevel avbRollbackIndex avbSecurityPatch;
    };
  };
}
