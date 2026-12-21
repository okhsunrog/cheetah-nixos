# USB host (OTG) on cheetah: research for the KM003C use case

Date: 2026-12-12. Research only: nothing here has run on the phone. Kernel worktree
`~/cheetah_dev/kernel/src-7.3.8` (branch `cheetah-7.3.8`, HEAD `3cd2e658e4`), NixOS config
`~/cheetah_dev/nix`. Tags: **[V]** checked in code, DT or config here, with the location given;
**[I]** inferred, needs checking on the phone; **[W]** from the web, URL given.

Downstream sources used (downloaded, not in the repo): Google `tcpci_max77759.c`,
`tcpci_max77759_vendor_reg.h` (google-modules/soc/gs, branch android-gs-pantah-6.1-android16,
`drivers/usb/typec/tcpm/google/`), Google `max77759_charger.c` + `max77759_regs.h`
(google-modules/bms, same branch); `upstream/google-bms/max77759_usecase.[ch]` (already local).
Stock DT: `reference/stock-cp4a/live.dtb` decompiled with `dtc`.

---

## 0. Summary and recommendation

- Stock cheetah sources VBUS for normal OTG from an **external boost**. MAX77759 GPIO5 (`bst-on`)
  turns the boost on. TCPC vendor register **0x92 EXTBST_CTRL bit0** (`EXT_BST_EN`) closes the
  load switch from the boost to VBUS. Meanwhile the MAX77759 charger sits in **mode 0x00 (all
  off)**. The charger's own reverse boost (**mode 0x0A**, CHGIN-OTG) is used only for fast role
  swap. [V: stock DT `max77759,ext-otg-only`; `max77759_get_otg_usecase()` in the downstream
  charger; `gs101_standby_to_otg()`/`gs101_otg_enable()` in `max77759_usecase.c`.]
