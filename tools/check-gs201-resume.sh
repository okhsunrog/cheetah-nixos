#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-2.0-only
# With no arguments read a snapshot on Cheetah. With two snapshots and
# an optional wake reason, verify one complete platform sleep offline.
# Never schedules a wake or requests sleep.
set -euo pipefail

compare() {
    awk -v wake="$3" '
    function fail(msg) {
        print "FAIL " msg > "/dev/stderr"
        bad=1
    }
    function need(k) {
        if (!((1,k) in s) || !((2,k) in s)) fail("missing " k)
    }
    function diff(k, value) {
        need(k)
        if (s[2,k]-s[1,k] != value) fail(k " " s[1,k] " -> " s[2,k])
    }
    function check(k, expected) {
        need(k)
        if (s[2,k] != expected) fail(k " " s[2,k] " expected " expected)
    }
    FNR==1 { i++ }
    NF!=2 || (i,$1) in s || $1 !~ /^[a-z0-9_]+$/ {
        fail("bad snapshot at line " FNR)
        next
    }
    $1=="boot" ? $2 !~ /^[0-9a-f]{64}$/ : $2 !~ /^-?[0-9]+$/ {
        fail("invalid " $1)
        next
    }
    { s[i,$1]=$2 }
    END {
        if (i!=2) {fail("expected two complete snapshots"); exit 1}
        need("boot")
        if (s[1,"boot"]!=s[2,"boot"]) fail("boot changed")
        diff("success",1)
        diff("fail",0)
        diff("sleep_soc_down",1)
        # The memory interface can power down repeatedly while the AP stays asleep.
        need("sleep_mif_down")
        if (s[2,"sleep_mif_down"] <= s[1,"sleep_mif_down"])
            fail("MIF count did not advance")
        diff("sleep_early",0)
        diff("ufs_errors",0)
        diff("pcie_errors",0)
        diff("rtc_irq",0)
        diff("power_irq",0)
        check("result",0)
        check("action",12)
        check("resumed",1)
        check("collapsed",1)
        check("cpu_hint_ok",1)
        check("aoc_checked",1)
        check("undo",0)
        check("faulted",0)
        check("rail_error",0)
        check("rail_restored",15)
        check("rail_verified",15)
        check("power_armed",1)
        check("soc_before",s[1,"sleep_soc_down"])
        check("mif_before",s[1,"sleep_mif_down"])
        check("soc_after",s[2,"sleep_soc_down"])
        check("mif_after",s[2,"sleep_mif_down"])
        irq=s[2,"wake_irq"]
        rtc=s[2,"rtc_count"]-s[1,"rtc_count"]
        pwr=s[2,"power_count"]-s[1,"power_count"]
        need("rtc_count")
        need("power_count")
        need("wake_irq")
        need("rtc_status")
        if (wake=="power" && (irq!=s[2,"power_irq"] || pwr<1 || rtc!=0 || s[2,"rtc_status"]!=0))
            fail("Power wake not proven")
        if (wake=="rtc" && (rtc!=1 || s[2,"rtc_status"]!=1 || pwr!=0))
            fail("RTC wake not proven")
        printf "SoC %d -> %d, MIF %d -> %d, wake IRQ %d, RTC +%d, Power +%d\n",
               s[1,"sleep_soc_down"], s[2,"sleep_soc_down"], s[1,"sleep_mif_down"],
               s[2,"sleep_mif_down"], irq, rtc, pwr
        if (bad) exit 1
        print "Verified one SYS_SLEEP in the same boot" (wake=="any" ? "" : " (" wake ")")
    }' "$1" "$2"
}

case "$#" in
0) ;;
2|3)
    case "${3:-any}" in power|rtc|any) ;; *) echo "Use power, rtc or any" >&2; exit 2;; esac
    compare "$1" "$2" "${3:-any}"
    exit ;;
*) echo "Usage: $0 [before.txt after.txt [power|rtc|any]]" >&2; exit 2 ;;
esac

debug=/sys/kernel/debug
pm=/sys/power
[[ -d /sys/devices/gs201-sleep && -r $debug/gs201_sleep && -r $debug/gs201_flexpmu ]] ||
    { echo "Run on Cheetah as root with the platform driver and debugfs" >&2; exit 1; }
start=$(cat "$pm/suspend_stats/success")
read -r boot _ < <(sha256sum /proc/sys/kernel/random/boot_id)
printf 'boot %s\nsuccess %s\nfail %s\n' "$boot" "$start" "$(cat "$pm/suspend_stats/fail")"
grep '^sleep_' "$debug/gs201_flexpmu"
irq=$(cat "$pm/pm_wakeup_irq" 2>/dev/null) || irq=0
printf 'wake_irq %d\n' "$irq"
awk '
NR==1 { n=NF }
$NF=="rtc-alarm0" || $NF=="KEY_POWER" {
    label=($NF=="rtc-alarm0" ? "rtc" : "power")
    sub(/:$/, "", $1)
    sum=0
    for (i=2; i<=n+1; i++) sum+=$i
    print label "_irq", $1
    print label "_count", sum
}' /proc/interrupts

while read -r name a b rest; do
    case "$name" in
      before|after) printf 'soc_%s %d\nmif_%s %d\n' "$name" "$a" "$name" "$b" ;;
      result|action|resumed|collapsed|cpu_hint_ok|aoc_checked|faulted|undo|rail_error|rail_restored|rail_verified)
          printf '%s %d\n' "$name" "$a" ;;
      mask) printf 'power_armed %d\n' "$(( !( (16#$b) & (1<<11) ) ))" ;;
      status) printf 'rtc_status %d\n' "$(( !!( (16#$b) & (1<<13) ) ))" ;;
    esac
done <"$debug/gs201_sleep"
awk '!/^Host Resets:/ {sum+=$NF} END {print "ufs_errors",sum+0}' \
    "$debug/ufshcd/14700000.ufs/stats"
awk '{sum+=$1} END {print "pcie_errors",sum+0}' /sys/bus/pci/devices/0000:00:00.0/aer_rootport_total*
[[ "$(cat "$pm/suspend_stats/success")" == "$start" ]]
