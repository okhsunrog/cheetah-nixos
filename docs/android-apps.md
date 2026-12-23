# Android applications

Two projects run side by side, both from their latest commits, to compare them (`nix/nixos/android.nix`).

- **apklayer**: Android's native libraries and framework as host processes, the app's code converted to run on a JVM, its own
  userspace binder. Runs as the user.
- **droidloom**: a whole Android 17 (ART, system_server) in its own namespaces, over the kernel's binder. A root service.

Neither starts by itself.

    apklayer install app.apk; apklayer run PACKAGE        # apklayer
    droidloomctl start; droidloomctl install app.apk      # droidloom
    droidloomctl launch PACKAGE

## A map application on both

24 December 2026, panning the same place at the same scale for 12 s, panel at 120 Hz. Frames are the shell's page flips, power is
the sum of the PMIC meters, memory is PSS.

| | apklayer | droidloom |
| --- | --- | --- |
| Panning, frames a second | 108-111 | 63, or 110-111 when started at 120 Hz |
| Longest gap between frames | 75-83 ms | 33-58 ms |
| Power while panning | 4.5 W | 3.2 W at 60, 4.9 W at 120 |
| Power, map standing still | 1.0 W | 1.0 W |
| Memory with the app | 2.6-2.7 GB | 2.4 GB |
| Memory without it | 0.7 GB | 1.5 GB |
| Start of the runtime | a few seconds | 27 s |
| Cold start of the app | 20-22 s until it can be used | about 1 s to the first frame |

An app store installs applications on both.

## Known problems

apklayer:

- Our patches are in `nix/patches/apklayer`, and upstream as pull requests 20 to 23.
- Once in about ten searches the map application's picture froze while its main thread still ran. Not explained.
- Every "appop" permission (draw over other apps, usage statistics) is granted at install, without a question.
- Without its sandbox (off by default) an application can read the user's whole home.
- An application that went full screen once stays without the status bar.

droidloom:

- The display is 60 Hz while no window is open. The first application reads that at its start and keeps to 60.
- A window opened without a touch (`droidloomctl launch` from a terminal) stays behind the current one: the shell wants an
  activation token.
