#!/usr/bin/env -S uv run --no-project --script
"""Run the actual Cheetah USB PM helpers on a host with mock hardware."""

import argparse
import os
import subprocess
import tempfile
from pathlib import Path


def test_observer(root):
    """Use a fake sysfs. Unrelated power sources must not mask a live port."""
    devices = root / "bus/platform/devices"
    usb = devices / "11210000.usb"
    clock = devices / "11000000.clock-controller"
    udc = root / "class/udc/11210000.usb"
    port = root / "class/typec/port0"
    partner = port.with_name("port0-partner")
    role = root / "class/usb_role/11210000.usb-role-switch/role"
    chg = root / "class/power_supply/max77759-charger/online"
    script = Path(__file__).with_name("gs201-usb-state.sh")

    def put(path, value):
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(f"{value}\n")

    def run(state, rc=0):
        result = subprocess.run(
            ["bash", script, state],
            check=False,
            env={**os.environ, "SYSROOT": str(root)},
            capture_output=True,
            text=True,
        )
        assert result.returncode == rc, (result.stdout, result.stderr)

    put(devices / "1c240000.display-controller/panel_asleep", 0)
    put(udc / "current_speed", "UNKNOWN")
    put(udc / "state", "not attached")
    put(role, "none")
    put(chg, 0)
    for node in (usb, clock):
        put(node / "power/control", "auto")
        put(node / "power/runtime_status", "suspended")
    for rail in ("pll", "vdd"):
        put(clock / f"of_node/{rail}-supply", 1)
    rails = {}
    for n in range(7, 11):
        r = root / f"class/regulator/regulator.{42 - n}"
        rails[n] = r
        put(r / "name", f"ldo{n}m")
        put(r / "num_users", 0)
        put(r / "state", "disabled")
        put(r / "microvolts", 750000)
    run("detached")
    put(rails[7] / "state", "enabled")
    run("detached", 1)
    put(rails[7] / "state", "disabled")
    put(clock / "power/runtime_status", "active")
    run("detached", 1)
    put(usb / "power/runtime_status", "active")
    put(udc / "current_speed", "super-speed-plus")
    put(udc / "state", "configured")
    put(role, "device")
    put(chg, 1)
    put(port / "orientation", "reverse")
    put(port / "power_role", "source [sink]")
    put(port / "data_role", "host [device]")
    partner.mkdir()
    for rail in rails.values():
        put(rail / "state", "enabled")
        put(rail / "num_users", 1)
    run("configured")
    run("super-speed-plus")
    run("high-speed", 1)
    put(rails[9] / "num_users", 0)
    run("configured", 1)
    run("report")
    print(
        "PASS: live observer accepts valid states and flags residual power or missing votes"
    )


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("kernel", type=Path)
    parser.add_argument("--dtb", type=Path, help="check the compiled Cheetah board")
    parser.add_argument("--sanitize", action="store_true")
    parser.add_argument(
        "--hsi0", action="store_true", help="require the managed HSI0 clock island"
    )
    args = parser.parse_args()
    k = args.kernel.resolve()
    sources = []
    for path, first, last in (
        (
            "regulator/s2mps11.c",
            "static unsigned int s2mpg12_ldo_map_mode(",
            "static const struct regulator_ops s2mpg12_ldo_ops",
        ),
        (
            "phy/samsung/phy-exynos5-usbdrd.c",
            "static int gs201_check_isolation(",
            "static int exynos5_usbdrd_gs101_phy_init(",
        ),
        (
            "usb/dwc3/drd.c",
            "static void dwc3_role_pm_put(",
            "static enum usb_role dwc3_usb_role_switch_get(",
        ),
    ):
        src = (k / "drivers" / path).read_text()
        start = src.index(first)
        sources.append(src[start : src.index(last, start)])
    with tempfile.TemporaryDirectory() as work:
        d = Path(work)
        test_observer(d / "fixture")
        (d / "usb-kernel.inc").write_text("\n".join(sources))
        flags = ["-std=gnu11", "-Wall", "-Wextra", "-Werror", "-O2"]
        if "s2mpg12_ldo_disable(" in sources[0]:
            flags.append("-DTEST_HSI0_LDO")
        if args.sanitize:
            flags += ["-fsanitize=address,undefined", "-fno-omit-frame-pointer"]

        def run_fixture(name):
            subprocess.run(
                [
                    os.environ.get("CC", "cc"),
                    *flags,
                    "-idirafter",
                    k / "include",
                    "-I",
                    d,
                    Path(__file__).with_name(f"gs201-{name}-test.c"),
                    "-o",
                    d / name,
                ],
                check=True,
            )
            subprocess.run([d / name], check=True)

        run_fixture("usb")
        if args.hsi0:
            src = (k / "drivers/clk/samsung/clk-gs201-hsi0.c").read_text()
            body = src[
                src.index("#define HSI0_CFG") : src.index(
                    "static int gs201_hsi0_sleep("
                )
            ]
            (d / "hsi0-kernel.inc").write_text(body)
            run_fixture("hsi0")
    if args.dtb:

        def prop(node, key, kind="s"):
            return subprocess.check_output(
                ["fdtget", "-t", kind, args.dtb, node, key], text=True
            ).strip()

        usb = "/soc@0/usb@11210000"
        phy = "/soc@0/phy@11200000"
        pmic = "/firmware/power-management/pmic-1/regulators"
        assert prop(usb, "compatible") == "google,gs201-dwc3 snps,dwc3"
        assert prop(usb, "role-switch-default-mode") == "peripheral"
        assert prop(usb, "usb-role-switch", "x") == ""
        assert prop(phy, "orientation-switch", "x") == ""
        handles = set()
        for n, mode, supplies in (
            (8, 1, ("pll", "dvdd-usb20", "vdda-usbdp")),
            (9, 3, ("vddh-usb20", "vddh-usbdp")),
            (10, 3, ("vdd33-usb20",)),
        ):
            node = f"{pmic}/ldo{n}m"
            ph = prop(node, "phandle", "x")
            assert int(ph, 16) and ph not in handles
            handles.add(ph)
            assert int(prop(node, "regulator-initial-mode", "u")) == mode
            for supply in supplies:
                assert prop(phy, f"{supply}-supply", "x") == ph, supply
        print(
            "PASS: external role switch, orientation, six PHY inputs and three LDO modes"
        )
        if args.hsi0:
            cmu = "/soc@0/clock-controller@11000000"
            vdd = f"{pmic}/ldo7m-hsi0"
            assert prop(cmu, "vdd-supply", "x") == prop(vdd, "phandle", "x")
            assert prop(cmu, "pll-supply", "x") == prop(phy, "pll-supply", "x")
            assert prop(vdd, "phandle", "x") not in handles
            assert prop(vdd, "regulator-initial-mode", "u") == "3"
            assert prop(vdd, "regulator-boot-on", "x") == ""
            print("PASS: HSI0 VDD and PLL wiring")


if __name__ == "__main__":
    main()
