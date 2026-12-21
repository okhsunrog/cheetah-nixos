#!/usr/bin/env python3
"""Offline GS201 source/DT audit. No device I/O, network, or generated register writes."""

import argparse
import csv
import hashlib
import json
import re
import subprocess
from collections import Counter
from pathlib import Path


def check(ok, message):
    if not ok:
        raise ValueError(message)


def body(src, name):
    m = re.search(
        r"\b" + name + r"(?:\[\])?\s*(?:__initconst\s*)?=\s*\{(.*?)^\};",
        src,
        re.MULTILINE | re.DOTALL,
    )
    check(m, f"cannot locate {name}")
    return re.sub(r"/\*.*?\*/|//[^\n]*", "", m[1], flags=re.DOTALL)


def nodes(path):
    # Only keep fields used below. Never save a decompiled live DTB.
    data = subprocess.check_output(
        ["dtc", "-q", "-I", "dtb", "-O", "dts", str(path)], text=True
    )
    keep = {
        "compatible",
        "interrupts",
        "gpa-use",
        "suspend_mode_idx",
        "pcieon_suspend_available",
        "pcieon_suspend_mode_idx",
        "wakeup_stat_offset",
        "wakeup_int_en_offset",
        "wakeup_int_en",
        "eint_wakeup_mask_offset",
        "use-pcieon-sleep",
        "samsung,pins",
        "samsung,pin-con-pdn",
        "regulator-initial-mode",
        "regulator-name",
    }
    stack, tree = [], {}
    for line in data.splitlines():
        s = line.strip()
        if s.endswith(" {"):
            stack.append(s[:-2].split()[-1].strip("/"))
            tree["/".join(stack)] = {}
        elif s == "};":
            stack.pop()
        elif stack and s.endswith(";"):
            k, _, v = s[:-1].partition(" = ")
            if k in keep:
                tree["/".join(stack)][k] = v.strip('"').replace('", "', " ")
    check(not stack, "unbalanced DT")
    return tree


def cells(s):
    return [int(x, 0) for x in s.strip("<>").split()]


def banks(soc, arch):
    groups = []
    ctrl = body(arch, "gs201_pin_ctrl")
    for group in ("alive", "far_alive"):
        ref = body(soc, "gs201_pin_" + group)
        local = re.findall(r"\.pin_banks\s*=\s*(gs\d+_pin_" + group + r")\b", ctrl)
        check(len(local) == 1, f"unknown {group} controller")
        rows = []
        for src, macro in [(ref, "EXYNOS9"), (body(arch, local[0]), "GS(?:101)?")]:
            entries = []
            for args in re.findall(macro + r"_PIN_BANK_EINTW\(([^()]*)\)", src):
                a = [v.strip() for v in args.split(",")]
                if macro == "EXYNOS9":
                    a = a[1:]
                entries.append(
                    (a[2].strip('"'), int(a[0]), int(a[5], 0) if len(a) == 6 else None)
                )
            rows.append(entries)
        check(
            rows[0] and [r[:2] for r in rows[0]] == [r[:2] for r in rows[1]],
            f"bank mismatch {group}",
        )
        groups.append([(*r, l[2]) for r, l in zip(*rows, strict=True)])
    return groups


