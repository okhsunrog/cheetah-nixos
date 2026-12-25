#!/system/bin/sh
# Android has started, so this was the visit: back to Linux from the next restart on, unless the user wants to stay.
MODDIR=${0%/*}
. "$MODDIR/common.sh"
[ -e "$STAY" ] && to=$HERE || to=$THERE
started
for try in 1 2 3 4 5 6; do next "$to" && exit 0; sleep 10; done
