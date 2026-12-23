# Modules rebuilt out of tree against the installed kernel (pkgs/kernel-modules.nix).
# tools/kmods-pack.sh exports these dirs from the kernel branch into kernel/kmods-src.
# Empty the list once the flake's kernel input has caught up with these commits.
[
  # the cameras' power: the receiver and the lenses are off between streams (docs/camera.md)
  { dir = "drivers/media/i2c"; obj = "ak7375"; }
  { dir = "drivers/media/i2c"; obj = "imx386"; }
  { dir = "drivers/media/i2c"; obj = "s5kgn1"; }
  { dir = "drivers/media/platform/samsung/gs201-csis"; obj = "gs201-csis"; }
  { dir = "drivers/phy/samsung"; obj = "phy-gs201-mipi-dcphy-rx"; }
]
