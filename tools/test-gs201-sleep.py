#!/usr/bin/env -S uv run --no-project --script
"""Test GS201 retention, PMU rollback and resume checks with mock I/O."""

import argparse
import os
import re
import subprocess
import tempfile
from pathlib import Path


def test_snapshots(path: Path, tool: Path):
    # IRQ numbers can change across boots. The PMIC parent reports the
    # timer wake while the child interrupt increments rtc-alarm0.
    baseline = {
        "boot": "a" * 64,
        "success": 9,
        "fail": 1,
        "sleep_soc_down": 5,
        "sleep_mif_down": 4,
        "sleep_early": 0,
        "ufs_errors": 0,
        "pcie_errors": 0,
        "power_irq": 88,
        "rtc_irq": 81,
        "power_count": 12,
        "rtc_count": 7,
        "rtc_status": 0,
        "wake_irq": 88,
        "action": 12,
        "result": 0,
        "resumed": 1,
        "collapsed": 1,
        "cpu_hint_ok": 1,
        "aoc_checked": 1,
        "undo": 0,
        "faulted": 0,
        "rail_error": 0,
        "rail_restored": 15,
        "rail_verified": 15,
        "power_armed": 1,
        "soc_before": 4,
        "soc_after": 5,
        "mif_before": 3,
        "mif_after": 4,
    }
    resumed = baseline | {
        "success": 10,
        "sleep_soc_down": 6,
        "sleep_mif_down": 5,
        "soc_before": 5,
        "soc_after": 6,
        "mif_before": 4,
        "mif_after": 5,
    }
    timer = resumed | {"wake_irq": 80, "rtc_status": 1, "rtc_count": 8}
    power = resumed | {"wake_irq": 88, "power_count": 13}

    def write(file, fields):
        file.write_text("".join(f"{k} {v}\n" for k, v in fields.items()))

    before = path / "before"
    after = path / "after"
    write(before, baseline)

    def compare(fields, reason, expected):
        write(after, fields)
        proc = subprocess.run(
            [tool, before, after, reason], capture_output=True, text=True, check=False
        )
        if proc.returncode != expected:
            raise AssertionError((fields, reason, proc.stdout, proc.stderr))

    compare(timer, "rtc", 0)
    # On a 15 minute RTC sleep the observed deltas were AP +1, MIF +6.
    compare(timer | {"sleep_mif_down": 10, "mif_after": 10}, "rtc", 0)
    for count in (3, 4):
        compare(timer | {"sleep_mif_down": count, "mif_after": count}, "rtc", 1)
    compare(timer | {"sleep_soc_down": 7, "soc_after": 7}, "rtc", 1)
    compare(power, "power", 0)
    compare(timer, "power", 1)
    compare(power, "rtc", 1)
    for k, v in {
        "boot": "b" * 64,
        "result": -11,
        "success": 11,
        "fail": 2,
        "sleep_soc_down": 5,
        "sleep_mif_down": 4,
        "sleep_early": 1,
        "pcie_errors": 1,
        "ufs_errors": 1,
        "soc_before": 3,
        "mif_after": 4,
        "rail_restored": 11,
        "power_armed": 0,
        "undo": -5,
        "action": 11,
    }.items():
        compare(timer | {k: v}, "any", 1)
    incomplete = timer.copy()
    del incomplete["faulted"]
    compare(incomplete, "any", 1)
    print("Cheetah resume snapshot checks passed")