- Mainline already has every piece for the **internal** path. Our `max77759_charger.c` registers
  a `chgin-otg` regulator (mode 0x0A). `tcpci_maxim` takes an exclusive `vbus` regulator in
  `max_tcpci_set_vbus()`. TCPM does source/DRP. dwc3 is `dr_mode = "otg"` with a role switch.
  xHCI is built in. So **the first test needs only a DT overlay**: the `chgin-otg-regulator`
  child, `vbus-supply`, `power-role = "dual"`, `try-power-role = "sink"` and stock's source PDO.
  Upstream gs101 (Pixel 6) does the same: linux-next DT patch `vbus-supply = <&chgin_otg_reg>`.
  The linux-perpetua fork reports host mode working on oriole that way.
  [W: https://lkml.org/lkml/2026/2/24/277, https://github.com/denialwm/linux-perpetua/pull/45]
- **The stock-faithful path** (external boost) needs new code: `gpio_max77759`
  un-blacklisted, a `regulator-fixed` on GPIO5, and `tcpci_maxim` writing 0x92. Make it the
  target default only after measuring both paths with the KM003C.
- Plan: Stage 0 (capture stock OTG in Android right now; the phone is there), Stage 1
  (read-only survey on Linux), Stage 2 (internal-boost overlay, `port_type` kept `sink` by
  default, host on demand), Stage 3 (external boost), Stage 4 (default + app packaging).
- Bugs to fix before or with Stage 2 [V code / I effect]: our charger probe with
  `default_ilim_ua=500000` (shipped via Omamobile's `charger` modprobe file) leaves the mode at
  CHG_BUCK_ON (5). `enable_chgin_otg()` then fails with "Invalid mode transition from 5 to 10"
  until a TCPM psy event resets it to OFF. On unbind, `max77759_charger_leave_charging()` leaves
  OTG on. Details in section 2.4.

---

## 1. Hardware path (Q1)

### 1.1 Parts and signals (stock DT, `reference/stock-cp4a/live.dtb`) [V]

| Signal | Stock DT | Mainline name | Role |
|---|---|---|---|
| `max77759,bst-on` | `<&max777x9_gpio 4 0>` = MAX77759 **GPIO5**, active high | `gpio_max77759` line 0 (`"GPIO5"`, `drivers/gpio/gpio-max77759.c` line names `{ "GPIO5", "GPIO6" }`); gs101 DT names it `"OTG boost [OTG_BOOST_EN]"` (`gs101-pixel-common.dtsi`) | external boost enable |
| `max77759,extbst-ctl` | `<&max77759_tcpc_gpio 0 0>`, a 1-line gpiochip in the downstream TCPC driver = **TCPC reg 0x92 bit0 EXT_BST_EN** (`ext_bst_en_gpio_set()`, `tcpci_max77759.c:723`) | none (mainline `tcpci_maxim` never touches 0x92) | boost-to-VBUS load switch ("VENDOR_EXTBST_CTRL control LSW1", `max77759_usecase.c:155`; "OTG_SW_EN (EXT_BST_EN in max77779)", `tcpci_max77759.c:1803`) |
| `in-switch-gpio` (+`ovp-present`, `quick-ramp-vbus-ovp`) on the TCPC node | `<&max777x9_gpio 5 GPIO_ACTIVE_LOW>` = MAX77759 **GPIO6** | `gpio_max77759` line 1 | VBUS input OVP switch. Raw low = switch on (normal), raw high = off (`ovp_operation()`, `tcpci_max77759.c:1719`). **Never drive it.** |
| `max77759,extbst-mode` | `<&s2mpg12_gpio 4 0>` (main PMIC GPIO4) | no S2MPG12 GPIO driver/node here (no `s2mpg12-gpio` in our DTs) | boost FCCM mode ("TPS61372 P1.1+", b/175706836); with `otg-fccm-vbatt-upperbd/lowerbd = 4000/3900 mV` the charger's `max77759_otg_fccm_worker()` sets it high above 4.0 V and low below 3.9 V, every 30 s |
| `max77759,ext-otg-only` | present | – | normal OTG only from the external boost |
| `source-pdos` | `<0x3601905a>` | same value as `PDO_FIXED(5000, 900, SUSPEND\|USB_COMM\|DATA_SWAP\|DUAL_ROLE)` (gs101-pixel-common.dtsi) | 5 V / 900 mA |
| connector | `power-role = "dual"`, `try-power-role = "sink"`, `new-source-frs-typec-current = <2>`, `self-powered` | ours: `power-role = "sink"` | |
| BCL | `batoilo_otg_trig_lvl = <4800>` (mA), `usb_otg_conf` | no BCL driver | battery over-current trip used during OTG |

No MAX20339 (AO37) on cheetah: the `lsw1-is_open/closed`, `vin-is_valid`, `ls1-en`, `otg-enable`
and `bst-sel` GPIOs are absent [V: grep in stock DT]. `gs101_otg_enable()` therefore takes its
simple branch, and `gs101_ls_mode()` returns without checking LSW1. Stock TCPC has no
`no-external-boost`, `manual-disable-vbus` or `ext-bst-ovp-clear-mv` [V], so a normal source
attach votes `GBMS_USB_OTG_ON` → `GSU_MODE_USB_OTG` (`enable_vbus_work()`,
`tcpci_max77759.c:1217`).

### 1.2 What stock does for OTG (GSU_MODE_USB_OTG, "5-1") [V, `max77759_usecase.c`]

Enable: `gs101_to_otg_usecase()` → `gs101_standby_to_otg()` → `gs101_otg_enable(EXT_MODE_OTG_5_0V)`,
the branch without `vin_is_valid`:
1. `gs101_otg_bypass_enable()`: writes CHG_CNFG_11 (0xC4) = `otg_value` (VBYPSET; cheetah DT has
   no `max77759,usb-otg-mv`, so 5000 mV, code 0x00) and sets CHG_CNFG_18 (0xCB) `OTG_V_PGM`.
2. `gs101_ext_mode()`: GPIO5 = 1 (no `bst_sel`, so 5 V).
3. 5 ms.
4. `gs101_ls_mode(1)`: TCPC 0x92 = 0x01. In the TCPC driver, if VBUS is not at vSafe0V
   (EXTENDED_STATUS 0x20 bit0), first GPIO6 high (OVP off), write, 10 ms, GPIO6 low
   (b/309900468).
5. 30 ms ("time for VBUS to be on").
6. `gs101_ext_bst_mode(1)` is skipped because `otg_fccm_reset` is set. The FCCM worker handles
   S2MPG12 GPIO4 by battery voltage.
7. 5 ms, then the charger mode is written: **CHG_CNFG_00 (0xB9) mode = 0x00** (ALL_OFF;
   `max77759_get_otg_usecase()` "5-1: USB_OTG → MAX77759_CHGR_MODE_ALL_OFF").

Disable (`gs101_to_standby()` from USB_OTG): FCCM GPIO 0 → 0x92 = 0 → GPIO5 = 0 → 100 ms ("Discharge
IN/OUT … done in TCPM") → mode 0x00. TCPC side: bleed discharge is on in POWER_CTRL; mainline sets
`auto_discharge_disconnect = true`.

OTG current limit: CHG_CNFG_05 (0xBE) `OTG_ILIM`, codes 0 = disabled, 0x01 = 500 mA … 0x0B = 1500 mA
(`max77759_regs.h`). Stock writes it only for the internal-boost cases (FRS, WLC_TX), at 1500 mA
(`GS101_OTG_ILIM_DEFAULT_MA`, "TODO: override in bootloader"). The external boost has its own
limit. Upstream gs101 says "extboost can only do ~1A, … advertise 900mA" [V:
gs101-pixel-common.dtsi comment].

### 1.3 Does the internal reverse boost (0x0A) reach the connector on cheetah? [I, strong]

Stock cheetah enables FRS (`new-source-frs-typec-current`). `max77759_frs_sourcing_vbus()` votes
`GBMS_USB_OTG_FRS_ON`, which gives `GSU_MODE_USB_OTG_FRS`: mode 0x0A with EXT_B off. The
FRS→OTG and OTG→FRS handovers (`gs101_otg_mode()`, `gs101_frs_to_otg()`) switch between "EXT_BST
(Regular OTG)" and "IF-PMIC OTG (FRS OTG)" while VBUS stays up. `gs101_otg_mode(FRS)` opens LSW1
(0x92 = 0) before going to FRS (b/192986752). So CHGIN-OTG must reach VBUS through the input
switch (GPIO6 OVP, which must be bidirectional while on), and the two boosts must never overlap.
Google uses the external boost for normal OTG anyway. Likely reasons are efficiency and heat, the
1 A vs 1.5 A note, and coexistence with wireless. **Measure both** (Stage 2 vs 3).

Board topology I could not verify: where the boost's load switch joins VBUS (before or after the
OVP), and which side the TCPC's VBUS sense is on. No schematic. The b/309900468 OVP toggle hints
that the sense node sits behind the OVP. Either way the TCPC's VBUS_PRESENT and vSafe0V reflect
what TCPM needs (stock relies on it).

### 1.4 Data side [V unless marked]

- USB2 data switch: TCPC 0x93 USBSW_CTRL = 0x09 connects D+/D−. Ours closes it on **every**
  attach, source/host included: `max_tcpci_set_roles()` → `max_tcpci_set_usb_switches(true)`
  (our commit 6271221be2). A PD partner that clears "USB comm capable" opens it again
  (`set_partner_usb_comm_capable`). Stock also writes USBSW_CONNECT for host
  (`enable_data_path_locked()`, `tcpci_max77759.c:1067-1160`).
- Role: TCPM source attach → `tcpm_src_attach()` → `tcpm_set_roles(…, TYPEC_SOURCE,
  tcpm_data_role_for_source())` = host → role switch `11210000.usb-role-switch` → dwc3
  `__dwc3_set_mode(HOST)` → gadget removed, xhci-plat added. `CONFIG_USB_XHCI_HCD=y`,
  `USB_XHCI_PLATFORM=y`, `USB_DWC3_DUAL_ROLE=y`, `USB_ROLE_SWITCH=y`, `USB_OTG=y`,
  `USB_STORAGE=y`, `USB_HID=y`, `USB_ACM=m` [V: `kernel/out-7.3.8/.config`. The Nix build is
  arm64 defconfig + `nix/pkgs/nixos-kernel.config`, which should match; check
  `nix build .#kernelConfig`].
- gs201 dwc3 is a bare `snps,dwc3` at 11210000 with only `usb2-phy`, `maximum-speed =
  "high-speed"` (gs201.dtsi:1532), so host is USB 2.0 only (enough for the KM003C).
  `gs201-cheetah.dts` sets `dr_mode = "otg"`, `usb-role-switch`, default peripheral.
- PHY: gs201 uses the gs101 ops → `exynos850_usbdrd_phy_init()`
  (`phy-exynos5-usbdrd.c:1790`), the same UTMI init the E850-96 board runs in **host** mode
  (`exynos850-e850-96.dts`: `role-switch-default-mode = "host"`, onboard hub). So there is no
  PHY host-mode gap [I, high confidence]. `orientation-switch` + our VBUS-valid logic: VBUS
  valid is forced while orientation ≠ NONE. In `tcpm_src_attach()`, `tcpm_set_roles()` →
  `tcpm_mux_set()` (`tcpm.c:1214`) sets the orientation and then the USB role, so host is
  unaffected. No `phy_set_mode` op is needed.
- The configfs gadget `g1` (initramfs) rebinds by itself when the UDC comes back after
  host→device: `gadget_match_driver()` matches by `udc_name` and `is_bound`
  (`drivers/usb/gadget/udc/core.c:1621`) [V code, I behaviour: check `g1/UDC` and `usb0`
  carrier after each swap; the kexec notes show dwc3 can need a reprobe].

---

## 2. What is missing (Q2)

### 2.1 Device tree

| Item | Now | Needed |
|---|---|---|
| connector `power-role` | `"sink"` | `"dual"` |
| `try-power-role` | absent | `"sink"` (as stock/gs101: the laptop and chargers keep the phone a sink) |
| `source-pdos` | absent | `<0x3601905a>` (5 V 900 mA; overlays use plain dtc without cpp, so raw numbers) |
| `typec-power-opmode` | `"default"` | keep (Rp default for the source side; TCPM uses Rp 1.5/3.0 for PD3 collision avoidance by itself) |
| `new-source-frs-typec-current` | absent | leave out (no FRS) |
| `vbus-supply` on usb-typec@25 | absent ("Failed to get vbus regulator handle", NOTES 2026-12-09) | Stage 2: `<&chgin_otg>`; Stage 3: the external-boost regulator |
| `chgin-otg-regulator` under pmic@66 | absent | `regulator-name = "chgin-otg"` (binding `mfd/maxim,max77759.yaml:50`; regulator `of_match` "chgin-otg-regulator", relative to the charger cell's node = pmic@66) |
| MAX77759 gpio node | no label, no line names | Stage 3: label, `gpio-line-names`, **`gpio-reserved-ranges = <1 1>`** so nothing can request GPIO6 (gpiolib-of honours it for any chip) |
| `pd-disable` | removed via `dtbEdits` | keep PD on; fallback `pd-disable` if source PD misbehaves |

Overlay for Stage 2 (applied with `cheetah.boot.dtbOverlays`, plain dtc, paths not labels, like
`nix/overlays/*.dtso`). **Draft, not applied:**

```dts
/dts-v1/;
/plugin/;
/* usb-host-chgin-test: VBUS from the MAX77759 charger's reverse boost (mode 0x0A) */
&{/soc@0/usi@10d600c0/i2c@10d60000/pmic@66} {
	host_chgin_otg: chgin-otg-regulator {
		regulator-name = "chgin-otg";
	};
};
&{/soc@0/usi@10d600c0/i2c@10d60000/usb-typec@25} {
	vbus-supply = <&host_chgin_otg>;
};
&{/soc@0/usi@10d600c0/i2c@10d60000/usb-typec@25/connector} {
	power-role = "dual";
	try-power-role = "sink";
	source-pdos = <0x3601905a>;	/* PDO_FIXED(5000, 900, SUSPEND|USB_COMM|DATA_SWAP|DUAL_ROLE) */
};
```

Stage 3 (in-tree DTS, because the gpio node needs a label/phandle): a `regulator-fixed`
`vbus-ext-bst` with `gpio = <&max77759_gpio 0 GPIO_ACTIVE_HIGH>`, `enable-active-high`, 5.0 V,
`startup-delay-us = <5000>`, `off-on-delay-us = <100000>`, plus `vbus-supply` and a
vendor bool (for example `maxim,ext-bst-en`) on the TCPC.

### 2.2 VBUS regulator drivers

- Internal path: **exists**. `max77759_charger.c:886-920` `enable_chgin_otg()` →
  `charger_set_mode(OTG_BOOST_ON)`, `fixed_uV = 5000000`. It does not program OTG_ILIM
  (0xBE) or VBYPSET (0xC4/0xCB); the bootloader/reset values apply, so read them in Stage 1.
  Upstream linux-next has the same op set [V: fetched
  `linux-next/drivers/power/supply/max77759_charger.c`].
- External path: **no driver**. Options:
  1. (preferred) `regulator-fixed` on GPIO5 + a small `tcpci_maxim` patch: in
     `max_tcpci_set_vbus()` write 0x92 = 0x01 after `regulator_enable()` (+30 ms), and 0x92 = 0
     before `regulator_disable()`. Clear 0x92 at probe and in a new `.shutdown`. Optionally port
     the b/309900468 OVP toggle; it is not needed while TCPM only sources from vSafe0V (below).
  2. A 1-line gpiochip in `tcpci_maxim` for EXT_BST_EN (as downstream) and two chained fixed
     regulators. That makes a TCPC→regulator→TCPC cycle for fw_devlink. Avoid.
  3. A regulator in our charger driver that runs the whole usecase sequence (GPIO5, 0x92 through
     the TCPC regmap, mode 0). It couples drivers. Avoid.
- `gpio_max77759`: blacklisted in `nix/nixos/hardware.nix:77`. Its probe writes no GPIO state
  (only regmap/IRQ setup; `gpio-max77759.c` probe) [V]. Needed only for Stage 3. Never run
  `gpioget`/`gpioset` on line 1: requesting it as input would undrive the OVP switch. `gpioinfo`
  is read-only.

### 2.3 TCPM / tcpci_maxim source side [V]

- `set_vbus` = `max_tcpci_set_vbus()` (regulator, exclusive "vbus", looked up lazily; returns
  `-ENODEV` for source without one). `frs_sourcing_vbus` set. `vbus_vsafe0v = true`.
  `auto_discharge_disconnect = true`. VSAFE0V alert unmasked in `max_tcpci_init_regs()`.
- TCPM enters SRC_ATTACHED only at vSafe0V (`tcpm.c:5478`, `tcpm_port_is_source(port) &&
  port->vbus_vsafe0v`): that guards against back-feed.
- Cosmetic: the lookup logs "Failed to get vbus regulator handle" at boot when the charger probes
  later. linux-perpetua changed it to `dev_err_probe()` [W PR #45].
- `port_type` is writable at runtime for a DRP port (`typec/class.c:1931`,
  `tcpm_port_type_set()` `tcpm.c:7950`): `sink`/`source`/`dual`. This is the safety lever and a
  future "OTG" toggle.

### 2.4 Our charger driver vs OTG [V code, I consequences]

- `charger_set_mode()` allows OTG only from OFF (`max77759_charger.c:780`).
  `nix/nixos/hardware.nix` ships Omamobile's `charger` conf (`default_ilim_ua=500000
  temp_guard=1`). With it, probe calls `max77759_charger_start_default()` → CHG_BUCK_ON
  (`:1732-1742`). With nothing plugged and no later TCPM psy notification (charger probes after
  TCPM registered), the first sink attach fails: `enable_chgin_otg()` returns -EINVAL, and so do
  `tcpm_src_attach()` and the TCPM error recovery. Fix: in `enable_chgin_otg()` go through OFF
  when the TCPM psy is offline. Or drop the probe-time start now that TCPM is standard (keep
  `default_ilim_ua` for Type-C default-power sources in `psy_work_item()`).
- `psy_work_item()` writes OFF whenever the `tcpm-source*` psy reads offline. I found no
  `power_supply_changed()` in TCPM's source states, only in sink, PPS, select_pdo, reset and
  registration (`tcpm.c` grep), so OTG should survive. But `tcpm_reset_port()` (hard reset,
  detach) and registration do notify. Make `psy_work_item()` leave mode 0x0A alone unless the
  regulator is disabled. Upstream's `external_power_changed()` has the same pattern (linux-next).
- `max77759_charger_leave_charging()` on unbind returns early for OTG, so **VBUS stays on after
  `rmmod max77759_charger`** while the TCPC still holds the regulator. Turn OTG off there, or
  refuse to unbind.
- With the external boost the charger must stay in mode 0. In source mode TCPM psy online = 0
  → OFF, so this holds by construction [V]. Our "bypass" (`chg->bypass`, PCA9468 owns the input)
  is unrelated to OTG (VBYPSET).
- Wakeup: `charger_update_awake()` holds a wakeup source while CHGIN is valid. Whether CHGIN
  reads valid while we source VBUS is unknown (0x0A, or external boost through the OVP); if so,
  no system suspend while hosting. Check CHG_DETAILS_00 (0xB5) bits 6:5 during OTG.

### 2.5 dwc3 / PHY / Kconfig [V]

Nothing missing for USB2 host (section 1.4). Optional `CONFIG_USB_UAS` for drives. SS host is a
separate project: the gs201 DT has no USB3 PHY lane wired to dwc3.

---

## 3. Risks (Q3)

| Risk | Analysis | Mitigation |
|---|---|---|
| Back-powering / both sides sourcing | TCPM sources only after vSafe0V [V]; Try.SNK keeps the phone a sink with DRP laptops and power banks. Remaining cases: non-compliant cables or devices back-feeding VBUS, and a **stale boost after reboot, kexec or panic**. CHG_CNFG_00, GPIO5 and 0x92 live in the MAX77759, which an AP reset does not reset [I]. Our charger sets OFF at probe (`max77759_charger_init()`); nothing clears 0x92 or GPIO5. Omamobile saw a stale boost on tegu after a reset (`device/tegu/USB-HOST-PLAN.md`: "boost stays up for the RT9470's watchdog period"). | `.shutdown` hooks (charger: mode OFF; tcpci_maxim: 0x92 = 0, `set_vbus(false)`); clear 0x92 at probe; pocketboot kexec: stop sourcing first (`port_type=sink`) |
| DRP toggling at TCPM probe with the laptop attached | Today the port is sink-only, so the laptop never sees our Rp. With `dual`, the TCPC toggles. It should start in the Rd phase (try-sink default state SNK_UNATTACHED) [I]; a brief gadget drop is possible. The contaminant check runs only while toggling (Omamobile risk table). | Boot with DT `dual` but set `port_type=sink` from a udev rule on `typec` port0 add; host on demand (`echo source` or `dual`) |
| OTG current limit | Internal: OTG_ILIM in 0xBE, unprogrammed by mainline; reset value unknown (code 0 = "disabled"). External: about 1 A by hardware (gs101 comment). TCPM advertises 900 mA (PDO) and Rp default; TCPM does not enforce a current. | Read 0xBE; Stage 2b: program OTG_ILIM 0x05 (900 mA) or 0x0B (1500 mA) in `enable_chgin_otg()`; measure trip behaviour with a load |
| Battery drain, low SoC | OTG runs from the battery; the stock BCL trip during OTG is 4.8 A; we have only the droop guard (BAT_OILO/SYS_UVLO → CPU boost off), which still applies. | Userspace policy: `port_type=sink` below about 10 % |
| Charger guard, charge limit, direct charging | All of these act only in CHG_BUCK_ON, or with the PCA9468 when a PPS source is online; in source mode TCPM psy is offline. No OTG+charging case exists on a single port. | The mode-transition fixes in 2.4. PCA9468: check it never enables on VBUS alone (it needs `nxp,usb-pd-source` PPS online) |
| PD as source | PD is on (pd-disable deleted). TCPM sends Source_Capabilities (5 V 0.9 A) up to nCapsCount; a non-PD device just gets Type-C power. Our discovery fixes (c88091eb35) and SOP'/VCONN (67b636b2dc) apply to source mode too. With an e-marked C-C cable (Ra on the other CC), TCPM turns VCONN on as source. | Watch the PD log on the meter; fallback `pd-disable` |
| Suspend | VBUS sourcing stays on through system suspend. xHCI/dwc3 host suspend on gs201 is untested; the device may re-enumerate on resume. Our charger may block suspend anyway (2.4). | Test after the basics. The app keeps the screen on; cheetah-shell has `idle-inhibit` |
| USB networking lost | Host role tears down the NCM gadget; SSH only over Wi-Fi (`cheetah-wifi`). | Dead-man timer: `systemd-run --on-active=180 sh -c 'echo sink > /sys/class/typec/port0/port_type'` |
| Module unload during OTG | Charger leaves OTG on (2.4); `rmmod tcpci_maxim` WARNs in tcpm (known, NOTES). | Don't unload while sourcing |

---

## 4. NixOS and the app (Q4)

KM003C facts [V `km003c-lib/src/device/config.rs`, `device/mod.rs`]: VID 0x5FC9, PID 0x0063.
Interface 0 is vendor bulk (EP 0x01/0x81, full mode), interfaces 1+2 are CDC-ACM, interface 3 is
HID (EP 0x05/0x85). The lib detaches kernel drivers from 0..3 through usbfs (nusb) and claims one.
`CONFIG_SENSORS_POWERZ` is **not set** [V `.config`], so no hwmon conflict. `cdc_acm` (m) binds
1+2 and gets detached. No hidraw access is needed.

- **udev**: `71-powerz-km003c.rules` uses `TAG+="uaccess"`, which must sort before
  `73-seat-late.rules`. NixOS `services.udev.extraRules` goes to **99-local.rules** [V:
  nixpkgs `nixos/modules/services/hardware/udev.nix:16`], too late for uaccess. Use
  `services.udev.packages = [ (pkgs.writeTextDir "lib/udev/rules.d/71-powerz-km003c.rules" …) ]`,
  or add `GROUP="users", MODE="0660"` (works at any position). uaccess needs an active logind
  session on seat0. cheetah-shell runs with `PAMName=login`, `TTYPath=/dev/tty1`,
  `LIBSEAT_BACKEND=logind` [V `cheetah-shell/nixos/session.nix`], so it has one. The user
  `okhsunrog` is in wheel, video, input, dialout (`configuration.nix:82`); no new group is needed.
- **Hotplug**: nusb `watch_devices()` uses the kernel uevent netlink, not libudev [I]. Nothing to
  configure.
- **Toolchain**: workspace `rust-version = 1.99.1`, edition 2024; the cheetah flake's nixpkgs has
  rustc **1.99.1** [V `nix eval`]. OK for `buildRustPackage`.
- **Git deps** (Cargo.lock): slint rev `5be8ace9…`, usbpd `feat/discover-identity` @ `5f83f4af…`,
  nusb fork `694ed760…`. These need `cargoLock.outputHashes` (or `allowBuiltinFetchGit`).
- **Renderer feature**: the default `desktop` feature is `renderer-skia` (`skia-bindings` in
  Cargo.lock). Its build script downloads prebuilt Skia or builds it from source (clang, gn,
  ninja, python), which is painful in a sandboxed cross build. For the phone build use
  `--no-default-features --features desktop-femtovg,plot-compute` (femtovg on wgpu, pure Rust;
  the same renderer as the web build). The app always calls
  `BackendSelector::require_wgpu_31(...)` (`km003c-slint/src/native.rs:62`).
- **Cross build in our flake**: copy cheetah-shell's `phone` pattern
  (`cheetah-shell/flake.nix`: target libs from `native.aarch64-linux`, toolchain
  `native.x86_64-linux.pkgsCross.aarch64-multiplatform`, `buildRustPackage`, `wrapProgram
  --prefix LD_LIBRARY_PATH`). Add `km003c-rs` as a `git+file://` input in
  `~/cheetah_dev/nix/flake.nix`. buildInputs: fontconfig freetype wayland libxkbcommon
  vulkan-loader libGL/libglvnd dbus. winit dlopens libwayland-client/libxkbcommon and wgpu
  dlopens libvulkan/libEGL, so they must be on `LD_LIBRARY_PATH`. Add
  `km003c-cli` (`km003c` binary) too: it is the first test, over SSH, without any GUI.
  `tools/cross-parts.py` + `deploy.sh` already pre-build x86_64-built inputs. Building on the
  phone also works but is slow. polars (non-wasm dep) is heavy: cap `-j` (the 2026-12-09 laptop
  thermal shutdown).
- **GPU**: `hardware.graphics.package = mesaCheetah` with `vulkanDrivers = [ "panfrost" "swrast" ]`
  and the G710 model-table patch (`nixos/phosh.nix`) [V]. So wgpu has **PanVK** (Vulkan) on
  `renderD128` (panthor) and Panfrost GLES via EGL. The plot's compute path needs 3 storage
  buffers per stage and a large `max_storage_buffer_binding_size`
  (`realtime-plot/src/lib.rs:23-35`). Check `vulkaninfo --summary` and the limits (vulkan-tools
  is installed). If PanVK fails, try `WGPU_BACKEND=gl` (Panfrost GLES 3.1 has compute and
  SSBOs on v10 [I]). Slint's `WGPUConfiguration::Automatic` should honour wgpu's env backends [I].
- **Under cheetah-shell** [V `src/server.rs` delegates]: xdg_shell, wl_shm, linux-dmabuf (with
  feedback), viewporter, fractional_scale, xdg_decoration, xdg_activation, text_input/input_method,
  cursor_shape, idle_inhibit, presentation, seat with touch (`add_touch()`). That covers winit's
  needs. Launcher: `.desktop` with `Type=Application`, `Exec=km003c-slint`
  (`src/launcher.rs:101`). Open questions [I]: dmabuf format/modifier match between PanVK WSI
  and the shell's renderer, server-side vs client-side decorations (prefer the shell
  fullscreening the toplevel), the app's UI scale at 1440×3120. `rfd` file dialogs need
  xdg-desktop-portal; without one, "open capture" fails (a CLI argument works).

---

## 5. Staged plan (Q5)

Common checks (Linux):
`cat /sys/class/typec/port0/{port_type,power_role,data_role,power_operation_mode,orientation}`,
`ls /sys/class/typec/port0-partner`,
`cat /sys/class/usb_role/11210000.usb-role-switch/role`,
`for r in /sys/class/regulator/*; do echo $r $(cat $r/name $r/state $r/num_users 2>/dev/null); done`,
`cat /sys/kernel/debug/usb/tcpm-1-0025` (single file; never grep debugfs recursively),
`lsusb -t`, `dmesg | grep -E 'tcpm|tcpci|xhci|dwc3|usbdrd|max77759'`.
Registers, read-only, bus 1: `i2cget -f -y 1 0x69 <reg>`: 0xB9 mode (low nibble), 0xB5
CHGIN_DTLS (bits 6:5), 0xBE OTG_ILIM, 0xC4 VBYPSET, 0xCB OTG_V_PGM.
`i2cget -f -y 1 0x25 <reg>`: 0x92 EXTBST, 0x93 USBSW (0x09), 0x1E POWER_STATUS, 0x20
EXTENDED_STATUS (bit0 vSafe0V), `i2cget -f -y 1 0x25 0x70 w` VBUS_VOLTAGE.

KM003C measurement setup: **phone → KM003C inline (passthrough) → load** (USB stick, keyboard, or
a C-to-A OTG adapter with a resistive load), with the KM003C's PC link going to the laptop
(`km003c record`/`watch`). To show the meter enumerating on the phone itself, plug it in as the
device; in that configuration it cannot measure its own supply.

**Stage 0: stock reference (now, in Android, no risk).** KernelSU root over adb Wi-Fi:
`tools/android-charge-snapshot.sh otg-<load>` with a USB device attached through the meter
(regmaps `13-0069-max77759_charger`, `i2c-max77759tcpc`; logbuffers tcpm/usbpd). Add
`dmesg | grep -E 'gs101_|use_case|fccm|ext_bst|OVP'` and `cat /sys/kernel/debug/gpio`
(GPIO5/GPIO6 and S2MPG12 GPIO4 states). Expected: 0xB9 mode 0x00, TCPC 0x92 = 0x01, 0x93 = 0x09,
0xC4 = 0x00, 0xCB OTG_V_PGM set, GPIO5 high, GPIO6 low. KM003C: VBUS level and ripple, rise time
after plug, discharge time after unplug, CC voltage (Rp level), PD Source_Capabilities (expect 5 V
0.9 A), current at the load, and the phone battery current from the snapshot. Also check: does
Android also enable OTG with nothing attached (it should not)?

**Stage 1: Linux read-only survey (no change).** On the current system with nothing plugged:
record the registers above (0xBE, 0xC4, 0xCB reset values; 0x92 should be 0) and `gpioinfo`
(read-only) if `gpio_max77759` is loaded by hand. Confirm `port0` `port_type` reads `[sink]`.

**Stage 2: internal boost, DT overlay `usb-host-chgin-test` (2.1) + charger fixes (2.4).**
- 2a, boot with the overlay plus a udev rule `ACTION=="add", SUBSYSTEM=="typec",
  KERNEL=="port0", ATTR{port_type}="sink"`. Verify: laptop link unchanged (gadget configured,
  role device, charging); `port_type` `dual source [sink]`; regulator `chgin-otg` present,
  `state disabled`; no repeated "Failed to get vbus regulator handle".
- 2b, over Wi-Fi with a dead-man timer: plug the meter-plus-load, then
  `echo source > /sys/class/typec/port0/port_type`. Verify: `power_role [source]`, `data_role
  [host]`, usb_role `host`, regulator `enabled`/`num_users 1`, 0xB9 & 0x0F = 0x0A, 0x93 = 0x09,
  POWER_STATUS VBUS present, xhci "xHCI Host Controller" plus a new bus, `lsusb` shows the load.
  Then the KM003C itself as the device: `lsusb` shows 5fc9:0063, then `km003c watch` over SSH.
  KM003C (inline): VBUS 5.0–5.1 V, current, ripple, CC voltage, PD trace (Source_Capabilities;
  continuous VBUS with no hard-reset dropouts for a non-PD device), discharge to below 0.8 V
  within about 650 ms after unplug (tSafe0V), and **0 V with nothing attached**. Battery-side
  power from the fuel gauge, to compute efficiency.
- 2c: `echo dual`: replug the meter (expect source/host) and the laptop 10× in both
  orientations (expect sink/device every time; the meter shows the current direction). A
  charger (sink). A DRP power bank (expect sink with Try.SNK). Detach/attach loops: the gadget
  must come back after host→device (`g1/UDC`, `usb0` carrier).
- 2d, limits: read 0xBE; with a known load near 0.9 A, observe the OTG_ILIM behaviour (VBUS
  droop or trip) and the charger's 0xB5 during OTG (wakeup question).

**Stage 3: external boost (stock path).** In-tree DTS: gpio label, line names,
`gpio-reserved-ranges = <1 1>`, `regulator-fixed` on line 0, `vbus-supply` to it; `tcpci_maxim`
EXTBST patch (2.2 option 1), `.shutdown` hooks; un-blacklist `gpio_max77759`.
- 3a: load `gpio_max77759` alone and verify `gpioinfo` (line 1 unused/reserved); charging from
  the laptop still fine.
- 3b: host test as in 2b. Expect 0xB9 mode 0x00 (not 0x0A) while sourcing, 0x92 = 0x01, regulator
  `vbus-ext-bst` enabled. KM003C: the same set as 2b, compared with Stage 2 and Stage 0
  (efficiency = P_load / P_batt, VBUS level, ripple, temperature after 10 min at the same load).
- 3c: kexec, reboot and `systemctl poweroff` while sourcing: VBUS must drop (meter) and
  0x92/GPIO5/0xB9 must be clear after boot.

**Stage 4: default and app.**
Fold the chosen path into `gs201-cheetah.dts`, keep `port_type=sink` at boot with an explicit
"host" switch, or `dual` once 2c is clean. Add the udev rule as a 71- file (section 4) and the
`km003c-slint` (femtovg-wgpu) and `km003c` packages in the flake, plus a `.desktop` entry. Check
the GUI under cheetah-shell on PanVK, then on GL. Then test suspend with the meter attached
(device survives or re-enumerates; VBUS state through suspend on the meter).

---

## 6. Open questions

1. Board topology of the boost load switch vs the OVP vs the TCPC VBUS sense (no schematic).
   Stage 0/3 register and GPIO captures plus meter data stand in.
2. Reset values of OTG_ILIM (0xBE) and VBYPSET/OTG_V_PGM (0xC4/0xCB), and whether 0x0A without
   OTG_V_PGM gives 5.0 or 5.1 V.
3. Whether the FCCM pin (S2MPG12 GPIO4) left unset matters at light load (TPS61372 mode) [I: no
   for <100 mA].
4. KM003C current draw on its PC port (light; measure in 2b).

## Sources

- Local: `kernel/src-7.3.8/drivers/usb/typec/tcpm/{tcpci_maxim_core.c,tcpm.c}`,
  `drivers/power/supply/max77759_charger.c`, `drivers/gpio/gpio-max77759.c`,
  `drivers/phy/samsung/phy-exynos5-usbdrd.c`, `drivers/usb/gadget/udc/core.c`,
  `arch/arm64/boot/dts/exynos/google/{gs201.dtsi,gs201-cheetah.dts,gs101-pixel-common.dtsi}`,
  `arch/arm64/boot/dts/exynos/exynos850-e850-96.dts`,
  `Documentation/devicetree/bindings/{mfd/maxim,max77759.yaml,usb/maxim,max33359.yaml}`;
  `reference/stock-cp4a/live.dtb`; `upstream/google-bms/max77759_usecase.[ch]`;
  `upstream/omamobile/device/cheetah/USB-C-PLAN.md` (B4c design), `device/tegu/USB-HOST-PLAN.md`;
  `notes/NOTES.md` 2026-12-09 (TCPM, role switch, "Failed to get vbus regulator handle");
  `nix/nixos/{hardware.nix,phosh.nix,configuration.nix}`, `nix/flake.nix`;
  `cheetah-shell/{flake.nix,nixos/session.nix,src/server.rs,src/launcher.rs}`;
  `~/code/rust/km003c-rs` (Cargo.toml, Cargo.lock, km003c-slint, km003c-lib, 71-powerz-km003c.rules).
- Google downstream:
  https://android.googlesource.com/kernel/google-modules/soc/gs/+/refs/heads/android-gs-pantah-6.1-android16/drivers/usb/typec/tcpm/google/tcpci_max77759.c ,
  …/tcpci_max77759_vendor_reg.h ,
  https://android.googlesource.com/kernel/google-modules/bms/+/refs/heads/android-gs-pantah-6.1-android16/max77759_charger.c ,
  …/max77759_regs.h
- Upstream: MAX77759 charger series (v8–v10, Amit Sunil Dhamne):
  https://ratatoskr.run/lkml/2026/03/3492222/t ; gs101 DT `vbus-supply = <&chgin_otg_reg>`:
  https://lkml.org/lkml/2026/2/24/277 , https://ratatoskr.run/b4-sent/2026/02/3425795 ;
  linux-next `drivers/power/supply/max77759_charger.c` (git.kernel.org next tree).
- Host mode working on Pixel 6 with chgin-otg: https://github.com/denialwm/linux-perpetua/pull/45 ;
  same regulator-lookup issue on raven: https://github.com/omnipha/linux-google-gs101/issues/17
