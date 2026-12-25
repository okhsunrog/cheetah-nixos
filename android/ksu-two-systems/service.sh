#!/system/bin/sh
# An update of Android would be written over Linux: the other slot is where they go.
stop update_engine
until [ "$(getprop sys.boot_completed)" = 1 ]; do sleep 2; done
settings put global ota_disable_automatic_update 1
stop update_engine
