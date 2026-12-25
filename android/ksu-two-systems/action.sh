#!/system/bin/sh
# The button in the manager
MODDIR=${0%/*}
. "$MODDIR/common.sh"
if [ -e "$STAY" ]; then rm -f "$STAY"; next "$THERE"; else touch "$STAY"; next "$HERE"; fi
sed -n 's/^description=//p' "$MODDIR/module.prop"
