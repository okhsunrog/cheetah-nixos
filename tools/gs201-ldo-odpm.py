#!/usr/bin/env -S uv run --no-project --script
"""Emit one optional measurement overlay for the remaining Cheetah LDO rails.

Run once per group. Apply each result to the original odpm overlay independently.
Only the PMIC meter channel inputs and labels change. No device is opened.
"""

import argparse
import re
import runpy
from pathlib import Path

here = Path(__file__).resolve().parent
tree = runpy.run_path(str(here / "gs201-power-inventory.py"))["tree"]
# Keep the five external channels and the S2MPG13 camera and AoC channels.
# The normal map already includes LDO15M, LDO2S, LDO7S, LDO9S and LDO14S.
GROUPS = (
    (1, "M", tuple(range(3, 12)), {15}),
    (2, "S", (2, 4, 5, 6, 7, 9, 10, 11), {2, 7, 9, 14}),
)


def assignments(stock, group):
    if group not in (1, 2, 3):
        raise ValueError("group must be 1, 2 or 3")
    result = []
    for chip, unit, slots, normal in GROUPS:
        numbers = [n for n in range(1, 29) if n not in normal]
        start = (group - 1) * len(slots)
        for channel, n in zip(slots, numbers[start : start + len(slots)], strict=True):
            regulator = f"S2MPG{chip + 11}_LDO{n}"
            labels = [
                node.get("schematic-name", "")
                for node in stock.values()
                if node.get("regulator-name") == regulator
            ]
            if len(labels) != 1 or not re.fullmatch(
                rf"L{n}{unit}_[0-9A-Za-z_]+", labels[0]
            ):
                raise ValueError(f"missing or invalid schematic name for {regulator}")
            result.append((chip, channel, 0x20 + n, labels[0]))
    return result


def render(entries):
    lines = [
        "// SPDX-License-Identifier: MIT",
        "/* Optional measurement channels. Apply on top of the standard odpm overlay. */",
        "/dts-v1/;",
        "/plugin/;",
        "",
    ]
    for chip, slot, mux, label in entries:
        node = f"/firmware/power-management/pmic-{chip}/power-meter/channel@{slot:x}"
        lines.extend(
            [
                "&{" + node + "} {",
                f"\tsamsung,source = <0x{mux:02x}>;",
                f'\tlabel = "{label}";',
                "};",
                "",
            ]
        )
    return "\n".join(lines)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("group", type=int, choices=(1, 2, 3))
    parser.add_argument(
        "--stock", type=Path, default=here.parent / "reference/stock-cp4a/live.dtb"
    )
    args = parser.parse_args()
    print(render(assignments(tree(args.stock), args.group)), end="")


if __name__ == "__main__":
    main()
