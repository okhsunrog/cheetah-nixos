# Modules rebuilt out of tree against the installed kernel (pkgs/kernel-modules.nix).
# tools/kmods-pack.sh exports these dirs from the kernel branch into kernel/kmods-src.
# Empty the list once the flake's kernel input has caught up with these commits.
[
  { dir = "drivers/gpu/drm/google"; obj = "gs-decon"; kbuild = ''
      obj-m += gs-decon.o
      gs-decon-y := gs-decon-main.o gs-dqe.o
    ''; }
  { dir = "drivers/gpu/drm/panel"; obj = "panel-samsung-s6e3hc4"; }
  # kernel738 (cheetah-7.3.8 at f65243ea4d) has tcpm/tcpci, the chargers and s5p-mfc fixes; ahead:
  { dir = "drivers/power/supply"; obj = "max77759_charger"; }  # no sleep with an input; charge limit
  { dir = "drivers/power/supply"; obj = "pca9468_charger"; }   # pauses on a charge hold
  { dir = "drivers/media/platform/samsung/s5p-mfc"; obj = "s5p-mfc"; kbuild = ''
      obj-m += s5p-mfc.o
      s5p-mfc-y += s5p_mfc.o s5p_mfc_intr.o s5p_mfc_dec.o s5p_mfc_enc.o s5p_mfc_ctrl.o s5p_mfc_pm.o
      s5p-mfc-y += s5p_mfc_opr.o s5p_mfc_opr_v5.o s5p_mfc_opr_v6.o s5p_mfc_cmd.o s5p_mfc_cmd_v5.o s5p_mfc_cmd_v6.o
    ''; }                                                            # 10-bit HEVC/VP9, START fix
  { dir = "drivers/thermal"; obj = "thermal-virtual"; }
  { dir = "drivers/gpu/drm/google"; obj = "gs-dsim-cmd"; }        # idle power: underrun counter for gs-decon
  { dir = "drivers/devfreq"; obj = "gs201-mif-devfreq"; }         # idle power: MIF DVFS        # skin estimate from NTC zones (new)
]
