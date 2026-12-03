#!/system/bin/sh

[ -z "$MODPATH" ] && MODPATH="${0%/*}"
type ui_print >/dev/null 2>&1 || ui_print() { echo "$1"; }

ui_print "- Installing Realme C21Y Universal IMEI & Cellular Network Fix (v2.1)..."

# Remove any legacy broken RIL hook directories if upgrading
rm -rf "$MODPATH/vendor" "$MODPATH/system/vendor" 2>/dev/null

# Select POSIX awk binary
AWK_BIN=""
if command -v awk >/dev/null 2>&1; then
    AWK_BIN="$(command -v awk)"
elif [ -x /data/adb/ap/bin/busybox ]; then
    AWK_BIN="/data/adb/ap/bin/busybox awk"
elif [ -x /data/adb/ksu/bin/busybox ]; then
    AWK_BIN="/data/adb/ksu/bin/busybox awk"
fi

# Locate active apns-conf.xml and target overlay path
SRC_APN=""
REL_APN=""
if [ -f /product/etc/apns-conf.xml ]; then
    SRC_APN="/product/etc/apns-conf.xml"
    # On APatch/KernelSU/Hybrid-Mount, /product is mounted separately when /system/product is a symlink
    if [ -L /system/product ] && { [ -d /data/adb/ap ] || [ -d /data/adb/ksu ]; }; then
        REL_APN="product/etc/apns-conf.xml"
    elif [ ! -d /data/adb/ap ] && [ ! -d /data/adb/ksu ]; then
        REL_APN="system/product/etc/apns-conf.xml"
    else
        REL_APN="product/etc/apns-conf.xml"
    fi
elif [ -f /system/etc/apns-conf.xml ]; then
    SRC_APN="/system/etc/apns-conf.xml"
    REL_APN="system/etc/apns-conf.xml"
fi

