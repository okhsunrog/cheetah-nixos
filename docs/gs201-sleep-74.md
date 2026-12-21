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

## Tracking the deferred work on CPU0

A follow-up on the same Pixel identified a source of SGI 5. The
[53 additional attempts](gs201-irq-work.csv) used temporary Pocketboot
entries with generation 105's init, DTB and modules. Each image was
identified by matching its linked GNU build ID against /sys/kernel/notes.
The laptop's USB 3 root hub was held active during each batch to isolate
suspend entry from the separate USB issue. The production kernel pin
remained unchanged.

| Image | Build ID | Successful deep sleeps |
|---|---|---|
| trace | `9706e9496b8e4879241fdf6f384919d83c483e30` | 15/17 |
| rcu-trace | `1d2271878e3049b303b117517c37cb00a4fc8781` | 16/16 |
| rcu | `f1f4449dff0baa94e28e2abd8edbb968f2fffd6b` | 20/20 |

The short batches used a six-second RTC alarm, a direct write of
`mem` and three seconds awake between attempts. Both baseline batches
failed on the second attempt. The other baseline tests, six logind
requests and seven direct rtcwake requests with longer gaps, all passed.
The two patched images passed 12 and 16 short cycles respectively and
four logind cycles each. The final boot recorded 20 SoC and 20 MIF
transitions, zero early wakes and zero failed suspends. This is a
single-device test, not general RCU stress coverage.

### The two failures

The diagnostic build kept a 64-entry CPU0 buffer. It recorded local
irq_work raises, their callers, execution of the callbacks and the raw
PSCI return. It printed after restoring interrupts. In the CSV, HPPIR
samples are taken after disabling local IRQs, immediately before the
platform enter callback and immediately after it. A blank PSCI return
on success means execution continued through cpu_resume. The clean
image has no instrumentation.

Both failures had the same final enqueue stack, in call order.

```text
freeze_secondary_cpus
  _cpu_down
    percpu_up_write
      rcu_sync_exit
        call_rcu
          __call_rcu_common
            irq_work_queue
              __irq_work_queue_local  (rcu_defer_drain)
```

Both showed HPPIR 5/5/5. The last callback ran only after the platform
returned. The raw PSCI return was **0**. ARM64 converted that direct
return to -95 because the CPU had not resumed through cpu_resume. The
GS201 coordinator independently reported -11 and unchanged firmware
counters. The firmware did not report PSCI NOT_SUPPORTED in either case.

### RCU fix

Linux 7.4's `should_rcu_defer()` defers callbacks queued with interrupts
disabled. Releasing the CPU hotplug percpu rwsem called
`rcu_sync_call()` under `spin_lock_irq()`. The last CPU could reach
suspend before the resulting IPI ran. In [the fix on cheetah-7.4](https://github.com/okhsunrog/linux-cheetah/commit/f1a09b0db7170494c15529b8227d028236d98643),
the last writer still changes GP_PASSED
to GP_EXIT under the lock. Only that writer enqueues the callback after
`spin_unlock_irq()`. An intervening last exit can request GP_REPLAY.
The patch neither clears an interrupt nor shortens the grace period.

The baseline trace recorded 32 hotplug-phase raises of rcu_defer_drain.
The patched trace recorded zero. Two patched cycles queued work on
resume, after the platform returned. Neither interfered with entry.

### Generation 106 release check

The Nix-built kernel from `f1a09b0db` booted normally through Pocketboot.
Its running GNU build ID matched `4292859082e5846eb214721c0eb3d40c022a558f`.
The device retained generation 105's userspace inputs, including Pocketboot,
KM003C and Floppa VPN. The overlaid DTB was byte-identical to 105's.

In a separate run, all 16 short cycles and 4 logind cycles passed in
one boot. SoC and MIF each advanced from 0 to 20 and the RTC child
count from 1 to 21. No early wakes, suspend failures, UFS errors or
PCIe errors were recorded. Direct UFS reads matched the new kernel
image before and after each logind cycle. The USB 3 root hub was kept
active during the tests and returned to auto afterwards. The USB
fallback under automatic host power management remains a separate issue.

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
