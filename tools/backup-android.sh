#!/usr/bin/env bash
# Read-only backup of a cheetah's device-unique storage from rooted Android over adb.
# Usage: tools/backup-android.sh OUTDIR
# Reads only (cat/dd from block devices); writes nothing on the phone.
set -euo pipefail
OUT=${1:?usage: $0 OUTDIR}
# The phone this checkout belongs to: one line in tools/.serial, kept out of git.
SERIAL=${SERIAL:-$(cat "$(dirname "$0")/.serial" 2>/dev/null || true)}
: "${SERIAL:?set SERIAL or write the serial number of the phone to tools/.serial}"
mkdir -p "$OUT"; chmod 700 "$OUT"; cd "$OUT"
A=(adb -s "$SERIAL")

su_out() { "${A[@]}" exec-out "su -c '$1'"; }
su_sh()  { "${A[@]}" shell "su -c '$1'" | tr -d '\r'; }

[ "$(su_sh 'getprop ro.product.device')" = cheetah ] || { echo "not cheetah" >&2; exit 1; }
[ "$(su_sh 'getprop ro.serialno')" = "$SERIAL" ] || { echo "serial mismatch" >&2; exit 1; }

# grab NAME DEVICE [DD-ARGS]: stream a block device (or a dd range of it) and check sha256 on both ends.
grab() {
  local name=$1 dev=$2 range=${3:-}
  local src="cat $dev"
  [ -n "$range" ] && src="dd if=$dev bs=4096 $range 2>/dev/null"
  su_out "$src" > "$name.img"
  local phone host
  phone=$(su_sh "$src | sha256sum" | cut -d' ' -f1)
  host=$(sha256sum "$name.img" | cut -d' ' -f1)
  if [ "$phone" = "$host" ]; then echo "ok   $name ($(stat -c%s "$name.img") bytes)"
  else echo "DIFF $name phone=$phone host=$host"; return 1; fi
}

su_sh 'sync'
# Whole small LUNs: bootloader A, bootloader B, devinfo/pinfo/blenv/mfg_data. Includes both GPT copies.
grab lun1-sdb /dev/block/sdb
grab lun2-sdc /dev/block/sdc
grab lun3-sdd /dev/block/sdd

# LUN0: everything before super (primary GPT + all small partitions), and the tail (backup GPT).
SUPER_START=$(su_sh 'cat /sys/block/sda/sda30/start')   # 512-byte sectors
[ "$(su_sh 'grep PARTNAME /sys/block/sda/sda30/uevent')" = PARTNAME=super ] || { echo "sda30 is not super" >&2; exit 1; }
SDA_BYTES=$(su_sh 'blockdev --getsize64 /dev/block/sda')
HEAD_BLOCKS=$(( SUPER_START * 512 / 4096 ))
TAIL_BLOCKS=256                                          # last 1 MiB
grab lun0-sda-head /dev/block/sda "count=$HEAD_BLOCKS"
grab lun0-sda-tail /dev/block/sda "skip=$(( SDA_BYTES / 4096 - TAIL_BLOCKS )) count=$TAIL_BLOCKS"

# Named copies of the device-unique partitions, twice, to catch live writes from Android.
for p in efs efs_backup modem_userdata persist misc frp metadata fips devinfo pinfo blenv mfg_data; do
  grab "$p" "/dev/block/by-name/$p"
  mv "$p.img" "$p.1.img"; grab "$p" "/dev/block/by-name/$p"
  if cmp -s "$p.1.img" "$p.img"; then rm "$p.1.img"; else echo "NOTE $p changed between reads (kept $p.1.img)"; fi
done

# Layout and identity of this dump (no IMEI here; the partitions themselves carry it).
{
  echo "date: $(date -Iseconds)"
  echo "build: $(su_sh 'getprop ro.build.fingerprint')"
  echo "bootloader: $(su_sh 'getprop ro.bootloader')"
  echo "baseband: $(su_sh 'getprop gsm.version.baseband')"
  echo "slot: $(su_sh 'getprop ro.boot.slot_suffix')"
  echo "sda_bytes: $SDA_BYTES"
  echo "super_start_sector512: $SUPER_START"
  su_sh 'for p in /sys/block/sd*/sd*; do echo "${p##*/} $(grep PARTNAME $p/uevent | cut -d= -f2) $(cat $p/start) $(cat $p/size)"; done' | sort -V
} > LAYOUT.txt
sha256sum -- *.img LAYOUT.txt > SHA256SUMS
chmod 400 -- *.img
echo "done: $OUT"
