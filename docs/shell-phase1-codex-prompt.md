# Task: a phone shell + Wayland compositor in Rust (Smithay + Slint), phase 1

You are starting a new project: a single-process Wayland compositor and phone shell for a
Pixel 7 Pro running mainline Linux and NixOS. Do your own research where this brief leaves
choices open; decide, document the decision in the repo (short ADRs), and move on.

## Why it exists

Phosh and Plasma Mobile are desktop environments adapted to phones: the shell is a separate
client of the compositor, so gestures cross a process boundary and window cards can't follow
the finger 1:1; there is no app lifecycle, no system Back, desktop session daemons, desktop
power semantics. This project fixes that by design: the shell UI is drawn by the compositor
process itself, gestures are recognised in the compositor, and the phone's power/thermal
state is a first-class input.

## Target device (facts, verified)

- Pixel 7 Pro (cheetah, Google Tensor G2 / gs201), mainline Linux 7.3.8, NixOS (aarch64).
  Access: `ssh cheetah-wifi` (root). Phosh runs there today as the fallback session
  (`phosh.service`, PAM `login`, tty1); keep it working and selectable.
- Display: `/dev/dri/card2` = gs-decon (KMS only, no render node), connector `DSI-1`,
  1440x3120, 120 Hz OLED (LTPO panel; mode switching not exposed yet). GPU:
  `/dev/dri/card1` + `/dev/dri/renderD128` = panthor (Mali-G710, Mesa 26.3, GLES 3.x,
  Vulkan via panvk). GBM/EGL on card2 already resolves to the Mali through Mesa's kmsro
  fallback (tested); wlroots needs an explicit render node, Smithay can do either — choose
  and document. Scale used today: 3.5 (≈ Android's 411 dp width).
- Input (libinput): `Synaptics TouchComm Touchscreen` (touch), `gpio-keys` (power,
  volume up/down).
- Sensors: `net.hadess.SensorProxy` on the system bus (iio-sensor-proxy API, served by an
  AoC proxy): accelerometer orientation, ambient light, proximity.
- Battery/charging: UPower; kernel exposes `charge_control_limit`, `charge_behaviour` on
  `max77759-charger`. Audio: PipeWire/WirePlumber. Network: NetworkManager. Modem: not yet.
- Suspend: s2idle works at kernel level; no userspace policy yet (the shell will own it later).

## Phase 1 scope (an MVP you can use on the phone)

1. Compositor (Smithay): DRM/KMS + GBM + EGL/GLES on the device above; libinput touch and
   keys; output at 1440x3120@120 with fractional scale; direct scanout for fullscreen
   clients where possible; damage tracking. A winit/nested backend for development on the
   laptop (mouse emulates touch) is mandatory.
2. Shell UI in-process with Slint, rendered on the GPU into the compositor's scene (find out
   how others embed Slint in a Smithay compositor; the software renderer is not acceptable
   at this resolution). Components: status bar (time, battery, Wi-Fi), home screen (app grid
   from .desktop files, search), gesture area. Slint is the one toolkit for everything this
   project draws, now and later (shell, lock screen, keyboard, our own system apps): no
   second UI stack (Denial pays for Flutter in the shell plus GPUI in its apps). Keep the
   look in one shared crate (tokens, springs, curves, motion timings), like Denial's
   denial-look. Accessibility from day one: expose the shell's UI through Slint's AccessKit
   / AT-SPI support; it is also how an agent will drive the phone later.
3. App model: one app fullscreen at a time (xdg-shell; maximize everything, dialogs as
   overlays); recents view with live window cards; launching via xdg-activation.
4. Gestures in the compositor, tracking the finger 1:1: swipe up = home, swipe up and hold
   = recents, horizontal swipe on the bar = switch app, edge swipe = Back (no standard
   Wayland Back exists: send a configurable key (Escape / Alt+Left) now, design a small
   protocol for later). Velocity-based decisions; take thresholds from Android Launcher3.
5. Input method: implement input-method-v2 + text-input-v3 + virtual-keyboard so an existing
   keyboard (squeekboard or stevia) works; own keyboard is a later phase.
