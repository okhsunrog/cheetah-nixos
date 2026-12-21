#!/usr/bin/env -S uv run --no-project --script
"""Check GS201 regulator descriptors offline against Google's matching tables.

Pass the local kernel root and a directory with s2mpg{12,13}-regulator.c
and s2mpg{12,13}-register.h. No device, compiler or network required.
This is a source consistency check for these driver macros, not a C parser.
"""

import argparse
import csv
import re
from dataclasses import asdict, dataclass
from pathlib import Path


@dataclass(frozen=True)
class Rail:
    control: int
    enable_mask: int
    selector: int
    levels: int
    minimum_uv: int
    step_uv: int


def bits(high, low=None):
    high = int(high)
    low = high if low is None else int(low)
    if not 0 <= low <= high < 8:
        raise ValueError(f"invalid bit range {high}, {low}")
    return (2 << high) - (1 << low)


def mask(expr):
    return bits(*re.findall(r"\d+", expr))


def insert(table, name, rail):
    if name in table:
        raise ValueError(f"duplicate regulator {name}")
    table[name] = rail


def source(path):
    return re.sub(r"/\*.*?\*/|//[^\n]*", "", path.read_text(), flags=re.DOTALL)


def vendor(directory, chip):
    hdr = source(directory / f"s2mpg{chip}-register.h")
    driver = source(directory / f"s2mpg{chip}-regulator.c")
    registers = {
        k: int(v, 16)
        for k, v in re.findall(rf"S2MPG{chip}_PM_(\w+)\s*=\s*(0x[\da-fA-F]+)", hdr)
    }
    groups = {
        k: int(v)
        for k, v in re.findall(
            rf"#define\s+S2MPG{chip}_REG_((?:STEP|MIN)\d+)\s+(\d+)", hdr
        )
    }
    table = {}
    pattern = (
        r'REG_DESC\("((?:BUCK|LDO)\w+)",\s*[^,]+,\s*(\d+),\s*_REG\(_(\w+)\),'
        r"\s*_N_VOLTAGES\((\d+)\),\s*_REG\(_(\w+)\),\s*_MASK\(([_\d]+)\)"
    )
    for name, g, out, n, ctrl, enable in re.findall(pattern, driver):
        insert(
            table,
            name.lower(),
            Rail(
                registers[ctrl],
                mask(enable),
                registers[out],
                int(n),
                groups["MIN" + g],
                groups["STEP" + g],
            ),
        )
    return table


def registers(hdr, chip):
    seq = hdr.split(f"enum s2mpg{chip}_pmic_reg {{", 1)[1].split("};", 1)[0]
    table = {}
    current = -1
    for item in seq.strip().rstrip(",").split(","):
        m = re.fullmatch(
            rf"S2MPG{chip}_PMIC_(\w+)(?:\s*=\s*(0x[\da-f]+|\d+))?", item.strip()
        )
        if not m:
            raise ValueError(f"unknown PMIC register expression {item}")
        current = int(m[2], 0) if m[2] else current + 1
        table[m[1]] = current
    return table


def linux(kernel, chip):
    driver = source(kernel / "drivers/regulator/s2mps11.c")
    hdr = source(kernel / f"include/linux/mfd/samsung/s2mpg{chip}.h")
    reg = registers(hdr, chip)
    groups = {
        k: int(v)
        for k, v in re.findall(
            rf"#define\s+S2MPG{chip}_LDO_((?:STEP|MIN)_G\d+)\s+(\d+)", hdr
        )
    }
    desc = driver.split(
        f"static const struct regulator_desc s2mpg{chip}_regulators[] = {{", 1
    )[1]
    desc = desc.split("\n};", 1)[0]
    macro = driver.split(f"#define regulator_desc_s2mpg{chip}_ldo(", 1)[1].split(
        "\n}", 1
    )[0]
    if ".enable_val" in macro:
        raise ValueError(
            f"S2MPG{chip} explicit enable_val breaks nonzero mode readback"
        )
    ops = driver.split("struct regulator_ops gs201_buck_ops = {", 1)[1].split("};", 1)[
        0
    ]
    if set(re.findall(r"\.(\w+)\s*=", ops)) != {
        "list_voltage",
        "is_enabled",
        "get_voltage_sel",
    }:
        raise ValueError("unexpected buck operations")
    table = {}
    for line in desc.splitlines():
        if not line.strip().startswith(f"regulator_desc_s2mpg{chip}_ldo"):
            continue
        args = line.split("(", 1)[1].rstrip(",")[:-1]
        params = args[: args.rindex(", ", 0, args.index("(", 1))].split(", ")
        enable = mask(args[len(", ".join(params)) + 2 :])
        if chip == 12:
            index, g, n, sel, ctrl = params
            suffix = "m"
        else:
            index, g = params[:2]
            suffix = "s"
            sel = f"L{index}S_CTRL"
            n, ctrl = ("64", sel) if "_own(" in line else params[2:]
        insert(
            table,
            f"ldo{index}{suffix}",
            Rail(
                reg[ctrl],
                enable,
                reg[sel],
                int(n),
                groups["MIN_G" + g],
                groups["STEP_G" + g],
            ),
        )
    buck = (
        rf'GS201_BUCK\("(\w+)",\s*S2MPG{chip}_(\w+),\s*(\d+),\s*(\d+),\s*(\d+),'
        rf"\s*S2MPG{chip}_PMIC_(\w+),\s*((?:BIT|GENMASK)\([0-9, ]+\)),\s*S2MPG{chip}_PMIC_(\w+)\)"
    )
    for name, ident, uv, step, n, ctrl, enable, sel in re.findall(buck, desc):
        if ident != re.sub(r"(?<=\d)[ms]$", "", name).upper():
            raise ValueError(f"{name} has unexpected ID {ident}")
        insert(
            table,
            name,
            Rail(reg[ctrl], mask(enable), reg[sel], int(n), int(uv), int(step)),
        )
    if chip == 13:
        fields = dict(re.findall(r"\.(\w+)\s*=\s*([^\n]+),", desc))
        if fields["ops"] != "&gs201_buck_ops" or fields["name"] != '"bucka"':
            raise ValueError("unexpected BUCKA definition")
        insert(
            table,
            "bucka",
            Rail(
                reg[fields["enable_reg"].removeprefix("S2MPG13_PMIC_")],
                mask(fields["enable_mask"]),
                reg[fields["vsel_reg"].removeprefix("S2MPG13_PMIC_")],
                int(fields["n_voltages"]),
                int(fields["min_uV"]),
                int(fields["uV_step"]),
            ),
        )
    return table


