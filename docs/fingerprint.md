# Unlocking with a finger on the Pixel 7 Pro

## As built

Since the afternoon of 25 December 2026 it works here too. What follows this section is the research from before; where they differ,
this one counts.

    cheetah-shell --(/run/cheetah-finger/look.sock)--> cheetah-finger serve --> bridge --> Google's HAL --> Trusty
                                                          '--(/run/cheetah-keys/pin.sock)--> cheetah-keys --> Titan M2

| Piece | Where |
|---|---|
| Google's programs, 148 files from our own CP4A image | `tools/extract-fingerprint-files.sh`, `requireFile` in [nix/pkgs/fingerprint](../nix/pkgs/fingerprint/default.nix) |
| Omamobile's shim, bridge and runner, with our patch | the same, [nix/patches/fingerprint](../nix/patches/fingerprint) |
| The service with the rules | [finger/](../finger) |
| The time of the last right PIN | `/run/cheetah-keys/right-pin`, from [keys/src/serve.rs](../keys/src/serve.rs) |
| Units, socket, the panel's light, the sensor's node | [nix/nixos/finger.nix](../nix/nixos/finger.nix) |
| The lock screen, Settings | [0028-finger.md](https://github.com/okhsunrog/cheetah-shell/blob/main/docs/0028-finger.md) of the shell |

What turned out otherwise than expected:

- **Android keeps its fingers and we keep ours**: Trusty has a second store for a second system (4.1).
- **No kernel patch was needed.** The Rust binder works with the shim. Our kernel makes no binder devices by itself,
  `cheetah-finger binderfs` does.
- **The HAL takes many first pictures for partial** (12 of 27 touches in the first trial) and then waits for another touch. The
  bridge now shows it the same finger again, up to three times, while it lies there.
- **A swipe over the sensor is not a finger.** The bridge wants a contact that lands on it and rests for 60 ms. It also gives one
  answer to a contact, so a stranger's finger that stays is one miss.
- fprintd is not used, nor PAM.

First trial, before that change: enrolled in 29 s, the right finger matched 10 times in 0.29 to 0.30 s after it had come to rest,
another one was refused 5 times in 0.40 to 0.54 s.

How sure each statement is:

- **[V]** I read it myself in the code, a file or a backup named next to it.
- **[R]** Omamobile (or a user of it) reports it. Not repeated by us.
- **[I]** my inference.

Paths:

- `om/` = `~/cheetah_dev/upstream/omamobile/` (commit e30fb65e, 7 Dec 2026, the same one our flake pins, `nix/flake.nix:8`)
- `om/PLAN` = `om/device/cheetah/FINGERPRINT-PLAN.md`, `om/RES` = `om/device/cheetah/FINGERPRINT-RESEARCH.md`
- `runner` = `om/packages/omamobile-fingerprint/lib/omamobile-fp-chroot`, `bridge` = `om/fingerprint/bridge/omamobile-fp-bridge.c`,
  `shim` = `om/fingerprint/shim/omamobile-fp-shim.c`
- `k/` = `~/cheetah_dev/kernel/src-7.4/` (branch cheetah-7.4), `nix/`, `docs/`, `notes/`, `keys/`, `cheetah-shell/` = ours
- `#N` = issue N of github.com/omamobile/omamobile, read today

## 0. The answer in short

1. It works at Omamobile, and **our kernel already has every kernel part**. No patch has to be taken.
2. What is missing is all userspace: Google's programs in a small chroot, a bridge to them, a service with rules, and the lock screen.
3. Two things decide whether to start at all, and Omamobile's plan does not cover either for this phone:
   - **This phone's factory calibration of the sensor (`mfg_data`) is blank.** 3,358,720 bytes, all zero, in our backup of 9 December [V].
     One Pixel 7 Pro with a blank one never matched a finger (#981) [R]. One Pixel 7 with a blank one matches 7 of 7 (#981, comment of 21 Dec) [R].
   - **Android on slot A is alive here** (`notes/NOTES.md:83`). Omamobile assumes it is gone (`om/RES:422-427`, `om/PLAN:163`).
     The first start of Trusty's storage from Linux makes Android's own copy worthless, and that cannot be undone. See 4.1.
4. So the first step costs nothing: add a finger **in Android on slot A** and see whether it unlocks. If not, stop.
   **Done on 25 December 2026, it works.** Enrolled in 21 s. The first 13 touches in a row matched, 15 in all, in 0.16 to 0.19 s;
   7 were refused, in 0.28 to 0.36 s. The blank `mfg_data` does not matter for this sensor: its application misses a temperature
   base and two files with dark pictures, says so at the start and goes on. [V, Android's log]

## 1. How it works at Omamobile

### The chain

    lock screen (PAM) -> fprintd -> libfprint driver omamobile_udfps
      -> root-only Unix socket -> bridge                          theirs, inside a chroot
      -> Goodix HAL, KeyMint, Gatekeeper, storageproxyd           Google's binaries, unchanged
      -> /dev/trusty-ipc-dev0, /dev/goodix_fp, RPMB, dma-heap     kernel
      -> Trusty: g7.app captures, matches, keeps the templates    secure world

(`om/PLAN:43-53`)

### Piece by piece

| Piece | What it is | Where |
|---|---|---|
| Sensor | Goodix optical "G7" (family "Delmar") under the panel, centre (717, 2360), radius 121 px | `om/RES:55`, `om/PLAN:1163` [R] |
| SPI | **Owned by the secure world.** No SPI controller in Linux has the sensor. Nobody knows which USI it is | `om/RES:56`; our DT says the same, `k/arch/arm64/boot/dts/exynos/google/gs201-cheetah.dts:77` [V]; #1337 [R] |
| Linux's share | Supply LDO15S of the second PMIC (2.5-3.3 V, on at first open, off at last close), reset `gpp1-1`, interrupt `gpa9-2` | `k/drivers/misc/goodix-fp.c:187-219,325-358` [V] |
| Events | Each interrupt goes to the HAL over netlink protocol 25, which exists only in the first network namespace | `goodix-fp.c:12-25,141-176` [V] |
| Trusted application | `g7.app`, 13.5 MB, signed and encrypted, loaded at each boot by `trusty_apploader` through a dma-buf | `om/RES:61`, `runner:759-772` |
| Protocol to it | Goodix's own, closed. Nobody speaks it but Google's HAL. A native driver is not possible | `om/RES:16-19` [R] |
| HAL | AIDL `IFingerprint` version 3. Same version in our CP4A image | `/vendor/etc/vintf/manifest/fingerprint-goodix.xml` [V] |
| Shim | LD_PRELOAD library: Android properties, log, no SELinux, services that do not exist | `shim:1-30` [V] |
| Bridge | 1600 lines of C for bionic. Plays FingerprintService, keystore and SystemUI: one session, the token for enrolling, the touchscreen, the light, a line protocol | `bridge:1-66` [V] |
| Runner | 850 lines of bash: namespaces, checks, start and stop order | `runner:29-63` [V] |
| fprintd side | Stock fprintd and a libfprint driver of about 750 lines | `om/packages/libfprint/omamobile-udfps.c` |

Kernel parts: `trusty_core/log/ipc/virtio` (Google's GPL driver), `goodix-fp` (theirs, with Google's interface), SCSI generic for the RPMB,
the panel's `local_hbm_mode`.

### One unlock

1. `AUTH` on the socket: the bridge calls `authenticate()` (`bridge:1238-1251`).
2. The bridge reads the touchscreen itself. A finger within 1.5 radii (`bridge:1090-1108`) is told to the HAL, then the light goes on, 120 ms pass,
   then `onUiReady` (`bridge:945-984`, `:235`).
3. The TA captures and matches. `MATCH id` or `NOMATCH`, light off (`bridge:1352-1374`, `:1170-1187`).
4. A match also brings a signed token. The bridge throws it away (`bridge:416-420`): **the unlock is a line of text from a root process, not a key.**

### Enrolling

The TA wants a token from Trusty's Gatekeeper. The bridge has a random secret of its own for that, kept in a file (`bridge:752-844`), so what really
guards enrolling is polkit in front of fprintd. About 17 good touches, the counter goes from 34 to 0 in steps of 2 (`om/PLAN:1165`) [R].
A touch without moving the finger is refused (`ACQUIRED 11`).

### Where templates are

In Trusty's file system **TD**: an encrypted file in `/var/lib/omamobile-fp/data/vendor/ss/0`, whose newest version number and root are in the RPMB, a
small part of the flash that only Trusty can write validly. Linux keeps only numbers (ids). Other stores there (`om/RES:330-337`):

| Store | Holds | File |
|---|---|---|
| TP | KeyMint, boot rollback counters | none, all in the RPMB |
| TD | templates, Gatekeeper's failure counts | `/data/vendor/ss/0` |
| TDP | things that survive a factory reset | `persist:/ss/0` |
| NSP | no rollback check | `persist:/ss/nsp` |

### The light

An optical sensor sees only what the panel lights. "Local high brightness mode" (LHBM) is a circle of 6 mm radius that **the panel draws by itself** over
any picture. Fixed commands, ours are the same bytes as Google's (`k/drivers/gpu/drm/panel/panel-samsung-s6e3hc4.c:872-900` against
`upstream/google-display-src/display-samsung-6.1/panel/panel-samsung-s6e3hc4.c:1235-1253`) [V]. Without it every capture is "dirty" and enrolling never
ends (#981, #1244) [R]. It needs a lit panel: refused when blank, at brightness 0, or without `allow_lhbm=1` (`panel-samsung-s6e3hc4.c:956-969`) [V].

### Speed and quality

**They publish no numbers** for speed, false accepts or false rejects; I searched their plans, notes and release notes. What there is:

- finger matches, another one does not (`om/PLAN:1166`); works after a fresh install (`om/PLAN:12`) [R]
- Pixel 7, same sensor: 7 of 7 right, 5 of 5 wrong refused (#981) [R]
- 120 ms are lost by design waiting for the light (`bridge:235`) [V]

### Known problems

| Problem | Source |
|---|---|
| The fifth miss locks the reader **for good**. It survives restarts, the PIN does not clear it, only `RESETLOCKOUT` by hand does | #826, #958, both open [R] |
| Never matches on one 7 Pro with a blank `mfg_data`; Google's repair tool wrote data for another sensor | #981, open [R] |
| On one 7 Pro the TA cannot read the chip at all, cause unknown | #1337, open [R] |
| Stopping and starting storageproxyd in one boot crashed Trusty: no sound, no sensors until a restart | `om/PLAN:1169`, `:1084` [R] |
| A sleep during a verify broke fprintd's claim | `om/device/cheetah/NOTES.md:780-805`, fixed [R] |
| The lock asked again all night (130,164 times) when no finger was enrolled | #170, fixed; #422 open [R] |
| Keys of the on-screen keyboard, and the "8" of their PIN pad, counted as a finger | `om/PLAN:843-846`, `:660-663`, fixed [R] |
| Going back to stock Android afterwards was planned (T2) but there is no evidence that it was done | `om/PLAN:1141-1146`; their own review says so, `om/docs/review/lessons/claims-4.md:87-96` [V] |

### What a second user needs

The factory image of the build on the phone; the bridge and the shim built for bionic; read-only copies of `mfg_data` and `persist:/ss` (the runner makes
them); one irreversible first start; a restart; then about 17 touches.

## 2. What we have and what is missing

### Kernel: complete

`git diff origin/omamobile HEAD -- drivers/trusty include/linux/trusty drivers/misc/goodix-fp.c` in `k/` is **empty** [V]. `kthread.c` differs only by the
newer Linux. GitHub has no newer commit on these files (checked today) [V].

| Part | State here |
|---|---|
| Trusty driver, memory fix `6049a2708`, CPU offline guard `4c461e925` | in the branch; runs at every boot for the audio DSP and the Titan M2 (`nix/nixos/keys.nix:34`) [V] |
| `goodix-fp` `7d66c5e1f`, binding `13cb5916f` | in the branch, never loaded: `blacklist goodix_fp` (`nix/nixos/hardware.nix:10,20`) [V] |
| Options | `om/kernel/configs/omamobile.config:223-229`; `DMABUF_HEAPS_SYSTEM=y` (`nix/pkgs/nixos-kernel.config:76`) [V] |
| Second PMIC and LDO15S | PMIC on already (`thermal-ntc-test`, `nix/nixos/configuration.nix:41`); LDO described at `gs201-cheetah.dts:368-378` [V] |
| Sensor node | there, `status = "disabled"` (`gs201-cheetah.dts:82-91`). One overlay name turns it on: `fingerprint-sensor` in `cheetah.boot.dtbOverlays` [V] |
| Panel LHBM | `798be569d`, merged with our idle refresh and sunlight boost (`panel-samsung-s6e3hc4.c:943-992`) [V]. Never lit by us |
| Panel type | Samsung `sdc-s6e3hc4` (`reference/stock-cp4a/cmdline-bootconfig.txt:1`), not the BOE one of #1244 [V] |

Worth changing in the panel driver (small, our own patch):

- **Only at 120 Hz.** Google allows the circle only at the peak rate: "abnormal display (like green tint)" and underruns otherwise, and no rate change while
  it is lit (`display-samsung-6.1/panel/panel-samsung-drv.c:4857-4865`, `panel-samsung-drv.h:672-682`) [V]. Ours lights at 60 Hz too, and
  `s6e3hc4_set_refresh_rate()` (`:797-814`) switches under a lit circle.
- **A cap that cannot be renewed.** The 3 s limit restarts with every write of 1 (`:970-975`), and the bridge writes one every 2 s while a finger is down
  (`bridge:1582-1584`). A wet spot would keep it lit without end [V].
- The sunlight boost and the circle exclude each other (`:964`, `:571`): in the sun the boost has to be ended first, and then waits 180 s (`:505`) [V].

### Userspace: missing

| Missing | Notes |
|---|---|
| The chroot's files | section 3 |
| Shim and bridge | need the Android NDK, or clang with bionic's headers (`om/fingerprint/Makefile:7-13`) |
| A runner for NixOS | paths are variables (`runner:67-71`), but `chroot` is looked for in `/usr/bin` only (`runner:206-208`) [V] |
| **Binder devices** | the runner needs `binder`, `hwbinder`, `vndbinder` to appear in a fresh binderfs (`runner:574-580`). Our kernel has none by default (`nixos-kernel.config:79-83`), and 7.4 has only the Rust binder. They have to be added through `binder-control`, as droidloom does. The shim's trick for the missing security context is needed with Rust as well (`k/drivers/android/binder/thread.rs:1038-1050`) [V] |
| `allow_lhbm=1` | one line of modprobe options |
| A unit that a `nixos-rebuild switch` never restarts | see 4.2 |
| A service with the rules, the lock screen, a page in Settings | section 5 |

fprintd and libfprint are not needed for the lock screen. They add a patched library, their own claim and sleep troubles, and a hidden extra verify
before each enrolling that counted as a miss (`om/PLAN:748-763`). Only `sudo` and polkit would want them. [I]

### Licences

| | Licence | Use |
|---|---|---|
| Runner, bridge, shim, tools | MIT (`om/LICENSE`, file headers) [V] | into `nix/` or beside `keys/`, notice kept |
| `omamobile-udfps.c` | LGPL-2.1-or-later (`:6-9`) [V] | only if fprintd is wanted |
| Kernel parts | GPL-2.0-only, some headers MIT [V] | already in our tree |
| Google's binaries, `g7.app` | proprietary | never published |
| Cheetah Shell | GPL-3.0-or-later | talks to the service over a socket, so nothing proprietary is linked to it |

## 3. Proprietary files

All from **our own factory image**, `factory/cp4a/…/image-cheetah-cp4a.261205.008.b2.zip`, which has `vendor.img` and `system.img` as plain ext4 [V].
Their tool (`om/tools/extract-fingerprint-vendor:42-62`) names them; I checked with debugfs that the vendor ones exist in CP4A [V]:

- vendor: `android.hardware.biometrics.fingerprint-service.goodix`, `gatekeeper-service.trusty`, `keymint-service.trusty`, `storageproxyd`,
  `trusty_apploader`, `vndservicemanager`, `firmware/g7.app` (13,504,851 bytes), `build.prop`, `etc/vintf`
- system: `servicemanager`, `build.prop`, `etc/vintf`; bionic from the `com.android.runtime` APEX
- the libraries they need. 145 files, 30 MB in CP2A (`om/RES:238`) [R]

**Take them from CP4A, not from a build Omamobile tested.** Trusty itself (`tzsw`) is the CP4A one in both slots: I compared both with the image, equal [V].
Application and secure system then belong together. Omamobile ran cheetah with CP2A and CP3A; CP4A is new ground [I].

From this phone, read only: `mfg_data` (blank) and `persist:/ss/{0,nsp}` (2.8 and 5.9 MB in our backup) [V].

Keeping them private:

- Like the GNSS firmware: a script in `tools/` makes a tar in `firmware/` (ignored by git, `.gitignore:4`), a `requireFile` with its hash takes it
  (`nix/pkgs/gnss-firmware.nix:5-20`). No binary cache may ever get that store path.
- The per-phone copies, the bridge's secret and Trusty's files stay in `/var/lib` on the phone, not in the Nix store, which everybody can read.
- Logs of the HAL can carry identifiers. Quote only the needed lines.

## 4. Risks

### 4.1 Android on the other slot

This is where we differ most from Omamobile.

- **What happens.** Linux starts with an empty TD file. Trusty then makes a new, empty TD and writes that to the RPMB (AOSP `trusty/app/storage`,
  `block_device_tipc.c`, `init_ns_fs()`: "Request empty file system if file is empty") [V in AOSP], seen as "clear requested, create empty"
  (`om/PLAN:972-976`) [R]. The file in Android's `/data` then no longer fits.
- **Android loses** its fingers, and Gatekeeper's failure counts. If Android has a **screen lock**, it probably cannot be opened any more: Gatekeeper answers
  an error when the record is missing (AOSP `gatekeeper.cpp`, `Verify()`; its records are in TD by default) and Android passes that on. Then only a factory
  reset helps [I from AOSP code, Pixel's build may differ]. Without a screen lock there is no such record and nothing to lose. On 9 December there was none
  on purpose (`notes/NOTES.md:112`). **Check it before stage 5.**
- **Android's files** should survive: KeyMint keeps its deletion secret in TP by default, which Linux does not replace [I]. Treat Android's data as lost anyway
  and save what matters.
- **It goes both ways, every time.** A start of Android moves the RPMB on, and then Linux's TD is the old one: our fingers are gone after each visit to
  slot A. The bridge does not recover by itself, it keeps a Gatekeeper handle that no longer fits (`bridge:812-844`) [V, effect I].
- **TDP** is the dangerous one, because Trusty does not simply clear it. It has not been written since January 2023, not by the factory reset or the flashing
  of 9 December either [V, dates in our persist backup]. The runner refuses to start if it or its copy changes.

**There is a way around it: two stores.** [V, on the phone, 25 December 2026] Trusty's storage knows a second system on the same phone,
meant for Android's test images. If the main file `/data/vendor/ss/0` cannot be opened, it takes `alternate/0`. The block in the
RPMB then holds both states, the active one and a backup of the other, and each system finds its own again
(`super.c`, `fs_init_from_super()`: "Swapping super-block with alternate"). Tried within Android: a directory in place of `0`, one
start with the alternate store, the file put back, and TD was loaded as it had been, not cleared. TDP is one for both and was not
written. So Android keeps the main store and Linux gets the alternate one: a directory named `0` is all it takes. A clear of the
alternate store does not touch the other; only a device that has shrunk would do that, and both are files here.

### 4.2 The others

| Risk | How bad | Omamobile's guard | For us |
|---|---|---|---|
| storageproxyd restarted in one boot halts Trusty | No sound and sensors until a restart. **The PIN keeps working**: the Titan M2 is asked through the GSA mailbox, not Trusty (`k/drivers/soc/google/gsa.c:742-782`) [V code, I effect] | marker in `/run`, token, no `Restart=` (`runner:472-496`, unit `:35-37`) | **`nixos-rebuild switch` restarts changed units.** Needs `restartIfChanged = false` and `stopIfChanged = false`, and a wrapper that outlives updates |
| Trusty crash takes Linux down | no, a warning: `TRUSTY_CRASH_IS_PANIC` is off (`k/drivers/trusty/trusty.c:202-206`, kernel config) [V] | same | keep it off |
| A halt at every start | loop of failing boots | a pending mark skips the next boot (`runner:478-484`) | keep |
| CPU taken offline: TA hangs | reader hangs | refused by the kernel (`trusty.c:1168-1174`) | the same code; nothing of ours offlines CPUs [V] |
| RPMB | no way back to an older state; wear as with Android | one start, one proxy | the same; the owner's word before stage 5 |
| `persist`, `mfg_data` written | calibration and Android's TDP lost | partitions read-only, read with debugfs, never mounted (`runner:320-339`) | our initramfs guard does it (`nix/initramfs/init:47-62`), backups exist |
| **SCSI generic** reaches all of the flash, past that guard | a wrong write to the bootloader is a permanent brick on this phone (`notes/NOTES.md:143`) | only the RPMB node is put into the chroot (`runner:564-565`); `sg` not autoloaded | not enough: those programs are root and could make other nodes (`runner:555`, no `nodev`, no dropped rights) [V]. Add systemd's `DevicePolicy=closed` with only the needed nodes, and drop capabilities |
| Panel burn-in | small: at 50 unlocks a day of 0.5 s about 2.5 h a year on one spot [I] | 3 s limit in the driver | a cap per touch that cannot be renewed; the drawn mark only while the panel is lit |
| Flicker, wrong colour | visible only | tested at both rates by eye (`om/PLAN:536-549`) | 120 Hz only. Google also swaps in other colour curves while it is lit (`docs/color-management-research.md:271`), we do not |
| Lockout for good | finger useless until reset | none yet (#958) | our service stops before the fifth miss, resets after a right PIN |
| Sleep | their fixes are for s2idle as far as I found; **we use deep sleep** | verify is cancelled and resumed | untested. The sensor's interrupt is a wake source while the HAL is open (`goodix-fp.c:221-234`) [V]: may wake the phone, or keep it from sleeping |
| Power | sensor supply on as long as the HAL runs [V] | not measured | our meter has that rail (`docs/gs201-sleep-ldo.csv:32`) |
| Kexec | Trusty unreachable after a kexec from a running system (`notes/NOTES.md:1062`) | | Pocketboot jumps before Trusty is loaded, so normal starts are fine [V notes] |
| Titan M2 | not touched: only Trusty's KeyMint takes part (`bridge:690-692`) [V] | | Android's slot 0 and our slots are safe |

Not a risk: a wrong RPMB key. Google programmed it, storageproxyd only passes signed messages on [I].

## 5. On our lock screen

### Who does what

    cheetah-shell --(socket)--> cheetah-finger (root) --> bridge --> HAL --> Trusty
                                      |-- the rules, the touchscreen, the light
                                      '-- the PIN through cheetah-keys

A new small service beside `keys/`, spoken to like the PIN's (`cheetah-shell/docs/0022-pin.md`): a Unix socket, a line of JSON each way. One connection is one
look for a finger. It ends when the shell closes it, so a dark display or a dead shell ends it.

    {"do":"look"}                      -> {"finger":"wait"|"seen"|"no"|"open"} or {"finger":"pin","why":"restart"}
    {"do":"fingers"}   {"do":"add","pin":"…"}   {"do":"forget","id":1,"pin":"…"}

### The light

**The shell does not ask for light. It asks to look for a finger.** Only the service lights the circle, and only when it sees a finger rest there on the
touchscreen itself. `local_hbm_mode` stays root's: our udev rule opens only `brightness` and `sunlight_boost` (`nix/nixos/hardware.nix:100-101`) [V].
Another program of the user that connects can at most start a look; without a finger on the glass nothing lights. The service can also check that the
caller is `cheetah-shell.service` by its cgroup, because applications run in scopes of their own (`cheetah-shell/nixos/session.nix:66`) [I].

How long: on after the finger has rested, off with the first answer, at most about 1 s per touch; the kernel's cap behind it. Expect 0.3 to 0.5 s [I].

### When the PIN is asked

The service decides, not the shell. `cheetah-keys` notes the time of the last right PIN (`keys/src/serve.rs:144-151` is the place).

| When | Rule |
|---|---|
| After a restart | PIN. The home directory will need it anyway |
| 72 h without a PIN | PIN, as Android (AOSP `DEFAULT_STRONG_AUTH_TIMEOUT_MS`) [V]. The owner may want 24 |
| 3 or 4 misses in a row | finger off until the PIN. **Before the TA's fifth** |
| After a right PIN | misses to zero, `RESETLOCKOUT` to the bridge |
| PIN changed, "lock now" in the power menu | PIN |
| No PIN set | no finger. Removing the PIN deletes the fingers |

### What the finger opens

- It takes the cover off a session whose files are already open. Nothing else.
- **Never a key.** The match is an answer, not a secret, so the fscrypt key must not hang on it. After a restart only the PIN opens the home directory.
- If locking should one day also close the home directory, the finger cannot open it again. Choose one of the two.
- PIN again for: adding or deleting a finger, changing or removing the PIN.
- Same limit as the PIN: a wall against people holding the phone, not between the user's own programs.

### Accidental touches

- **The sensor lies on the "8".** At our density of 3.5 that key is at y 2301-2574, the sensor at 2239-2481 (from `cheetah-shell/src/pin.rs:59-83`) [V, computed].
  Look for a finger only on the bare cover, never while the keys show.
- **The swipe up passes over it.** The bridge takes any contact that *enters* the circle (`bridge:1090-1108`) [V], so a swipe would flash the light and may
  count as a miss. It has to start inside and rest there for about 80 ms.
- The finger that unlocked is still down when the desktop appears. Our router keeps the contact with the cover until it is lifted
  (`cheetah-shell/docs/0013-input-routing.md:4`), so their trouble with a long press on the desktop should not occur [I].
- Notifications and the power menu above the cover: no look while the menu is open.

### The dark panel

Ours is always off when locked, and the circle needs a lit panel. So: power key, then finger. The shell ignores touches while dark
(`cheetah-shell/src/input/target.rs`, `press_target_in`) [V]. Touching a dark panel to unlock would mean keeping the touch controller awake and waking the
panel first: more power, more delay, more pocket touches. Later, if at all. In deep sleep touch does not wake the phone.

## 6. Plan

Small: an evening's change. Medium: several parts with tests. Large: a project of its own. "Finger": the owner is needed.

| | Stage | Size | Finger | Passes when | Undo |
|---|---|---|---|---|---|
| 0 | **Android on slot A: PIN, add a finger, unlock 10 times with it, another finger refused.** Keep the HAL's log lines about calibration. Then remove finger and PIN | small | yes | it unlocks reliably | nothing changed in Linux |
| 1 | On the laptop: script for the files, bridge and shim built, runner for NixOS and Rust binder, tests with a fake bridge | medium | no | programs load, tests pass | delete |
| 2 | Sensor node on, `goodix_fp` by hand: supply on and off, interrupts counted, rail measured; the Trusty ports answer | small | no | as `om/PLAN:495-520` | previous generation |
| 3 | The light: panel patch, then once by hand, 1 s | small | eyes | circle in place, right colour, off by itself, at 120 Hz | `allow_lhbm=0` |
| 4 | Copies of `persist:/ss` and `mfg_data`, compared with the backup | small | no | equal, partitions still read-only | delete the copies |
| 5 | **First start of the storage, TA, KeyMint, Gatekeeper, HAL, in one go. Cannot be undone.** Fresh backups, Android without a screen lock, the owner's word | medium | no | chip found, sensor at (717, 2360), `tp`, `tdp`, `nsp` loaded, no RPMB errors; sound, sensors and PIN fine; TDP copy unchanged after a restart | stop using it. Android's TD stays lost |
| 6 | Add a finger and match, with their control tool | small | yes | 20 of 20 right within a set time, other fingers refused | delete the finger |
| 7 | `cheetah-finger`: rules, PIN time, reset of lockouts, tests against a fake bridge | medium | no | tests, then by hand | unit off, PIN as before |
| 8 | Shell: mark on the cover, look, vibration, Settings page for fingers | medium | yes | daily use | setting off |
| 9 | Deep sleep, a week of use, power, misses, an update in between | medium | a little | no wake-ups, no lost sound, PIN never blocked | unit off |
| 10 | Perhaps: `sudo` with fprintd, finger on the dark panel, keeping Android's and our fingers | large | yes | | |

All of it together is large. Nothing before stage 5 leaves a trace in the phone's secure storage. Stages 1 to 4 are only worth it after 0 passes.

If stage 0 fails with the blank calibration: Google's web tool for repaired displays (`pixelrepair.withgoogle.com/udfps`) writes `mfg_data`. In #981 it did
not help. It is the owner's decision, not an agent's.

## 7. Questions for the owner

1. Has a finger ever worked on this phone, and was the display ever replaced? The calibration is blank and the phone was bought used or as a test device
   (`notes/NOTES.md:8` says only "bought for experiments").
2. Answered on 25 December 2026: Android on slot A has no screen lock and no fingers. Stage 5 takes nothing from it that is in use.
   Stage 0 needs a PIN there for a moment; remove it afterwards.
3. Is it acceptable that every start of Android deletes the fingers in Linux, and the other way round?
4. 72 or 24 hours until the PIN?

## 8. Not checked

- Anything on the phone: which slot Android's state is in today, whether `mfg_data` is still blank, whether the modules load.
- Whether the CP4A programs run in their chroot, and with the Rust binder. droidloom shows that Android 17 programs can.
- How Pixel's Trusty is configured. AOSP's defaults were read, not Google's build.
- Speed, false accepts, resistance to a printed finger: no data from anybody.
- fprintd's path was read only as far as needed.

My reading of AOSP was from the public main branch on android.googlesource.com, temporary copies, deleted.
