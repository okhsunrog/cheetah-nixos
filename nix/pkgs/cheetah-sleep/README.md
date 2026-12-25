# Cheetah sleep

On the development phone a short press of Power only toggles the display.
Sleep in the menu of a held Power key requests system sleep explicitly. Automatic sleep is off.

With the optional automatic policy enabled, after DECON reports
`panel_asleep=1`, cheetah-auto-sleep waits 30 seconds before asking
logind to suspend. Screen transitions restart the timer. While the
screen is on the watcher blocks on POLLPRI. It requests no frames.
A refusal retries after 30 seconds. A dark resume gets a ten-second
grace period. A failed or very short entry backs off for another minute.

The `cheetah.sleep.mode` option selects the logind suspend path. Its
module default is `"s2idle"` (`SuspendState=freeze`). Set it to
`"deep"` for GS201 SYS_SLEEP. This sets `SuspendState=mem` and
`MemorySleepMode=deep` in [systemd-sleep.conf](https://www.freedesktop.org/software/systemd/man/latest/systemd-sleep.conf.html).
The boot parameter keeps the kernel on s2idle until an explicit selection.
The watcher does not write to /sys/power/state or change the charger guard.
The service honours logind sleep inhibitors. It checks SSH on port 22,
attached USB partners and hosts, charger presence, media streams, streaming
cameras, open codec devices, ModemManager call objects and common maintenance
processes. These are conservative checks. Use an explicit inhibitor for
work that must continue, including new call stacks and updates.

    systemd-inhibit --what=sleep --mode=block --why="transfer" my-command
    sudo cheetah-sleep check
    sudo systemctl stop cheetah-auto-sleep.service
    sudo systemctl start cheetah-auto-sleep.service
    journalctl -b -u cheetah-auto-sleep -u systemd-suspend

The check command reports the first reason and never requests sleep.
The shell asks logind directly after checking power inputs and panel
blanking. It honours sleep inhibitors but allows an explicit request
during SSH. The watcher does not authenticate or lock the user.

## Platform sleep

Use the matching kernel, DTB and modules. PSCI on its own advertises
`deep` even on older kernels. In deep mode systemd requires
`/sys/devices/gs201-sleep` and the watcher also checks the available
kernel modes. DECON requires the panel to be asleep. The kernel refuses
an unprepared transition, including an unacknowledged AoC power vote,
live modem PHY, incorrect UFS retention or PCIe wake still armed.

The BCM4389 can keep its firmware while the PCIe link and PHY sleep.
The deep configuration disables PCI PME on that endpoint when the
network interface is created. There is no out-of-band Wi-Fi wake path
on this build. NetworkManager can disconnect and reassociate across a
logind suspend. Keeping the same interface does not guarantee an
uninterrupted SSH session.

For diagnosis compare `/sys/kernel/debug/gs201_flexpmu` before and
after a wake, within a single boot. An increase in `sleep_soc_down`
confirms the SoC transition. Check `sleep_mif_down` independently
because a peripheral can keep DRAM active. `sleep_early` counts early
wakes. `/sys/kernel/debug/gs201_sleep` reports the last transition and
its rollback status. Ordinary system suspend needs no writes to debugfs.

`cheetah.sleep.wakeOnTouch` defaults to false. The Power key still wakes
the phone. Enabling this setting permits the Synaptics interrupt as a
wake source. It does not by itself guarantee that the shell lights the
panel. TODO for Settings → Gestures: expose a persisted user switch,
keep it off by default and distinguish a recognized wake gesture from
an arbitrary touch interrupt.

Run `bash pkgs/cheetah-sleep/test.sh` on a host with bash, jq and
coreutils. No actual suspend command is used in this test.
