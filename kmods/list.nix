# Modules rebuilt out of tree against the installed kernel (pkgs/kernel-modules.nix).
# tools/kmods-pack.sh exports these dirs from the kernel branch into kernel/kmods-src.
# Empty the list once the flake's kernel input has caught up with these commits.
[
  # kernel738 (cheetah-7.3.8 at f65243ea4d) has tcpm/tcpci, the chargers and s5p-mfc fixes; ahead:
  { dir = "drivers/power/supply"; obj = "max77759_charger"; }  # no sleep while an input is there
]
