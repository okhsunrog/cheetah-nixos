# USB host, stage 2 (internal boost): implementation, deployment, test plan

Date: 2026-12-12. Follows `docs/usb-host-research.md` (sections 2.1, 2.4, 3, 5 "Stage 2").
Nothing here has run on the phone yet. It is built and checked on the laptop only.

## 1. What changed

### Kernel: branch `usb-host` (worktree `kernel/wt-usbhost`, on `cheetah-7.3.8` at `3cd2e658e4`)

Three commits, all in `drivers/power/supply/max77759_charger.c` (a module). No Kconfig change, no
header change, no built-in code, so **no full kernel rebuild** is needed. `tcpci_maxim`/TCPM are
unchanged (see 1.4).

| Commit | What |
|---|---|
| `bb10110e7b` OTG boost from a charging mode with no input | `enable_chgin_otg()` no longer fails with "Invalid mode transition from 5 to 10". If the charger is in a charging mode (the probe's `default_ilim_ua` start, CHG_BUCK_ON) and **CHGIN has no input**, it goes to OFF and then to OTG (0x0A). If CHGIN has an input (something else on VBUS, or the PCA9468 bypass holding it), it refuses with `-EBUSY`, so it never boosts against a source. `psy_work_item()` now uses `charger_set_input_mode()`, which leaves mode 0x0A alone. Before, a tcpm-source notification while sourcing (port reset, current-limit change) wrote OFF under the regulator's consumer. |
| `60b91413db` OTG boost off on unbind and shutdown | `chgin_otg_stop()` runs from a devm action released **before** the regulator is unregistered (unbind) and from a new platform `.shutdown` (reboot, poweroff, and kexec through `device_shutdown()`). It writes OFF if the mode is 0x0A and sets `otg_stopped`, so a later enable from the TCPC returns `-ESHUTDOWN`. `max77759_charger_leave_charging()` no longer skips the OTG mode. |
| `279bcea6d8` program the OTG boost current limit | New parameter `otg_ilim_ua` (0644, default **1000000**). It is written to CHG_CNFG_05 (0xBE) OTG_ILIM[3:0] on every boost enable: 500–1500 mA in 100 mA steps, rounded down, code = 1 + (mA−500)/100. `0` keeps the chip's value. Log: `OTG boost, current limit 1000 mA`. |

Why 1000 mA (code 0x6): the port advertises 900 mA as a source (PDO, and Type-C default current on
CC), so 1000 mA gives some margin for inrush. It is also the chip's reset value (regmap CSV
`CHG_CNFG_05,0xBE,0x36` → OTG_ILIM 6) and about what stock's external boost delivers ("~1A",
gs101-pixel-common.dtsi). Stock writes 1500 mA only around FRS/WLC-TX and restores it afterwards
(`gs101_otg_update_ilim()`). The register is not under CHGPROT: stock writes it unlocked.
Note that the regmap is REGCACHE_FLAT, so check the hardware with `i2cget`, not the regmap
debugfs.

Everything that already existed is unchanged: guard, thresholds, IR compensation, thermal cdev,
droop, bypass, wakeup. The OTG checks are the only new code on the mode paths. The charging paths
still go through `__charger_set_mode()` with the old OFF-only transition rule.

Build check: W=1 clean, both in-tree (`kernel/out-usbhost`, `.config` from
`nix eval --raw ~/cheetah_dev/nix#kernelConfig` plus olddefconfig) and out of tree against the
installed kernel (`kernel.dev` 7.3.8-cheetah, the same way `pkgs/kernel-modules.nix` builds it).
checkpatch: clean apart from the missing Signed-off-by, like the rest of the branch. The built
module is in `kernel/out-usbhost/kmod/max77759_charger.ko` (vermagic `7.3.8-cheetah SMP preempt
mod_unload aarch64`).

### DT overlay: `nix/overlays/usb-host-internal.dtso`

- `pmic@66/chgin-otg-regulator { regulator-name = "chgin-otg"; }` (label `host_chgin_otg`). Without
  `regulator-always-on`, the DT parser grants REGULATOR_CHANGE_STATUS.
- `usb-typec@25: vbus-supply = <&host_chgin_otg>`. fw_devlink links the TCPC to the MFD device
  (pmic@66), which comes up early, so the TCPC still probes before the charger. Until the charger
  probes, the lazy lookup in `max_tcpci_set_vbus()` gets `-EPROBE_DEFER` and logs "Failed to get
  vbus regulator handle" (cosmetic, sink unaffected). After that it holds the regulator
  exclusively.