def wake_map(groups, stock, board, pm, irq):
    fixed = all(row[3] is not None for group in groups for row in group)
    check(
        (
            fixed
            and "bank->eint_num = bdata->eint_num;" in irq
            and ".eint_num" in irq
            and "= wake_bit," in irq
            and "bank->eint_num = eint_num;" not in irq
            or (
                not fixed
                and re.search(r"static int eint_num;", irq)
                and re.search(r"eint_num\s*=\s*eint_num\s*\+\s*bank->nr_pins;", irq)
            )
        )
        and "bit = bank->eint_num + irqd->hwirq;" in irq,
        "Linux EINT algorithm changed; review model",
    )
    widths = cells(pm["gpa-use"])
    ref = groups[0] + groups[1]
    check(len(widths) == len(ref) == 12, "expected 12 GS201 banks")
    seen = set()
    pins = []

    def spi(tree, name):
        vals = [
            cells(d["interrupts"])
            for path, d in tree.items()
            if path.split("/")[-1] in (name, name + "-gpio-bank")
        ]
        check(
            len(vals) == 1
            and len(vals[0]) == 3 * count
            and all(x == 0 for x in vals[0][::3]),
            "invalid SPI list " + name,
        )
        return vals[0][1::3]

    def labels(tree):
        return {
            d["samsung,pins"]: k.split("/")[-1]
            for k, d in tree.items()
            if "samsung,pins" in d
        }

    sl, bl = labels(stock), labels(board)
    reverse = {}
    ix = 0
    for name, count, _, _ in groups[1] + groups[0]:
        reverse[name] = ix
        ix += count
    ix = 0
    for i, (name, count, start, base) in enumerate(ref):
        check(
            start == sum(widths[:i]) and count <= widths[i],
            f"CP4A vs Google offset mismatch {name}",
        )
        a, b = spi(stock, name), spi(board, name)
        for pin in range(count):
            key = f"{name}-{pin}"
            bit = start + pin
            check(bit not in seen and 0 <= bit < 96, "invalid wake bit")
            seen.add(bit)
            pins.append(
                {
                    "pin": key,
                    "stock_label": sl.get(key, ""),
                    "board_label": bl.get(key, ""),
                    "stock_spi": a[pin],
                    "board_spi": b[pin],
                    "google_bit": bit,
                    "linux_alive_first": (ix if base is None else base) + pin,
                    "linux_far_first": (reverse[name] if base is None else base) + pin,
                }
            )
        ix += count
    return pins


def clocks(src, board):
    defs = {
        k: int(v, 16)
        for k, v in re.findall(
            r"^#define\s+(\w+)\s+(0x[\da-fA-F]+)\b", src, re.MULTILINE
        )
    }
    regs = {}
    names = {}
    for path, node in board.items():
        comp = node.get("compatible", "")
        if not comp.startswith("google,gs201-cmu-"):
            continue
        base = int(path.split("@")[-1], 16)
        name = comp.removeprefix("google,gs201-cmu-")
        names[base] = name
        info = body(src, name + "_cmu_info")
        match = re.search(r"\.clk_regs\s*=\s*(\w+)", info)
        if match:
            for field in body(src, match[1]).split(","):
                key = field.strip()
                if key:
                    check(key in defs, "unknown register " + key)
                    regs[base, defs[key]] = key
    check(regs, "no Linux CMU offsets found")
    return names, regs


def sequences(src, names, regs):
    src = src.split("#else")[0]
    totals = {}
    save = []
    for phase in ("enter", "save", "exit", "early"):
        seq = body(src, phase + "_sleep")
        ops = re.findall(
            r'PMUCAL_SEQ_DESC\(PMUCAL_(\w+),\s*"([^"]+)",\s*(0x\w+),\s*(0x\w+),', seq
        )
        check(ops and len(ops) == seq.count("PMUCAL_SEQ_DESC"), "unparsed " + phase)
        totals[phase] = dict(Counter(row[0] for row in ops))
        if phase != "save":
            continue
        for op, label, b, o in ops:
            check(
                op in {"SAVE_RESTORE", "COND_SAVE_RESTORE", "READ", "COND_READ"},
                "unknown save op",
            )
            base, off = int(b, 16), int(o, 16)
            save.append(
                {
                    "base": hex(base),
                    "offset": hex(off),
                    "action": op,
                    "google": label,
                    "linux_cmu": names.get(base, ""),
                    "linux_clk_regs": regs.get((base, off), ""),
                }
            )
    return totals, save


