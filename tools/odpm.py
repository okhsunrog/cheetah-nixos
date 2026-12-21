#!/usr/bin/env -S uv run --script
# /// script
# requires-python = ">=3.11"
# dependencies = []
# ///
"""Per-rail power from the S2MPG12/S2MPG13 ODPM (hwmon s2mpg12-meter), like Android's deltas.

On the phone (NixOS, root not needed):
  odpm.py [-t SECONDS] [-n REPEAT] [--sort] [--csv FILE]
    reads every energyN_input of the hwmon devices named s2mpg13 and s2mpg12 (that order,
    as Android lists iio:device0 = S2MPG13 first), waits SECONDS (default 10), reads again and
    prints per rail the mean power in mW and the energy in mJ over the window, the totals per
    PMIC, and the battery power from max170xx_battery (voltage_now x current_now sampled at
    1 Hz over the same window). -n 0 repeats until ^C.

    If Linux suspends partway through a window, the sampler cannot observe the sleeping
    current. Instead it reports elapsed and suspended time, and estimates net battery
    power from the signed QH delta and mean endpoint voltage on a disconnected phone.
    Negative battery power means discharge. The window includes all awake time.
    The tool never requests sleep or schedules a wake. Leave the phone unplugged
    throughout. A live SSH session inhibits Cheetah automatic sleep.

From Android captures (adb), for the same table:
  adb shell 'cat /sys/bus/iio/devices/iio:device*/energy_value' > before.txt
  sleep 120
  adb shell 'cat /sys/bus/iio/devices/iio:device*/energy_value' > after.txt
  odpm.py android before.txt after.txt
    Format per device: "t=<ms>" then "CH<n>(T=<ms>)[<rail>], <uWs>" lines (odpm-whi.c).

Energy counters latch at most every update_interval (1 s by default): a window starts and ends
up to that long before the read, which is below 1 % at -t 120.
"""

import argparse
import csv
import os
import re
import signal
import sys
import time
from contextlib import nullcontext
from pathlib import Path

ROOT = Path(os.environ.get("ODPM_ROOT", "/"))  # a fake sysfs tree for testing
HWMON = ROOT / "sys/class/hwmon"
BATTERY = ROOT / "sys/class/power_supply/max170xx_battery"
PMICS = ("s2mpg13", "s2mpg12")  # Android's order: iio:device0 is the S2MPG13


def now() -> float:
    return time.clock_gettime(time.CLOCK_BOOTTIME)


def read_int(path: Path) -> int | None:
    try:
        return int(path.read_text().strip())
    except (OSError, ValueError):
        return None


def find_meters() -> list[tuple[str, Path, list[tuple[int, str]]]]:
    """[(pmic, hwmon dir, [(channel index, label)])] in Android's order."""
    found = {}
    for d in sorted(HWMON.glob("hwmon*")):
        try:
            name = (d / "name").read_text().strip()
        except OSError:
            continue
        if name not in PMICS:
            continue
        chans = []
        for f in d.glob("energy*_input"):
            m = re.fullmatch(r"energy(\d+)_input", f.name)
            if not m:
                continue
            idx = int(m.group(1))
            try:
                label = (d / f"energy{idx}_label").read_text().strip()
            except OSError:
                label = f"{name}_ch{idx - 1}"
            chans.append((idx, label))
        found[name] = (d, sorted(chans))
    return [(p, *found[p]) for p in PMICS if p in found]


def snapshot(meters) -> tuple[dict[tuple[str, str], int], dict[str, float]]:
    """Energies in uJ per (pmic, rail), and the time of the first read per PMIC (it latches)."""
    energy, stamp = {}, {}
    for pmic, d, chans in meters:
        stamp[pmic] = now()
        for idx, label in chans:
            v = read_int(d / f"energy{idx}_input")
            if v is None:
                print(f"warning: {d.name}/energy{idx}_input ({label}) unreadable", file=sys.stderr)
                continue
            energy[(pmic, label)] = v
    return energy, stamp


def meter_faults(meters):
    """Health counters for invalid windows when the debugfs files are accessible."""
    counters = {}
    for pmic, _, _ in meters:
        path = ROOT / f"sys/kernel/debug/{pmic}-meter/stats"
        try:
            status = path.read_text()
        except OSError:
            return None
        values = re.findall(r"^(short_windows|reconfigs|resets|dropped_windows): (\d+)$",
                            status, re.MULTILINE)
        if len(dict(values)) != 4:
            return None
        counters[pmic] = dict(values)
    return counters