- connector: `power-role = "dual"`, `try-power-role = "sink"`, `source-pdos = <0x3601905a>`
  (decoded: 5000 mV, 900 mA, dual-role, USB suspend, USB comm, DR swap; identical to stock).
  `typec-power-opmode` stays `"default"` (Rp default). No FRS. PD stays on (the base DTB has no
  `pd-disable`).
- Check: `dtc -@` compiles it with no warnings. `fdtoverlay` applies it to the
  `kernel/dtbs/exynos/google/gs201-cheetah.dtb` from `nix eval ~/cheetah_dev/nix#kernel`, after
  `thermal-ntc-test` and `thermal-virtual-skin`. The result decompiles with the same 3 warnings
  as the base DTB, and the properties are where expected.

### Sink at boot, host on demand (udev rule for `nixos/hardware.nix`, not added by me)

```
# USB host stage 2 (overlay usb-host-internal): boot as a sink; host only on demand
ACTION=="add", SUBSYSTEM=="typec", KERNEL=="port0", ATTR{port_type}="sink"
```
(`udevadm verify`: OK. `services.udev.extraRules`, i.e. 99-local, is fine for this one.)

Why this rule rather than a dual-role default. With `dual`, a sink device plugged in at any time
(a USB stick, the meter) gets VBUS and the host role by itself, and a DRP laptop or Mac can send
PR_Swap. TCPM accepts PR_Swap only when `port_type` is DRP. With `sink`, PR_Swap is rejected as it
is today. The code says the laptop link would survive DRP:
- `tcpm_init()` ends in PORT_RESET (CC open for PD_T_ERROR_RECOVERY, 100 ms) whatever the port
  type, so the one VBUS drop at TCPM probe already happens today.
- With try-sink the default state is SNK_UNATTACHED, and toggling starts with Rd
  (`tcpm_start_toggling(port, TYPEC_CC_RD)`). A source-only laptop or charger is detected in that
  phase, and our Rp phase means nothing to a source (Rp against Rp).
- A DRP partner goes through Try.SNK.

So I expect no difference with a laptop. That stays a claim until test T5 has run on the phone,
which is why the default is `sink`. Side effect: if udev writes `sink` while TCPM is still
attaching (not yet `connected`), `tcpm_port_type_set()` does one more PORT_RESET, a second short
VBUS/gadget blip at boot. If it writes once the port is attached as sink/device, nothing happens.

### NixOS: `nix/pkgs/km003c-udev/` (KM003C uaccess)

`71-powerz-km003c.rules` (the km003c-rs rule: VID 5fc9, PID 0063, `MODE="0660"`,
`TAG+="uaccess"`) installed as `lib/udev/rules.d/71-powerz-km003c.rules`. A package is needed
because `extraRules` lands in 99-local, after 73-seat-late. Wire it with:
```nix
services.udev.packages = [ (pkgs.callPackage ../pkgs/km003c-udev { }) ];
```
Builds; `udevadm verify` OK.

**The flake only sees tracked files:**
`git -C ~/cheetah_dev/nix add overlays/usb-host-internal.dtso pkgs/km003c-udev` before building.
(The untracked `overlays/odpm.dtso` is not mine.)

### Test scripts (`~/cheetah_dev/tools`)

- `usb-host-state.sh LABEL`: read-only snapshot. It covers typec port0 and partner, usb_role, the
  `chgin-otg` regulator (state, num_users, consumer), tcpm-source and charger psy, battery, module
  params, UDC/gadget/usb0, `lsusb`/`lsusb -t`, and registers. Charger 0x69: B9 mode, B4 CHGIN ok,
  B5 CHGIN_DTLS, B6/B7, BE OTG_ILIM in mA, C2, C4 VBYPSET, CB OTG_V_PGM. TCPC 0x25: 1A, 1C, 1D,
  1E VBUS present/sourcing, 1F, 20 vSafe0V, 92 EXTBST, 93 USBSW, 70 VBUS_VOLTAGE in mV. Also the
  TCPM debugfs log (drained) and filtered dmesg. The bus is found from `*-0025`. It never reads
  0xB0/0xB1 (clear on read).
