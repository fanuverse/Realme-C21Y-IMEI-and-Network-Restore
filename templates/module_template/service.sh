#!/system/bin/sh
MODDIR=${0%/*}

until [ "$(getprop sys.boot_completed)" = "1" ]; do
    sleep 1
done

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

# Universal Unisoc T610 fast dormancy disable (prevents idle/commute PDP teardowns worldwide)
set_prop persist.vendor.radio.fd.disable 1
set_prop persist.vendor.radio.fastdormancy false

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

# Wait up to 30s for TelephonyProvider and active SIM operator PLMN(s)
WAIT_COUNT=0
SIM_PLMNS=""
while [ "$WAIT_COUNT" -lt 30 ]; do
    if content query --uri content://telephony/carriers --projection _id --where "_id=1" >/dev/null 2>&1; then
        SIM_PLMNS=$(getprop gsm.sim.operator.numeric 2>/dev/null | tr ',' '\n' | grep -E '^[0-9]{5,6}$' | sort -u)
        if [ -n "$SIM_PLMNS" ]; then
            break
        fi
    fi
    WAIT_COUNT=$((WAIT_COUNT + 1))
    sleep 1
done

# Helper: universally ensure default internet APNs for a PLMN include Initial Attach (ia)
# while preserving the carrier's authentic APN name, credentials, and IPv4/IPv6 protocol.
ensure_ia_for_plmn() {
    plmn="$1"
    content query --uri content://telephony/carriers \
        --projection _id:type \
        --where "numeric='$plmn' AND carrier_enabled=1" 2>/dev/null | while IFS= read -r row; do
        row_id=$(echo "$row" | sed -n 's/.*_id=\([0-9][0-9]*\).*/\1/p')
        row_type=$(echo "$row" | sed -n 's/.*type=\([^,]*\(,[^=]*\)*\)$/\1/p' | tr -d '\r')
        # Trim any trailing space
        row_type=$(echo "$row_type" | sed 's/[[:space:]]*$//')
        [ -z "$row_id" ] || [ -z "$row_type" ] && continue

        # Normalize comma-wrapped lowercase token list for exact matching
        norm=",$(echo "$row_type" | tr 'A-Z' 'a-z' | tr -d ' \t'),"
        case "$norm" in
            *,default,*)
                case "$norm" in
                    *,ia,*|*,ims,*)
                        # Already has ia, or carries ims (Unisoc RIL rejects IMS in SET_INITIAL_ATTACH_APN)
                        ;;
                    *)
                        content update --uri content://telephony/carriers \
                            --bind type:s:"${row_type},ia" \
                            --where "_id=${row_id}" 2>/dev/null
                        ;;
                esac
                ;;
        esac
    done
}

# Apply fixes dynamically for whatever SIM PLMN(s) are inserted (works in any country)
FIRST_PLMN=""
for plmn in $SIM_PLMNS; do
    [ -z "$FIRST_PLMN" ] && FIRST_PLMN="$plmn"
    case "$plmn" in
        63601)
            # Ethio Telecom (Ethiopia) carrier quirk:
            # Legacy etc.com falls back to mms.et on SIMs with mms.et HSS default, and LTE IPv6 is non-routable.
            content update --uri content://telephony/carriers \
                --bind apn:s:et.com \
                --bind protocol:s:IP \
                --bind roaming_protocol:s:IP \
                --bind type:s:"default,ia,supl,dun,hipri" \
                --bind carrier_enabled:i:1 \
                --where "numeric='63601'" 2>/dev/null
            ;;
        63602)
            # Safaricom Ethiopia carrier quirk: enforce pure IPv4 + Initial Attach (ia)
            content update --uri content://telephony/carriers \
                --bind protocol:s:IP \
                --bind roaming_protocol:s:IP \
                --bind type:s:"default,ia,supl,dun,hipri" \
                --bind carrier_enabled:i:1 \
                --where "numeric='63602'" 2>/dev/null
            ;;
        *)
            # Universal worldwide path: add Initial Attach (ia) to default APNs without altering
            # carrier-specific APN name or IPv4/IPv6 protocol (safe for IPv6-only networks).
            ensure_ia_for_plmn "$plmn"
            ;;
    esac
done

# Universally select a preferred default APN for the active SIM if currently unset
if [ -n "$FIRST_PLMN" ]; then
    PREF_APN=$(content query --uri content://telephony/carriers/preferapn 2>/dev/null)
    if [ -z "$PREF_APN" ] || echo "$PREF_APN" | grep -q "No result found"; then
        APN_ID=$(content query --uri content://telephony/carriers \
            --projection _id \
            --where "numeric='$FIRST_PLMN' AND carrier_enabled=1 AND type LIKE '%default%'" 2>/dev/null | sed -n 's/.*_id=\([0-9][0-9]*\).*/\1/p' | head -n 1)
        if [ -n "$APN_ID" ]; then
            content insert --uri content://telephony/carriers/preferapn --bind apn_id:i:"$APN_ID" 2>/dev/null
        fi
    fi
fi

# Adaptive VoLTE guard: only disable VoLTE churn when the modem reports the active carrier(s)
# do NOT allow VoLTE (CSFB-only networks). VoLTE-capable/VoLTE-only carriers stay enabled.
VOLTE_ALLOWED=$(getprop gsm.sys.sim.volte.allowedplmn 2>/dev/null)
case "$VOLTE_ALLOWED" in
    *1*)
        # At least one active SIM allows VoLTE — leave VoLTE untouched
        ;;
    0|0,0)
        set_prop persist.vendor.sys.volte.enable false
        settings put global volte_vt_enabled 0 2>/dev/null
        settings put global volte_vt_enabled1 0 2>/dev/null
        ;;
esac

# Universal mobility & handover resilience settings (preserve user's mobile_data & SIM choice)
settings put global mobile_data_always_on 1 2>/dev/null
settings put global data_stall_recovery_on_bad_network 1 2>/dev/null
settings put global restricted_networking_mode 0 2>/dev/null
