"""Fingers and keys for a phone without hands. Runs on the phone as root, for example through tools/phone-shell.sh look.

phone-touch.py ACTION[, ACTION]...
  tap X Y | hold X Y SECONDS | swipe X0 Y0 X1 Y1 [MS]   in pixels of the upright panel, 1440 x 3120
  power | volup | voldown | screenshot                  the side keys, the last is Power with Volume down
  wait SECONDS
A dark display is lit first, unless the first action is power.
"""
import glob
import struct
import sys
import time

EV_KEY, EV_ABS, BTN_TOUCH = 1, 3, 0x14A
SLOT, X, Y, TRACK = 0x2F, 0x35, 0x36, 0x39
KEYS = {"voldown": 114, "volup": 115, "power": 116}


def device(name):
    for path in glob.glob("/sys/class/input/event*/device/name"):
        if name in open(path).read():
            return open("/dev/input/" + path.split("/")[4], "wb", buffering=0)
    raise SystemExit(f"no input device {name}")


def send(to, *events):
    to.write(b"".join(struct.pack("qqHHi", 0, 0, *e) for e in (*events, (0, 0, 0))))


touch, keys, finger = device("Touchscreen"), device("gpio-keys"), int(time.time()) % 30000


def down(x, y):
    global finger
    finger += 1
    send(touch, (EV_ABS, SLOT, 0), (EV_ABS, TRACK, finger), (EV_ABS, X, int(x)), (EV_ABS, Y, int(y)), (EV_KEY, BTN_TOUCH, 1))


def move(x, y):
    send(touch, (EV_ABS, X, int(x)), (EV_ABS, Y, int(y)))


def up():
    send(touch, (EV_ABS, TRACK, -1), (EV_KEY, BTN_TOUCH, 0))


def hold(x, y, seconds):
    down(x, y)
    time.sleep(seconds)
    up()


def swipe(x0, y0, x1, y1, ms=200):
    down(x0, y0)
    for i in range(1, 21):
        time.sleep(ms / 20000)
        move(x0 + (x1 - x0) * i / 20, y0 + (y1 - y0) * i / 20)
    up()


def press(*names, seconds=0.08):
    for name in names:
        send(keys, (EV_KEY, KEYS[name], 1))
        time.sleep(0.05)
    time.sleep(seconds)
    for name in reversed(names):
        send(keys, (EV_KEY, KEYS[name], 0))


def dark():
    return open("/sys/bus/platform/devices/1c240000.display-controller/panel_asleep").read().strip() == "1"


actions = [a.split() for a in " ".join(sys.argv[1:]).split(",") if a.strip()]
if dark() and actions[:1] != [["power"]]:
    press("power")
    time.sleep(1.3)
for name, *numbers in actions:
    numbers = [float(n) for n in numbers]
    if name == "tap":
        hold(*numbers, 0.06)
    elif name == "hold":
        hold(*numbers)
    elif name == "swipe":
        swipe(*numbers)
    elif name == "wait":
        time.sleep(*numbers)
    elif name == "screenshot":
        press("voldown", "power", seconds=0.2)
    elif name in KEYS:
        press(name)
    else:
        raise SystemExit(__doc__)
    time.sleep(0.05)