- `usb-host-session.sh source|dual [SECONDS] | sink | status`: arms the dead-man first and
  refuses to switch if the timer did not start. The dead-man is a transient systemd timer
  `usb-host-deadman` that writes `sink` after SECONDS (default 300) and logs to kmsg. Then it
  writes `port_type`. `sink` switches back and disarms.

Both run on the phone from the laptop:
`ssh cheetah-wifi bash -s -- ARGS < tools/usb-host-*.sh`.

### 1.4 Not changed, on purpose

- `tcpci_maxim`/TCPM: none is needed for stage 2. `set_vbus` is regulator based. vSafe0V (alert,
  `vbus_vsafe0v`), `auto_discharge_disconnect` and the bleed discharge are already set. TCPM
  sources only after vSafe0V. Possible follow-ups, only if the measurements ask for them: (a)
  discharge slower than 650 ms → force-discharge in `max_tcpci_set_vbus(false)` until vSafe0V;
  (b) the boot-time "Failed to get vbus regulator handle" → `dev_err_probe`/dbg on
  `-EPROBE_DEFER`; (c) stage 3: EXTBST 0x92 and `.shutdown` in tcpci_maxim. Any of these would
  need `tcpci_maxim` added to `kmods/list.nix` (dir `drivers/usb/typec/tcpm`, kbuild
  `obj-m += tcpci_maxim.o` + `tcpci_maxim-y := tcpci_maxim_core.o maxim_contaminant.o`).
- Residual risk: a panic or watchdog reset while sourcing leaves 0x0A on until the next kernel's
  charger probe (`max77759_charger_init()` writes OFF) or the bootloader. An I2C write from a panic
  notifier is not safe, so there is none.
- `rmmod max77759_charger` is refused ("in use") once the TCPC holds the regulator: the regulator
  core takes a module reference. Unbinding the charger through sysfs while the TCPC holds it
  hits the core's `WARN_ON(open_count)` and leaves a stale handle in tcpci_maxim. That is
  pre-existing upstream behaviour; don't do it.

## 2. Deploy

1. Modules: `max77759_charger` is already in `nix/kmods/list.nix` (dir `drivers/power/supply`,
   which also rebuilds `pca9468_charger`, unchanged), so the list needs no change. Then
   `tools/kmods-pack.sh usb-host` (it exports every listed dir from that rev; `usb-host` contains
   all of `cheetah-7.3.8`), then `tools/deploy.sh switch` (PHONE=root@10.77.77.139 over Wi-Fi).
   For a quick check before the overlay (T0), without a deploy:
   `scp kernel/out-usbhost/kmod/max77759_charger.ko cheetah-wifi:/root/chg-dev/`. Then on the
   phone (unplugged):
   `rmmod pca9468_charger max77759_charger; insmod /root/chg-dev/max77759_charger.ko default_ilim_ua=500000 temp_guard=1 charge_start_threshold=75 charge_end_threshold=80; modprobe pca9468_charger`
   (insmod skips modprobe.d, hence the explicit options; same pattern as `tools/dc-run.sh`).
   This works only without the overlay. With it, rmmod is refused once the TCPC holds the
   regulator.
2. Overlay and rules: in `nixos/configuration.nix`
   `cheetah.boot.dtbOverlays = [ "thermal-ntc-test" "thermal-virtual-skin" "usb-host-internal" ];`.
   Add the udev line above in `nixos/hardware.nix` `services.udev.extraRules`, and the
   `km003c-udev` package. `git add` the new files. Then `tools/deploy.sh switch` (rootfs: rules,
   modules) and `PHONE=root@10.77.77.139 tools/push-boot.sh` (slot B images with the overlay),
   then reboot. `BUILDINFO` must list `overlays: thermal-ntc-test thermal-virtual-skin
   usb-host-internal`.
3. Deploy the modules and the boot images together, before the reboot. The overlay with the old
   module brings back the 5→10 failure and leaves VBUS on across reboot.

## 3. On-phone test plan

