#!/usr/bin/env bash
# Per second: the PPS request in force (from the capture's PD log) next to the meter's V and I.
# Usage: tools/dc-setpoint.sh LABEL
set -uo pipefail
D=$(cd "$(dirname "$0")/.." && pwd); L=${1:?label}; C=$D/captures/matrix/$L
K=~/code/rust/km003c-rs/target/release/km003c; T=$(mktemp -d)
$K export --unix-time -o $T/m.csv "$C.km003c" >/dev/null 2>&1
# Decoded PPS requests, or raw RDOs (no Source_Capabilities in the capture): 20 mV / 50 mA units
grep -E "RDO: (PPS|PDO#[0-9]+ \(Raw=)" -B1 "$C.log" | grep -oE "^[0-9:.]+|@ [0-9.]+V / [0-9.]+A|Raw=0x[0-9A-Fa-f]+" | paste - - |
  awk '{split($1,t,":"); s=int(t[1]*3600+t[2]*60+t[3])
    if ($2 ~ /^Raw=/) { r=strtonum(substr($2,5)); printf "%d %.2f %.2f\n", s, int(r/512)%4096*0.02, (r%128)*0.05 }
    else { gsub("V","",$3); gsub("A","",$5); print s, $3, $5 } }' > $T/req
awk -F, 'NR>1 {split(strftime("%H %M %S",int($23/1000)),a," "); k=a[1]*3600+a[2]*60+a[3]
  v[k]+=$12; c[k]+=($13<0?-$13:$13); n[k]++} END{for(k in n) print k, v[k]/n[k]/1e6, c[k]/n[k]/1e6}' $T/m.csv | sort -n > $T/met
awk 'NR==FNR{rv[$1]=$2; ri[$1]=$3; next} {sv="-"; si="-"; for(t=$1;t>=$1-60;t--) if(t in rv){sv=rv[t]; si=ri[t]; break}
  if($3>0.5) printf "%02d:%02d:%02d  request %s V %s A   meter %.3f V %.3f A\n", $1/3600, ($1%3600)/60, $1%60, sv, si, $2, $3}' $T/req $T/met
rm -rf $T