def main():
    here = Path(__file__).resolve().parent
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument(
        "kernel", type=Path, help="directory with the Cheetah Linux sources"
    )
    parser.add_argument(
        "--sanitize", action="store_true", help="enable address and UB sanitizers"
    )
    args = parser.parse_args()
    soc = args.kernel / "drivers/soc/samsung"
    header = (soc / "gs201-sleep.h").read_text()
    # Keep the actual layout and transaction code, including early aborts.
    acpm = (args.kernel / "include/linux/firmware/samsung/gs201-acpm.h").read_text()
    layout = header[
        header.index("struct gs201_rails {") : header.index(
            "static inline void gs201_mark"
        )
    ]
    stats = acpm[
        acpm.index("struct gs201_sleep_stats {") : acpm.index(
            "int gs201_acpm_sleep_stats"
        )
    ]
    core = (soc / "gs201-sleep-main.c").read_text()
    transaction = (
        core[
            core.index("#define GS201_SLEEP_MAGIC") : core.index(
                "static struct dentry *control"
            )
        ]
        + core[
            core.index("static DEFINE_MUTEX") : core.index(
                "static struct notifier_block cpu_pm_nb"
            )
        ]
        + core[
            core.index("static void domains_resume") : core.index(
                "static const struct syscore_ops"
            )
        ]
        + core[
            core.index("static int gs201_begin(") : core.index(
                "static struct dev_pm_domain"
            )
        ]
        + core[
            core.index("static int __init gs201_sleep_init(") : core.index(
                "static void __exit gs201_sleep_exit("
            )
        ]
    )
    pmic = (args.kernel / "include/linux/mfd/samsung/s2mpg13.h").read_text()
    # Check each symbol before compiling so that an address change requires review.
    registers = []
    for buck, addr in [(3, 0x13), (4, 0x15), (7, 0x1B), (9, 0x1F)]:
        name = f"S2MPG13_PMIC_B{buck}S_CTRL"
        definition = re.search(
            rf"^\s*{name}\s*=\s*(0x[\da-fA-F]+),", pmic, re.MULTILINE
        )
        if not definition or int(definition[1], 16) != addr:
            parser.error(f"unexpected register for {name}")
        registers.append(f"#define {name} {addr}")
    rails = (soc / "gs201-sleep-rails.c").read_text()
    # Replace kernel-only includes, preserving the functions under test verbatim.
    rails = re.sub(r"^#include .*?$", "", rails, flags=re.MULTILINE)
    pmu = (soc / "gs201-sleep-pmu.c").read_text()
    # Leave DT lookup and AoC device access to hardware tests.
    pmu = (
        pmu[pmu.index("#define GS201_SLEEP_HINT") : pmu.index("static void aoc_put")]
        + pmu[pmu.index("int gs201_check_hint(") :]
    )
    names = set(re.findall(r"\b(?:GS101_\w+|GS201_WAKEUP2_STAT)\b", pmu))
    regs = (args.kernel / "include/linux/soc/samsung/exynos-regs-pmu.h").read_text()
    for name in sorted(names):
        macro = re.search(rf"^#define\s+{name}\b.*", regs, re.MULTILINE)
        if not macro:
            parser.error(f"missing PMU register {name}")
        registers.append(macro[0])
    with tempfile.TemporaryDirectory(prefix="gs201-sleep-") as work:
        path = Path(work)
        test_snapshots(path, here / "check-gs201-resume.sh")
        (path / "retention-state.h").write_text(
            "\n".join([layout, stats, *registers, ""])
        )
        (path / "retention-code.h").write_text(rails)
        (path / "wake-code.h").write_text(pmu)
        (path / "transaction-code.h").write_text(transaction)
        flags = [
            "-std=gnu11",
            "-O1",
            "-g",
            "-Wall",
            "-Wextra",
            "-Werror",
            "-Wno-sign-compare",
        ]
        if args.sanitize:
            flags += ["-fsanitize=address,undefined", "-fno-omit-frame-pointer"]
        subprocess.run(
            [
                os.environ.get("CC", "cc"),
                *flags,
                "-I",
                work,
                "-I",
                str(args.kernel / "drivers/firmware/samsung"),
                str(here / "gs201-sleep-fixtures.c"),
                "-o",
                str(path / "tests"),
            ],
            check=True,
        )
        subprocess.run([str(path / "tests")], check=True)


if __name__ == "__main__":
    main()
