#!/usr/bin/env python3
"""Play effects on the CS40L26 through evdev force feedback (docs/haptics.md). Runs on the phone.

  haptics.py info
  haptics.py rumble MS PERCENT        FF_RUMBLE, what feedbackd sends
  haptics.py sine MS PERCENT [ATTACK_MS]
  haptics.py wave N|NAME [PERCENT] [MS]   FF_CUSTOM, a waveform of cs40l26.bin
  haptics.py rom N [PERCENT] [MS]     FF_CUSTOM, a waveform of the chip's ROM
  haptics.py demo [PERCENT]           every waveform of cs40l26.bin in turn, with its name
  haptics.py seq SPEC...              several effects from one process, for recordings:
                                      SPEC = rumble:MS:PERCENT | wave:N:PERCENT:MS | sleep:MS
                                      | gain:PERCENT (for the whole device; feedbackd sets 75)
"""
import array
import fcntl
import os
import struct
import sys
import time

NAME = "cs40l26_vibra"
EV_FF, FF_RUMBLE, FF_PERIODIC, FF_SINE, FF_CUSTOM, FF_GAIN = 0x15, 0x50, 0x51, 0x5A, 0x5D, 0x60
EVIOCSFF, EVIOCRMFF, EVIOCGEFFECTS = 0x40304580, 0x40044581, 0x80044584
RAM, ROM = 0, 1
# The order in the stock file, named as in Google's vibrator HAL (vibrator/cs40l26/Vibrator.cpp)
WAVES = ["long", "reserved", "click", "short", "thud", "spin", "quick_rise", "slow_rise",
         "quick_fall", "light_tick", "low_tick", "mfg1", "mfg2", "mfg3"]


def device():
    base = "/sys/class/input"
    for e in sorted(os.listdir(base)):
        if e.startswith("event"):
            with open(f"{base}/{e}/device/name") as f:
                if f.read().strip() == NAME:
                    return f"/dev/input/{e}"
    sys.exit(f"no input device {NAME}")


class Vibra:
    def __init__(self):
        self.fd = os.open(device(), os.O_RDWR)

    def upload(self, kind, ms, union):
        # struct ff_effect: type, id, direction, trigger{button, interval}, replay{length, delay}
        buf = bytearray(struct.pack("=HhHHHHHxx", kind, -1, 0, 0, 0, ms, 0) + union.ljust(32, b"\0"))
        fcntl.ioctl(self.fd, EVIOCSFF, buf)
        return struct.unpack_from("=h", buf, 2)[0]

    def rumble(self, ms, percent):
        return self.upload(FF_RUMBLE, ms, struct.pack("=HH", 0xFFFF * percent // 100, 0))

    def periodic(self, waveform, ms, percent, attack=0, custom=b"", ptr=0):
        return self.upload(FF_PERIODIC, ms, struct.pack(
            "=HHhhHHHHHxxIQ", waveform, 10, 0x7FFF * percent // 100, 0, 0,
            attack, 0, 0, 0, len(custom) // 2, ptr)[:32])

    def custom(self, bank, index, percent=100, ms=0):
        data = array.array("h", [bank, index])
        return self.periodic(FF_CUSTOM, ms, percent, custom=data.tobytes(), ptr=data.buffer_info()[0])

    def play(self, effect, count=1):
        os.write(self.fd, struct.pack("@llHHi", 0, 0, EV_FF, effect, count))

    def gain(self, percent):
        self.play(FF_GAIN, 0xFFFF * percent // 100)


def wave(name):
    return WAVES.index(name) if name in WAVES else int(name)


def main(argv):
    if not argv:
        sys.exit(__doc__)
    cmd, args = argv[0], argv[1:]
    v = Vibra()
    if cmd == "info":
        n = array.array("i", [0])
        fcntl.ioctl(v.fd, EVIOCGEFFECTS, n)
        bits = bytearray(16)
        fcntl.ioctl(v.fd, 0x80000000 | len(bits) << 16 | 0x4520 + EV_FF, bits)
        have = [k for k, b in dict(rumble=0x50, periodic=0x51, sine=0x5A, custom=0x5D, gain=0x60).items()
                if bits[b // 8] >> b % 8 & 1]
        print(device(), "effects:", n[0], "features:", *have)
        return
    num = [int(a) for a in args] if cmd in ("rumble", "sine") else None
    if cmd == "rumble":
        v.play(v.rumble(*num))
        time.sleep(num[0] / 1000 + 0.1)
    elif cmd == "sine":
        v.play(v.periodic(FF_SINE, *num))
        time.sleep(num[0] / 1000 + 0.1)
    elif cmd in ("wave", "rom"):
        index = wave(args[0]) if cmd == "wave" else int(args[0])
        percent, ms = (int(a) for a in (args[1:] + ["100", "0"][len(args) - 1:]))
        v.play(v.custom(RAM if cmd == "wave" else ROM, index, percent, ms))
        time.sleep(max(ms, 1000) / 1000)
    elif cmd == "demo":
        percent = int(args[0]) if args else 100
        for i, name in enumerate(WAVES[:11]):
            if name == "reserved":
                continue
            print(i, name, flush=True)
            e = v.custom(RAM, i, percent, 400 if name in ("long", "short") else 0)
            for _ in range(3):
                v.play(e)
                time.sleep(0.8)
            fcntl.ioctl(v.fd, EVIOCRMFF, e)
            time.sleep(0.7)
    elif cmd == "seq":
        ready = []
        for spec in args:
            kind, *p = spec.split(":")
            p = [wave(x) for x in p]
            ready.append((kind, p[0]) if kind in ("sleep", "gain") else
                         ("play", v.rumble(*p) if kind == "rumble" else v.custom(RAM, *p)))
        for what, x in ready:
            if what == "sleep":
                time.sleep(x / 1000)
            elif what == "gain":
                v.gain(x)
            else:
                v.play(x)
    else:
        sys.exit(__doc__)


if __name__ == "__main__":
    main(sys.argv[1:])
