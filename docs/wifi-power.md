# Wi-Fi idle power on cheetah (BCM4389 over PCIe): research and implementation

Date 2026-12-13. Kernel branch `wifi-power` in `upstream/linux-omamobile` (worktree
`kernel/wt-wifi`), on `cheetah-7.3.8` (050a109650). Build dir `kernel/out-wifi`. Nothing has run on
the phone yet: every number below "expected" is an estimate to be checked with the test plan
(section 6).

Path abbreviations:

- `K/` = `kernel/wt-wifi` (our tree, branch `wifi-power`)
- `D/` = `tmp/dhd-src/bcm4389`: Google's bcmdhd for this chip,
  `android.googlesource.com/kernel/google-modules/wlan/bcmdhd/bcm4389`, branch
  `android-gs-pantah-6.1-android16` @ 1366c40e1c7e (shallow clone)
- `G/` = `tmp/dhd-src/soc-gs/drivers/pci/controller/dwc`: Google's Exynos PCIe RC driver,
  `kernel/google-modules/soc/gs`, same branch @ 057ab18a9cc0 (sparse clone)
- `S/` = `reference/stock-cp4a` (`dmesg.txt` line numbers after stripping the ANSI colours)
- `M/` = `tmp/dlkm-wifi`: `bcmdhd4389.ko`, `pcie-exynos-gs.ko` from the CP4A `vendor_dlkm.img`
- `O/` = `upstream/omamobile`

## 0. Summary

The Wi-Fi/BT supply (VSYS_PWR_WLAN_BT) draws 200-225 mW on NixOS against 43 mW on stock, in the
same state (connected, idle, screen on). The radio settings are not the main difference: stock
runs PM2 (`SUPPORT_PM2_ONLY`, `D/Kbuild:482,606`) and keeps the firmware's defaults with the
screen on (the "optimised preinit" leaves them to the firmware, `S/dmesg.txt:2933`). The
difference is in how the host drives the chip. Four things keep the BCM4389 awake under
brcmfmac and not under bcmdhd:

| # | Cause | Stock (bcmdhd + pcie-exynos-gs) | NixOS before this branch | Fix here | Expected on the WLAN rail |
|---|---|---|---|---|---|
| 1 | **Host power-domain requests** | released after firmware boot; only ARM/backplane requested around each backplane access | all four domains (PCIe, ARM/BP, MAC aux, MAC main) requested as long as brcmfmac is bound | `brcmfmac.deep_sleep=1` | large, likely the main part [I] |
| 2 | **Firmware deep sleep** (inband device wake) | on: "FW supports Inband dw ? Y", "ENABLING DW:2" | host cap says "no device wake", which is bcmdhd's "Disable DS altogether" | `brcmfmac.deep_sleep=2` | large together with 1 [I] |
| 3 | **PM2 return-to-sleep time** | firmware default (bcmdhd never sets `pm2_sleep_ret`) | **2000 ms**: cfg80211's -1 timeout clamped by `min_t(u32, ...)` | default fixed + `pm2_sleep_ret` param | 0-80 mW, depends on background traffic [I] |
| 4 | **PCIe L1.2** | on (`use-l1ss = "true"`, `exynos_pcie_rc_l1ss_ctrl()`) | ASPM L1 only: no `supports-clkreq` in the cheetah DT, DT ASPM default excludes L1SS, endpoint LTR max latency 0 | overlay `wifi-power` + RC driver | about -60 mW (panther: 281 → 221 mW), plus ~115 mW on the PCIe PHY LDOs, which are not on this rail |
| 5 | Runtime PM: D3 and PHY off after ~1.5 s idle | on ("DHD Runtime PM Timer ON", L1SS off/on every ~1.5 s) | none | not done (section 7) | the rest of the gap [I] |

Also fixed: the BCM4389 D2H poll read a chip register every 10 ms for 500 ms after every
interrupt, only for a debug message, which takes the link out of L1/L1.2 a hundred times a second.

[I] = inferred, not measured. The 0/1/2 levels of `deep_sleep` exist so that each step can be
measured on its own (section 6). Pass criteria: WLAN rail at or below 80 mW connected and idle,
no Wi-Fi drop over 30 min, iperf3 within 10 % of the baseline.

## 1. Findings

### 1.1 What stock does (bcmdhd 101.102.28.28, firmware 20.101.91)