Setup: Wi-Fi ssh (`cheetah-wifi`) for all of T2–T7. Battery above 40 %. On the laptop:
`mkdir -p logs/usb-host`, and define
`st() { ssh cheetah-wifi bash -s -- "$1" < tools/usb-host-state.sh | tee logs/usb-host/$1.txt; }`
and `ses() { ssh cheetah-wifi bash -s -- "$@" < tools/usb-host-session.sh; }`.
KM003C inline: **phone → KM003C (passthrough) → load** (C-to-A OTG adapter with a USB stick, a
keyboard or a resistive load). The meter's PC port goes to the laptop:
`~/code/rust/km003c-rs/target/release/km003c record --time local --good-crc -d 1800 captures/usb-host/LABEL.km003c`
(or `watch`). Keep `ssh cheetah-wifi dmesg -W | tee logs/usb-host/dmesg.log` running.

**T0: module only, old DTB (laptop or charger attached; regression check).**
`st t0-found`. Expect: `dmesg` shows "found: mode …" / "probed: mode 0x5 …" (default_ilim start),
`otg_ilim_ua 1000000`, no regulator (no overlay), and charging the same as before: guard lines,
the 75/80 threshold hold, PCA9468 bypass on a PPS charger. Unplug, plug back: same.

**T1: boot with the overlay + sink rule (2a).** Laptop attached at boot.
`st t1-boot`. Expect:
`port_type` = `dual source [sink]`, `power_role` `[sink]`, `data_role` `[device]`, usb_role
`device`, udc `configured`, `g1 UDC` = `11210000.usb`, usb0 carrier 1, charging as in T0.
Regulator `chgin-otg`: `state disabled`, `num_users 0`, consumer link `*-0025-vbus` present (TCPC
holds it). 0xB9 mode 5 (or 4 or 0 under hold/bypass), 0x92 0x00, 0x93 0x09. At most one or two
"Failed to get vbus regulator handle" from early boot, none later. No "Invalid mode transition".
`dmesg | grep -i contaminant` empty. Also reboot once with nothing attached and with a charger
attached: same end state.

**T2: host with the meter and a load (2b).** Laptop USB unplugged. Meter recording.
1. `st t2-before` with the meter plus load plugged in and still sink: KM003C VBUS **0 V** (nothing
   sources), 0xB9 mode 0 or 5, EXTENDED_STATUS vSafe0V 1.
2. `ses source 300`, then within 5 s `st t2-src`. Expect:
   - typec: `port_type` `[source]`, `power_role` `[source]`, `data_role` `[host]`, partner
     present, usb_role `host`, no UDC, `g1 UDC` empty.
   - regulator `chgin-otg`: `state enabled`, `num_users 1`.
   - 0xB9 low nibble **0xa**, 0xBE low nibble **0x6** (1000 mA), 0x93 0x09, 0x92 0x00,
     POWER_STATUS vbus_present 1, VBUS_VOLTAGE ≈ 5000 mV.
   - dmesg: `max77759-charger … OTG boost, current limit 1000 mA`. After a T0-style probe start
     you also get `mode 0x5 with no input: off for the OTG boost`.
   - TCPM log: `SRC_ATTACH_WAIT -> SRC_ATTACHED`, `vbus:=1 charge=0`, `VBUS on`, `SRC_STARTUP`,
     `SRC_SEND_CAPABILITIES`, … `SRC_READY`.
   - xhci: `xHCI Host Controller`, `new USB bus registered`, `new high-speed USB device`.
     `lsusb` shows the load.

   KM003C: VBUS **≈ 5.0–5.1 V** (USB limit ≥ 4.75 V; record the level and ripple, the open
   question about OTG_V_PGM/VBYPSET), current at the load, CC voltage at Rp default (≈ 0.4 V
   with a 5.1 kΩ Rd). PD trace: **Source_Capabilities with one PDO, Fixed 5 V 0.9 A**
   (dual-role, USB comm, DRS). With a non-PD load it repeats about every 150 ms with no
   GoodCRC, up to 33 times (about 5 s, PD_N_CAPS_COUNT), then stops, and VBUS stays up without
   drops. With a PD sink you get Request → Accept → PS_RDY at 5 V, and CC may then show Rp
   1.5/3.0 A (PD3 collision avoidance).
3. Battery side: `cat /sys/class/power_supply/max170xx_battery/current_now` a few times, with
   and without the load, for P_batt and efficiency. Also note 0xB5 CHGIN_DTLS while boosting. If
   it reads valid (3), the wakeup source is held and there is no suspend while hosting (expected,
   harmless).
4. `ses sink`, then `st t2-back`. Expect VBUS back to 0 V on the meter, regulator disabled,
   0xB9 mode 0, `port_type [sink]`.

