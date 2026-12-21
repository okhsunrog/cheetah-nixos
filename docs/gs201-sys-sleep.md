# GS201 system suspend on Cheetah

2026-12-13 · Pixel 7 Pro · pre-implementation design review

**Hardware follow-up.** Cheetah has now entered and returned from
SYS_SLEEP, with both the SoC and MIF counters advancing. See
[the implementation and validation notes](gs201-sys-sleep-results.md)
for the two firmware stalls, the tested kernel, the power measurements
and outstanding checks. This document records the starting point and
the original design decisions. Its future-tense work list predates the
hardware tests.

## What carries over from s2idle

The watcher, logind inhibitors, DRM panel-off decision, USB power guard,
freezer and device PM callbacks are common work. Keep the 421 MHz MIF
suspend OPP for the device phase and the fallback. It reduced the measured
three memory channels during s2idle from 135.9 to 26.3 mW. It says nothing
about DRAM retention or MIF collapse. Two runs of 100 RTC cycles exercised
device resume. Each cycle also exposed a UFS host reset and a DME warning.
The [measurements and limitations](gs201-s2idle.md) include a separate
end-to-end policy test. The 469 mW result is a subtotal of 24 ODPM channels
in s2idle. There is no comparable stock deep-sleep battery measurement here.

The split in [Linux suspend flow](https://docs.kernel.org/admin-guide/pm/suspend-flows.html)
is visible in `kernel/power/suspend.c:440–478`. Both paths reach device noirq.

```text
panel off + policy permits sleep → freeze tasks → devices → late → noirq
  s2idle → CPUs idle independently (C2) → device resume
  deep   → secondary CPUs offline → local IRQs off → syscore_suspend
             ├─ failure before arm       → unwind successful steps
             ├─ pending wake after arm   → syscore_resume without PSCI
             └─ PSCI SYSTEM_SUSPEND      → rejection, early wake or AP down
           → syscore_resume → IRQs / CPUs back → device resume
```

[Android SystemSuspend](https://source.android.com/docs/core/power/systemsuspend)
coordinates wake locks, wakeup_count and a request for `mem`. The actual
choice behind `mem` depends on the kernel. Our NixOS policy explicitly
requests `freeze` and boots with `mem_sleep_default=s2idle`.
`drivers/firmware/psci/psci.c:530–557,589–592` can expose deep from a
firmware feature check. It passes a physical resume entry to PSCI. It
does not configure GS201 wake sources, clocks or retention. Keep PSCI as
the provider of platform suspend operations.

## What the Google sources establish

The CP4A live tree and modules list establish the board configuration and
presence of exynos_pm, acpm_flexpmu_dbg and pcie_exynos_gs. Source analysis
uses [Google GS, pantah 6.1 Android 16](https://android.googlesource.com/kernel/google-modules/soc/gs/+/057ab18a9cc0e318538b419eafc565a7fbe1d320/).
This reference is not a trace or exact binary identification of CP4A.
The firmware internals, actual selected mode and residence time on stock
remain unobserved. Google paths below are relative to that revision.

1. [exynos-pm.c](https://android.googlesource.com/kernel/google-modules/soc/gs/+/057ab18a9cc0e318538b419eafc565a7fbe1d320/drivers/soc/google/exynos-pm.c#150)
   registers syscore hooks. When compiled with CP_PMUCAL it vetoes CP reset.
   CP4A `/exynos-pm` selects index 8. The optional PCIe callback or a test
   override can select 13. The index, CPU hint, GIC SPI and Linux IRQ are
   different number spaces.
2. `include/soc/google/pmucal_system.h`, `drivers/soc/google/cal-if/gs201/cal_data.c`
   and `flexpmu_cal_define_gs201.h` map **8 → SYS_SLEEP → hint 4** and
   **13 → SYS_SLEEP_HSI1ON → hint 6**. Mode 13 shares the SLCMON sequences,
   with its own hint. CP4A sets use-pcieon-sleep true on PCIe0 at 11920000
   (modem) and false on PCIe1 at 14520000 (Wi-Fi). The dwc-whi driver
   checks that property before registering pcie_linkup_stat and updating
   the link flag. The dwc tree has the registration commented out. Existence
   of the DT property alone cannot establish callback registration. Our
   board disables PCIe0. Keep live CP links outside the first supported case.
3. exynos_set_wakeupmask applies three dynamic external masks and clears two
   old wake-status words before programming two internal enable words.
   CP4A EINT offsets are 0x3a80/84/88, status 0x3950/3970, internal enables
   0x3944/3964 with values 0x1001f0bf and 0x1f0. These are comparison data.
   Decode each input against the devices actually owned by Linux. RTC,
   VGPIO and mailbox events require separate validation.
4. `cal-if/pmucal_system.c:27–83` accounts for a conditional HSI0 TCXO
   request, sets CPU_INFORM on the executing CPU, saves context and runs
   the three entry descriptors. They enable the group 2 handshake, clear
   group 1 pending state and enable the CPU0 interrupt path. Secure
   PMU_ALIVE writes use privileged access. INTR_GEN is separate. Take
   pre-sleep AP, MIF and early counts plus the MIF request mask. Vendor
   exynos_pm_syscore_suspend ignores the return of exynos_prepare_sys_powerdown.
   The port must propagate errors and undo partial preparations.
5. On return Google compares AP-down counts. An unchanged count selects
   the short recovery path. A changed count selects the full exit. MIF-down
   and the early counter are separate diagnostics. A successful AP transition
   can leave MIF active. Both branches invoke the conditional context restore.
   The early branch explicitly clears the hint. Wake status and EINT pending
   data must be captured before lost or cleared. Log them after IRQs return.
   The Google source does not establish that every attempted sleep reaches
   DRAM self-refresh or that a particular regulator physically drops.

## Wake routing is the first correctness issue

[Google pin banks](https://android.googlesource.com/kernel/google-modules/soc/gs/+/057ab18a9cc0e318538b419eafc565a7fbe1d320/drivers/pinctrl/gs/pinctrl-gs201.c#74)
give explicit PMU bases. CP4A gpa-use independently reserves five slots at
gpa2 for four physical pins. PMU bit 19 is unused. Both DTBs agree on **all
66 GIC SPIs**. Preserve their interrupts and GPIO counts.

Our `drivers/pinctrl/samsung/pinctrl-exynos-arm64.c:2236–2303` uses GS201
ALIVE and the GS101 FAR_ALIVE layout. `pinctrl-exynos.c:476–520,786,856–857`
allocates a static running total across probes and adds the bank-local pin.
Assuming ALIVE probes first, 47 of 66 mask positions differ. Reversing the
probe order changes them again. The audit models both orders. It does not
read a live PMU mask. Zero in an EINT mask enables wake.

| Source | Pin | GIC SPI in both DTBs | PMU bit, Google | Linux model, ALIVE first |
|---|---|---:|---:|---:|
| USB PD | gpa9-7 | 41 | 42 | 41 |
| Power | gpa10-0 | 42 | 43 | 42 |
| Volume down | gpa10-1 | 43 | 44 | 43 |
| Wi-Fi host wake | gpa6-1 | 45 | 46 | 45 |
| Bluetooth host wake | gpa6-6 | 50 | 51 | 50 |
| Touch | gpa7-0 | 52 | 53 | 52 |
| Volume up | gpa8-5 | 61 | 62 | 61 |

An adjacent enabled source can hide this bug. With ALIVE first, Volume
down can unmask Power's intended bit. Test Power independently with both
volume sources disabled, then the reverse. Linux IRQ 109 observed for
Power in s2idle does not test the PMU bit. The S2MPG12 RTC enters via the
PMIC parent (GIC SPI 72 in our DT) and VGPIO. Test it separately.

The Linux path already attempts mask writes. samsung_pinctrl_suspend's
second bank loop calls gs101_pinctrl_suspend even for banks without PDN
fields. no_retention_data still obtains the PMU regmap, with zero pad
release registers. Keep one mask owner, handle write failures and check
the last mask after all wake votes. Add GS201-specific explicit wake bases
including FAR_ALIVE, without changing shared GS101 descriptors or adding
a fake GPIO. Check repeated/deferred probe, disabled sources, bits 31/32
and 63/64, hole 19 and every pin in both orders. A declared pin does not
prove that its device has requested wake. Touch stays opt-in.

## Restore coverage and ownership

[GS201 application processor tables](https://android.googlesource.com/kernel/google-modules/soc/gs/+/057ab18a9cc0e318538b419eafc565a7fbe1d320/drivers/soc/google/cal-if/gs201/flexpmu_cal_system_gs201.h#140)
and `pmucal_rae.c:232–289` give the following counts for mode 8 only.

| Array | Operations | Meaning |
|---|---:|---|
| enter_sleep | 3 | 2 writes and 1 pending clear |
| save_sleep | 545 | 300 unconditional and 41 conditional save/restore, 170 reads and 34 conditional reads |
| exit_sleep | 37 | 24 writes, 4 conditional writes, 3 pending clears, 6 atomic sets |
| early_sleep | 9 | 5 writes and 4 pending clears |

Only 341 descriptors can produce restore writes. A conditional entry
needs permission at capture and restore and a valid snapshot from this
attempt. READ entries do not set need_restore. A full exit includes MIF
power-management and bus clock gating, UFS MISC, and TOP_OUT atomic
operations for pad release. These actions have no equivalent in the
short branch. Do not execute both branches or replay a stale snapshot.

`clk-gs201.c` → `clk-exynos-arm64.c` → `clk.c:477–530,621–643` already
registers syscore save/restore for clk_regs. Static intersection by CMU
base and offset yields 169 matches. Register names also agree in all 169.
A match does not prove matching masks, sequencing or restoration on hardware.

| Context | Restore candidates | In Linux clk_regs | Review |
|---|---:|---:|---|
| MISC | 58 | 57 | CLKOUT0 |
| PERIC0 | 60 | 59 | CLKOUT0 |
| PERIC1 | 41 | 40 | CLKOUT0 |
| TOP | 15 | 13 | CLKOUT0, CMU_HCHGEN_CLKMUX |
| APM | 73 | 0 | Existing CMU deliberately read-only, shared with firmware |
| HSI1 | 38 | 0 | All conditional on domain state |
| MIF0–3 and CPUCL0–2 | 52 | 0 | Verify clock-output ownership |
| NOCL0, TPU, AUR, G3D | 4 | 0 | SHORTSTOP, last three conditional |
| **Total** | **341** | **169** | **172 require separate review** |

Do not add 172 writes mechanically. Check masks, powered state, owner and
which values firmware restores. Keep CCF responsible for its registers
when the order is valid. In `drivers/base/syscore.c`, suspend runs in reverse
registration order and resume in forward order. Simply registering a new
PM hook last would run its resume after already registered clock restore.
Prove the order against dependencies before choosing hook placement.
Separate PMU prerequisites from late peripheral restoration when needed.

## Driver work in dependency order

### 1. Observe the firmware without changing its state

Use the existing SRAM mapping and resource bounds in
`drivers/firmware/samsung/exynos-acpm.c`. Linux currently describes the IPC
channels. Google looks up a **named buffer** via acpm_ipc_get_buffer,
[fw_header/framework.h](https://android.googlesource.com/kernel/google-modules/soc/gs/+/057ab18a9cc0e318538b419eafc565a7fbe1d320/drivers/soc/google/acpm/fw_header/framework.h#313)
and fw_header/common.h. Respect 32-bit SRAM offsets, framework and plugin
versions, bounded names, alignment and the end of the mapped resource.
Do not cast the local acpm_shmem to the Google framework. Even the count
fields used for IPC differ. Confirm the layout on the target firmware.
Check for cyclic buffer lists, duplicate names, overflow, undersized
buffers and a firmware restart. Unknown layouts must leave platform
sleep disabled without affecting IPC, RTC or s2idle.

[acpm_flexpmu_dbg.c](https://android.googlesource.com/kernel/google-modules/soc/gs/+/057ab18a9cc0e318538b419eafc565a7fbe1d320/drivers/soc/google/acpm/acpm_flexpmu_dbg.c#122)
uses these inputs relative to FLEXPMU_DBG for the reviewed layout. DATA_LINE
is 16 bytes and DATA_IDX is 8. Require a verified layout and at least 384
bytes for these four fields. The table gives no absolute SRAM address.

| Field | Buffer offset | Interpretation |
|---|---:|---|
| SW_FLAG | 0xac | MIF request mask in bits 23–16 |
| AP_COUNT_SLEEP | 0x168 | Early wake count |
| AP_COUNT_SLEEP | 0x16c | AP SoC down count |
| MIF_COUNT_SLEEP | 0x17c | MIF down count |

Expose a small read-only snapshot, without the vendor MIF_ALWAYS_ON or
log controls. Resolve the buffer before suspend. Keep a preallocated
record per attempt, with boot/firmware epoch, phase, selected scenario,
PSCI result when available, pending flags, wake status and counters.
In the IRQ-off phase use bounded reads, no allocations, sleeping IPC,
blocking logs or filesystem access. Compare unsigned 32-bit deltas only
within the same verified epoch. Check stability across reads. Count
events separately from time in state. SICD has its own counters.

| Evidence | Decision |
|---|---|
| Preparation failed before arm | Undo completed actions immediately. A failing syscore hook cannot rely on its own resume callback. |
| Armed but pending wake, or firmware rejects entry with unchanged AP count | Undo handshake and staged changes. Do not execute full collapse recovery. |
| AP unchanged after attempted entry | Follow early recovery and record pending sources, early count and firmware status. |
| AP advanced, MIF unchanged | Full AP resume. Record MIF blockers and do not claim memory collapse. |
| AP and MIF advanced | Full resume. Validate context, elapsed sleep and energy separately. |
| Invalid epoch, inaccessible or inconsistent counters | Before entry, veto. After entry, use an independently validated recovery path and inhibit retries. No default branch is safe to assume. |

### 2. Establish prerequisites for the first supported configuration

| Owner and current evidence | Missing work and evidence required |
|---|---|
| PMU and pinctrl · `drivers/soc/samsung/{exynos-pmu,gs101-pmu}.c`, `drivers/pinctrl/samsung/` | Fix EINT numbering first. Existing secure regmap supports atomic bit operations. Audit GS201 access ranges and errors. Coordinate pinctrl late masks, internal enables, C2 hotplug and last-CPU sleep hint. Refuse the wrong final CPU. Preserve C2 for s2idle. |
| S2MPG12 RTC · `drivers/mfd/sec-acpm.c`, sec-irq and rtc-s5m | Verify PMIC alarm, parent IRQ, VGPIO path, latched cause and clearing on a second alarm. Require independent Power and RTC recovery. Keep touch disabled by default. |
| UFS and HSI2UFS · `drivers/ufs/host/ufs-exynos.c:883,1875,2095–2177` | Trace both peer-ID writes before changing link init. Check reset, REFCLK, PHY isolation, HSI2 clocks, UFS MISC, coherency and storage protection before I/O. Validate data and errors across aborted and completed transitions. |
| GPIO retention · gs201.dtsi and board pin groups | HSI2UFS gph3 exists in the driver but is absent from the compiled DT. Google sets gph3-1 RST_N and gph3-0 REFCLK_OUT to previous state. Verify mux, PDN pull and release ordering. Similarly verify BT gpp16-2/3 and CP reset pins. |
| PMICs · `drivers/regulator/s2mps11.c`, sec-acpm | Determine which consumers lose supplies with PWREN, preserve shared users and sequence loads first. Keep BUCK controls read-only during discovery. Verify reset defaults, dependencies and firmware ownership per line. |
| CMU, interconnect and time · clk-gs201, exynos_mct, GICv3 | Resolve the context table above. MCT has a restart callback. Verify counter progression, RTC compensation, next timer, IRQ delivery and USI clocks. Check MIF/INT votes before unfreezing DMA clients. |
| DISP, DPU, GPU · GS DECON, DSIM, Panthor | Prove display quiescence, domain state and reconstruction after context loss. Restore trigger/TE, panel, DQE and the first frame when requested. An RTC wake must stay dark. Check the original dark-colors fault after Power. |
| Domain and DMA owners · genpd, SysMMU, secure firmware | CP4A declares 22 Exynos domain nodes. This board DT has no power-domains references. Establish retention or restoration per active master, parent clocks, protection, IOMMU mappings and IRQs before DMA. Audit clk_ignore_unused and pd_ignore_unused by domain. Never remove both globally as a test. |
| Connectivity · pcie-gs201, pcie-gs201-cp, brcmfmac, hci_bcm | Wi-Fi D3 ACK and hot resume in s2idle do not prove PCIe PHY shutdown or context restore. Quiesce or isolate outstanding DMA. Verify hot and cold return. Reject active modem until supported. Verify host wake routing before promising remote reachability. |
| USB, battery, AoC, sensors and camera | First configuration excludes USB power and live streams. Verify quiescence, pending mailbox requests and MIF voters. Preserve charger, thermal and audio guards. Later test plug wake, role changes, calls, sensor streams and alarms separately. |

Stock has 49 groups with pin-con-pdn, Linux 9. These counts include groups
without an active consumer. Verify actual pin use and bank capability before
adding sleep states. Wi-Fi gph2-4/5 already have PDN declarations. Missing
PWREN settings and pad retention must be reviewed together.

### 3. Resolve the PMIC evidence

The [Google regulator binding](https://android.googlesource.com/kernel/google-modules/soc/gs/+/057ab18a9cc0e318538b419eafc565a7fbe1d320/include/dt-bindings/regulator/samsung,s2mpg-regulator.h)
defines mode 1 as PWREN-controlled. The two vendor regulator drivers cache
the mode in s2m_set_mode and consume it on enable. A DT initial value
does not establish the final hardware value. CP4A requests 15 mode 0,
31 mode 1 and 34 mode 3 across 80 converters.

For those 31 mode-1 requests the [generation 78 awake snapshot](gs201-power-coverage.md)
contains 26 two-bit values of 3, four two-bit values of 1 (BUCK10M,
LDO13M, BUCKC and BUCKD), and one single-bit enabled LDO3M. A one-bit
field cannot distinguish the two-bit modes. Compare equivalent stock
readback, pin ownership and each converter's encoding before changing
anything. The 26 differences are audit candidates. They cannot establish
a power saving or justify writing mode 1 to all rails.

### 4. Integrate and validate

* Implement the preparation and recovery state machine as GS201-specific
  kernel code alongside exynos-pmu. Bind only to a validated board and
  firmware layout. Keep normal PSCI, driver PM and CCF ownership. Gate
  platform work on the appropriate suspend target. Reject unsupported
  entry before any destructive transition. Keep automatic policy on s2idle.
* First test the plan in memory. Inject failure at every step including
  after the last syscore callback, reverse registration order, stale
  snapshots, late IRQ, counter wrap and controller restart. Check that
  conditional domains are never accessed while off. Then validate counters
  and independent wake sources in s2idle. A PM core test can still execute
  syscore callbacks. It is not automatically a harmless simulation.
* Before a supervised platform attempt require a tested recovery route,
  known boot images and exact DTB, verified kernel build ID, persistent
  phase markers and a watchdog independent of the wake path. A NixOS
  generation alone does not roll back vendor_kernel_boot. An RTC alarm
  alone is insufficient if PMU routing fails.
* Future acceptance requires a controlled abort, then a short RTC wake and
  a Power wake separately. Check counters, first I/O, filesystem errors,
  clocks, PMIC modes, interrupts and dark wake. Stop on any new UFS
  failure, missing time, unexplained reset, DMA fault, missed alarm,
  corrupt display or unstable firmware telemetry. No automatic deep retry.
* Only then run endurance and paired unplugged battery windows with the
  same radios, traffic, temperature, sensor load and AOD state. Compare
  charge loss, AP/MIF events, wake frequency and measured time in state.
  Wi-Fi runtime D3, LTPO and full conversion of all domains to genpd can
  proceed independently where safety and state ownership are established.

## Reproduce the comparison

Linux source `019919294048f2fa41d3ae943277aa9086d1ab94` differs from
`f45992acddf3de21eafd900ffb8bc81f629c9310` only in DECON notification
and ABI documentation. Nix generation 80 uses revision 264b9a5. The board
DTB SHA-256 is `d92ede41613aee4fb9be14c24488621bbe0128e58fa84ead13e29e16d7f50569`.

Run from cheetah_dev with dtc on PATH. GS points to the pinned Google
source tree, BOARD to the compiled Cheetah DTB and OUT to a fresh report
directory. The optional selector file is the archived 80-row register
comparison from generation 78.

```sh
uv run --offline --no-project python tools/gs201-sys-sleep.py \
  --soc "$GS" --kernel kernel/src-7.3.8 \
  --stock reference/stock-cp4a/live.dtb --board "$BOARD" --out "$OUT"
```

Append `--selectors "$SELECTORS"` for the awake comparison. Outputs are
audit.json, wake.csv, save.csv, stock-rails.csv and two PDN CSVs. The
parser targets these source versions. Review it after changes in C macros,
DT bindings, wake-bit allocation or clock registration. It performs no
hardware operations. The companion [power inventory](gs201-power-coverage.md)
covers local domains separately. The [Omamobile checklist](../upstream/omamobile/device/cheetah/SUSPEND-PLAN.md)
provided leads for the EINT gap and retention review. Its external test
results are not measurements of this installation.