Build flags (`D/Kbuild`): `PCIE_INB_DW` (143), `DHD_PCIE_RUNTIMEPM -DMAX_IDLE_COUNT=5` (569),
`SUPPORT_PM2_ONLY` (482, 606: "Set PM 2 always regardless suspend/resume"),
`ENABLE_MAX_DTIM_IN_SUSPEND`, `SUPPORT_DEEP_SLEEP` (478-479), `DISABLE_PM_BCNRX` (367),
`ARP_OFFLOAD_SUPPORT` (105), `NDO_CONFIG_SUPPORT`/`IPV6_NDO_SUPPORT` (617-619), `APF` (351),
`BCMPCIE_OOB_HOST_WAKE` (580).

Stock boot (`S/dmesg.txt`): 2509 `dhd_plat_l1ss_ctrl: Control L1ss RC side 0` (off during firmware
download, JIRA SWWLAN-139454 in `D/dhd_linux.c:10232,15829`), 2900 "FW supports Inband dw ? Y",
2915 "ENABLING DW:2" (`DEVICE_WAKE_INB`, `D/dhd_pcie.h:145-151`), 2933 "hostwake_oob enabled",
2964 "arp_enable:1 arp_ol:0", 2975 L1SS RC side on, 3039 "DHD Runtime PM Timer ON", 3340
"SETSUSPENDMODE 1" (screen off). From 73 s on, `dhd_plat_l1ss_ctrl` alternates 0/1 every ~1-4 s:
that is the runtime PM suspend/resume of the bus (`D/dhd_pcie_linux.c:1180,1298`).

**Power domains.** The BCM4389 is a multi-backplane chip (`D/include/siutils.h:963-969`
`MULTIBP_CAP`). bcmdhd requests the four save/restore domains only for the firmware download and
reset (`dhd_bus_pcie_pwr_req_reload_war()`, `D/dhd_pcie.c:843`), clears them in `dhd_bus_init()`
(`D/dhd_pcie.c:14251`, `dhd_bus_pcie_pwr_req_clear_reload_war()`), clears the ARM/BP request and
its DAR copy at the end of `dhdpcie_readshared()` (`D/dhd_pcie.c:14093-14102`), and from then on
requests only ARM/BP around each backplane access, reference-counted
(`_dhd_bus_pcie_pwr_req_cmn()` / `_clear_cmn()`, `D/dhd_pcie.c:751-830`; callers: console poll
3416, membytes 5640, `dhd_bus_cmn_readshared/writeshared` 6522/6690, mailbox 13155/13221).
It reaches the PCIe core's registers (doorbells, mailbox interrupt status) through the core's own
BAR0 window at +0x2000 (`D/aiutils.c:986-994`, `PCI_16KB0_PCIREGS_OFFSET` in
`D/include/pcicfg.h:652`), not through the backplane.

brcmfmac (`K/.../brcmfmac/pcie.c`, `brcmf_pcie_srpwr_request()`, commit e68fe01876) requests all
four domains and the DAR ARM/BP copy at probe and reset, and its commit message says it: "The
requests stay on while the driver is bound, which costs idle power ... releasing them once the
firmware runs is left for later."

**Deep sleep.** `dhd_set_host_cap()` (`D/dhd_msgbuf.c:3829-3875`) writes
`HOSTCAP_DS_INBAND_DW | HOSTCAP_DS_NO_OOB_DW` when the firmware has `PCIE_SHARED_INBAND_DS`
(`D/include/bcmpcie.h:117`), and only `HOSTCAP_DS_NO_OOB_DW` in the "Disable DS altogether"
branch (3872). brcmfmac writes the latter (`brcmf_pcie_set_host_cap()`), so the firmware never
asks to sleep. The handshake: `dhd_bus_handle_mb_data()` (`D/dhd_pcie.c:12903-13115`, DS-ENTER-REQ
→ DS-ACK when `host_active_cnt == 0`; DS-EXIT-NOTE → device wake released),
`dhd_bus_inb_set_device_wake()` (12240-12364, H2D `DEVICE_WAKE` 0x40 / `DS_ACTIVE` 0x20, wait up
to `DS_EXIT_TIMEOUT` 1000 ms, `D/dhd_proto.h:73`; no wait in atomic context, 1 ms delay),
`dhd_prot_inc_hostactive_devwake_assert()` around H2D posts (`D/dhd_msgbuf.c:5619-5650`), mailbox
bits in `D/include/bcmpcie.h:484-529`. Omamobile noted the gap at bring-up: "Inband device wake
... the host opts in, and brcmfmac doesn't. Expect no deep sleep, so more power use"
(`O/device/cheetah/WIFI-BATTERY-PLAN.md:238`).

