# Modules rebuilt out of tree against the installed kernel (pkgs/kernel-modules.nix).
# tools/kmods-pack.sh exports these dirs from the kernel branch into kernel/kmods-src.
# Empty the list once the flake's kernel input has caught up with these commits.
[
  # the panel lowers its own rate while idle; compressed scanout and frame checksums
  # (overlays/decon-afbc.dtso), and a fix for false flip timeouts
  { dir = "drivers/gpu/drm/panel"; obj = "panel-samsung-s6e3hc4"; }
  { dir = "drivers/gpu/drm/google"; obj = "gs-decon";
    kbuild = "gs-decon-y := gs-decon-main.o gs-dqe.o\nobj-m += gs-decon.o"; }
  # memory up on a touch, and its levels above 2028 MHz with INT (overlays/idle-power.dtso)
  { dir = "drivers/devfreq"; obj = "gs201-mif-devfreq"; }
  # the GPU's clock follows its load instead of jumping to the top (nixos/hardware.nix)
  { dir = "drivers/devfreq"; obj = "governor_gpu_load"; }
  # CPU clocks up for a tap and while an application starts (nixos/hardware.nix)
  { dir = "drivers/cpufreq"; obj = "cpu-burst"; }
  # slows the GPU and the CPUs down when the battery sags (overlays/battery-limiter.dtso)
  { dir = "drivers/soc/samsung"; obj = "gs201-bcl"; }
]
