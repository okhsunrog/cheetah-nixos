# Modules rebuilt out of tree against the installed kernel (pkgs/kernel-modules.nix).
# tools/kmods-pack.sh exports these dirs from the kernel branch into kernel/kmods-src.
# Empty the list once the flake's kernel input has caught up with these commits.
[
  { dir = "drivers/usb/typec/tcpm"; obj = "tcpm"; }
  { dir = "drivers/power/supply"; obj = "max17042_battery"; }
  { dir = "drivers/power/supply"; obj = "p9412_charger"; }
  { dir = "drivers/power/supply"; obj = "max77759_charger"; }
]