**PM2 return-to-sleep.** bcmdhd sets `pm2_sleep_ret` only in the `DHD_CUSTOM_CONFIG_RTS_IN_SUSPEND`
option (`D/dhd_common.c:11544-11575`; default 200 ms, 20 ms in suspend, `D/dhd.h:4649-4653`),
which is not in the Kbuild: stock runs the firmware's default. brcmfmac's
`brcmf_cfg80211_set_power_mgmt()` writes `min_t(u32, timeout, BRCMF_PS_MAX_TIMEOUT_MS)`;
cfg80211 passes `wdev->ps_timeout`, which is -1 unless set through the wireless extensions
(`K/net/wireless/core.c:1697`, `nl80211.c:15000`; `CONFIG_CFG80211_WEXT` is off here), so the
firmware gets 2000 ms: after every frame the radio stays awake for 2 s. That also explains why
power save made only a 95 mW difference (305 vs 210 mW) on our measurements and none in
Omamobile's.

**L1 substates.** `G/pcie-exynos-rc.c:4269-4598` `exynos_pcie_rc_set_l1ss()`, Wi-Fi branch, in this
order: RC `L1SS_CONTROL2` T_POWER_ON 200 us (0xa1), RC DBI 0xb44 = 0xea (T_POWER_OFF 2,
T_L1.2 10, T_PCLKACK 3), RC LTR enable, RC `L1SS_CONTROL` LTR_L1.2_THRESHOLD 0x40a0 (160 x 1024 ns)
and Common_Mode_Restore 0x20|0x0a (42 us) and the four enables; EP T_POWER_ON 200 us, **EP LTR Max
Snoop/No-Snoop Latency 3 x 1048576 ns** (`WIFI_L1SS_LTR_LATENCY` 0x1b4), EP LTR enable, EP L1SS
control; then ASPM L1 + Common Clock on both ends, `CLKREQ_EN` on the EP
(`G/pcie-exynos-rc.h:142-177,250-276`). bcmdhd calls it through `dhd_plat_l1ss_ctrl()`
(`D/dhd_custom_google.c:933`): off before the firmware download and around bus suspend, on after.
Stock DT: `use-l1ss = "true"`, `use-ia = "true"` on `pcie@14520000` (`S/device-tree.tar`).

Our RC driver already had the root port's half (commit 21c80b228d, Ángel René, panther): the L1SS
capability (L1.1/L1.2 ASPM+PCI-PM, Common_Mode_Restore 42 us, T_POWER_ON 200 us), DBI 0xb44, the
I/A sequencer that re-locks the CDR on L1.2 exit, ELBI `DBI_L1_EXIT_DISABLE`, the Q-channel gating
as Google (`K/drivers/pci/controller/dwc/pcie-gs201.c:384-456`). It is gated on the DT property
`supports-clkreq`, which `gs201-cheetah.dts` does not have: that is why `lspci` shows the root
port's L1SubCap empty. Panther test there: PCIe PHY rails LDO3S + LDO18S 71 + 48 → 4 + 0 mW, Wi-Fi
VSYS 281-286 → 221-224 mW, with `pcie_aspm.policy=powersupersave`. What was still missing:

- On DT platforms the PCI core enables only L0s and L1 by default
  (`K/drivers/pci/pcie/aspm.c:885-930`), so the substates stay off unless user space or
  `powersupersave` switches them on. With policy `default`, `link/clkpm` follows
  `clkpm_default` (0), which is why writing 1 there did nothing.
- ASPM L1.2 needs LTR on the whole path (`aspm.c:808`, `ltr_path`) and a latency tolerance above
  LTR_L1.2_THRESHOLD. The PCI core enables LTR (`pci_configure_ltr()`) but never programs the
  endpoint's LTR Max Latency registers on DT platforms (only ACPI `_DSM` and vmd do,
  `K/drivers/pci/controller/vmd.c:920-953`). With them at zero the device may report no tolerance
  at all, so the link would stop at L1.1. Google writes 3 ms.

