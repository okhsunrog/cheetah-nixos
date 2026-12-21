#!/usr/bin/env -S uv run --no-project --script
"""Run the Cheetah Wi-Fi disassociation logic with host-only firmware fixtures."""

import argparse
import os
import re
import subprocess
import tempfile
from pathlib import Path


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("kernel", type=Path, help="path to Cheetah kernel sources")
    parser.add_argument(
        "--sanitize", action="store_true", help="enable address and UB sanitizers"
    )
    args = parser.parse_args()
    base = args.kernel / "drivers/net/wireless/broadcom/brcm80211/brcmfmac"
    source = (base / "cfg80211.c").read_text()
    header = (base / "cfg80211.h").read_text()
    features = (base / "feature.c").read_text()

    def excerpt(text, pattern):
        match = re.search(pattern, text, re.DOTALL | re.MULTILINE)
        if not match:
            parser.error(f"unexpected brcmfmac source layout for {pattern}")
        return match[0]

    # Keep the actual firmware/version guard as well as both paths that
    # issue DISASSOC. Mock the other cfg80211 and netdev callbacks.
    chip = features[features.index("/* set chip related quirks */") :]
    chip = excerpt(chip, r"case BRCM_CC_4389_CHIP_ID:.*?\bbreak;")
    functions = [
        "brcmf_link_down",
        "brcmf_cfg80211_disconnect",
        "brcmf_is_linkdown",
        "brcmf_notify_connect_status",
        "brcmf_link_down_and_wait",
    ]
    parts = [
        "static void attach(struct brcmf_pub *drvr) {"
        + chip.split(":", 1)[1].split("break;", 1)[0]
        + "}",
        excerpt(source, r"^enum brcmf_disassoc_state \{[^}]+\};"),
        excerpt(header, r"^enum brcmf_vif_status \{[^}]+\};"),
    ]
    for name in functions:
        parts.append(
            excerpt(
                source, r"^static (?:void|bool|s32)\s+" + name + r"\([^;]+?\n\{.*?^\}"
            )
        )
    flags = [
        "-std=gnu11",
        "-O1",
        "-g",
        "-Wall",
        "-Werror",
        "-Wno-unused-variable",
        "-Wno-unused-but-set-variable",
    ]
    if args.sanitize:
        flags += ["-fsanitize=address,undefined", "-fno-omit-frame-pointer"]
    with tempfile.TemporaryDirectory(prefix="gs201-wifi-") as work:
        (Path(work) / "wireless-under-test.h").write_text("\n".join(parts) + "\n")
        exe = Path(work) / "test"
        fixture = Path(__file__).with_name("gs201-sleep-wifi.c")
        subprocess.run(
            [os.environ.get("CC", "cc"), *flags, "-I", work, fixture, "-o", exe],
            check=True,
        )
        subprocess.run([exe], check=True)


if __name__ == "__main__":
    main()
