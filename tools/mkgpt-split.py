#!/usr/bin/env python3
"""Build cheetah LUN0 GPT with userdata shrunk and a new 'linux' partition after it.

Input: the stock LUN0 head and tail dumps from tools/backup-android.sh.
Output (in OUTDIR):
  stock-head.bin   LBA 0..5 of the stock table (PMBR, header, entries)    -> rollback
  stock-tail.bin   last 5 LBAs of the stock table (entries, backup header) -> rollback
  new-head.bin     LBA 0..5, new table
  new-tail.bin     last 5 LBAs, new table
Everything except entry 31's last LBA, a new entry 32, the entry count and the CRCs stays
byte-identical; the script asserts that.
"""
import argparse, struct, uuid, zlib, os, sys

BS = 4096
LINUX_FS_TYPE = uuid.UUID('0fc63daf-8483-4772-8e79-3d69d8477de4')

ap = argparse.ArgumentParser()
ap.add_argument('backup_dir')
ap.add_argument('out_dir')
ap.add_argument('--userdata-gib', type=int, default=64)
ap.add_argument('--name', default='linux')
ap.add_argument('--guid', help='unique GUID for the new partition (default: random)')
a = ap.parse_args()

head = open(os.path.join(a.backup_dir, 'lun0-sda-head.img'), 'rb').read(6 * BS)
tail_dump = open(os.path.join(a.backup_dir, 'lun0-sda-tail.img'), 'rb').read()

def parse_hdr(b):
    assert b[:8] == b'EFI PART'
    hsz, = struct.unpack_from('<I', b, 12)
    return dict(hsz=hsz, crc=struct.unpack_from('<I', b, 16)[0],
                my=struct.unpack_from('<Q', b, 24)[0], alt=struct.unpack_from('<Q', b, 32)[0],
                first=struct.unpack_from('<Q', b, 40)[0], last=struct.unpack_from('<Q', b, 48)[0],
                el=struct.unpack_from('<Q', b, 72)[0], n=struct.unpack_from('<I', b, 80)[0],
                es=struct.unpack_from('<I', b, 84)[0], ecrc=struct.unpack_from('<I', b, 88)[0])

def hdr_crc(b, hsz):
    h = bytearray(b[:hsz]); h[16:20] = b'\0' * 4
    return zlib.crc32(h)

P = parse_hdr(head[BS:2 * BS])
assert hdr_crc(head[BS:2 * BS], P['hsz']) == P['crc'], 'stock primary header crc'
assert P['my'] == 1 and P['el'] == 2 and P['es'] == 128 and P['first'] == 6
ent_cap = (P['first'] - P['el']) * BS // P['es']
ents = bytearray(head[2 * BS: 2 * BS + ent_cap * P['es']])
assert zlib.crc32(ents[:P['n'] * P['es']]) == P['ecrc'], 'stock entries crc'

last_lba = P['alt']
tail_blocks = last_lba - (P['last'] + 1) + 1          # backup entries + backup header
assert tail_blocks == 5, tail_blocks
stock_tail = tail_dump[-tail_blocks * BS:]
B = parse_hdr(stock_tail[-BS:])
assert hdr_crc(stock_tail[-BS:], B['hsz']) == B['crc'] and B['my'] == last_lba and B['el'] == P['last'] + 1
assert stock_tail[:ent_cap * P['es']] == bytes(ents), 'backup entries differ from primary'

def entry(k):
    e = ents[k * 128:(k + 1) * 128]
    return dict(type=uuid.UUID(bytes_le=bytes(e[0:16])), guid=uuid.UUID(bytes_le=bytes(e[16:32])),
                start=struct.unpack_from('<Q', e, 32)[0], end=struct.unpack_from('<Q', e, 40)[0],
                attr=struct.unpack_from('<Q', e, 48)[0], name=e[56:128].decode('utf-16le').rstrip('\0'))

n = P['n']
ud = entry(n - 1)
assert ud['name'] == 'userdata' and ud['end'] == P['last'], ud
assert all(entry(k)['name'] != a.name for k in range(n))
assert ents[n * 128:(n + 1) * 128] == bytes(128), 'slot for the new entry is not empty'

ud_end = ud['start'] + a.userdata_gib * 2**30 // BS - 1
lx_start = (ud_end + 1 + 255) // 256 * 256            # 1 MiB aligned
lx_end = P['last']
assert lx_start < lx_end

new = bytearray(ents)
struct.pack_into('<Q', new, (n - 1) * 128 + 40, ud_end)
guid = uuid.UUID(a.guid) if a.guid else uuid.uuid4()
e = bytearray(128)
e[0:16] = LINUX_FS_TYPE.bytes_le
e[16:32] = guid.bytes_le
struct.pack_into('<QQQ', e, 32, lx_start, lx_end, 0)
nm = a.name.encode('utf-16le'); assert len(nm) <= 72
e[56:56 + len(nm)] = nm
new[n * 128:(n + 1) * 128] = e
n2 = n + 1
ecrc = zlib.crc32(new[:n2 * 128])

def build_hdr(stock_hdr_block, is_primary):
    h = bytearray(stock_hdr_block)
    struct.pack_into('<I', h, 80, n2)
    struct.pack_into('<I', h, 88, ecrc)
    struct.pack_into('<I', h, 16, 0)
    struct.pack_into('<I', h, 16, zlib.crc32(h[:P['hsz']]))
    return bytes(h)

new_head = head[:BS] + build_hdr(head[BS:2 * BS], True) + bytes(new)
new_tail = bytes(new) + build_hdr(stock_tail[-BS:], False)
assert len(new_head) == 6 * BS and len(new_tail) == 5 * BS

# Self-check: what changed vs stock.
def diff_ranges(x, y):
    out, i = [], 0
    while i < len(x):
        if x[i] != y[i]:
            j = i
            while j < len(x) and x[j] != y[j]: j += 1
            out.append((i, j)); i = j
        else: i += 1
    return out
allowed_head = [(BS + 16, BS + 20), (BS + 80, BS + 84), (BS + 88, BS + 92),
                (2 * BS + (n - 1) * 128 + 40, 2 * BS + (n - 1) * 128 + 48),
                (2 * BS + n * 128, 2 * BS + (n + 1) * 128)]
for s, t in diff_ranges(head, new_head):
    assert any(s >= x and t <= y for x, y in allowed_head), f'unexpected change at {s:#x}..{t:#x}'

os.makedirs(a.out_dir, exist_ok=True)
for name, data in [('stock-head.bin', head), ('stock-tail.bin', stock_tail),
                   ('new-head.bin', new_head), ('new-tail.bin', new_tail)]:
    open(os.path.join(a.out_dir, name), 'wb').write(data)

gib = lambda s, t: (t - s + 1) * BS / 2**30
print(f'LUN0 last LBA {last_lba}, usable {P["first"]}..{P["last"]}, entries {n} -> {n2} (capacity {ent_cap})')
print(f'userdata: {ud["start"]}..{ud["end"]} ({gib(ud["start"], ud["end"]):.2f} GiB) -> {ud["start"]}..{ud_end} ({gib(ud["start"], ud_end):.2f} GiB)')
print(f'{a.name}: {lx_start}..{lx_end} ({gib(lx_start, lx_end):.2f} GiB), type {LINUX_FS_TYPE}, guid {guid}')
print(f'gap between: {lx_start - ud_end - 1} blocks')
print(f'write: new-head.bin at LBA 0 (6 blocks), new-tail.bin at LBA {last_lba - 4} (5 blocks)')