Values, Google vs mainline after this branch: T_POWER_ON 200 us on both ends (same; the PCI core
takes the larger of the two capabilities, the BCM4389 advertises 50 us); Common_Mode_Restore 42 us
(same); LTR_L1.2_THRESHOLD 160 us (Google) vs 2 + 4 + 42 + 200 = 248 us (PCI core's formula,
`aspm.c:715`): a little more conservative; DBI 0xb44 0xea (same); LTR max 3 ms (same).

### 1.2 What the 43 mW stock number includes

Screen on, connected, Bluetooth on (stock does not soft-block it), radio at the firmware's
defaults (DTIM skipping, packet filters, APF and RA filtering are only applied in
`dhd_set_suspend()` with the screen off, `D/dhd_linux.c:2267-2480`), runtime PM and deep sleep
on. So brcmfmac's radio configuration is not behind with the screen on; the host protocol is.

## 2. PCIe L1 substates (deliverable 1)

What the gs201 RC needs, and where it is now:

| Item | Where |
|---|---|
| CLKREQ# pin gph2-1 in function 2 | `pcie1_clkreq` in `pcie_1`'s `pinctrl-0` (already) |
| Root port L1SS capability: L1.1/L1.2 ASPM + PCI-PM, CM restore 42 us, T_POWER_ON 200 us | `gs201_pcie_setup_l1ss()` (21c80b228d), when `supports-clkreq` |
| L1.2 entry timings DBI 0xb44 = 0xea | same |
| CDR re-lock on L1.2 exit (I/A sequencer) | `gs201_pcie_ia_program()` (already, `use_ia=1` default) |
| No forced L1 exit on DBI access, L1 exit in hardware mode, Q-channel as Google | `gs201_pcie_setup_elbi()` (already) |
| PHY: L1.2 power-down support | PHY CAL table (already; panther showed the LDOs drop) |
| **Enable L1.1/L1.2 (+ ClockPM) on both ends** | **new** `gs201_pcie_host_post_init()`: `pci_enable_link_state_locked(PCIE_LINK_STATE_ALL)` per device, as qcom/vmd |
| Common_Mode_Restore, T_POWER_ON, LTR_L1.2_THRESHOLD in both ends' control registers | PCI core `aspm_calc_l12_info()` from the capabilities |
| LTR enable on RC and EP | PCI core `pci_configure_ltr()` |
| **EP LTR Max Snoop/No-Snoop latency 3 ms** | **new** `gs201_pcie_set_ltr_max()`, if they read 0 |
| `supports-clkreq` on `&pcie_1` | **new** `nix/overlays/wifi-power.dtso` |

There is no extra handshake with the endpoint on stock beyond this: bcmdhd only switches L1SS off
for the firmware download and bus suspend (and Google's `exynos_pcie_l1_exit()` software L1 exit
is used only with `DHD_PCIE_L1_EXIT_DURING_IO`, not in this build). brcmfmac clears the
endpoint's ASPM bits around its own reset/FLR and restores config space after it.

Switches: module parameter `pcie_gs201.l1ss=0` (no L1SS capability, nothing enabled), or drop the
overlay, or at runtime `echo 0 > /sys/bus/pci/devices/0000:01:00.0/link/l1_2_aspm` (and
`l1_1_aspm`, `clkpm`).

Built as modules: `CONFIG_PCIE_GS201=m`, `CONFIG_PHY_GS201_PCIE=m`, `CONFIG_PCIEASPM=y`
(built in), `CONFIG_PCIEASPM_DEFAULT=y`. No kernel rebuild or config change needed.

## 3. Wi-Fi driver side (deliverable 2)

### 3.1 What brcmfmac can do, and what stock does