def audit(soc, kernel, stock, board):
    pm = stock["/exynos-pm"]
    check(
        pm["compatible"] == "samsung,exynos-pm"
        and cells(pm["suspend_mode_idx"]) == [8]
        and cells(pm["pcieon_suspend_mode_idx"]) == [13],
        "unexpected stock sleep mode",
    )
    gs = soc / "drivers"
    local = kernel / "drivers"
    pin = local / "pinctrl/samsung"
    groups = banks(
        (gs / "pinctrl/gs/pinctrl-gs201.c").read_text(),
        (pin / "pinctrl-exynos-arm64.c").read_text(),
    )
    wake = wake_map(
        groups,
        stock,
        board,
        pm,
        "\n".join(
            (pin / f).read_text()
            for f in ("pinctrl-exynos.c", "pinctrl-exynos.h", "pinctrl-samsung.c")
        ),
    )
    names, regs = clocks((local / "clk/samsung/clk-gs201.c").read_text(), board)
    totals, save = sequences(
        (gs / "soc/google/cal-if/gs201/flexpmu_cal_system_gs201.h").read_text(),
        names,
        regs,
    )

    def pdn(tree):
        return [
            {
                "group": k.split("/")[-1],
                "pins": n.get("samsung,pins", ""),
                "mode": cells(n["samsung,pin-con-pdn"])[0],
            }
            for k, n in tree.items()
            if "samsung,pin-con-pdn" in n
        ]

    rails = [
        {
            "name": n["regulator-name"],
            "initial_mode": cells(n["regulator-initial-mode"])[0],
        }
        for n in stock.values()
        if re.fullmatch(r"S2MPG1[23]_(BUCK|LDO)\w+", n.get("regulator-name", ""))
    ]
    restores = [s for s in save if s["action"].endswith("SAVE_RESTORE")]
    report = {
        "stock_pm": {k: cells(v) for k, v in pm.items() if k != "compatible"},
        "stock_pcie": {
            k: v["use-pcieon-sleep"]
            for k, v in stock.items()
            if "use-pcieon-sleep" in v
        },
        "spi_differences": sum(r["stock_spi"] != r["board_spi"] for r in wake),
        "wake_pins": len(wake),
        "bit_differences_alive_first": sum(
            r["google_bit"] != r["linux_alive_first"] for r in wake
        ),
        "bit_differences_far_first": sum(
            r["google_bit"] != r["linux_far_first"] for r in wake
        ),
        "ops": totals,
        "restore_descriptors": len(restores),
        "matched_clk_regs": sum(bool(r["linux_clk_regs"]) for r in restores),
        "matched_read_descriptors": sum(
            bool(r["linux_clk_regs"]) for r in save if r["action"].endswith("READ")
        ),
        "unmatched_by_base": dict(
            Counter(r["base"] for r in restores if not r["linux_clk_regs"])
        ),
        "pmic_modes": dict(Counter(r["initial_mode"] for r in rails)),
        "stock_pdn_groups": len(pdn(stock)),
        "board_pdn_groups": len(pdn(board)),
    }
    return report, {
        "wake": wake,
        "save": save,
        "stock-rails": rails,
        "stock-pdn": pdn(stock),
        "board-pdn": pdn(board),
    }


def compare_selectors(path, rails):
    """Report awake enable fields only. An initial mode is not a measured sleep state."""
    with path.open(newline="") as f:
        rows = list(csv.DictReader(f))
    by_name = {r["rail"]: r for r in rows}
    check(len(by_name) == len(rows) == len(rails) == 80, "expected 80 unique rails")
    values = Counter()
    for r in rails:
        pmic, rail = r["name"].lower().split("_")
        if rail[-1].isdigit():
            rail += "m" if pmic == "s2mpg12" else "s"
        row = by_name.pop(rail)
        mask = int(row["enable_mask_hex"], 0)
        bits = int(row["mode_bits_hex"], 0)
        check(0 < mask < 256 and bits & ~mask == 0, "invalid mode bits " + rail)
        unit = mask & -mask
        check(mask // unit in (1, 3), "unexpected field width " + rail)
        r["rail"] = rail
        r["awake_width"] = mask.bit_count()
        r["awake_value"] = bits // unit
        if r["initial_mode"] == 1:
            values[f"{r['awake_width']}bit_{r['awake_value']}"] += 1
    return dict(values)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    for key in ["soc", "kernel", "stock", "board", "out"]:
        parser.add_argument("--" + key, required=True, type=Path)
    parser.add_argument(
        "--selectors", type=Path, help="optional archived selector-check.csv"
    )
    a = parser.parse_args()
    result, tables = audit(a.soc, a.kernel, nodes(a.stock), nodes(a.board))
    result["board_sha256"] = hashlib.sha256(a.board.read_bytes()).hexdigest()
    if a.selectors:
        result["awake_values_for_stock_mode_1"] = compare_selectors(
            a.selectors, tables["stock-rails"]
        )
    a.out.mkdir(parents=True, exist_ok=True)
    for name, rows in tables.items():
        with (a.out / (name + ".csv")).open("w", newline="") as f:
            writer = csv.DictWriter(f, fieldnames=rows[0], lineterminator="\n")
            writer.writeheader()
            writer.writerows(rows)
    text = json.dumps(result, indent=2, sort_keys=True)
    (a.out / "audit.json").write_text(text + "\n")
    print(text)


if __name__ == "__main__":
    main()
