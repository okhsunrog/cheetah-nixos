#!/usr/bin/env -S uv run --no-project --script
"""Offline design check for shared GS201 INT votes. Never programs a clock.

Pass the CP4A DTB, the Linux DTB, and the Linux kernel tree. Output is a
conservative proposal, not a reconstruction of Google's ALT DVFS governor.
"""

import argparse
import itertools
import re
import subprocess
from pathlib import Path


def decompile(path):
    return subprocess.check_output(
        ["dtc", "-q", "-I", "dtb", "-O", "dts", path], text=True
    )


def read_inputs(stock, linux, kernel):
    values = re.findall(r"mif_int_map = <([^>]+)>;", decompile(stock))
    if len(values) != 1:
        raise ValueError("expected one MIF-to-INT table")
    cells = [int(x, 0) for x in values[0].split()]
    pairs = list(zip(cells[::2], cells[1::2], strict=True))
    if not pairs or not all(
        a > c and b >= d for (a, b), (c, d) in itertools.pairwise(pairs)
    ):
        raise ValueError("unexpected MIF-to-INT table order")
    table = decompile(linux).split("opp-table-mif {", 1)[1].split("\n\t};", 1)[0]
    freq = sorted(
        (int(hi, 0) << 32) + int(lo, 0)
        for hi, lo in re.findall(r"opp-hz = <(\w+) (\w+)>;", table)
    )
    if not freq or any(f % 1000 for f in freq):
        raise ValueError("expected complete MIF operating points in kHz")
    cam = (
        kernel / "drivers/media/platform/samsung/gs201-csis/gs201-csis.c"
    ).read_text()
    camera = int(re.search(r"static unsigned int int_khz = (\d+);", cam)[1])
    dpu = (kernel / "drivers/gpu/drm/google/gs-decon-main.c").read_text()
    floors = re.search(r"mif_floor_khz\[2\] = \{ (\d+), (\d+) \}", dpu)
    return (
        list(reversed(pairs)),
        [f // 1000 for f in freq],
        camera,
        tuple(map(int, floors.groups())),
    )


def requested_int(table, actual_mif, votes):
    # Round up between stock rows until the real cross-domain constraints
    # are known. External consumers own their individual minimum requests.
    for ceiling, floor in table:
        if actual_mif <= ceiling:
            return max([floor, *votes])
    raise ValueError("no validated upper bound for this MIF rate")


def check_suspend_opp(stock, linux):
    """Match the suspend rate independently of the MIF-to-INT model."""
    cp4a = decompile(stock).split("devfreq_mif@17000010 {", 1)[1].split("};", 1)[0]
    values = re.search(r"freq_info = <([^>]+)>;", cp4a)
    _, _, suspend, minimum, _, _ = (int(x, 0) for x in values[1].split())
    table = decompile(linux).split("opp-table-mif {", 1)[1].split("\n\t};", 1)[0]
    chosen = []
    for body in re.findall(r"opp-\d+\s*\{([^}]*)\}", table):
        if "opp-suspend;" not in body:
            continue
        hi, lo = re.search(r"opp-hz = <(\w+) (\w+)>;", body).groups()
        chosen.append((int(hi, 0) << 32) + int(lo, 0))
    if chosen != [1000 * suspend]:
        raise ValueError(f"MIF suspend points {chosen} Hz do not match {suspend} kHz")
    print(f"CP4A MIF minimum {minimum} kHz, suspend {suspend} kHz matches board")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    for key in ["stock", "linux", "kernel"]:
        parser.add_argument(key, type=Path)
    parser.add_argument(
        "--check-suspend", action="store_true", help="require the stock MIF suspend OPP"
    )
    args = parser.parse_args()
    if args.check_suspend:
        check_suspend_opp(args.stock, args.linux)
    table, rates, camera, display = read_inputs(args.stock, args.linux, args.kernel)
    print("stock kHz", table)
    print("MIF kHz | candidate INT floor | with camera")
    for f in rates:
        print(f, requested_int(table, f, []), requested_int(table, f, [camera]))
    for mif, minimum in table:
        assert requested_int(table, mif, []) == minimum
    cases = 0
    for base, dpu, cam1, cam2 in itertools.product(
        rates, [0, *set(display)], [0, camera], [0, camera]
    ):
        applied = max(base, dpu)
        pending = [cam1, cam2]
        before = requested_int(table, applied, pending)
        for new in rates:
            # Upscale INT before MIF. Retain the old higher INT minimum
            # until a decreasing rate has been acknowledged. A failed
            # transition must preserve the previous requirements.
            target = max(new, dpu)
            after = requested_int(table, target, pending)
            transition = requested_int(table, max(applied, target), pending)
            assert transition >= before and transition >= after
            for other in pending:
                assert requested_int(table, target, [other]) >= other
                assert requested_int(table, target, [other]) >= requested_int(
                    table, target, []
                )
            cases += 1
    print(cases, "transition cases. No hardware writes.")


if __name__ == "__main__":
    main()