| Knob | brcmfmac | Stock bcmdhd | Recommendation |
|---|---|---|---|
| PM mode | `iw set power_save on` → PM_FAST (2); PM_MAX only during WoWLAN suspend | PM2 always (`SUPPORT_PM2_ONLY`) | keep on (NM `wifi.powersave=3`) |
| PM2 return-to-sleep | 2000 ms (bug) → firmware default with this branch; `brcmfmac.pm2_sleep_ret=<ms>` | firmware default | default; try 50-100 ms if traffic is bursty |
| Firmware deep sleep, host power requests | none → `brcmfmac.deep_sleep=1/2` | yes | 2 once it passes W3 |
| DTIM skip (`bcn_li_dtim`), listen interval | not set (wake every DTIM) | 0 with screen on; up to ~925 ms (`MAX_DTIM_ALLOWED_INTERVAL`) with screen off | nothing for now (no knob; a later patch could tie it to WoWLAN/suspend) |
| ARP offload, ND offload | on by default (`arp_ol` agent + peer auto-reply, `arpoe`, `ndoe`), host IPs pushed (`brcmf_inetaddr_changed()`), off while `IFF_ALLMULTI`/promisc | ARP offload on in suspend only | check `ip link show wlp1s0` has no `ALLMULTI`/`PROMISC` |
| Multicast filtering | `mcast_list` from the netdev; `allmulti` if requested | `allmulti` 0 in suspend (`PASS_ALL_MCAST_PKTS`) | avoid services that join many groups or set allmulti |
| Packet filters / APF | none | APF + unicast-only filter in suspend | nothing (screen-on idle doesn't use them on stock either) |
| Roaming | firmware roaming on, trigger -75 dBm (`WL_ROAM_TRIGGER_LEVEL`), `roamoff=1` hands it to wpa_supplicant | firmware roaming, trigger -75 dBm | keep |
| `feature_disable` | bitmask of `BRCMF_FEAT_*` (feature.h): MBSS, MCHAN, PNO, WOWL, P2P, RSDB, TDLS, ... | n/a | not a power knob; leave 0 |
| `p2pon` | 0 (no legacy p2p) | p2p-dev and aware interfaces exist but idle | leave 0 |

### 3.2 NixOS settings (suggested, not applied)

```nix
# NetworkManager: power save explicitly on (3 = enable) for every Wi-Fi connection.
networking.networkmanager.wifi.powersave = true;

# brcmfmac: deep sleep step by step (0 = as before, 1 = power domains released,
# 2 = + firmware deep sleep). Start with 1 for test W3a, then 2.
boot.extraModprobeConfig = ''
  options brcmfmac deep_sleep=2
'';
# Optional, only if test W2 shows the firmware default is too long:
#   options brcmfmac deep_sleep=2 pm2_sleep_ret=100

# The DT overlay (after the ones already listed):
cheetah.boot.dtbOverlays = [ /* ... */ "wifi-power" ];
```

NetworkManager's own background scan stays at wpa_supplicant's `simple:30:-70:86400` (a scan
every 30 s only below -70 dBm) unless the connection is WPA-Enterprise or several APs of the SSID
were seen; at -55 dBm next to the AP it does not scan. Worth checking during the tests: no
`IFF_ALLMULTI` on `wlp1s0`, and what else talks on the network (`tcpdump -i wlp1s0 -n` for a
minute: mDNS, SSDP, ARP storms and NTP polls each wake the radio).

## 4. Changes

Branch `wifi-power` (6 commits on `cheetah-7.3.8`):

| Commit | What |
|---|---|
| `PCI: dwc: gs201: Enable L1 PM Substates on the Wi-Fi link by default` | post_init: device in D0, `pci_enable_link_state_locked(PCIE_LINK_STATE_ALL)`; EP LTR max latency 3 ms if 0; `l1ss` module param (default 1) |
| `wifi: brcmfmac: keep the firmware's PM2 return-to-sleep time by default` | no `pm2_sleep_ret` write when cfg80211's timeout is -1 |
| `wifi: brcmfmac: add a pm2_sleep_ret module parameter` | `brcmfmac.pm2_sleep_ret` (0644, ms, -1 default) |
| `wifi: brcmfmac: pcie: don't read the mailbox status from the D2H poll` | the 10 ms poll touches only host memory |
| `wifi: brcmfmac: pcie: optionally release the BCM4389 power domains` | `deep_sleep>=1`: PCIe core registers via BAR0+0x2000, domain requests released after `brcmf_attach()`, ARM/BP requested around each TCM access, all requested again before reset/remove |
| `wifi: brcmfmac: pcie: support the inband device wake deep sleep` | `deep_sleep=2`: `HOSTCAP_DS_INBAND_DW`, bcmdhd's host state machine, `ds_hold`/`ds_release` bus ops around every msgbuf submission, D3 integration, debugfs `deep_sleep` |

DT: `nix/overlays/wifi-power.dtso` (`supports-clkreq` on `&pcie_1`). Test only:
`nix/overlays/wifi-power-odpm.dtso` (LDO3S/LDO18S on two S2MPG13 meter channels instead of GNSS
core and camera, which read ~0 on NixOS; apply after `odpm`).

Build check (2026-12-13): full `Image modules dtbs` in `kernel/out-wifi` from
`nix eval --raw ~/cheetah_dev/nix#kernelConfig` + olddefconfig, then the touched objects with
`W=1`: no errors, no warnings. `checkpatch.pl -g cheetah-7.3.8..wifi-power`: 0 errors, 0
warnings (two CHECKs: a double blank line in brcmfmac's own style, `spinlock_t` with its comment
on the block above). Both overlays compile with `dtc -@` and apply with `fdtoverlay` to the built
`gs201-cheetah.dtb` (`supports-clkreq` lands on `/soc@0/pcie@14520000`; `wifi-power-odpm` stacks
on `odpm`). The two list.nix entries below were built the way `nix/pkgs/kernel-modules.nix`
does it (script `tmp/kmods-wifi-test.sh`, against `out-wifi`): `brcmfmac.ko` and
`pcie-gs201.ko` link, `modinfo` shows `deep_sleep`, `pm2_sleep_ret` and `l1ss`.

## 5. Deploy

Both drivers are modules; the kernel image stays.

1. `tools/kmods-pack.sh wifi-power` (the branch is `cheetah-7.3.8` plus these commits, so the other listed modules come out as before; exports the listed dirs and updates the
   flake input).
2. Suggested additions to `nix/kmods/list.nix` (not applied):

```nix
  # wifi-power: PCIe L1 substates. drivers/pci whole, because pcie-designware.h
  # includes ../../pci.h (kernel.dev has no drivers/ headers).
  { dir = "drivers/pci"; obj = "pcie-gs201"; kbuild = ''
      obj-m += pcie-gs201.o
      pcie-gs201-y := controller/dwc/pcie-gs201.o
    ''; }
  # wifi-power: brcmfmac deep sleep, pm2_sleep_ret, poll. The parent dir for ../include.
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
    ''; }
```

The vendor modules `brcmfmac-wcc/-cyw/-bca` stay the installed kernel's: the only header change
they see is two members appended to `struct brcmf_bus_ops`, which they don't use. The PHY driver
(`phy-gs201-pcie`) is unchanged.

3. Add `"wifi-power"` (and, for test W1 only, `"wifi-power-odpm"` after `"odpm"`) to
   `cheetah.boot.dtbOverlays`; the modprobe options from 3.2 per test step.
4. `PHONE=root@10.77.77.139 tools/deploy.sh switch` (boot images change because of the overlay,
   so flash/push as usual for a DTB change), reboot.

Check after boot: `modinfo -F parm brcmfmac | grep -E 'deep_sleep|pm2_sleep_ret'`,
`modinfo -F parm pcie_gs201 | grep l1ss`, `dmesg | grep -E 'L1 PM Substates advertised|power
domain requests released|inband device wake'`.

## 6. Test plan

Same conditions as the 2026-12-13 baseline for every arm: connected to the same AP, phone in the
same place, Bluetooth soft-blocked, screen on at the same brightness and idle (then repeat the
final arm screen off and awake), no SSH session open during the windows (use a short `ssh ... 'sleep
2; python3 odpm.py -t 120 -n 3 > /tmp/w.txt' &` and read the file later, or run it from a local
shell). Each arm: `python3 odpm.py -t 120 -n 3 --sort`, read `VSYS_PWR_WLAN_BT` (and
`L3S_PCIE1`, `L18S_PCIE1` with the test overlay) and the battery line. Alternate arms where a
runtime switch exists (ABAB).

| Test | Setup | Check | Expected WLAN rail | Pass |
|---|---|---|---|---|
| W0 | current system | baseline | 200-225 mW | — |
| W1 | overlay `wifi-power` (+ `wifi-power-odpm`), new `pcie-gs201`, brcmfmac `deep_sleep=0` | `lspci -vvv -s 01:00.0` and `-s 00:00.0`: `L1SubCap: ... ASPM_L1.2+ ASPM_L1.1+`, `L1SubCtl1: ... ASPM_L1.2+ ASPM_L1.1+` on both; `LnkCtl: ASPM L1 Enabled; ... ClockPM+`; `DevCtl2: ... LTR+` on both; the EP's `LTR` ext. capability `Max snoop latency: 3145728ns`; `cat /sys/bus/pci/devices/0000:01:00.0/link/l1_2_aspm` = 1. A/B: `echo 0 > .../link/l1_2_aspm; echo 0 > .../link/l1_1_aspm` vs 1 | -40 to -60 mW vs W0; L3S + L18S from ~100+ to < 10 mW | WLAN rail drops; PHY LDOs drop; no `link down`/`completion timeout` in dmesg; iperf3 within 10 % |
| W2 | + new brcmfmac (`pm2_sleep_ret` fix), `deep_sleep=0` | A/B on one boot: `echo 2000 > /sys/module/brcmfmac/parameters/pm2_sleep_ret; iw dev wlp1s0 set power_save off; iw dev wlp1s0 set power_save on` (old behaviour) vs the same with `200` | 0-80 mW below W1, more on a busy LAN | lower with 200 than with 2000; ping RTT to the AP may rise by up to a beacon interval |
| W3a | `deep_sleep=1` (reload: `modprobe -r brcmfmac_wcc brcmfmac; modprobe brcmfmac deep_sleep=1`, or reboot with the option) | dmesg "power domain requests released, powerctl 0x...": the value's bits 11:8 must be 0; `cat /sys/kernel/debug/ieee80211/phy0/deep_sleep` shows "power domains released: yes"; no "backplane not up" warnings | lower than W2 if the firmware power-gates without deep sleep; may be ~W2 [I] | Wi-Fi works, no firmware trap (`dmesg | grep -i 'trap\|halt\|crash'`) |
| W3b | `deep_sleep=2` | dmesg "inband device wake deep sleep on"; debugfs `deep_sleep`: `acks` and `exit notes` keep rising at idle, `exit timeouts` 0, `mailbox send failures` 0, state mostly `sleep` | the target: ≤ 80 mW; stock-like 40-60 mW if runtime PM is not the rest of the gap | ≤ 80 mW; no drop in 30 min (`ping -i 5` to the AP from a second machine, `journalctl -u NetworkManager`), iperf3 down/up within 10 % of W0, SSH interactive latency fine |
| W4 | W3b, screen off (awake, `echo 1 > /sys/class/backlight/.../bl_power` or the shell's blank) | | ≤ 60 mW (stock 31) | |
| W5 | W3b + `systemctl suspend` / resume 3 times | Wi-Fi back after each resume, debugfs state returns to `active`/`sleep` | — | no "Timeout on response for entering D3", no stuck state `host wake wait` |

iperf3: `iperf3 -c <pc> -t 20` and `-R`, 3 runs each, compare medians. Expected unchanged (the
link only leaves L1.2 for 200 us + CDR re-lock; DHD also turns L1SS off only around bus suspend).

If W3b shows `exit timeouts` or Wi-Fi stalls: note the debugfs counters and
`dmesg | grep brcmf`, then go back to `deep_sleep=1`. If W1 shows link-down errors or Wi-Fi fails
to come up: `pcie_gs201.l1ss=0` (or drop the overlay), and report `lspci -vvv` plus the
`pcie-gs201` history dump.

## 7. Not done, next steps

- **Runtime PM of the bus** (stock: after ~1.5 s idle, D3 inform, L1SS off, link to L2 and the PHY
  off through `exynos_pcie_pm_suspend()`, waking on the WL_HOST_WAKE GPIO gpa6-1 with
  `bus:hostwake_oob`). Needs a host-wake interrupt in brcmfmac and PM ops in `pcie-gs201`; the
  remaining gap after W3b, if any, is most likely here.
- DTIM skipping with the screen off (`bcn_li_dtim`, `MAX_DTIM_ALLOWED_INTERVAL` 925 ms), APF.
- If W3a/W3b pass, make `deep_sleep=2` the default for the BCM4389 family.

## 8. Rollback

- L1SS: `pcie_gs201.l1ss=0` on the kernel command line or in modprobe options, or remove
  `"wifi-power"` from `cheetah.boot.dtbOverlays` (without `supports-clkreq` the new code does
  nothing).
- Deep sleep: drop the `deep_sleep` option (default 0 = the old behaviour, apart from the poll
  and pm2 fixes).
- pm2: `options brcmfmac pm2_sleep_ret=2000` restores the old value.
- Everything: remove the `wifi-power` entries from `nix/kmods/list.nix` (or re-run
  `tools/kmods-pack.sh` on `cheetah-7.3.8`) and deploy; the installed kernel's modules come back.
