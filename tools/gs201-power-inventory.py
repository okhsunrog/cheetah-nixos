#!/usr/bin/env -S uv run --no-project --script
"""Compare Cheetah PMIC and power-domain descriptions with a captured system.

Usage: uv run --no-project tools/gs201-power-inventory.py STOCK_DTB LIVE_DTB
  REGULATOR_SUMMARY OUT_DIR [--states states.tsv]
Use the raw FDT from /sys/firmware/fdt and regulator_summary from debugfs.
The optional, tab-separated states file has one row per regulator class
device (name, state, microvolts). Additional fields are ignored.
With --stock-summary, include the consumer names from the Android capture.
The FDT can contain private boot information. Only export power fields.
"""

import argparse
import csv
import re
import subprocess
from collections import Counter
from pathlib import Path


def tree(blob):
    # dtc emits one node header or property per line. Ignore labels and
    # retain only the subset needed for this board comparison.
    text = subprocess.check_output(
        ["dtc", "-q", "-I", "dtb", "-O", "dts", str(blob)], text=True
    )
    nodes, stack = {}, []
    for line in text.splitlines():
        s = line.strip()
        if s.endswith(" {"):
            name = s[:-2].split()[-1]
            stack.append(name.strip("/"))
            nodes["/".join(stack)] = {}
        elif s == "};":
            stack.pop()
        elif stack and s.endswith(";"):
            k, _, v = s[:-1].partition(" = ")
            if k in {
                "compatible",
                "status",
                "regulator-name",
                "subsys-name",
                "schematic-name",
                "phandle",
                "power-domains",
                "need_smc",
                "reg",
                "#power-domain-cells",
                "#address-cells",
                "#size-cells",
                "ranges",
                "cal_id",
                "cmu_id",
            }:
                nodes["/".join(stack)][k] = v.strip('"')
    if stack:
        raise ValueError(f"unbalanced dtc output for {blob}")
    return nodes


def consumers(text):
    result = {}
    parent = None
    for line in text.splitlines()[2:]:
        if not line.strip():
            continue
        name = line.split()[0]
        if re.match(r"^ \S", line):
            parent = name
            result[parent] = []
        elif parent and re.match(r"^    \S", line):
            result[parent].append(name)
    return result


def pmics(stock, live, registry, state, reference):
    for node in stock.values():
        name = node.get("regulator-name", "")
        m = re.fullmatch(r"S2MPG(12|13)_(LDO\d+|BUCK[A-Z0-9]+)", name)
        if not m:
            continue
        main = m[1] == "12"
        rail = m[2].lower()
        if rail[-1].isdigit():
            rail += "m" if main else "s"
        key = f"/firmware/power-management/pmic-{1 if main else 2}/regulators/{rail}"
        binding = live.get(key)
        dt = "absent" if binding is None else binding.get("status", "okay")
        local = (binding or {}).get("regulator-name", rail)
        if dt == "disabled":
            local = rail
        present = local in registry
        status, uv = state.get(local, ("", "")) if present else ("", "")
        yield {
            "stock": name,
            "schematic": node.get("schematic-name", ""),
            "subsystem": node.get("subsys-name", ""),
            "board_node": dt,
            "registered_as": local if present else "",
            "state": status,
            "microvolts": uv,
            "consumers": " ".join(registry.get(local, [])),
            "stock_consumers": " ".join(reference.get(name, [])),
        }


def cells(node, key):
    return [int(x, 16) for x in re.findall(r"0x[\da-fA-F]+", node.get(key, ""))]


def one(node, key, default=None):
    vals = cells(node, key)
    if not vals:
        return default
    if len(vals) != 1:
        raise ValueError(f"{key} should contain a single cell")
    return vals[0]


def present(nodes, path):
    while path:
        if nodes[path].get("status", "okay") not in ("okay", "ok"):
            return False
        path = path.rpartition("/")[0]
    return True


def number(words):
    value = 0
    for word in words:
        value = (value << 32) + word
    return value


