# Linux and Android on one phone

Linux is on slot B and the stock Android on slot A, each with a boot chain and a data partition of its own. Either can start the
other one without a computer.

| From | How |
| --- | --- |
| Linux | Settings → Other system → Restart into Android. The same as `systemctl start cheetah-other-system` |
| Android | An ordinary restart. A module of KernelSU gives the choice back to Linux once Android has started |

So Android is a visit. To stay there over a restart, press the button of the module "Linux on the other slot" in KernelSU Next.
It switches between staying and returning, and the description of the module says which one it is.

`cheetah-slot status` tells what will start.

## What decides

Two places, and both have to agree:

| | |
| --- | --- |
| `devinfo`, bytes 0x30-0x37 | the bootloader's record: which slot is active, has it started before, how many tries are left |
| `bBootLunEn`, an attribute of the flash | from which of its two boot units the processor loads the bootloader: 1 is slot A, 2 is slot B |

With only the first one changed the old bootloader starts again and changes it back. That is why switching from Linux failed on 9
December 2026. [cheetah-slot](../slot) does what Google's boot control HAL does (`setActiveBootSlot()` in
`device/google/gs-common/bootctrl/aidl/BootControl.cpp`). It asks the flash through `/dev/bsg/ufs-bsg0`, which the kernel has for
that, so it needs no patch.

**The value 0 of `bBootLunEn` turns the boot units off**, and the phone would not start any more, not even its bootloader. The
program has no way to say it. It also

- writes nothing unless it knows the version of `devinfo`, both places agree and there is a boot image in the other slot;
- reads both back from the flash, and puts the old values back if one differs;
- opens the read-only disk with `devinfo` only for that one block.

The service restarts the phone only after that.

## If the other system does not start

The bootloader counts three tries for a slot that has not been marked as started. Linux marks itself
([boot-success.nix](../nix/nixos/boot-success.nix)), Android's module does it for Android. After three failures the bootloader should
take the other slot. This has not been tried. With a computer it is `fastboot --set-active=b` in any case.

## The module of Android

[android/ksu-two-systems](../android/ksu-two-systems), installed with `ksud module install`. It also stops `update_engine`, now and
at every start: **an update of Android is written over the other slot, which is Linux.** `update_engine` was also what marks Android
as started, so the module does that.

A start of Android spoils fingers that Linux has stored, if it ever has any ([fingerprint.md](fingerprint.md)).

## Tried

25 December 2026: Settings → Android → restart → Linux, and a restart within Android with the button on, without fastboot. Both places were read back at each step, by the
program, by the kernel's sysfs and by Android's HAL. Four bytes of `devinfo` change and no other.
