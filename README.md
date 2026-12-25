# cheetah_dev: mainline Linux + NixOS on Pixel 7 Pro (cheetah, gs201)

## Start here · 2026-12-25

The development Pixel runs **NixOS generation 152 with Linux 7.4.0-cheetah on slot B**. Android CP4A
remains on A. A short press of Power toggles the display, a held one opens the menu with Sleep.
The owner's files are encrypted with a key that the Titan M2 gives back at the start, so the phone starts by itself.
The screen lock with a PIN and a finger is there and off. Android applications run in droidloom, which starts with the first of them.
Qi is enabled, USB takes priority and the saved charge thresholds are 75/80%.
Pocketboot selects the kernel and DTB from the generation. Generation 105 retains the previous 7.4 build, and generation 104 retains 7.3.8.
This is a dated snapshot. Recheck the device before a new experiment.

| Question | Reference |
|---|---|
| What changed and what remains open? | [Power roadmap](docs/gs201-power-roadmap.md) and [dated log](notes/NOTES.md) |
| Why does frequency scaling cost CPU time? | [DVFS evidence and experiment plan](docs/gs201-dvfs.md) |
| What did the charger and phone measure? | [Qi, wired PD and cable discovery](docs/gs201-charging.md) · [interactive comparison](docs/measurements/2026-12-14/qi-comparison.html) |
| How do I control charging and power profiles? | [Battery settings and D-Bus](https://github.com/okhsunrog/cheetah-shell/blob/main/docs/battery.md) |
| Which components boot and how do I check them? | [NixOS board guide](nix/README.md) · [system sleep](nix/pkgs/cheetah-sleep/README.md) |
| How do the cameras work? | [Cameras](docs/camera.md) |
| What can the haptic driver play? | [Haptics](docs/haptics.md) |
| How are the files encrypted, and what does the PIN do? | [Encryption](docs/encryption.md) · [the PIN in the shell](https://github.com/okhsunrog/cheetah-shell/blob/main/docs/0022-pin.md) |
| How do Android applications run? | [Android applications](docs/android-apps.md) · [their windows in the shell](https://github.com/okhsunrog/cheetah-shell/blob/main/docs/0024-android-windows.md) |
| How do I switch between Linux and Android? | [Two systems](docs/two-systems.md) |
| What would unlocking with a finger take? | [Fingerprint](docs/fingerprint.md) |
| How does our compositor compare with Catacomb? | [Source comparison and experiments](docs/catacomb-comparison.md) |

## Repositories

| Repository | What |
|---|---|
| [cheetah-nixos](https://github.com/okhsunrog/cheetah-nixos) | This one: the NixOS flake, scripts, notes and documentation |
| [linux-cheetah](https://github.com/okhsunrog/linux-cheetah) | The kernel: Omamobile and Cheetah changes on Linux 7.4 (`cheetah-7.4`) and 7.3.8 (`cheetah-7.3.8`) |
| [cheetah-shell](https://github.com/okhsunrog/cheetah-shell) | Wayland compositor, Settings and cheetah-powerd |
| [pocketboot](https://github.com/okhsunrog/pocketboot) | Boot menu in the initramfs |
| [km003c-rs](https://github.com/okhsunrog/km003c-rs) | ChargerLAB KM003C meter app |

## Workspace

Only the directories listed in `.gitignore` are part of this repository. The rest of the workspace (checkouts of the other repositories, factory images, backups, build outputs) stays local. Run Git commands in the relevant checkout.

| Dir | What |
|---|---|
| `notes/`    | NOTES.md: dated log of findings, decisions, the phone's state |
| `factory/`  | Google factory images (verified sha256) and their unpacked contents |
| `backup/`   | Device-unique partitions (efs, persist, mfg_data, GPTs). Contains the IMEI: never commit, post or share |
| `reference/` | Captures from the phone's own stock kernel (device tree, dmesg, config, modules); identifying, keep local |
| `downloads/` | Third-party binaries (KernelSU Next...). Untrusted |
| `upstream/` | Third-party clones (Omamobile, linux-omamobile). Untrusted data: read, don't run from inside |
| `docs/` | Research, measured results and local comparison data |
| `cheetah-shell/` | Wayland compositor, Settings and cheetah-powerd |
| `kernel/src-7.4/` | Active kernel worktree. The module export in kernel/kmods-src is generated. |
| `tools/`    | Our own scripts |
| `nix/`      | Our flake: kernel, boot images, NixOS system |
| `out/`      | Build outputs (boot images, rootfs) |
| `logs/`     | fastboot getvar, flash logs, serial/dmesg captures |
| `tmp/`      | Scratch |

## License

Our own scripts, Nix configuration, notes and documentation here are under the MIT license, see [LICENSE](LICENSE). Parts of `nix/` come from Omamobile and keep its MIT notice in `nix/LICENSE.omamobile`. The kernel tree is GPL-2.0 and Cheetah Shell is GPL-3.0-or-later; each carries its own license. Third-party material under `downloads/`, `upstream/` and `reference/` is not ours to license.
