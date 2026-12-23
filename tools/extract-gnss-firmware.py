#!/usr/bin/env python3
"""The GNSS receiver's two firmware files, from the phone's own vendor image.

usage: extract-gnss-firmware.py VENDOR_IMG OUTDIR   (needs debugfs of e2fsprogs in PATH)

SensorHub.patch is a file of the image. The ESW patch is inside /vendor/bin/hw/gpsd: for each chip
revision its .data has a record {u32 segments, pad, u64 table, u64 version string}, and the table
entries are {u32 chip address, pad, u64 data, u32 size, pad}. Output, for cheetah-gnssd:
'BCMGLLP1' | u16 length | version | u32 n | n x (u32 address | u32 size | data).
"""
import pathlib
import struct
import subprocess
import sys

CHIP = b"4776_A0"


def dump(image, path, out):
    subprocess.run(["debugfs", "-R", f"dump {path} {out}", image], check=True, stderr=subprocess.DEVNULL)
    return out.read_bytes()


def esw(elf):
    phoff, = struct.unpack_from("<Q", elf, 0x20)
    size, count = struct.unpack_from("<HH", elf, 0x36)
    loads = [struct.unpack_from("<IIQQQQ", elf, phoff + i * size) for i in range(count)]
    loads = [(off, va, n) for kind, _, off, va, _, n in loads if kind == 1]
    offset = lambda va: next(va - v + o for o, v, n in loads if v <= va < v + n)
    address = lambda at: next(at - o + v for o, v, n in loads if o <= at < o + n)
    start = elf.index(b":" + CHIP + b"@")
    start = elf.rindex(b"\0", 0, start) + 1
    version = elf[start:elf.index(b"\0", start)]
    record = elf.index(struct.pack("<Q", address(start))) - 16
    n, table = struct.unpack_from("<IxxxxQ", elf, record)
    assert 0 < n < 16
    out = [b"BCMGLLP1", struct.pack("<H", len(version)), version, struct.pack("<I", n)]
    for i in range(n):
        chip, data, length = struct.unpack_from("<IxxxxQI", elf, offset(table) + i * 24)
        at = offset(data)
        out += [struct.pack("<II", chip, length), elf[at:at + length]]
    return b"".join(out)


image, target = sys.argv[1], pathlib.Path(sys.argv[2]) / "brcm/bcm4776"
target.mkdir(parents=True, exist_ok=True)
assert b"<AsicVersion=0x00" + CHIP.replace(b"_", b"") in dump(image, "/firmware/SensorHub.patch", target / "SensorHub.patch")
gpsd = target / "gpsd.tmp"
patch = esw(dump(image, "/bin/hw/gpsd", gpsd))
gpsd.unlink()
(target / "gll-patch-4776_A0.bin").write_bytes(patch)
print(target, *(f"{f.name} {f.stat().st_size}" for f in sorted(target.iterdir())))