6. Protocols for app compatibility: xdg-shell, xdg-decoration (server-side "none"),
   linux-dmabuf (feedback), viewporter, fractional-scale-v1, presentation-time, xdg-activation,
   layer-shell (for existing tools), idle-notify / idle-inhibit, cursor-shape (harmless),
   single-pixel-buffer, data-device / primary-selection, ext-session-lock (a built-in lock
   screen may come in phase 2, but don't allow an unlocked session if the locker dies).
7. Rotation from the sensor proxy (with a lock toggle); power key: screen off/on (DPMS);
   volume keys to PipeWire.
8. NixOS packaging: a flake with the package (aarch64) and a NixOS module/session that can
   replace or sit beside Phosh (greetd or a systemd unit like phosh.service).

Non-goals for phase 1: calls/SMS UI (GNOME Calls/Chatty run as apps), notification centre
beyond a stub, app freezing, own keyboard, HDR, multi-window.

## Quality bar

- Measured, not claimed: log frame times and touch-to-present latency
  (presentation-time); target ≤ 2 frames at 120 Hz for gesture tracking. Keep a short perf
  log in the repo with real numbers from the phone.
- Rust 2024, Cargo.lock committed, clippy clean, unit tests for gesture state machines and
  layout, structured logging (tracing). Typed IPC if anything leaves the process (no state
  passed through files).
- Commit in small steps with clear messages; no assistant attribution in commits.

## Learn from (read code and docs; don't fork blindly)

- niri (github.com/YaLTeR/niri): the most complete Smithay compositor; protocols, DRM
  backend, render-node handling, animations.
- cosmic-comp (github.com/pop-os/cosmic-comp): Smithay at scale, protocol coverage.
- Catacomb + epitaph (sourcehut, Christian Dürr): a phone compositor on Smithay.
- Denial (github.com/denialwm/denial, manual.denialwm.org): in-process shell (Flutter
  embedder) on Smithay, gestures at the native boundary, direct scanout — architecture docs.
- Penumbra (github.com/penumbra-mobile/penumbra-env): Smithay + Slint phone shell; reusable
  crates (layer-shell-slint, penumbra-gestures), overview cards. Its shell-as-clients and
  file IPC are what we do differently.
- cheip-os (github.com/cheipstudio-cmyk/cheip-os, docs/ARCHITECTURE.md): Slint + Smithay
  thread in one process.
- Weirdfish (github.com/michaeljoiner/Weirdfish, docs/ and phone-seed/docs/SHELL.md,
  MEMORY.md, POWER.md, KEYBOARD.md): the best written behaviour spec (gesture thresholds,
  app lifecycle with cgroup freezing, power policy) — treat as requirements input, not code.
- Marathon (github.com/patrickjquinn/Marathon-Shell): in-process Qt shell, cgroup freezer.
- Phosh/phoc (gitlab.gnome.org/World/Phosh): the protocol set real phone apps expect, edge
  Back in phoc (late 2026), lock screen and Calls integration.
- Android Launcher3 / SystemUI (AOSP): gesture constants, recents behaviour.
- Omamobile (github.com/derekross/omamobile, packages/omamobile-shell): what already works on
  this exact phone (Hyprland-based), device quirks.

## Research yourself before coding

- The best way to render a Slint UI on the GPU inside a Smithay compositor (Slint platform
  API + femtovg/skia into an FBO/texture in the compositor's EGL context, or Slint's own
  OpenGL renderer), and how input is routed between Slint and client surfaces.
- Render-node vs primary-node GBM on a split display/GPU SoC with Smithay; scanout format
  and modifier negotiation between gs-decon and panthor (expect linear only).
- Fractional scale 3.5 end to end (Slint, clients, cursor-less touch).
- Frame scheduling at 120 Hz and future VRR/LTPO.

## Phase 1 acceptance

On the phone, from boot: the session starts; home screen shows installed apps; a libadwaita
app (e.g. GNOME Console) and Firefox open fullscreen at scale 3.5 with working text input via
the on-screen keyboard; swipe-home, recents with live cards, app switching and edge Back
work by touch; rotation and screen on/off work; Phosh is still selectable as a fallback.
Report measured gesture latency and idle power draw (screen on, nothing happening) against
Phosh on the same phone.
