# /// script
# requires-python = ">=3.12"
# ///
"""Print the x86_64-built derivations an aarch64 system needs from the build machine.

The system is built on the phone (deploy.sh: --build-host), which can't build derivations whose
`system` is x86_64-linux: our cross-built kernel modules, the phone shell, pocketboot. This
lists every x86_64 derivation that an aarch64 derivation of the closure takes as an input (the
boundary), as `drv^*` installables, so deploy.sh can build them here and copy them over.

Usage: uv run tools/cross-parts.py <toplevel .drv>
"""

import json
import subprocess
import sys


def main() -> None:
    drv = sys.argv[1]
    out = subprocess.run(
        ["nix", "derivation", "show", "-r", drv],
        check=True, capture_output=True, text=True,
    ).stdout
    data = json.loads(out)
    drvs = data.get("derivations", data)  # newer nix nests them

    def path(p: str) -> str:
        return p if p.startswith("/nix/store/") else f"/nix/store/{p}"

    systems = {path(k): v.get("system") for k, v in drvs.items()}
    wanted = set()
    for name, d in drvs.items():
        if d.get("system") != "aarch64-linux":
            continue
        inputs = d.get("inputDrvs") or d.get("inputs", {}).get("drvs", {})
        for dep in inputs:
            dep = path(dep)
            if systems.get(dep) == "x86_64-linux":
                wanted.add(dep)
    for d in sorted(wanted):
        print(f"{d}^*")


if __name__ == "__main__":
    main()
