// SPDX-License-Identifier: GPL-2.0-only
/* Host mock: no real wireless operations. Compile against extracted production functions. */
#include <errno.h>
#include <stdio.h>
#include <assert.h>
#include <stdbool.h>
#include <stdint.h>
#include <string.h>
typedef uint8_t u8;
typedef uint16_t u16;
typedef uint32_t u32;
typedef int32_t s32;
#define ETH_ALEN 6
#define BRCMF_E_DEAUTH 5
#define BRCMF_E_DEAUTH_IND 6
#define BRCMF_E_DISASSOC_IND 12
#define BRCMF_E_LINK 16
#define BRCMF_E_STATUS_SUCCESS 0
#define BRCMF_E_REASON_DEAUTH 2
#define BRCMF_EVENT_MSG_LINK 1
#define BRCMF_C_DISASSOC 52
#define NL80211_IFTYPE_STATION 2
#define NL80211_IFTYPE_P2P_CLIENT 8
#define BRCMF_FEAT_QUIRK_DISASSOC_LINK 3
#define BRCMF_FEAT_QUIRK_P2P_DISC_INDEX 2
#define BRCMF_PROFILE_FWSUP_NONE 0
#define BRCMF_BUS_UP 1
#define BRCMF_SCAN_STATUS_SUPPRESS 0
#define BIT(n) (1ul << (n))
#define cpu_to_le32(n) (n)
#define brcmf_dbg(...) ((void)0)
#define bphy_err(...) ((void)0)
#define WLAN_REASON_UNSPECIFIED 1
#define test_bit(bit, a) (!!(*(a) & BIT(bit)))
#define set_bit(bit, a) (*(a) |= BIT(bit))
#define clear_bit(bit, a) (*(a) &= ~BIT(bit))
#define atomic_set(p, v) __atomic_store_n((p), (v), __ATOMIC_SEQ_CST)
#define atomic_read(p) __atomic_load_n((p), __ATOMIC_SEQ_CST)
#define atomic_cmpxchg(ptr, old, val) \
	__sync_val_compare_and_swap((ptr), (old), (val))
static int test_and_clear_bit(int bit, unsigned long *flags)
{
	int old = test_bit(bit, flags);
	clear_bit(bit, flags);
	return old;
}
struct wiphy {};
struct net_device {};
struct ieee80211_channel;
struct brcmf_event_msg {
	u32 status, event_code, reason, flags, ifidx, bsscfgidx;
	u8 addr[6];
};
struct brcmf_scb_val_le {
	u8 ea[6];
	u32 val;
};
struct brcmf_cfg80211_profile {
	u8 bssid[6];
	int use_fwsup;
};
struct brcmf_cfg80211_vif {
	struct brcmf_if *ifp;
	struct {
		struct wiphy *wiphy;
		struct net_device *netdev;
		int iftype;
	} wdev;
	unsigned long sme_state;
	struct brcmf_cfg80211_profile profile;
	int disassoc;
};
struct radio {
	int state;
	bool p2p_enable;
};
struct brcmf_pub {
	struct brcmf_cfg80211_info *config;
	struct radio *bus_if, *settings;
	const char *fwver;
	unsigned long chip_quirks;
};
struct brcmf_if {
	int ifidx;
	struct brcmf_cfg80211_vif *vif;
	struct brcmf_pub *drvr;
	struct net_device *ndev;
};
struct brcmf_cfg80211_info {
	struct brcmf_pub *pub;
	unsigned long scan_status;
};
static struct brcmf_cfg80211_info cfg0;
static struct brcmf_if primary;
static struct brcmf_cfg80211_vif sta;
static struct brcmf_pub dev0;
static struct radio radio;
static struct net_device ndev0;
static struct brcmf_event_msg msg;
static int fw_ret, delay_ms, cmds, cleanups, event_in_ioctl;
#define brcmf_feat_is_quirk_enabled(ifp, quirk) \
	((ifp)->drvr->chip_quirks & BIT(quirk))
#define wiphy_to_cfg(w) (&cfg0)
#define netdev_priv(n) (&primary)
#define check_vif_up(v) test_bit(BRCMF_VIF_STATUS_READY, &(v)->sme_state)
#define brcmf_is_apmode(v) false
#define brcmf_is_ibssmode(v) false
#define brcmf_is_nonetwork(c, e) false
#define brcmf_is_linkup(v, e) \
	((e)->event_code == BRCMF_E_LINK && ((e)->flags & 1))
