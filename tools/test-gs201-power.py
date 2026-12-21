#!/usr/bin/env -S uv run --no-project --script
"""Offline regressions for the GS201 power inventory.

Usage: uv run --no-project tools/test-gs201-power.py REFERENCE LIVE_DTB
REFERENCE contains the four Google PMIC files used by check-gs201-regulators
and flexpmu_cal_local_gs201.h. The device is never opened.
"""

import re
import runpy
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

tools = Path(__file__).resolve().parent
checks = runpy.run_path(str(tools / "check-gs201-regulators.py"))
g = runpy.run_path(str(tools / "gs201-power-inventory.py"))
kernel = tools.parent / "kernel/src-7.3.8"


class Inventory(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.stock = g["tree"](tools.parent / "reference/stock-cp4a/live.dtb")
        cls.live = g["tree"](live_dtb)
        cls.cal = g["cal_tables"](base / "flexpmu_cal_local_gs201.h")

    def test_actual(self):
        p, e = g["graph"](self.stock, self.live, self.cal)
        self.assertEqual(len(p), 22)
        self.assertEqual(len(e), 101)
        self.assertEqual(
            {(q["domain"], q["parent"]) for q in p if q["parent"]},
            {
                ("pd-embedded_g3d", "pd-g3d"),
                ("pd-ipp", "pd-pdp"),
                ("pd-dpu", "pd-disp"),
                ("pd-dns", "pd-itp"),
            },
        )
        self.assertEqual(sum(r["kind"] == "debug" for r in e), 22)
        self.assertEqual(sum(r["kind"] == "device" for r in e), 75)
        self.assertEqual(len(list(g["restore_inventory"](p, self.cal))), 758)
        self.assertTrue(
            any(
                x["domain"] == "pd-dpu"
                and x["live_enabled"] == "/soc@0/display-controller@1c240000"
                for x in e
            )
        )

    def test_standby_meter_map(self):
        # Apply the overlays on a skeleton board. Never copy a live FDT
        # or its identifying properties into an overlay fixture.
        overlay = tools.parent / "nix/overlays"
        with tempfile.TemporaryDirectory() as work:
            folder = Path(work)
            board = folder / "base.dts"
            board.write_text(
                "/dts-v1/; / { firmware { power-management { pmic-1 {}; pmic-2 {}; }; }; };"
            )
            root = folder / "base.dtb"

            def compile_blob(src, dest):
                subprocess.run(
                    ["dtc", "-q", "-@", "-I", "dts", "-O", "dtb", "-o", dest, src],
                    check=True,
                )

            compile_blob(board, root)
            maps = []
            for name in ("odpm", "standby-bucks-odpm"):
                blob = folder / (name + ".dtbo")
                out = folder / (name + ".dtb")
                compile_blob(overlay / (name + ".dtso"), blob)
                subprocess.run(["fdtoverlay", "-i", root, "-o", out, blob], check=True)
                maps.append(
                    subprocess.check_output(
                        ["dtc", "-q", "-I", "dtb", "-O", "dts", out], text=True
                    )
                )
                root = out

        def channels(dts):
            ch = {}
            chip = None
            for line in dts.splitlines():
                line = line.strip()
                if line.startswith("pmic-"):
                    chip = "s2mpg12" if line.startswith("pmic-1 ") else "s2mpg13"
                if line.startswith("channel@"):
                    key = (chip, int(line.split("@")[1].split()[0], 16))
                    ch[key] = {}
                if line.startswith("label = "):
                    ch[key]["name"] = line.split('"')[1]
                if line.startswith("samsung,source = "):
                    ch[key]["mux"] = int(line.split("<")[1].split(">")[0], 0)
            return ch

        stripped = [
            re.sub(r"(?m)^[ \t]*(?:label|samsung,source) = .*?;$", "", s) for s in maps
        ]
        self.assertEqual(stripped[0], stripped[1])
        old, new = map(channels, maps)
        self.assertEqual(len(old), 24)
        self.assertEqual(old.keys(), new.keys())
        self.assertEqual(sum(new[k] != old[k] for k in old), 10)
        for selection in (old, new):
            self.assertEqual(len({t["name"] for t in selection.values()}), 24)
            for chip in ("s2mpg12", "s2mpg13"):
                self.assertEqual(
                    len({v["mux"] for (c, _), v in selection.items() if c == chip}), 12
                )

        converters = {
            v["regulator-name"]: v["schematic-name"]
            for v in self.stock.values()
            if re.fullmatch(
                r"S2MPG1[23]_BUCK(?:[0-9]+|[ACD]|BOOST)", v.get("regulator-name", "")
            )
        }
        self.assertEqual(len(converters), 24)
        covered = set()
        for (chip, _), rail in (*old.items(), *new.items()):
            num = rail["mux"]
            if num > 16:
                continue
            suffix = {11: "D", 12: "A", 13: "C", 16: "BOOST"}.get(num, str(num))
            reg = chip.upper() + "_BUCK" + suffix
            self.assertEqual(converters[reg], rail["name"])
            covered.add(reg)
        self.assertEqual(covered, set(converters))

    def test_ldo_maps(self):
        module = runpy.run_path(str(tools / "gs201-ldo-odpm.py"))
        assign = module["assignments"]
        labels = {
            "L15M_VDD_SLC_M",
            "L2S_PLL_MIPI_UFS",
            "L7S_SENSORS",
            "L9S_GNSS_CORE",
            "L14S_ALIVE",
        }
        for group in range(1, 4):
            rows = assign(self.stock, group)
            self.assertEqual(len(rows), 17)
            self.assertEqual(len({(c, k) for c, k, _, _ in rows}), 17)
            for chip, channel, mux, label in rows:
                self.assertIn(
                    channel, range(3, 12) if chip == 1 else (2, 4, 5, 6, 7, 9, 10, 11)
                )
                self.assertGreaterEqual(mux, 0x21)
                self.assertLessEqual(mux, 0x3C)
                self.assertTrue(
                    label.startswith(f"L{mux - 0x20}{'M' if chip == 1 else 'S'}_")
                )
                self.assertNotIn(label, labels)
                labels.add(label)
            subprocess.run(
                ["dtc", "-q", "-@", "-I", "dts", "-O", "dtb", "-o", "-", "-"],
                check=True,
                input=module["render"](rows).encode(),
                stdout=subprocess.DEVNULL,
            )
        self.assertEqual(len(labels), 56)
        with self.assertRaises(ValueError):
            assign(self.stock, 4)
        with self.assertRaises(ValueError):
            assign({}, 1)

    def test_changed_control(self):
        bad = self.cal.copy()
        bad["dpu_on"] = []
        with self.assertRaisesRegex(ValueError, "control address"):
            g["graph"](self.stock, self.live, bad)

    def test_loop(self):
        bad = self.stock.copy()
        p = next(x for x in bad if x.startswith("/pd-disp@"))
        bad[p] = dict(bad[p], **{"power-domains": "<0x21>"})
        with self.assertRaisesRegex(ValueError, "cycle"):
            g["graph"](bad, self.live, {})

    def test_unresolved(self):
        bad = self.stock.copy()
        bad["/invalid"] = {"power-domains": "<0xdead>"}
        with self.assertRaisesRegex(ValueError, "unknown provider"):
            g["graph"](bad, self.live, {})

    def test_tables(self):
        self.assertEqual(len(checks["check"](kernel, base)), 80)

    def mutate(self, file, old, new):
        with tempfile.TemporaryDirectory() as d:
            for f in [
                "drivers/mfd/sec-acpm.c",
                "drivers/regulator/s2mps11.c",
                "include/linux/mfd/samsung/s2mpg12.h",
                "include/linux/mfd/samsung/s2mpg13.h",
            ]:
                p = Path(d) / f
                p.parent.mkdir(parents=True, exist_ok=True)
                s = (kernel / f).read_text()
                if file in f:
                    self.assertIn(old, s)
                    s = s.replace(old, new, 1)
                p.write_text(s)
            with self.assertRaises(ValueError):
                checks["check"](Path(d), base)

    def test_addr(self):
        self.mutate("s2mpg13.h", "B1S_CTRL = 0x0f", "B1S_CTRL = 0x10")

    def test_mask(self):
        self.mutate("s2mps11.c", "L26M_CTRL, GENMASK(7, 6)", "L26M_CTRL, BIT(7)")

    def test_write(self):
        self.mutate(
            "s2mps11.c", "gs201_buck_ops = {", "gs201_buck_ops = {\n .enable = invalid,"
        )

    def test_step(self):
        self.mutate(
            "s2mps11.c",
            '"buck1m", S2MPG12_BUCK1, 200000, 6250',
            '"buck1m", S2MPG12_BUCK1, 200000, 12500',
        )

    def test_buck_write_range(self):
        self.mutate(
            "sec-acpm.c",
            "S2MPG12_PMIC_L1M_CTRL, S2MPG12_PMIC_LDO_CTRL2",
            "S2MPG12_PMIC_B1M_CTRL, S2MPG12_PMIC_LDO_CTRL2",
        )

    def test_volt(self):
        self.mutate(
            "s2mps11.c",
            '"buck1m", S2MPG12_BUCK1, 200000',
            '"buck1m", S2MPG12_BUCK1, 220000',
        )


if __name__ == "__main__":
    if len(sys.argv) < 3:
        sys.exit(__doc__)
    base = Path(sys.argv.pop(1))
    live_dtb = Path(sys.argv.pop(1))
    unittest.main()