patch_apn_xml() {
    src="$1"
    dst="$2"
    tmp="${dst}.tmp"
    mkdir -p "$(dirname "$dst")"
    $AWK_BIN '
    function get_attr(b, attr,    pat, pos, idx, abs_idx, c, after, qpos) {
        pat = attr "=\""
        pos = 1
        while (pos <= length(b)) {
            idx = index(substr(b, pos), pat)
            if (idx == 0) return ""
            abs_idx = pos + idx - 1
            c = (abs_idx > 1) ? substr(b, abs_idx - 1, 1) : " "
            if (c == " " || c == "\t" || c == "\n") {
                after = substr(b, abs_idx + length(pat))
                qpos = index(after, "\"")
                if (qpos > 0) return substr(after, 1, qpos - 1)
                return ""
            }
            pos = abs_idx + length(pat)
        }
        return ""
    }
    function replace_attr(b, attr, val,    pat, pos, out, idx, abs_idx, c, after, qpos, replaced) {
        pat = attr "=\""
        pos = 1
        out = ""
        replaced = 0
        while (pos <= length(b)) {
            idx = index(substr(b, pos), pat)
            if (idx == 0) {
                out = out substr(b, pos)
                break
            }
            abs_idx = pos + idx - 1
            c = (abs_idx > 1) ? substr(b, abs_idx - 1, 1) : " "
            if (c == " " || c == "\t" || c == "\n") {
                out = out substr(b, pos, idx - 1) attr "=\"" val "\""
                after = substr(b, abs_idx + length(pat))
                qpos = index(after, "\"")
                pos = abs_idx + length(pat) + qpos
                replaced = 1
            } else {
                out = out substr(b, pos, idx - 1 + length(pat))
                pos = abs_idx + length(pat)
            }
        }
        if (!replaced) {
            if (out ~ /\n/) {
                sub(/\/>/, "    " attr "=\"" val "\"\n    />", out)
            } else {
                sub(/\/>/, " " attr "=\"" val "\" />", out)
            }
        }
        return out
    }
    function has_token(csv, tok,    t) {
        t = "," tolower(csv) ","
        gsub(/[ \t]/, "", t)
        return (index(t, "," tolower(tok) ",") > 0)
    }
    function patch_block(b,    mcc, mnc, apn_type) {
        mcc = get_attr(b, "mcc")
        mnc = get_attr(b, "mnc")
        apn_type = get_attr(b, "type")

        # 1. Carrier-specific quirks (only applied when MCC/MNC matches)
        if (mcc == "636" && mnc == "01") {
            # Ethio Telecom: legacy etc.com falls back to mms.et on SIMs with mms.et HSS default;
            # LTE IPv6 is non-routable, so enforce et.com + pure IPv4 + Initial Attach (ia).
            seen_63601 = 1
            b = replace_attr(b, "apn", "et.com")
            b = replace_attr(b, "protocol", "IP")
            b = replace_attr(b, "roaming_protocol", "IP")
            b = replace_attr(b, "type", "default,ia,supl,dun,hipri")
            if (get_attr(b, "carrier_enabled") == "0") {
                b = replace_attr(b, "carrier_enabled", "1")
            }
            return b
        }
        if (mcc == "636" && mnc == "02") {
            # Safaricom Ethiopia: enforce pure IPv4 + Initial Attach (ia)
            seen_63602 = 1
            b = replace_attr(b, "protocol", "IP")
            b = replace_attr(b, "roaming_protocol", "IP")
            b = replace_attr(b, "type", "default,ia,supl,dun,hipri")
            if (get_attr(b, "carrier_enabled") == "0") {
                b = replace_attr(b, "carrier_enabled", "1")
            }
            return b
        }

        # 2. Universal worldwide fix for Unisoc T610 LTE mobility/handover:
        # Ensure every default internet APN includes Initial Attach (ia) while preserving
        # each carrier'\''s authentic APN name, credentials, and IPv4/IPv6 protocol.
        # Skip APNs that include "ims" because Unisoc libimpl-ril.so rejects IMS-flagged
        # APNs in SET_INITIAL_ATTACH_APN ("RIL_APN_TYPE_IMS error!").
        if (apn_type != "" && has_token(apn_type, "default") && !has_token(apn_type, "ia") && !has_token(apn_type, "ims")) {
            b = replace_attr(b, "type", apn_type ",ia")
        }
        return b
    }
    BEGIN {
        in_apn = 0
        block = ""
        seen_63601 = 0
        seen_63602 = 0
        marked = 0
    }
    {
        line = $0
        sub(/\r$/, "", line)
        if (line ~ /<!-- c21y-universal-apn-patch -->/) {
            next
        }
        if (!in_apn && line ~ /<apns([ \t>]|$)/) {
            print line
            if (!marked) {
                print "    <!-- c21y-universal-apn-patch -->"
                marked = 1
            }
            next
        }
        if (!in_apn && line ~ /<apn([ \t]|$)/ && line !~ /\/>/) {
            in_apn = 1
            block = line "\n"
            next
        }
        if (in_apn) {
            block = block line "\n"
            if (line ~ /\/>/) {
                printf "%s", patch_block(block)
                in_apn = 0
                block = ""
            }
            next
        }
        if (line ~ /<apn([ \t]|$)/ && line ~ /\/>/) {
            print patch_block(line)
            next
        }
        if (line ~ /<\/apns>/) {
            if (!seen_63601) {
                print "    <apn carrier=\"Ethio Telecom\""
                print "        mcc=\"636\""
                print "        mnc=\"01\""
                print "        apn=\"et.com\""
                print "        protocol=\"IP\""
                print "        roaming_protocol=\"IP\""
                print "        type=\"default,ia,supl,dun,hipri\""
                print "    />"
            }
            if (!seen_63602) {
                print "    <apn carrier=\"Safaricom Ethiopia\""
                print "        mcc=\"636\""
                print "        mnc=\"02\""
                print "        apn=\"safaricom\""
                print "        protocol=\"IP\""
                print "        roaming_protocol=\"IP\""
                print "        type=\"default,ia,supl,dun,hipri\""
                print "    />"
            }
        }
        print line
    }
    ' "$src" > "$tmp" && [ -s "$tmp" ] && mv -f "$tmp" "$dst"
}

if [ -n "$SRC_APN" ] && [ -n "$AWK_BIN" ]; then
    DST_APN="$MODPATH/$REL_APN"
    ui_print "- Patching $SRC_APN -> $REL_APN (Universal Initial Attach + carrier quirks)..."
    if patch_apn_xml "$SRC_APN" "$DST_APN" && [ -s "$DST_APN" ]; then
        chcon u:object_r:system_file:s0 "$DST_APN" 2>/dev/null
        ui_print "- Universal APN XML overlay generated successfully."
    else
        ui_print "! Warning: Failed to generate APN XML overlay; relying on runtime DB fix."
        rm -f "$DST_APN" "${DST_APN}.tmp" 2>/dev/null
    fi
else
    ui_print "! Warning: Source apns-conf.xml or awk not found; relying on runtime DB fix."
fi

# Set permissions in both installer (Magisk/APatch/KSU) and standalone modes
if type set_perm_recursive >/dev/null 2>&1; then
    set_perm_recursive "$MODPATH" 0 0 0755 0644
    set_perm "$MODPATH/service.sh" 0 0 0755
    set_perm "$MODPATH/post-fs-data.sh" 0 0 0755
    set_perm "$MODPATH/customize.sh" 0 0 0755
else
    find "$MODPATH" -type d -exec chmod 0755 {} + 2>/dev/null
    find "$MODPATH" -type f -exec chmod 0644 {} + 2>/dev/null
    chmod 0755 "$MODPATH/service.sh" "$MODPATH/post-fs-data.sh" "$MODPATH/customize.sh" 2>/dev/null
    chown -R 0:0 "$MODPATH" 2>/dev/null
fi

ui_print "- Realme C21Y Universal Cellular Network Fix installed!"