def base_address(nodes, path):
    # Compare first MMIO resources on simple buses only. Never match chip
    # selects or I2C addresses. Empty ranges and absent ranges differ.
    parent = path.rpartition("/")[0]
    count = one(nodes[parent], "#address-cells", 2)
    reg = cells(nodes[path], "reg")
    if len(reg) <= count or not 1 <= count <= 2 or not nodes[path].get("compatible"):
        return None
    addr = number(reg[:count])
    while parent:
        bus = nodes[parent]
        parent = parent.rpartition("/")[0]
        if "ranges" not in bus:
            return None
        if bus["ranges"] == "":
            continue
        child_cells = one(bus, "#address-cells", 2)
        parent_cells = one(nodes[parent], "#address-cells", 2)
        size_cells = one(bus, "#size-cells", 1)
        if not all(1 <= n <= 2 for n in (child_cells, parent_cells, size_cells)):
            return None
        width = child_cells + parent_cells + size_cells
        data = cells(bus, "ranges")
        if len(data) % width:
            return None
        for offset in range(0, len(data), width):
            row = data[offset : offset + width]
            first = number(row[:child_cells])
            if first <= addr < first + number(row[-size_cells:]):
                addr = number(row[child_cells:-size_cells]) + addr - first
                break
        else:
            return None
    return addr if addr >= 0x10000000 else None


def cal_tables(path):
    if not path:
        return {}
    # Linux branch of the vendor header. Parse constants, never run C.
    src = re.sub(r"/\*.*?\*/|//[^\n]*", "", path.read_text(), flags=re.DOTALL)
    src = src.split("#else", 1)[0]
    entries = {}
    for key, body in re.findall(
        r"struct\s+pmucal_seq\s+(\w+)\[\]\s*=\s*\{(.*?)\};", src, re.DOTALL
    ):
        if key in entries:
            raise ValueError(f"duplicate sequence {key}")
        steps = re.findall(
            r'PMUCAL_SEQ_DESC\(\s*PMUCAL_(\w+)\s*,\s*"([^"]+)"\s*,\s*'
            r"(0x[\da-fA-F]+|0)\s*,\s*(0x[\da-fA-F]+|0)\s*,",
            body,
        )
        if len(steps) != body.count("PMUCAL_SEQ_DESC("):
            raise ValueError(f"unparsed operations in {key}")
        entries[key] = [
            (op, name, int(base, 0), int(offset, 0)) for op, name, base, offset in steps
        ]
    if not entries:
        raise ValueError("no GS201 calibration tables found")
    return entries


def graph(stock, live, cal):
    def providers(nodes):
        return {
            p: n for p, n in nodes.items() if n.get("compatible") == "samsung,exynos-pd"
        }

    def short(p):
        return p.split("/")[-1].split("@")[0]

    pd = providers(stock)
    live_pd = {short(p): v for p, v in providers(live).items()}
    ids = {one(v, "phandle"): p for p, v in pd.items()}
    if (
        None in ids
        or len(ids) != len(pd)
        or any(one(n, "#power-domain-cells") != 0 for n in pd.values())
    ):
        raise ValueError("expected unique zero-cell GS201 domain providers")
    mmio = {}
    for path in live:
        addr = base_address(live, path)
        if addr:
            mmio.setdefault(addr, []).append(path)
    parents = {short(path): [] for path in pd}
    edges = []
    for path, node in stock.items():
        targets = cells(node, "power-domains")
        if not targets:
            continue
        debug = node.get("compatible") == "samsung,exynos-pd-dbg"
        kind = "child" if path in pd else ("debug" if debug else "device")
        addr = base_address(stock, path)
        for ref in targets:
            if ref not in ids:
                raise ValueError(f"unknown provider {ref:#x} in {path}")
            domain = short(ids[ref])
            if kind == "child":
                parents[short(path)].append(domain)
            candidates = mmio.get(addr, []) if kind == "device" else []
            edges.append(
                {
                    "domain": domain,
                    "kind": kind,
                    "stock_node": path,
                    "enabled": present(stock, path),
                    "compatible": node.get("compatible", "").split('"')[0],
                    "mmio": hex(addr) if addr else "",
                    "live_candidates": " ".join(candidates),
                    "live_enabled": " ".join(p for p in candidates if present(live, p)),
                }
            )

    def depth(name, seen):
        if name in seen:
            raise ValueError(f"domain cycle at {name}")
        return max((1 + depth(p, seen | {name}) for p in parents[name]), default=0)

    rows = []
    for path, node in pd.items():
        name = short(path)
        key = name.removeprefix("pd-").replace("-", "_")
        members = [e for e in edges if e["domain"] == name]
        devices = [e for e in members if e["kind"] == "device"]
        addr = base_address(stock, path)
        data = {}
        if cal:
            on = cal[key + "_on"]
            off = cal[key + "_off"]
            save = cal[key + "_save"]
            regs = [s for s in save if s[0] == "SAVE_RESTORE"]
            for seq in (on, off):
                if not any(
                    op == "WRITE" and base + offset == addr
                    for op, _, base, offset in seq
                ):
                    raise ValueError(
                        f"{name} control address differs from the vendor sequence"
                    )
            cmu = one(node, "cmu_id")
            data = {
                "save_entries": len(regs),
                "cmu_entries": sum(base == cmu for _, _, base, _ in regs),
                "other_save_bases": " ".join(
                    hex(v) for v in sorted({s[2] for s in regs} - {cmu})
                ),
                "extra_steps": " ".join(
                    sorted({op for op, *_ in save} - {"READ", "SAVE_RESTORE"})
                ),
                "on_steps": len(on),
                "off_steps": len(off),
            }
        rows.append(
            dict(
                domain=name,
                stock_status=node.get("status", "okay"),
                parent=" ".join(parents[name]),
                depth=depth(name, set()),
                secure_restore="need_smc" in node,
                pmu=hex(addr) if addr else "",
                cal_id=hex(one(node, "cal_id", 0)),
                cmu=hex(one(node, "cmu_id", 0)),
                stock_references=len(members),
                device_edges=len(devices),
                enabled_device_edges=sum(e["enabled"] for e in devices),
                debug_edges=sum(e["kind"] == "debug" for e in members),
                live_mmio_candidates=sum(bool(e["live_enabled"]) for e in devices),
                live_exynos_pd=live_pd.get(name, {}).get(
                    "status", "okay" if name in live_pd else "absent"
                ),
                **data,
            )
        )
    return rows, edges