def battery_sample() -> tuple[float, float] | None:
    v, i = read_int(BATTERY / "voltage_now"), read_int(BATTERY / "current_now")
    if v is None or i is None:
        return None
    return v / 1e6, i / 1e6  # V, A


def unplugged_charge() -> tuple[int, int] | None:
    """Signed charge counter in µAh and voltage in µV. Reject an unknown power path."""
    for name in ("max77759-charger", "pca9468-charger"):
        if read_int(BATTERY.parent / name / "online") != 0:
            return None
    charge = read_int(BATTERY / "charge_counter")
    voltage = read_int(BATTERY / "voltage_now")
    if charge is None or voltage is None or voltage <= 0:
        return None
    return charge, voltage


def sleep_battery(before, after, duration):
    """Return voltage, net charge in mAh and signed mW. QH steps are 2 mAh on Cheetah."""
    if before is None or after is None or duration <= 0:
        return None
    delta = (after[0] - before[0]) / 1000
    # Zero is below gauge resolution. A rise can indicate charging, reset or wrap.
    if delta >= 0:
        return None
    voltage = (before[1] + after[1]) / 2e6
    return voltage, delta, delta * voltage * 3600 / duration


def print_table(rows, totals, battery, seconds, sort):
    """rows: [(pmic, rail, mW, mJ)]"""
    if sort:
        rows = sorted(rows, key=lambda r: -r[2])
    w = max([len(r[1]) for r in rows] + [20])
    print(f"window {seconds:.1f} s")
    print(f"{'PMIC':8} {'RAIL':{w}} {'mW':>10} {'mJ':>12}")
    for pmic, rail, mw, mj in rows:
        print(f"{pmic:8} {rail:{w}} {mw:10.1f} {mj:12.1f}")
    print("-" * (w + 33))
    for name, mw in totals:
        print(f"{'':8} {name:{w}} {mw:10.1f}")
    if battery:
        v, i, p, n = battery
        state = "discharging" if i < 0 else "charging"
        print(f"{'battery':8} {'V*I (' + str(n) + ' samples)':{w}} {p * 1000:10.1f}"
              f"   {v:.3f} V, {i * 1000:.1f} mA ({state})")
    print()


def totals_of(rows):
    out = []
    for pmic in PMICS:
        sub = [r for r in rows if r[0] == pmic]
        if sub:
            out.append((f"sum {pmic}", sum(r[2] for r in sub)))
    vsys = [r for r in rows if r[1].startswith("VSYS_")]
    if vsys:
        out.append(("sum VSYS_*", sum(r[2] for r in vsys)))
    out.append(("sum all rails", sum(r[2] for r in rows)))
    return out


def measure(meters, seconds: float, sort: bool, writer):
    e0, t0 = snapshot(meters)
    faults = meter_faults(meters)
    q0 = unplugged_charge()
    start = now()
    active_start = time.monotonic()
    bat = []
    end = start + seconds
    while True:
        s = battery_sample()
        if s:
            bat.append(s)
        left = end - now()
        if left <= 0:
            break
        time.sleep(min(1.0, left))
    duration = now() - start
    active = time.monotonic() - active_start
    asleep = duration - active
    # The awake samples are biased when the process was frozen. Clock
    # reads are separate system calls, so ignore sub-10 ms differences.
    suspended = asleep > 0.010
    charge = sleep_battery(q0, unplugged_charge(), duration) if suspended else None
    e1, t1 = snapshot(meters)
    final_faults = meter_faults(meters)
    invalid = None
    if faults != final_faults:
        invalid = "meter reported a reset, reconfiguration, short or dropped window"
    elif suspended and faults is None:
        # Count saturation after a long uninterrupted suspend drops all its samples.
        # The 20-bit count at 125 Hz can saturate after just over two hours.
        if asleep >= 7200:
            invalid = "cannot verify meter continuity over a long sleep without debugfs"
        else:
            print("warning: meter continuity not verified (debugfs unavailable)", file=sys.stderr)
    expected = sum(len(channels) for _, _, channels in meters)
    if len(e0) != expected or e0.keys() != e1.keys():
        invalid = "incomplete energy readings"
    elif any(e1[k] < e0[k] for k in e0):
        invalid = "energy counter went backwards"

    rows = []
    for pmic, _, chans in ([] if invalid else meters):
        dt = t1[pmic] - t0[pmic]
        for _, label in chans:
            k = (pmic, label)
            d = e1[k] - e0[k]  # uJ
            rows.append((pmic, label, d / dt / 1000, d / 1000))
    battery = None
    if bat and not suspended:
        v = sum(s[0] for s in bat) / len(bat)
        i = sum(s[1] for s in bat) / len(bat)
        p = sum(s[0] * s[1] for s in bat) / len(bat)
        battery = (v, i, p, len(bat))
    if invalid:
        print(f"ODPM totals omitted. {invalid}.", file=sys.stderr)
    print_table(rows, totals_of(rows) if rows else [], battery, duration, sort)
    if suspended:
        print(f"Suspended {asleep:.3f} s of {duration:.3f} s. All averages cover the entire window.")
        if charge:
            voltage, delta, mw = charge
            step = 2 * voltage * 3600 / duration
            print(f"Battery QH estimate {mw:.1f} mW ({delta:.1f} mAh, {voltage:.4f} V, "
                  f"{step:.1f} mW per 2 mAh step)")
        else:
            print("Battery estimate unavailable. Check external power, QH resolution and resets.")
    if writer:
        ts = time.strftime("%Y-%m-%dT%H:%M:%S")
        for pmic, rail, mw, mj in rows:
            writer.writerow([ts, f"{duration:.3f}", pmic, rail, f"{mw:.2f}", f"{mj:.2f}"])
        if charge:
            writer.writerow([ts, f"{duration:.3f}", "battery", "QH", f"{charge[2]:.2f}", ""])
        if battery:
            writer.writerow([ts, f"{duration:.3f}", "battery", "V*I", f"{battery[2] * 1000:.2f}", ""])


