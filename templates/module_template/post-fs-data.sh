#!/system/bin/sh
MODDIR=${0%/*}

RESETPROP=$(command -v resetprop 2>/dev/null)
[ -z "$RESETPROP" ] && [ -x /data/adb/ap/bin/resetprop ] && RESETPROP=/data/adb/ap/bin/resetprop
[ -z "$RESETPROP" ] && [ -x /data/adb/ksu/bin/resetprop ] && RESETPROP=/data/adb/ksu/bin/resetprop

set_prop() {
    if [ -n "$RESETPROP" ]; then
        "$RESETPROP" -n "$1" "$2" 2>/dev/null || setprop "$1" "$2" 2>/dev/null
    else
        setprop "$1" "$2" 2>/dev/null
    fi
}

# Universal Unisoc T610 radio stability: disable aggressive fast dormancy bearer drops
# Note: VoLTE is handled adaptively in service.sh so VoLTE-only carriers are never broken.
set_prop persist.vendor.radio.fd.disable 1
set_prop persist.vendor.radio.fastdormancy false
set_prop ro.telephony.default_network 9

# Bind-mount fallback for universal apns-conf.xml if OverlayFS did not mount it
if [ -f "$MODDIR/product/etc/apns-conf.xml" ] && [ -f /product/etc/apns-conf.xml ]; then
    if ! grep -q 'c21y-universal-apn-patch' /product/etc/apns-conf.xml 2>/dev/null; then
        mount -o bind "$MODDIR/product/etc/apns-conf.xml" /product/etc/apns-conf.xml 2>/dev/null
    fi
elif [ -f "$MODDIR/system/etc/apns-conf.xml" ] && [ -f /system/etc/apns-conf.xml ]; then
    if ! grep -q 'c21y-universal-apn-patch' /system/etc/apns-conf.xml 2>/dev/null; then
        mount -o bind "$MODDIR/system/etc/apns-conf.xml" /system/etc/apns-conf.xml 2>/dev/null
    fi
fi
