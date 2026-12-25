# Android applications

droidloom (`nix/nixos/android.nix`): a whole Android 17 (ART, system_server) in its own namespaces, over the kernel's binder, as a
root service. It does not start by itself: the first icon of an Android application that is tapped starts it, in about 30 s with a
splash. Settings, Android has a switch to start it with the phone.

    droidloomctl start; droidloomctl install app.apk
    droidloomctl launch PACKAGE

Running without an application in front it holds about 800 MB of memory and costs about 50 mW (647 against 597 mW, display on
and dark, 25 December 2026). How the shell treats its windows is in the shell's
[docs/0024-android-windows.md](https://github.com/okhsunrog/cheetah-shell/blob/main/docs/0024-android-windows.md).

Until 25 December 2026 apklayer was installed beside it, to compare: Android's native libraries and framework as host processes,
the application's code converted to run on a JVM, its own userspace binder. It was removed. droidloom starts applications in about
a second instead of 8-35, scrolls more evenly and runs every application tried; apklayer needs no root service, half the memory
when idle and a few seconds to start itself. Everything below about apklayer is from those days.

## A map application on both

24 December 2026, panning the same place at the same scale for 12 s, panel at 120 Hz. Frames are the shell's page flips, power is
the sum of the PMIC meters, memory is PSS.

| | apklayer | droidloom |
| --- | --- | --- |
| Panning, frames a second | 108-111 | 119 (63 without our patch) |
| Longest gap between frames | 75-83 ms | 25-42 ms |
| Power while panning | 4.5 W | 5.0 W (3.2 W at 60) |
| Power, map standing still | 1.0 W | 1.0 W |
| Memory with the app | 2.6-2.7 GB | 2.4 GB |
| Memory without it | 0.7 GB | 1.5 GB |
| Start of the runtime | a few seconds | 27 s |
| Cold start of the app | 20-22 s until it can be used | about 1 s to the first frame |

An app store installs applications on both.

## First screens

Until a login, a permission or a licence stops the test. Location and notifications were refused. The start in apklayer is
until the accessibility tree has texts, polled; in droidloom it is Android's time to the first frame. They are not the same
measure, but the difference is far larger than that.

| | apklayer | start | droidloom | start |
| --- | --- | --- | --- | --- |
| Organic Maps | works | 8 s | works | 0.5 s |
| VLC | works | 9 s | works | 0.4 s |
| Telegram | works, to the login | 11 s | works, to the login | 0.6 s |
| Firefox | works; quits when its window starts hidden | 9 s | works | 0.8 s |
| A taxi application | works | 11 s | works | 0.7 s |
| A city guide with a map | works | not measured | works | 0.6 s |
| A government services application | works, to its set-up before the login; not over the VPN | 35 s | the same | 1.1 s |
| An online shop | refused by its own bot check | - | works | 2.3 s |

Installing takes 13-26 s from an APK in apklayer (it converts the code to JVM classes) and 3-10 s in droidloom; a 300 MB
application takes about 4 minutes and 1.5 minutes from the store, with the download.

## Banks

Five bank and payment applications, to the login screen and no further; every permission refused, no VPN.

| | droidloom | apklayer |
| --- | --- | --- |
| Reach the login | all five | three |
| Quit at the start | none | two: their protection library does not load, or a method of theirs is too long for the JVM |

Before a login, know what keeps the data:

- Its files are encrypted since 25 December 2026 ([encryption.md](encryption.md)), with a key that opens by itself at the
  start of the phone. The screen has a lock if its owner has set a PIN.
- droidloom's key store is software (`keymint-service.nonsecure`), so an application's keys are files on that disk.
- droidloom tells applications that this is a Pixel 7 Pro with a verified boot. That is its default, not ours, and not
  true here. A bank may check more after the login.
- droidloom keeps adb on, for the phone's user: any program of that user can see and press Android's screen.
- SELinux is off inside droidloom.

## Known problems

apklayer:

- Our patches are upstream, pull requests 20 to 23, all merged.
- A Java method above 64 KB of JVM code cannot be converted; protection libraries have such methods.
- Once in about ten searches the map application's picture froze while its main thread still ran. Not explained.
- Every "appop" permission (draw over other apps, usage statistics) is granted at install, without a question.
- Its sandbox is off by default upstream, and then an application can read the user's whole home. Here it was on
  (`APKLAYER_SANDBOX=1`): an application has its own uid, an empty home and its own data.
- An application that went full screen once stays without the status bar.

droidloom:

- The display was 60 Hz while no window was open; the first application read that at its start and kept to 60. Our
  patch (`nix/patches/droidloom`) gives it the outputs' rate. The presenter is built from source for it.
- A window opened without a touch (`droidloomctl launch` from a terminal) stays behind the current one: the shell wants an
  activation token.
