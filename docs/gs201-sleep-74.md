# GS201 suspend and USB link recovery on Linux 7.4

Pixel 7 Pro, generation 105, 2026-12-21. Kernel `42f47054e7`, running
GNU build ID `ad765584ad8a0c14426b130fcee3045fdf762a1d`.

The [29 trials](gs201-sleep-74.csv) separate two failures. All failed
sleep entries kept a 10 Gbit/s link. All four drops to 480 Mbit/s
followed verified SoC and MIF collapse.

## Entry to SYS_SLEEP

With no injected work, 12 of 16 direct requests and 9 of 11 logind
requests succeeded. Each entered deep sleep with the panel off, an
explicit charge hold at 5 V and an independent RTC alarm. These were
supervised tests with a cable attached. The shell's normal input guard
remains in place. On each success, SoC and MIF advanced by one in the
same boot, the RTC status bit latched and IRQ 105 woke the system.
An alarm firing after a failed request also increments the RTC count.
Use [the checker](../tools/check-gs201-resume.sh) to distinguish them.
Direct reads of the kernel from UFS matched across every trial. All four
rail modes were restored and no new UFS or PCIe errors were counted.

A temporary module sampled ISR_EL1 and later ICC_HPPIR1_EL1 at the
syscore and CPU PM boundaries. It recorded the values in memory and
printed after resume. Empty fields mean no sample, 1023 means no eligible
interrupt at that read. IRQ numbers below are for this boot.

* Of the 19 non-injected trials with an interrupt ID at CPU_PM_ENTER,
  all 4 failures had SGI 5 pending on CPU0 and all 15 successes had 1023.
  For p7, t2 and t3 it was already pending at the first syscore callback.
  The two earlier failures without an ID cannot be attributed definitively.
* On ARM64, SGI 5 (Linux IRQ 6 here) carries `IPI_IRQ_WORK`. In t1 and
  t4 the first syscore sample was clear. Queueing a single empty hard
  irq_work callback there produced SGI 5, a direct return with Linux
  error -95 and unchanged counters both times. The callback ran after
  interrupts were enabled. In t2 and t3 the module skipped injection
  because an interrupt was already pending. All four paired controls
  c1–c4 slept successfully.
* In `arch/arm64/kernel/suspend.c`, a zero return from the finisher
  instead of entry through `cpu_resume` becomes -EOPNOTSUPP. PSCI can
  also map NOT_SUPPORTED to that error. The raw return was not sampled.
  The separate -11 comes from `gs201_finish()` when the SoC counter has
  not advanced. The coordinator's 0x701 marker precedes PSCI.

The next measurement should capture the callback and caller at
`irq_work_raise()` on the last online CPU during suspend, and the raw
return in `psci_system_suspend()`. Use a bounded memory buffer and defer
printing until resume. Clearing SGI 5 could strand queued work.

## USB after resume

The attached Framework presents USB 3 and USB 2 on separate xHCI
controllers. On the four slow returns the phone still requested
SuperSpeed Plus (`DCFG & 7 == 5`), while `DSTS & 7 == 0` indicated
High-Speed. The orientation stayed normal. During l3 and l11 the USB 3
controller at 00:0d.0 stayed in D3cold while 00:14.0 enumerated USB 2.
On other attempts the USB 3 controller woke from D3cold normally.

After verified collapse, 4 of 14 links fell back with the USB 3 root
hub on auto and 0 of 7 with it held active. The sample is small and
the order was not randomized. All four slow links recovered without a
cable change or DWC3 driver reload by temporarily keeping the USB 3
root hub active and cycling the phone UDC's soft connection over Wi-Fi.
In the first three cases the same soft reconnect under auto had left
the link at 480 Mbit/s. Restore the hub's original policy after testing.
The observations do not distinguish a lost host wake from a missed
SuperSpeed training window on the device.
