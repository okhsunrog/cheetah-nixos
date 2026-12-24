# Encrypted files behind a PIN

The aim is Android's scheme: the system starts by itself, the user's files open with the PIN. Nothing of the user's is
encrypted yet; this is what has been checked.

## The parts

- **The UFS controller encrypts.** `fscrypt` gives each file its own AES-256-XTS key, made from the key of its directory, and
  ext4 sends the key with every request (`CONFIG_FS_ENCRYPTION_INLINE_CRYPT`, mount option `inlinecrypt`). File names are
  encrypted by the CPU. The controller has raw keys; Android's come wrapped, so its kernel never sees them.
- **The Titan M2 guards the PIN.** `/dev/gsc0` (`CONFIG_GOOGLE_GSA_GSC`) reaches its Weaver and nothing else. Weaver gives a
  slot's 16-byte value for the right 16-byte key and makes everybody wait after wrong ones. `tools/titan.py` tries it.

## Checked, 24 December 2026

Titan M2, firmware 0.3.2, 64 slots:

- Android on the other slot of the phone uses slot 0. Never write that one.
- The right key opens a slot, a wrong one does not. The fifth different wrong key makes the slot wait 60 s, for the right key
  too. The same wrong key again is not counted.
- The count survives a restart of the phone, and so does the wait: 32 of 60 s were left after a reboot. The sixth wrong key
  makes it 5 minutes. (Further steps, from the Pixel 6 project's reading of the firmware: 15, 30, 90 minutes, 4, 12, 36 hours,
  4, 13, 41, 123 days, 1, 3, 9 years.)
- Writing the slot again starts it afresh.
- `EraseValue` answers status 1. Write random bytes under a random key instead.

Files on the root file system (`tune2fs -O encrypt /dev/sda32`, done while mounted; the boot menu still reads it):

- The kernel says `AES-256-XTS using blk-crypto (native)`: the controller does it. Ten blocks read from the disk itself were
  exactly what AES-256-XTS gives in software for the file's key.
- What the controller wrote the CPU read after a reboot without `inlinecrypt`, and the other way round.
- Four deep sleeps, each in the middle of writing an encrypted file: every file was right afterwards.
- Without the key there are only scrambled names, and no contents.

One run of 4 s each, direct I/O, all PMIC rails:

| | plain | controller | CPU |
| --- | --- | --- | --- |
| Sequential write | 1047 MB/s, 0.93 W | 1067 MB/s, 0.86 W | 1126 MB/s, 1.48 W |
| Sequential read | 2019 MB/s, 0.90 W | 2017 MB/s, 0.91 W | 2140 MB/s, 1.71 W |
| CPU use, sequential | 5-6 % | 5-6 % | 19-23 % |

## Undoing it

Delete the encrypted directories, then, with the file system unmounted: `debugfs -w -R "feature -encrypt" DEVICE`.

## Next

1. A key made from a PIN of 6 random digits and a Titan slot, and a long recovery phrase beside it.
2. A lock screen with the PIN, shown before the user's session has its files.
3. Moving `/home` and droidloom's data, with a backup.

Not covered: the bootloader is unlocked, so somebody with the phone in hand can start a changed system that waits for the PIN.
The keys are in memory from the first PIN until the phone is off. Sizes and the number of files stay visible.
