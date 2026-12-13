# Modules rebuilt out of tree against the installed kernel (pkgs/kernel-modules.nix).
# tools/kmods-pack.sh exports these dirs from the kernel branch into kernel/kmods-src.
# Empty the list once the flake's kernel input has caught up with these commits.
[
  { dir = "drivers/soc/google/aoc"; obj = "aoc_core"; kbuild = ''
      ccflags-y += -I$(src)
      obj-m += aoc_core.o
      aoc_core-y := aoc.o aoc_ipc_core.o aoc_firmware.o aoc_service_core.o aoc_v1.o aoc_sensor_power.o
    ''; } # Retain BLK_AOC for suspend to RAM.
  { dir = "drivers/phy/samsung"; obj = "phy-gs201-pcie"; } # inactive link isolation for deep sleep
  { dir = "drivers/usb/typec/tcpm"; obj = "tcpm"; } # serialize early port_type requests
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
  { dir = "drivers/devfreq"; obj = "gs201-mif-devfreq"; }         # idle power: MIF DVFS
  # wifi-power: PCIe L1 substates. drivers/pci whole, because pcie-designware.h
  # includes ../../pci.h (kernel.dev has no drivers/ headers).
  { dir = "drivers/pci"; obj = "pcie-gs201"; kbuild = ''
      obj-m += pcie-gs201.o
      pcie-gs201-y := controller/dwc/pcie-gs201.o
    ''; }
  # wifi-power: brcmfmac deep sleep, pm2_sleep_ret, no register read in the poll.
  { dir = "drivers/net/wireless/broadcom/brcm80211"; obj = "brcmfmac"; kbuild = ''
      ccflags-y += -I$(src)/brcmfmac -I$(src)/include
      ccflags-$(CONFIG_BRCMDBG) += -DDEBUG
      obj-m += brcmfmac.o
      brcmfmac-y := $(addprefix brcmfmac/, cfg80211.o chip.o fwil.o fweh.o p2p.o proto.o common.o core.o firmware.o fwvid.o feature.o btcoex.o vendor.o pno.o xtlv.o bcdc.o fwsignal.o commonring.o flowring.o msgbuf.o sdio.o bcmsdh.o pcie.o)
      brcmfmac-$(CONFIG_BRCMDBG) += brcmfmac/debug.o
      brcmfmac-$(CONFIG_BRCM_TRACING) += brcmfmac/tracepoint.o
      brcmfmac-$(CONFIG_OF) += brcmfmac/of.o
      brcmfmac-$(CONFIG_DMI) += brcmfmac/dmi.o
      brcmfmac-$(CONFIG_ACPI) += brcmfmac/acpi.o
    ''; }        # skin estimate from NTC zones (new)
]