#define brcmf_notify_connect_status_ap(...) 0
#define brcmf_map_fw_linkdown_reason(e) 3
#define brcmf_proto_delete_peer(...) ((void)0)
#define brcmf_inform_ibss(...) ((void)0)
#define ieee80211_get_channel(...) NULL
#define cfg80211_ibss_joined(...) ((void)0)
#define cfg80211_disconnected(...) ((void)0)
#define brcmf_bss_connect_done(...) ((void)0)
#define brcmf_net_setcarrier(...) ((void)0)
#define cfg_to_ndev(...) (&ndev0)
#define brcmf_init_prof(...) ((void)0)
#define complete(...) ((void)0)
#define brcmf_btcoex_set_mode(...) (cleanups++)
#define brcmf_set_pmk(...) ((void)0)
#define ether_addr_equal(a, b) (!memcmp((a), (b), 6))
#define is_valid_ether_addr(a) (!((a)[0] & 1) && memcmp((a), (u8[6]){ 0 }, 6))
static void brcmf_delay(u32 ms)
{
	delay_ms += ms;
}
static int brcmf_fil_cmd_data_set(struct brcmf_if *, int, void *, int);
#include "wireless-under-test.h"
static int brcmf_fil_cmd_data_set(struct brcmf_if *ifp, int id, void *arg,
				  int size)
{
	assert(id == BRCMF_C_DISASSOC);
	cmds++;
	if (event_in_ioctl)
		assert(!brcmf_notify_connect_status(ifp, &msg, NULL));
	return fw_ret;
}
static void reset(bool enabled)
{
	radio = (struct radio){ .state = 1 };
	dev0 = (struct brcmf_pub){ .config = &cfg0,
				   .bus_if = &radio,
				   .settings = &radio,
				   .fwver = enabled ? "01-68777be5" :
						      "unfamiliar" };
	cfg0 = (struct brcmf_cfg80211_info){ .pub = &dev0 };
	primary =
		(struct brcmf_if){ .vif = &sta, .drvr = &dev0, .ndev = &ndev0 };
	sta = (struct brcmf_cfg80211_vif){
		.ifp = &primary,
		.wdev = { .iftype = NL80211_IFTYPE_STATION, .netdev = &ndev0 },
		.sme_state = BIT(BRCMF_VIF_STATUS_CONNECTED) |
			     BIT(BRCMF_VIF_STATUS_READY)
	};
	msg = (struct brcmf_event_msg){ .event_code = BRCMF_E_LINK,
					.reason = BRCMF_E_REASON_DEAUTH,
					.addr = { 2, 0, 1, 2, 3, 4 } };
	memcpy(sta.profile.bssid, msg.addr, 6);
	fw_ret = delay_ms = cmds = cleanups = event_in_ioctl = 0;
	attach(&dev0);
}
static void drop(void)
{
	assert(brcmf_cfg80211_disconnect(NULL, &ndev0, 3) == fw_ret);
	assert(cmds == 1);
}
static void link_event(void)
{
	assert(!brcmf_notify_connect_status(&primary, &msg, NULL));
}
static void check(int wait)
{
	int old = delay_ms, cleaned = cleanups;
	brcmf_link_down_and_wait(&sta);
	assert(delay_ms == old + wait && cleanups == cleaned + 1);
}
enum bad_event {
	UNKNOWN_FIRMWARE,
	SECONDARY_STA,
	P2P_CLIENT,
	OTHER_INTERFACE,
	OTHER_BSS,
	FAILED_LINK,
	OTHER_REASON,
	OTHER_EVENT,
	WRONG_FLAGS,
	OTHER_PEER,
	ZERO_ADDRESS,
	FAILED_COMMAND,
	MULTICAST_ADDRESS,
	NO_REQUEST,
	NUM_BAD_EVENTS
};

static void reject_event(enum bad_event which)
{
	reset(which != UNKNOWN_FIRMWARE);
	switch (which) {
	case SECONDARY_STA:
		primary.ifidx = 1;
		break;
	case P2P_CLIENT:
		sta.wdev.iftype = NL80211_IFTYPE_P2P_CLIENT;
		break;
	case OTHER_INTERFACE:
		msg.ifidx = 1;
		break;
	case OTHER_BSS:
		msg.bsscfgidx = 2;
		break;
	case FAILED_LINK:
		msg.status = 1;
		break;
	case OTHER_REASON:
		msg.reason = 7;
		break;
	case OTHER_EVENT:
		msg.event_code = BRCMF_E_DEAUTH;
		break;
	case WRONG_FLAGS:
		msg.flags = 2;
		break;
	case OTHER_PEER:
		msg.addr[5]++;
		break;
	case ZERO_ADDRESS:
		memset(sta.profile.bssid, 0, ETH_ALEN);
		memset(msg.addr, 0, ETH_ALEN);
		break;
	case FAILED_COMMAND:
		fw_ret = -EIO;
		event_in_ioctl = 1;
		break;
	case MULTICAST_ADDRESS:
		sta.profile.bssid[0] = 1;
		msg.addr[0] = 1;
		break;
	case NO_REQUEST:
		clear_bit(BRCMF_VIF_STATUS_CONNECTED, &sta.sme_state);
		break;
	case UNKNOWN_FIRMWARE:
		break;
	default:
		assert(false);
	}
	if (which != NO_REQUEST)
		drop();
	link_event();
	check(500);
}

int main(void)
{
	/* An event can race the firmware command on a separate worker. */
	for (int i = 0; i < 2; i++) {
		reset(true);
		event_in_ioctl = i;
		drop();
		if (!i) {
			check(500);
			link_event();
		}
		/* Two successive closes, then wiphy suspend. */
		check(0);
		check(0);
		check(0);
		assert(cmds == 1);
		link_event();
		check(0);
		msg.flags = BRCMF_EVENT_MSG_LINK;
		link_event();
		check(500);
	}

	for (int i = 0; i < NUM_BAD_EVENTS; i++)
		reject_event(i);

	/* A fresh disassociation must not benefit from an older response. */
	reset(true);
	drop();
	link_event();
	set_bit(BRCMF_VIF_STATUS_CONNECTED, &sta.sme_state);
	check(500);
	assert(cmds == 2);

	reset(true);
	drop();
	link_event();
	sta.wdev.iftype = NL80211_IFTYPE_P2P_CLIENT;
	check(500);

	puts("BCM4389 confirmations, fallback cases, duplicate close and renewal passed");
}