def restore_inventory(power, cal):
    for row in power:
        name = row["domain"]
        key = name.removeprefix("pd-").replace("-", "_")
        for index, (op, register, base, offset) in enumerate(cal[key + "_save"]):
            if op == "SAVE_RESTORE":
                yield {
                    "domain": name,
                    "sequence_index": index,
                    "register": register,
                    "region": hex(base),
                    "offset": hex(offset),
                    "in_cmu": hex(base) == row["cmu"],
                }


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    for key in ("stock", "live", "summary", "output"):
        parser.add_argument(key, type=Path)
    parser.add_argument("--states", type=Path)
    parser.add_argument("--stock-summary", type=Path)
    parser.add_argument("--cal", type=Path, help="Google flexpmu_cal_local_gs201.h")
    args = parser.parse_args()
    stock, live = tree(args.stock), tree(args.live)
    registry = consumers(args.summary.read_text())
    state = {}
    if args.states:
        for name, enabled, uv, *_ in csv.reader(
            args.states.read_text().splitlines(), delimiter="\t"
        ):
            state[name] = enabled, uv
    reference = consumers(args.stock_summary.read_text()) if args.stock_summary else {}
    rows = list(pmics(stock, live, registry, state, reference))
    cal = cal_tables(args.cal)
    power, edges = graph(stock, live, cal)
    if (
        len({r["stock"] for r in rows}) != 80
        or len(rows) != 80
        or not power
        or not registry
    ):
        parser.error("unexpected GS201 input. Check stock DTB and regulator_summary")
    if "google,gs201-cheetah" not in live.get("", {}).get("compatible", ""):
        parser.error("this inventory expects the mainline gs201-cheetah device tree")
    if len({r["registered_as"] for r in rows if r["registered_as"]}) != sum(
        bool(r["registered_as"]) for r in rows
    ):
        parser.error("one registration matched multiple rails")
    args.output.mkdir(parents=True, exist_ok=True)
    reports = [("regulators", rows), ("domains", power), ("domain-users", edges)]
    if cal:
        reports.append(("domain-context", list(restore_inventory(power, cal))))
    for name, data in reports:
        if not data:
            parser.error(f"no {name} rows")
        with (args.output / (name + ".csv")).open("w", newline="") as stream:
            out = csv.DictWriter(stream, fieldnames=data[0].keys())
            out.writeheader()
            out.writerows(data)
    for kind in ("LDO", "BUCK"):
        group = [r for r in rows if "_" + kind in r["stock"]]
        print(
            kind,
            len(group),
            "registered",
            sum(bool(r["registered_as"]) for r in group),
            "board",
            dict(Counter(r["board_node"] for r in group)),
            "with consumers",
            sum(bool(r["consumers"]) for r in group),
        )
    print(
        "exynos-pd",
        len(power),
        "stock",
        dict(Counter(d["stock_status"] for d in power)),
        "live",
        dict(Counter(d["live_exynos_pd"] for d in power)),
    )
    dummy = registry.get("regulator-dummy", [])
    (args.output / "dummy.txt").write_text("".join(f"{key}\n" for key in dummy))
    print("dummy", *dummy)


if __name__ == "__main__":
    main()
