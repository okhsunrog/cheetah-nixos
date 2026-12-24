# Encrypted files

The aim is Android's scheme: the system starts by itself, the user's files are encrypted. For now it is as Android without a
screen lock, so that the phone can be worked on without anybody near it: the key opens at boot, no PIN. A PIN later replaces
one protector of the key; the files stay as they are.

Encrypted since 25 December 2026: `/home/okhsunrog`, `/var/lib/droidloom`, `/var/lib/systemd/coredump`. Not encrypted: the
system, logs, Wi-Fi passwords, Bluetooth keys, `/root`, `/tmp`.

## The parts

- **The UFS controller encrypts.** `fscrypt` gives each file its own AES-256-XTS key, made from the key of its directory, and
  ext4 sends the key with every request (`CONFIG_FS_ENCRYPTION_INLINE_CRYPT`, mount option `inlinecrypt`). File names are
  encrypted by the CPU. The controller has raw keys; Android's come wrapped, so its kernel never sees them.
- **The Titan M2 guards the PIN.** `/dev/gsc0` (`CONFIG_GOOGLE_GSA_GSC`) reaches its Weaver and nothing else. Weaver gives a
  slot's 16-byte value for the right 16-byte key and makes everybody wait after wrong ones. `tools/titan.py` tries it.

## The key

`cheetah-keys` (`keys/`, `nix/nixos/keys.nix`) has one master key for all encrypted directories. It lies in
`/var/lib/cheetah-keys/vault.json`, encrypted twice:

- with a secret that is half in that file, half in slot 40 or 41 of the Titan M2. `cheetah-keys.service` opens this one at
  boot, before anything looks for files. A copy of the disk without this phone's chip opens nothing.
- with a recovery phrase of 160 random bits, printed once by `cheetah-keys init`.

| | |
| --- | --- |
| `cheetah-keys status` | open or closed, and the slot |
| `cheetah-keys unlock`, `lock` | by hand what boot does, and the reverse |
| `cheetah-keys recover < phrase` | opens with the phrase, when the chip does not |
| `cheetah-keys renew` | another secret in the other slot; the old slot is overwritten. |
| `cheetah-keys renew phrase < phrase` | the same when the chip has lost its secret |
| `cheetah-keys protect DIR` | whatever is put into the empty DIR is encrypted. Existing files have to be copied into it |

What to know before trusting files to it:

- **Phrase and `vault.json` are both needed** when the chip fails. Keep a copy of both away from the phone, and copy the file
  again after `renew`.
- Resetting Android to factory settings, or `fastboot -w`, probably makes the Titan forget its slots. Not tried. The phrase
  still opens the key, and `renew phrase` gives the chip a new secret.
- If the key does not open, the phone starts anyway and root's ssh works; encrypted directories show scrambled names.
- To put a closed phone right without a restart: `cheetah-keys unlock`, or `cheetah-keys recover < phrase` and
  `cheetah-keys renew phrase < phrase`; then `systemctl stop cheetah-shell user@1000; systemctl start cheetah-shell`.
- Moving a file into an encrypted directory from outside is a copy and a deletion, not a rename. The old blocks keep the
  contents until `fstrim`.
- NixOS generations older than this service start with the directories closed. `cheetah-keys` is not in them.
- Without a PIN this protects a disk or its copy, not a phone in somebody's hands.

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

`cheetah-keys`, 25 December 2026, on an empty directory:

- The key opens at 3.6 s of the boot, in 0.12 s, three restarts of three. Before the service loaded the chip's driver itself
  it failed: `gsa` otherwise comes with the audio DSP, at 16 s.
- That failed boot went on without the key, 12 s later than usual, with everything else running.
- The phrase opens the key without the chip and in small letters; a wrong one does not. After `renew` the old file does not
  open with the chip. With the first copy of the file damaged the second one is used.
- A secret the chip does not know any more: `unlock` and `renew` fail, `renew phrase` puts it right.
- Closed: files cannot be read, nor made. The kernel computes the same name for the key as the program.
- Three deep sleeps in the middle of writing: after each the chip took a new secret and opened the key, and the files were right.

Moving the files, the same day, with the session stopped:

- Copied with `cp -a --preserve=all` into new directories (`cheetah-keys protect`), then swapped with `mv --exchange`. All 14418
  entries had the same contents, owners, modes, times and extended attributes, read back from the disk.
- A block of a music file starts with `fLaC` in the old copy and with noise in the new one.
- The old copies were deleted and `fstrim /` run: the old block reads as zeros.
- After a restart the session, the browser, droidloom (27 s to start, as before) and saved crashes work. Three deep sleeps
  while writing into the home directory: right.
- Started with the key closed: the session comes up with an empty-looking home, ssh works, and the steps above bring it back.

## Undoing it

Copy the files out of the encrypted directories and delete those, then, with the file system unmounted: `debugfs -w -R "feature -encrypt" DEVICE`.

## Next

1. A protector from a PIN of 6 random digits and a Titan slot instead of the automatic one, and a screen that asks for it.
   The home directory itself is the encrypted one, not `/home`: NixOS makes missing home directories before the key is there.

Not covered: the bootloader is unlocked, so somebody with the phone in hand can start a changed system that waits for the PIN.
The keys are in memory while the phone is on. Sizes and the number of files stay visible.