**T3: the KM003C as the device.** Phone → the KM003C's data port. `ses source 300`, then
`ssh cheetah-wifi 'lsusb -d 5fc9:0063 && lsusb -t && ls -l /dev/bus/usb/*/* && getfacl $(for d in /sys/bus/usb/devices/*; do [ "$(cat $d/idVendor 2>/dev/null)" = 5fc9 ] && echo /dev/bus/usb/$(printf %03d $(cat $d/busnum))/$(printf %03d $(cat $d/devnum)); done)'`.
Expect 5fc9:0063, cdc_acm on interfaces 1+2 (`ttyACM0`), HID on interface 3, and an ACL entry
for the seat user (km003c-udev installed and cheetah-shell running). Optional: a cross-built
`km003c` CLI copied over, `km003c watch` over SSH. `ses sink` at the end.

**T4: unplug, discharge, nothing attached.** Still recording inline, `ses source 300`:
- Unplug the load from the meter's output. KM003C: VBUS from 5 V to below 0.8 V **within about
  650 ms** (tSafe0V). Read the decay time from the capture. The TCPM log should show
  `SRC_UNATTACHED` and `vbus:=0`. The regulator is disabled and 0xB9 mode is 0.
- **0 V with nothing attached:** meter in place, nothing downstream, `port_type` source. VBUS
  must stay at 0 V for a minute (no Rd, no VBUS).
- Replug the load 10 times, in both orientations. Every attach must come up as source/host with
  VBUS, and every detach must discharge. `st t4-loop`.

**T5: dual role (2c).** `ses dual 600`. Replug the meter plus load 5 times: source/host every
time. Laptop 10 times in both orientations: **sink/device every time**. The meter inline between
laptop and phone shows the current direction into the phone. Check that the gadget comes back
(`g1 UDC`, usb0 carrier 1, ssh over USB works again). Then a plain charger and a PPS charger
(sink, PCA9468 behaves as before), and a DRP power bank (sink thanks to Try.SNK; if it ends as
source, note it). Leave the laptop attached and `ses sink`: nothing must change (already
sink/device, no PORT_RESET).

**T6: VBUS must never outlive the driver.** Meter plus load inline, `ses source 900`, VBUS on.
- `ssh cheetah-wifi rmmod max77759_charger`: expect "Module max77759_charger is in use"; VBUS
  stays on (correct, TCPC owns it).
- `ssh cheetah-wifi systemctl reboot`: the meter must show VBUS falling **before** the
  bootloader screen (log `shutdown: OTG boost off` if the console is visible). After boot,
  `st t6-reboot`: 0xB9 mode not 0xa, regulator disabled, port sink.
- The same with `systemctl kexec` (or pocketboot's kexec path) and with `systemctl poweroff`.
  For poweroff, check the meter shows 0 V while the phone is off.

**T7: limits (2d), optional.** Load near 0.9 A. Watch VBUS droop and trip at
`otg_ilim_ua=1000000`. Then `echo 1500000 > /sys/module/max77759_charger/parameters/otg_ilim_ua`
(it applies at the next enable: `ses sink; ses source 300`). Compare. Note the temperature after
10 min (`cat /sys/class/thermal/thermal_zone*/temp` for usb-pwr/quiet).

Reading the tcpm log empties it, so take a `st` after every step.

## 4. Rollback

- Now, on the phone: `echo sink > /sys/class/typec/port0/port_type` (or `ses sink`). The
  dead-man does the same by itself after its timeout.
- If VBUS is stuck on with a hung driver (emergency only, then reboot): find the bus
  `b=$(basename /sys/bus/i2c/devices/*-0025); b=${b%-0025}`, then
  `v=$(i2cget -f -y $b 0x69 0xb9); i2cset -f -y $b 0x69 0xb9 $((v & 0xf0))` (mode bits to OFF,
  other bits kept). This bypasses the driver's regmap cache, so reboot afterwards.
- Configuration: drop `usb-host-internal` from `cheetah.boot.dtbOverlays`, then
  `tools/push-boot.sh` and reboot. Without `vbus-supply` the TCPC can never source again.
  Remove the typec udev line. The new charger module is harmless without the overlay (T0) and
  can stay. To go back fully: `tools/kmods-pack.sh` (default `cheetah-7.3.8`) and
  `tools/deploy.sh switch`. The previous NixOS generation and slot A (Android) stay available
  as usual.
