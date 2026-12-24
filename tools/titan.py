#!/usr/bin/env -S uv run --script
# /// script
# requires-python = ">=3.11"
# dependencies = []
# ///
"""The Titan M2's Weaver through /dev/gsc0 (kernel: CONFIG_GOOGLE_GSA_GSC), on the phone as root.

Weaver keeps a value behind a key in each of its slots. The right key reads the value; wrong keys
make the slot wait, longer each time. Android keeps the secret of its screen lock in a slot, and
writing a slot destroys what was in it: `test` wants the slots Android uses, and refuses those.

  titan.py info                          firmware version, number of slots, sizes
  titan.py timeout SLOT                  how long the slot makes a reader wait now (changes nothing)
  titan.py test SLOT --used 0,1          writes a random value to SLOT, reads it with the right and
                                         with wrong keys, waits once (a minute), overwrites it

EraseValue (method 3) answers status 1 on this chip's firmware (0.3.2), so a slot is cleared by
writing random bytes under a random key that nobody keeps.
"""

import argparse
import ctypes
import fcntl
import secrets
import struct
import sys
import time

NUGGET, WEAVER = 0x00, 0x03
GET_CONFIG, WRITE, READ, _ERASE_VALUE, _WARM_UP, GET_TIMEOUT = range(6)
REQUEST = struct.Struct("=BBHIQII")  # struct gsc_ioc_nos_call_req
NOS_CALL = 1 << 30 | REQUEST.size << 16 | ord("c") << 8 | 3
OK, WRONG_KEY, THROTTLED = range(3)


def call(app: int, method: int, args: bytes, room: int = 64) -> bytes:
    buf = ctypes.create_string_buffer(args, max(len(args), room, 1))
    req = bytearray(REQUEST.pack(app, 0, method, len(args), ctypes.addressof(buf), room, 0))
    with open("/dev/gsc0", "rb", buffering=0) as chip:
        fcntl.ioctl(chip, NOS_CALL, req)
    *_, length, status = REQUEST.unpack(req)
    if status:
        raise RuntimeError(f"the chip answered status {status:#x} to {app:#x}/{method}")
    return buf.raw[:length]


def varint(n: int) -> bytes:
    out = bytearray()
    while True:
        out.append(n & 0x7F | (0x80 if n > 0x7F else 0))
        n >>= 7
        if not n:
            return bytes(out)


def message(slot: int, *fields: bytes) -> bytes:
    """slot = 1, then the byte strings as fields 2, 3...; proto3 leaves out a zero."""
    out = b"\x08" + varint(slot) if slot else b""
    for number, value in enumerate(fields, 2):
        out += varint(number << 3 | 2) + varint(len(value)) + value
    return out


def fields(data: bytes) -> dict[int, int | bytes]:
    out, i = {}, 0

    def number() -> int:
        nonlocal i
        n = shift = 0
        while True:
            byte = data[i]
            i += 1
            n |= (byte & 0x7F) << shift
            shift += 7
            if not byte & 0x80:
                return n

    while i < len(data):
        tag = number()
        value = number()
        if tag & 7 == 2:
            value, i = data[i : i + value], i + value
        elif tag & 7:
            raise RuntimeError(f"unexpected field type {tag & 7}")
        out[tag >> 3] = value
    return out


def config() -> tuple[int, int, int]:
    f = fields(call(WEAVER, GET_CONFIG, b""))
    return f[1], f[2], f[3]


def read(slot: int, key: bytes) -> tuple[int, bytes, float]:
    """(OK, WRONG_KEY or THROTTLED; the value; seconds to wait)"""
    f = fields(call(WEAVER, READ, message(slot, key)))
    return f.get(1, OK), f.get(3, b""), f.get(4, f.get(2, 0)) / 1000


def timeout(slot: int) -> float:
    f = fields(call(WEAVER, GET_TIMEOUT, message(slot)))
    if f.get(1, 0):
        raise RuntimeError(f"no timeout for slot {slot}: status {f[1]}")
    return f.get(2, 0) / 1000


def check(what: str, good: bool, note: str = "") -> None:
    print(f"{'ok  ' if good else 'FAIL'} {what}{' (' + note + ')' if note else ''}", flush=True)
    if not good:
        raise SystemExit(1)


def test(slot: int, used: set[int]) -> None:
    slots, key_size, value_size = config()
    if slot in used or not 0 <= slot < slots:
        raise SystemExit(f"slot {slot}: used by Android, or not one of {slots}")
    wait = timeout(slot)
    if wait:
        raise SystemExit(f"slot {slot} makes readers wait {wait:.0f} s: somebody uses it")
    key, value = secrets.token_bytes(key_size), secrets.token_bytes(value_size)
    call(WEAVER, WRITE, message(slot, key, value))
    try:
        check("the right key opens it", read(slot, key)[:2] == (OK, value))
        wrong = secrets.token_bytes(key_size)
        result, got, wait = read(slot, wrong)
        check("a wrong key does not", result == WRONG_KEY and not got, f"wait {wait:.0f} s")
        result, _, wait = read(slot, wrong)
        check("the same wrong key again is not counted", result == WRONG_KEY and not wait)
        tries = 1
        while not wait and tries < 8:
            result, _, wait = read(slot, secrets.token_bytes(key_size))
            tries += 1
        check("new wrong keys make the slot wait", bool(wait), f"{wait:.0f} s after {tries}")
        result, got, _ = read(slot, key)
        check("then the right key has to wait, too", result == THROTTLED and not got)
        print(f"     waiting {wait:.0f} s", flush=True)
        time.sleep(wait + 1)
        check("and opens it after that", read(slot, key)[:2] == (OK, value))
        check("which ends the waiting", timeout(slot) == 0)
    finally:
        call(WEAVER, WRITE, message(slot, secrets.token_bytes(key_size), secrets.token_bytes(value_size)))
    result, got, _ = read(slot, key)
    check("overwritten: the old key opens nothing", result == WRONG_KEY and not got)


def main() -> None:
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    sub = p.add_subparsers(dest="command", required=True)
    sub.add_parser("info")
    sub.add_parser("timeout").add_argument("slot", type=int)
    t = sub.add_parser("test")
    t.add_argument("slot", type=int)
    t.add_argument("--used", required=True, help="slots Android uses, separated by commas; - for none")
    a = p.parse_args()
    if a.command == "info":
        print(call(NUGGET, 0, b"", 512).split(b"\0")[0].decode(errors="replace").strip())
        print("slots %d, key %d bytes, value %d bytes" % config())
    elif a.command == "timeout":
        print(f"{timeout(a.slot):.0f} s")
    else:
        test(a.slot, set() if a.used == "-" else {int(s) for s in a.used.split(",")})


if __name__ == "__main__":
    sys.exit(main())
