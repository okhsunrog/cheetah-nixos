# Modules rebuilt out of tree against the installed kernel (pkgs/kernel-modules.nix).
# tools/kmods-pack.sh exports these dirs from the kernel branch into kernel/kmods-src.
# Empty the list once the flake's kernel input has caught up with these commits.
[
  { dir = "drivers/usb/typec/tcpm"; obj = "tcpm"; }            # discovery ends on Not_Supported / no answer
  { dir = "drivers/usb/typec/tcpm"; obj = "tcpci"; }           # SOP' only as VCONN source
  { dir = "drivers/power/supply"; obj = "max77759_charger"; }  # stock-like step-charging tiers
  { dir = "drivers/power/supply"; obj = "pca9468_charger"; }   # PPS start, tiers, unplug
]
