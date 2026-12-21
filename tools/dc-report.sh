#!/usr/bin/env bash
# Summary of one matrix run: cable identity, source caps, PPS entry, driver states, meter means.
# Usage: tools/dc-report.sh LABEL
set -uo pipefail
D=$(cd "$(dirname "$0")/.." && pwd); L=${1:?label}
C=$D/captures/matrix/$L; G=$D/logs/matrix/$L-dmesg.log
K=~/code/rust/km003c-rs/target/release/km003c
echo "== cable (SOP')"
grep -A4 "CBL→     SOP': Vendor_Defined" "$C.log" | grep -E "(Passive|Active) cable[:,]" | sed 's/^ */   /' | sort -u | head -4
echo "   SOP' requests: $(grep -c "→CBL     SOP': Vendor_Defined" "$C.log"), cable replies: $(grep -c "CBL→     SOP': Vendor_Defined" "$C.log")"
echo "== source caps (first)"
awk '/SOP: Source_Capabilities/{f=1;next} f&&/^ /{if(/PDO\[/)print;next} f{exit}' "$C.log"
echo "== hard resets: $(grep -c "Hard_Reset\|Hard Reset" "$C.log")"
echo "== driver"
grep -E "starting|->|stopped|did not enter|not enough|input target" "$G" | sed 's/^\[ *\([0-9.]*\)\]/[\1]/' | head -20
echo "== meter"
rm -f /tmp/$L.csv; $K export --unix-time -o /tmp/$L.csv "$C.km003c" >/dev/null 2>&1
awk -F, 'NR>1 && -$13>100000 {t=int($23/1000); v[t]+=$12; c[t]+=$13; k[t]++}
  END{for(t in k) printf "%s %.3f %.3f\n", strftime("%H:%M:%S",t), v[t]/k[t]/1e6, -c[t]/k[t]/1e6}' /tmp/$L.csv | sort |
  awk '{p=$2*$3; if(p>mp){mp=p;mv=$2;mi=$3;mt=$1}; last=$0} END{printf "   peak 1 s: %s %.3f V %.3f A %.1f W\n   last 1 s: %s\n", mt,mv,mi,mp,last}'