def parse_android(path: Path) -> dict[str, tuple[int, dict[str, int]]]:
    """{device key: (t ms, {rail: uWs})}; devices in file order, keyed by their first rail."""
    devs, cur_t, cur = [], None, None
    for line in path.read_text().splitlines():
        line = line.strip()
        m = re.fullmatch(r"t=(\d+)", line)
        if m:
            cur_t, cur = int(m.group(1)), {}
            devs.append((cur_t, cur))
            continue
        m = re.fullmatch(r"CH(\d+)\(T=\d+\)\[([^\]]+)\],\s*(\d+)", line)
        if m and cur is not None:
            cur[m.group(2)] = int(m.group(3))
    return {f"iio{n}": d for n, d in enumerate(devs)}


def android(before: Path, after: Path, sort: bool):
    a, b = parse_android(before), parse_android(after)
    rows = []
    for key in a:
        if key not in b:
            continue
        (ta, ea), (tb, eb) = a[key], b[key]
        dt = (tb - ta) / 1000
        if dt <= 0:
            sys.exit(f"{key}: no time between the captures")
        pmic = {"iio0": "s2mpg13", "iio1": "s2mpg12"}.get(key, key)
        for rail, v in ea.items():
            if rail in eb:
                d = eb[rail] - v  # uWs = uJ
                rows.append((pmic, rail, d / dt / 1000, d / 1000))
    secs = (b["iio0"][0] - a["iio0"][0]) / 1000 if "iio0" in a and "iio0" in b else 0
    print_table(rows, totals_of(rows), None, secs, sort)


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("-t", "--time", type=float, default=10.0, help="window in seconds (default 10)")
    ap.add_argument("-n", "--repeat", type=int, default=1, help="windows to measure, 0 = until ^C")
    ap.add_argument("--sort", action="store_true", help="sort by power instead of channel order")
    ap.add_argument("--csv", type=Path, help="also append rows to this CSV file")
    ap.add_argument("mode", nargs="?", choices=["android"], help="compare two Android captures")
    ap.add_argument("files", nargs="*", type=Path)
    args = ap.parse_args()

    if args.mode == "android":
        if len(args.files) != 2:
            ap.error("android needs BEFORE and AFTER files")
        android(*args.files, args.sort)
        return

    meters = find_meters()
    if not meters:
        sys.exit("no s2mpg12/s2mpg13 hwmon device: is s2mpg12-meter loaded and the odpm overlay on?")
    for pmic, d, chans in meters:
        print(f"{pmic}: {d} ({len(chans)} channels)", file=sys.stderr)

    signal.signal(signal.SIGINT, lambda *_: sys.exit(0))
    with args.csv.open("a", newline="") if args.csv else nullcontext() as out:
        writer = csv.writer(out) if out else None
        n = 0
        while args.repeat == 0 or n < args.repeat:
            measure(meters, args.time, args.sort, writer)
            if out:
                out.flush()
            n += 1


if __name__ == "__main__":
    main()
