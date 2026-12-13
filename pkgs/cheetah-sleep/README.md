# Cheetah sleep

The Power key still belongs to the compositor. After DECON reports
`panel_asleep=1`, cheetah-auto-sleep waits 30 seconds before asking
logind to suspend. Screen transitions restart the timer. While the
screen is on the watcher blocks on POLLPRI. It requests no frames.
A refusal retries after 30 seconds. A dark resume gets a ten-second
grace period. A failed or very short entry backs off for another minute.

Only `freeze` (suspend-to-idle) is allowed through systemd. The watcher
does not write to /sys/power/state and does not change the charger guard.
The service honours logind sleep inhibitors. It checks SSH on port 22,
attached USB partners and hosts, charger presence, media streams, open
camera or codec devices, ModemManager call objects and common maintenance
processes. These are conservative checks. Use an explicit inhibitor for
work that must continue, including new call stacks and updates.

    systemd-inhibit --what=sleep --mode=block --why="transfer" my-command
    sudo cheetah-sleep check
    sudo systemctl stop cheetah-auto-sleep.service
    sudo systemctl start cheetah-auto-sleep.service
    journalctl -b -u cheetah-auto-sleep -u systemd-suspend

To keep a development phone awake without an SSH session, stop the
service or set `cheetah.sleep.automatic = false;` in the board config.
The check command reports the first reason and never requests sleep.
A manual `systemctl suspend` uses logind directly and does not run the
watcher's extra checks. The watcher does not authenticate or lock the
user. Incoming Wi-Fi packets cannot be relied on to wake a sleeping
phone. Keep the display on or hold an inhibitor for remote access.

`cheetah.sleep.wakeOnTouch` defaults to false. The Power key still wakes
the phone. Enabling this setting permits the Synaptics interrupt as a
wake source. It does not by itself guarantee that the shell lights the
panel. TODO for Settings → Gestures: expose a persisted user switch,
keep it off by default and distinguish a recognized wake gesture from
an arbitrary touch interrupt.

Run `bash pkgs/cheetah-sleep/test.sh` on a host with bash, jq and
coreutils. No actual suspend command is used in this test.
