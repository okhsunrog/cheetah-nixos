#!/usr/bin/env -S uv run --no-project --script
"""Replay gauge and rail samples around a simulated suspend. No devices needed."""

import contextlib
import csv
import io
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

import odpm

BEFORE = (0, 4267500)
AFTER = (-24000, 4271562)


class Windows(unittest.TestCase):
    def measure(
        self,
        elapsed,
        awake,
        before=BEFORE,
        after=AFTER,
        energy=175459445,
        faults=(0, 0),
    ):
        key = ("s2mpg13", "test")
        samples = [({key: 10}, {key[0]: 0}), ({key: energy + 10}, {key[0]: elapsed})]
        fake = [(key[0], None, [(1, key[1])])]
        out = io.StringIO()
        data = io.StringIO()
        # Two samples of high awake current must never stand in for the
        # battery draw over the long gap where the process was frozen.
        with (
            patch.object(odpm, "snapshot", side_effect=samples),
            patch.object(odpm, "meter_faults", side_effect=faults),
            patch.object(odpm, "unplugged_charge", side_effect=[before, after]),
            patch.object(odpm, "battery_sample", return_value=(4.0, -0.5)),
            patch.object(odpm, "now", side_effect=[0, 0, elapsed, elapsed]),
            patch.object(odpm.time, "monotonic", side_effect=[0, awake]),
            patch.object(odpm.time, "sleep") as pause,
            contextlib.redirect_stdout(out),
        ):
            odpm.measure(fake, 1.0, False, csv.writer(data))
        pause.assert_called_once_with(1.0)
        return out.getvalue(), list(csv.reader(io.StringIO(data.getvalue())))

    def test_real_sleep_window(self):
        text, rows = self.measure(907.369, 6.510)
        self.assertIn("Suspended 900.859 s", text)
        self.assertIn("33.9 mW per 2 mAh step", text)
        self.assertNotIn("V*I", text)
        self.assertEqual(rows[0][1:5], ["907.369", "s2mpg13", "test", "193.37"])
        self.assertEqual(rows[1][1:4], ["907.369", "battery", "QH"])
        self.assertAlmostEqual(float(rows[1][4]), -406.5, delta=0.1)

    def test_awake(self):
        text, rows = self.measure(1.0, 1.0, None, None, 1000)
        self.assertIn("V*I", text)
        self.assertNotIn("QH", text)
        self.assertEqual(rows[0][4], "1.00")
        self.assertEqual(rows[1][3:5], ["V*I", "-2000.00"])

    def test_do_not_guess(self):
        for start, end in (
            (BEFORE, None),
            (None, AFTER),
            (BEFORE, BEFORE),
            (AFTER, BEFORE),
        ):
            text, rows = self.measure(907.369, 6.51, start, end)
            self.assertIn("unavailable", text)
            self.assertNotIn("V*I", text)
            self.assertEqual(len(rows), 1)

    def test_meter_reset(self):
        for energy, faults in ((-10, (0, 0)), (100, (0, 1)), (100, (None, None))):
            err = io.StringIO()
            with contextlib.redirect_stderr(err):
                text, rows = self.measure(9000, 1, energy=energy, faults=faults)
            self.assertIn("ODPM totals omitted", err.getvalue())
            self.assertNotIn("sum all rails", text)
            self.assertEqual(len(rows), 1)
            self.assertEqual(rows[0][3], "QH")

    def test_stats(self):
        with tempfile.TemporaryDirectory() as d, patch.object(odpm, "ROOT", Path(d)):
            meters = [("s2mpg13", None, [])]
            stats = Path(d) / "sys/kernel/debug/s2mpg13-meter/stats"
            stats.parent.mkdir(parents=True)
            self.assertIsNone(odpm.meter_faults(meters))
            stats.write_text(
                "short_windows: 0\nresets: 1\ndropped_windows: 2\nreconfigs: 3\n"
            )
            self.assertEqual(
                odpm.meter_faults(meters)["s2mpg13"]["dropped_windows"], "2"
            )

    def test_gauge_requires_both_chargers_off(self):
        with tempfile.TemporaryDirectory() as d:
            base = Path(d)
            battery = base / "max170xx_battery"
            battery.mkdir()
            (battery / "charge_counter").write_text(str(AFTER[0]))
            (battery / "voltage_now").write_text(str(AFTER[1]))
            with patch.object(odpm, "BATTERY", battery):
                for name in ("max77759-charger", "pca9468-charger"):
                    self.assertIsNone(odpm.unplugged_charge())
                    (base / name).mkdir()
                    flag = base / name / "online"
                    flag.write_text("1")
                    self.assertIsNone(odpm.unplugged_charge())
                    flag.write_text("0")
                self.assertEqual(odpm.unplugged_charge(), AFTER)
                (battery / "voltage_now").write_text("0")
                self.assertIsNone(odpm.unplugged_charge())


if __name__ == "__main__":
    unittest.main()