def check_access(kernel, chip, rails):
    """Check the ACPM permissions as well as the regulator operations."""
    hdr = source(kernel / f"include/linux/mfd/samsung/s2mpg{chip}.h")
    reg = registers(hdr, chip)
    acpm = source(kernel / "drivers/mfd/sec-acpm.c")
    prefix = f"s2mpg{chip}_pmic_"
    config = acpm.split(f"s2mpg{chip}_regmap_config_pmic = {{", 1)[1].split("};", 1)[0]

    def allowed(op):
        tag = prefix + op
        if not re.search(rf"\.{op}_table\s*=\s*&{tag}_table,", config):
            raise ValueError(f"{tag} table disconnected")
        table = acpm.split(tag + "_table = {", 1)[1].split("};", 1)[0]
        if not re.search(rf"\.yes_ranges\s*=\s*{tag}_registers,", table):
            raise ValueError(f"{tag} ranges disconnected")
        block = acpm.split(tag + "_registers[] = {", 1)[1].split("};", 1)[0]
        spans = re.findall(
            rf"regmap_reg_range\(S2MPG{chip}_PMIC_(\w+),\s*S2MPG{chip}_PMIC_(\w+)\)",
            block,
        )
        if not spans or len(spans) != block.count("regmap_reg_range("):
            raise ValueError(f"unrecognised {tag} permissions")
        return {i for start, end in spans for i in range(reg[start], reg[end] + 1)}

    buck = {
        i
        for k, v in rails.items()
        if k.startswith("buck")
        for i in (v.control, v.selector)
    }
    if buck & allowed("wr"):
        raise ValueError(f"firmware-owned converter writable via S2MPG{chip}")
    if chip == 13:
        readable = allowed("rd")
        if buck - readable or 0x21 in readable:
            raise ValueError("unexpected S2MPG13 buck read permissions")


def check(kernel, directory):
    rows = []
    for chip, count in [(12, 38), (13, 42)]:
        expected = vendor(directory, chip)
        found = linux(kernel, chip)
        if expected.keys() != found.keys() or len(expected) != count:
            raise ValueError(
                f"S2MPG{chip} expected {count}, parsed {len(expected)} and {len(found)}, "
                f"unmatched {expected.keys() ^ found.keys()}"
            )
        check_access(kernel, chip, found)
        for name, ref in expected.items():
            value = found[name]
            if value != ref:
                raise ValueError(f"S2MPG{chip} {name} has {value}, vendor has {ref}")
            rows.append(dict(pmic=f"S2MPG{chip}", rail=name, **asdict(value)))
    return rows


if __name__ == "__main__":
    cli = argparse.ArgumentParser(description=__doc__)
    cli.add_argument("kernel", type=Path)
    cli.add_argument("reference", type=Path)
    cli.add_argument("--csv", type=Path)
    options = cli.parse_args()
    rows = check(options.kernel, options.reference)
    if options.csv:
        with options.csv.open("w", newline="") as stream:
            out = csv.DictWriter(stream, fieldnames=rows[0].keys())
            out.writeheader()
            out.writerows(rows)
    print(f"{len(rows)} GS201 regulator descriptors match the reference")
