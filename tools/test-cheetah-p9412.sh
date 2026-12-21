#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-2.0-only
# Test receiver operations against a simulated register file, without hardware.
set -euo pipefail
export TMPDIR=${TMPDIR:-"$HOME/tmp_zfs/codex_tmp/cheetah-qi"}
mkdir -p "$TMPDIR"
Q=$(mktemp -d "$TMPDIR/receiver-test.XXXXXXXX")
trap 'rm -f "$Q/rx-ramp.c" "$Q/rx-ramp"; rmdir "$Q"' EXIT
cd "$(dirname "$0")/.."
ulimit -c 0
f=kernel/src-7.3.8/drivers/power/supply/p9412_charger.c
{
cat <<'END'
#include <stdio.h>
#include <errno.h>
#include <assert.h>
#include <stdint.h>
#include <string.h>
#include <arpa/inet.h>
typedef uint8_t u8;
typedef uint16_t u16;
typedef u16 __be16;
#define ARRAY_SIZE(x) (sizeof(x)/sizeof(*x))
#define cpu_to_be16 htons
#define I2C_M_RD 1
struct i2c_msg { u16 addr, flags, len; u8 *buf; };
struct i2c_client { int adapter; u16 addr; };
struct seq_file { void *private; char buf[512]; };
#define seq_printf(s,...) sprintf((s)->buf+strlen((s)->buf),__VA_ARGS__)
static u16 get_unaligned_le16(u8 *p) {return p[0] | p[1]<<8;}
static int reads, fail_at, change, error;
static u8 regs[256] = {[0]=0x12,0x94,[0x40]=0x70,0x17,0x88,0x13,0xbc,2,37,0,[0x89]=20,[0xc6]=36};
static int i2c_transfer(int adapter, struct i2c_msg *m, int n) {
 assert(!adapter && n==2 && !m->flags && m->len==2 && !m->buf[0]);
 assert(m->addr==0x3c && m[1].addr==0x3c && m[1].flags==I2C_M_RD);
 int reg=m->buf[1];
 if (++reads==fail_at) return error;
 if (change && reads==5) regs[0x4c]=1;
 memcpy(m[1].buf,regs+reg,m[1].len);
 return 2;
}
END
sed -n '/^#define P9412_CHIP_ID/,/^static int p9412_snapshot_show/{ /^static int p9412_snapshot_show/!p; }' "$f"; cat <<'END'
#include <stdbool.h>
#define dev_info_ratelimited(...) ((void)0)
#define dev_warn_ratelimited(...) ((void)0)
#define GENMASK(h,l) 28
#define BIT(k) (1U<<(k))
#define of_machine_is_compatible(s) 1
END
sed -n '/^#define P9412_STATUS/,/^static int p9412_command_idle/{ /^static int p9412_command_idle/!p; }' "$f"
cat <<'END'
#define DEFINE_MUTEX(n) int n
#define guard(t) (void)
#define msleep(t) assert(t==500)
static int sent,reason,lose;
static int i2c_master_send(struct i2c_client*c,const u8*x,int n){
 assert(x[0]==0);
 if(x[1]==0x38||x[1]==0x3a){memcpy(regs+x[1],x+2,2);return n;}
 if(x[1]==0x4e&&x[2]==32){assert(!(regs[0x3a]&28));regs[0x36]&=~regs[0x3a];return n;}
 if(x[1]==0x3f){assert(n==3);reason=x[2];}
 else {assert(n==4 && x[1]==0x4e && x[2]==8 && !x[3]);sent++;if(lose)regs[0]=0;}
 return n;
}
END
sed -n '/^static int p9412_command_idle/,/^}/p; /^static DEFINE_MUTEX(p9412_cmd_lock)/,/^}/p' "$f"
cat <<'END'
struct notifier_block {int dummy;};
struct delayed_work {int dummy;};
#define irqreturn_t int
#define IRQ_HANDLED 1
#define scoped_guard(a,b) if(1)
#define WRITE_ONCE(a,b) ((a)=(b))
#define usleep_range(a,b) (void)0
#define put_unaligned_le16(a,b) ((b)[0]=(a)&255,(b)[1]=(a)>>8)
static int disabled,notified;
#define disable_irq_nosync(n) disabled++
#define power_supply_changed(x) notified++
END
sed -n '/^struct p9412_events {/,/^static int p9412_irq_number/{ /^static int p9412_irq_number/!p; }; /^static int p9412_enable_faults/,/^}/p' "$f"
cat <<'END'
struct work_struct { int dummy; };
struct power_supply { int present; };
union power_supply_propval { int intval; };
static struct p9412_events gate;
static struct power_supply pmic;
static int gpio_writes, gpio_failure, read_error, retry;
#define container_of(a,b,c) (&gate)
#define POWER_SUPPLY_PROP_PRESENT 1
#define power_supply_get_by_name(n) (&pmic)
#define power_supply_put(psy) ((void)0)
#define dev_err_ratelimited(...) ((void)0)
#define mod_delayed_work(...) retry++
static int power_supply_get_property(struct power_supply *psy, int prop,
                                     union power_supply_propval *val)
{
 assert(prop==POWER_SUPPLY_PROP_PRESENT);
 val->intval=psy->present;
 return read_error;
}
static int gpiod_direction_output(struct gpio_desc *desc, int enabled)
{
 assert(enabled==!pmic.present);
 gpio_writes++;
 return gpio_failure;
}
END
sed -n '/^static void p9412_source_work(/,/^}/p' "$f"
cat <<'END'
static void check_usb_gate(void)
{
 p9412_source_work(NULL);
 assert(!gpio_writes && !gate.wired);
 pmic.present=1;
 p9412_source_work(NULL);
 p9412_source_work(NULL);
 assert(gpio_writes==1 && gate.wired);
 pmic.present=0;
 read_error=-EIO;
 p9412_source_work(NULL);
 assert(gate.wired && retry==1 && gpio_writes==1);
 read_error=0;
 gpio_failure=-EIO;
 p9412_source_work(NULL);
 assert(gate.wired && gpio_writes==2);
 gpio_failure=0;
 p9412_source_work(NULL);
 assert(!gate.wired && gpio_writes==3);
 puts("PASS receiver USB priority, no duplicate GPIO writes, read and GPIO errors");
}
int main(void) {
 struct i2c_client c={0,0x3c};
 int cap=0; assert(sizeof(cheetah_fod_epp)==16);
 #define check() p9412_check_epp(&c,false,&cap)
 regs[0x4c]=2;regs[0x6c]=0xe8;regs[0x6d]=3;
 regs[0x42]=0x10;regs[0x43]=0x27;regs[0x44]=232;regs[0x45]=3;
 assert(!check() && cap==1000000);
 assert(p9412_check_epp(&c,true,NULL)==-ERANGE);
 regs[0x43]=37;assert(!check()&&cap==250000);
 regs[0x43]=34;assert(check()==-ERANGE);
 regs[0x43]=39;regs[0x46]=53;assert(!check()&&cap==1000000);
 regs[0x46]=54;assert(!check()&&cap==1000000);
 regs[0x46]=55;assert(!check()&&cap==1000000);
 regs[0x46]=0;assert(check()==-ERANGE);
 regs[0x46]=53;regs[0x34]=4;assert(check()==-EIO);
 regs[0x34]=0;regs[0x36]=4;assert(check()==-EIO);
 regs[0x36]=0;
 regs[0x46]=47;regs[0x45]=4;assert(check()==-ERANGE);
 regs[0x45]=3;regs[0x36]=8;assert(check()==-EIO);
 regs[0x36]=0;regs[0x89]=10;assert(check()==-EAGAIN);
 struct p9412_events events={.client=&c,.armed=true};
 regs[0x38]=0xcd;regs[0x39]=0xdb;
 assert(!p9412_enable_faults(&c)&&regs[0x38]==0xdd&&regs[0x39]==0xdb);
 regs[0x36]=64;assert(p9412_irq_thread(9,&events)==1&&!regs[0x36]&&!disabled&&!events.failed);
 regs[0x36]=68;assert(p9412_irq_thread(9,&events)==1&&regs[0x36]==68&&disabled==1&&notified==1&&events.failed);
 puts("PASS IRQ mask, non-fault ACK, OVT latch and notification");
 regs[0x36]=0;assert(!p9412_end_fault(&c)&&!sent);
 regs[0x36]=4;regs[0x4e]=1;assert(p9412_end_fault(&c)==-EBUSY&&!sent);
 regs[0x4e]=0;assert(!p9412_end_fault(&c)&&sent==3&&reason==3);
 regs[0x36]=16;lose=1;assert(p9412_end_fault(&c)==-ENODEV&&sent==4&&reason==4);
 puts("PASS hardware OVT/OVV, EPT, busy command and detach");
 puts("PASS receiver EPP current, startup, droop, die, OVC, contract");
 check_usb_gate();
}
END
} >"$Q/rx-ramp.c"
cc -Wall -Werror -O2 "$Q/rx-ramp.c" -o "$Q/rx-ramp" && "$Q/rx-ramp"
