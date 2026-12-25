# The boot control HAL through servicemanager, as Google's own updater uses it. The `bootctl` of Android 17 still speaks the
# old interface and changes nothing. Calls, in the order of IBootControl.aidl: 1 getActiveBootSlot,
# 7 isSlotMarkedSuccessful, 8 markBootSuccessful, 9 setActiveBootSlot.
HAL=android.hardware.boot.IBootControl/default
STAY=/data/adb/two-systems-stay
case $(getprop ro.boot.slot_suffix) in _a) HERE=0 THERE=1 ;; _b) HERE=1 THERE=0 ;; *) exit 1 ;; esac

# "Result: Parcel(<tab>00000000 00000001   '........')": no exception, 1
ask() { service call $HAL "$@" | sed -n "s/.*[^0-9a-f]00000000 0000000\([01]\) .*/\1/p"; }
active() { ask 1; }

# update_engine does this, and we stop it (service.sh). Without it the bootloader gives a slot up after three starts.
started() { [ "$(ask 7 i32 $HERE)" = 1 ] || service call $HAL 8 > /dev/null; }

say() {
    log -t two-systems "$1"
    sed -i "s/^description=.*/description=$1 The button switches between Linux and Android./" "$MODDIR/module.prop"
}

# The slot of the next restart. True if the HAL says so afterwards.
next() {
    [ "$(active)" = "$1" ] || service call $HAL 9 i32 "$1" > /dev/null
    if [ "$(active)" != "$1" ]; then say "The slot could not be changed."; return 1; fi
    if [ "$1" = $HERE ]; then say "The next restart stays in Android."; else say "The next restart starts Linux."; fi
}
