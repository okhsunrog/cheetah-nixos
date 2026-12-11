# Modules rebuilt out of tree against the installed kernel (pkgs/kernel-modules.nix).
# tools/kmods-pack.sh exports these dirs from the kernel branch into kernel/kmods-src.
# Empty the list once the flake's kernel input has caught up with these commits.
[
  { dir = "drivers/usb/typec/tcpm"; obj = "tcpm"; }            # discovery ends on Not_Supported / no answer
  { dir = "drivers/usb/typec/tcpm"; obj = "tcpci"; }           # SOP' only as VCONN source
  { dir = "drivers/power/supply"; obj = "max77759_charger"; }  # stock-like step-charging tiers
  { dir = "drivers/power/supply"; obj = "pca9468_charger"; }   # PPS start, tiers, unplug
  # skip data before the H.264 sequence header (Chromium), DEC_CMD_START
  { dir = "drivers/media/platform/samsung/s5p-mfc"; obj = "s5p-mfc"; kbuild = ''
      obj-m += s5p-mfc.o
      s5p-mfc-y += s5p_mfc.o s5p_mfc_intr.o s5p_mfc_dec.o s5p_mfc_enc.o s5p_mfc_ctrl.o s5p_mfc_pm.o
      s5p-mfc-y += s5p_mfc_opr.o s5p_mfc_opr_v5.o s5p_mfc_opr_v6.o s5p_mfc_cmd.o s5p_mfc_cmd_v5.o s5p_mfc_cmd_v6.o
    ''; }
]
