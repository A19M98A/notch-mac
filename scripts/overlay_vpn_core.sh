#!/usr/bin/env bash
# overlay-vpn-core v8
# Standalone root-owned VPN core helper for Overlay (zero ocpanel/Python dependency).
# Installed to /usr/local/libexec/overlay-vpn-core.sh (root:wheel, 0755).
set -euo pipefail

CMD="${1:-}"
shift || true

case "$CMD" in
    start-singbox)
        BIN="$1"
        CFG="$2"
        PID_FILE="$3"
        LOG_FILE="$4"
        if [ -f "$PID_FILE" ]; then
            OLD_PID="$(cat "$PID_FILE" 2>/dev/null || true)"
            if [ -n "$OLD_PID" ]; then
                kill -TERM "$OLD_PID" 2>/dev/null || true
            fi
            rm -f "$PID_FILE"
        fi
        # Cleanly stop any Kill-Switch guard sing-box instance sharing tun-in
        pkill -TERM -f "killswitch.json" 2>/dev/null || true
        "$BIN" check -c "$CFG"
        trap '' HUP
        "$BIN" run -c "$CFG" >> "$LOG_FILE" 2>&1 < /dev/null &
        SB_PID=$!
        disown "$SB_PID" 2>/dev/null || true
        echo "$SB_PID" > "$PID_FILE"
        # Flush stale pre-VPN DNS cache (e.g. poisoned 10.10.34.34-36 entries)
        dscacheutil -flushcache 2>/dev/null || true
        killall -HUP mDNSResponder 2>/dev/null || true
        ;;
    start-openconnect)
        BIN="$1"
        PID_FILE="$2"
        SERVER="$3"
        USER_NAME="${4:-}"
        PASSWORD="${5:-}"
        EXTRA_ARGS="${6:-}"
        LOG_FILE="${7:-/tmp/overlay-openconnect.log}"
        if [ -f "$PID_FILE" ]; then
            OLD_PID="$(cat "$PID_FILE" 2>/dev/null || true)"
            if [ -n "$OLD_PID" ]; then
                kill -INT "$OLD_PID" 2>/dev/null || kill -TERM "$OLD_PID" 2>/dev/null || true
            fi
            rm -f "$PID_FILE"
        fi
        ARGS=("--background" "--non-inter" "--pid-file=$PID_FILE")
        if [ -n "$USER_NAME" ]; then
            ARGS+=("--user" "$USER_NAME")
        fi
        if [ -n "$EXTRA_ARGS" ]; then
            # shellcheck disable=SC2206
            EXTRA_ARR=($EXTRA_ARGS)
            ARGS+=("${EXTRA_ARR[@]}")
        fi
        if [ -n "$PASSWORD" ]; then
            ARGS+=("--passwd-on-stdin")
            trap '' HUP
            printf '%s\n' "$PASSWORD" | "$BIN" "${ARGS[@]}" "$SERVER" >> "$LOG_FILE" 2>&1
        else
            trap '' HUP
            "$BIN" "${ARGS[@]}" "$SERVER" >> "$LOG_FILE" 2>&1 < /dev/null
        fi
        dscacheutil -flushcache 2>/dev/null || true
        killall -HUP mDNSResponder 2>/dev/null || true
        ;;
    start-openconnect-secondary)
        # Multi-VPN interface-only OpenConnect/FortiClient mode:
        # Never overwrites macOS default route or system DNS.
        # Optional arg 10: ROUTE_MODE = "lan" (default, pins gateway to physical LAN) | "parent" (routes through sing-box TUN parent VPN).
        # Optional arg 11: VPNC_SCRIPT_FILE (per-connection script path so multiple OpenConnect sessions never collide).
        BIN="$1"
        PID_FILE="$2"
        SERVER="$3"
        USER_NAME="${4:-}"
        PASSWORD="${5:-}"
        EXTRA_ARGS="${6:-}"
        LOG_FILE="${7:-/tmp/overlay-openconnect.log}"
        GATEWAY_IP="${8:-}"
        APPLIED_FILE="${9:-}"
        ROUTE_MODE="${10:-lan}"
        VPNC_SEC="${11:-/tmp/overlay-vpnc-secondary.sh}"
        if [ -f "$PID_FILE" ]; then
            OLD_PID="$(cat "$PID_FILE" 2>/dev/null || true)"
            if [ -n "$OLD_PID" ]; then
                kill -INT "$OLD_PID" 2>/dev/null || kill -TERM "$OLD_PID" 2>/dev/null || true
            fi
            rm -f "$PID_FILE"
            sleep 0.3
        fi
        if [ "$ROUTE_MODE" != "parent" ]; then
            LAN_GW="$(netstat -rn -f inet 2>/dev/null | awk '$1 == "default" && $4 !~ /^utun/ && $4 !~ /^lo/ && $2 ~ /^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$/ { print $2; exit }')"
            if [ -n "$LAN_GW" ] && [ -n "$GATEWAY_IP" ]; then
                route -n delete -host "$GATEWAY_IP" >/dev/null 2>&1 || true
                if route -n add -host "$GATEWAY_IP" "$LAN_GW" >/dev/null 2>&1 && [ -n "$APPLIED_FILE" ]; then
                    echo "${GATEWAY_IP}/32" >> "$APPLIED_FILE"
                fi
            fi
        fi
        if [ "$ROUTE_MODE" = "parent" ]; then
            cat > "$VPNC_SEC" <<'VPNC_PARENT_EOF'
#!/bin/sh
case "${reason:-}" in
  connect)
    MTU="${INTERNAL_IP4_MTU:-1350}"
    if [ -n "${INTERNAL_IP4_ADDRESS:-}" ] && [ -n "${TUNDEV:-}" ]; then
      ifconfig "$TUNDEV" inet "$INTERNAL_IP4_ADDRESS" "$INTERNAL_IP4_ADDRESS" netmask 255.255.255.255 mtu "$MTU" up
      # Interface-scoped default route so sockets bound via bind_interface reach this VPN.
      # VPNGATEWAY is intentionally NOT pinned to LAN_GW so it flows through sing-box TUN -> parent VPN.
      route -n delete -ifscope "$TUNDEV" default >/dev/null 2>&1 || true
      route -n add -ifscope "$TUNDEV" default -interface "$TUNDEV" >/dev/null 2>&1 || true
    fi
    ;;
esac
exit 0
VPNC_PARENT_EOF
        else
            cat > "$VPNC_SEC" <<'VPNC_EOF'
#!/bin/sh
case "${reason:-}" in
  connect)
    MTU="${INTERNAL_IP4_MTU:-1350}"
    if [ -n "${INTERNAL_IP4_ADDRESS:-}" ] && [ -n "${TUNDEV:-}" ]; then
      ifconfig "$TUNDEV" inet "$INTERNAL_IP4_ADDRESS" "$INTERNAL_IP4_ADDRESS" netmask 255.255.255.255 mtu "$MTU" up
      # Interface-scoped default route so sockets bound via bind_interface reach this VPN
      # without ever modifying the global macOS default route or DNS.
      route -n delete -ifscope "$TUNDEV" default >/dev/null 2>&1 || true
      route -n add -ifscope "$TUNDEV" default -interface "$TUNDEV" >/dev/null 2>&1 || true
    fi
    LAN_GW="$(netstat -rn -f inet 2>/dev/null | awk '$1 == "default" && $4 !~ /^utun/ && $4 !~ /^lo/ && $2 ~ /^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$/ { print $2; exit }')"
    if [ -n "$LAN_GW" ] && [ -n "${VPNGATEWAY:-}" ]; then
      route -n delete -host "$VPNGATEWAY" >/dev/null 2>&1 || true
      route -n add -host "$VPNGATEWAY" "$LAN_GW" >/dev/null 2>&1 || true
    fi
    ;;
esac
exit 0
VPNC_EOF
        fi
        chown root:wheel "$VPNC_SEC"
        chmod 755 "$VPNC_SEC"
        ARGS=("--background" "--non-inter" "--pid-file=$PID_FILE" "--script=$VPNC_SEC")
        case " $EXTRA_ARGS " in
            *" --dtls "*|*" --no-dtls "*) ;;
            *) ARGS+=("--no-dtls") ;;
        esac
        if [ -n "$USER_NAME" ]; then
            ARGS+=("--user" "$USER_NAME")
        fi
        if [ -n "$EXTRA_ARGS" ]; then
            # shellcheck disable=SC2206
            EXTRA_ARR=($EXTRA_ARGS)
            ARGS+=("${EXTRA_ARR[@]}")
        fi
        if [ -n "$PASSWORD" ]; then
            ARGS+=("--passwd-on-stdin")
            trap '' HUP
            printf '%s\n' "$PASSWORD" | "$BIN" "${ARGS[@]}" "$SERVER" >> "$LOG_FILE" 2>&1
        else
            trap '' HUP
            "$BIN" "${ARGS[@]}" "$SERVER" >> "$LOG_FILE" 2>&1 < /dev/null
        fi
        ;;
    apply-oc-routes)
        ROUTES_FILE="$1"
        APPLIED_FILE="$2"
        # Detect physical (non-utun) IPv4 gateway even while OpenConnect utun is active
        GW="$(netstat -rn -f inet 2>/dev/null | awk '$1 == "default" && $4 !~ /^utun/ && $4 !~ /^lo/ && $2 ~ /^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$/ { print $2; exit }')"
        if [ -z "$GW" ]; then
            echo "Could not detect physical LAN gateway for OpenConnect split-tunnel" >&2
            exit 1
        fi
        # Clean previously applied routes first
        if [ -f "$APPLIED_FILE" ]; then
            while IFS= read -r old_cidr; do
                [ -z "$old_cidr" ] && continue
                route -n delete -net "$old_cidr" >/dev/null 2>&1 || true
            done < "$APPLIED_FILE"
            rm -f "$APPLIED_FILE"
        fi
        # Apply fresh bypass routes pointing directly to the physical LAN gateway
        : > "$APPLIED_FILE"
        if [ -f "$ROUTES_FILE" ]; then
            while IFS= read -r cidr; do
                [ -z "$cidr" ] && continue
                route -n delete -net "$cidr" >/dev/null 2>&1 || true
                if route -n add -net "$cidr" "$GW" >/dev/null 2>&1; then
                    echo "$cidr" >> "$APPLIED_FILE"
                fi
            done < "$ROUTES_FILE"
        fi
        dscacheutil -flushcache 2>/dev/null || true
        killall -HUP mDNSResponder 2>/dev/null || true
        ;;
    clear-oc-routes)
        APPLIED_FILE="${1:-}"
        if [ -n "$APPLIED_FILE" ] && [ -f "$APPLIED_FILE" ]; then
            while IFS= read -r old_cidr; do
                [ -z "$old_cidr" ] && continue
                route -n delete -net "$old_cidr" >/dev/null 2>&1 || true
            done < "$APPLIED_FILE"
            rm -f "$APPLIED_FILE"
        fi
        ;;
    stop-pid)
        PID="$1"
        PID_FILE="${2:-}"
        APPLIED_FILE="${3:-}"
        kill -INT "$PID" 2>/dev/null || kill -TERM "$PID" 2>/dev/null || true
        if [ -n "$PID_FILE" ]; then
            rm -f "$PID_FILE"
        fi
        if [ -n "$APPLIED_FILE" ] && [ -f "$APPLIED_FILE" ]; then
            while IFS= read -r old_cidr; do
                [ -z "$old_cidr" ] && continue
                route -n delete -net "$old_cidr" >/dev/null 2>&1 || true
            done < "$APPLIED_FILE"
            rm -f "$APPLIED_FILE"
        fi
        ;;
    stop-all)
        SB_PID="${1:-}"
        OC_PID="${2:-}"
        APPLIED_FILE="${3:-}"
        CONFIG_DIR="${4:-}"
        pkill -TERM -f "sing-box run" 2>/dev/null || true
        pkill -INT openconnect 2>/dev/null || pkill -TERM openconnect 2>/dev/null || true
        [ -n "$SB_PID" ] && rm -f "$SB_PID"
        [ -n "$OC_PID" ] && rm -f "$OC_PID"
        if [ -n "$APPLIED_FILE" ] && [ -f "$APPLIED_FILE" ]; then
            while IFS= read -r old_cidr; do
                [ -z "$old_cidr" ] && continue
                route -n delete -net "$old_cidr" >/dev/null 2>&1 || true
            done < "$APPLIED_FILE"
            rm -f "$APPLIED_FILE"
        fi
        if [ -n "$CONFIG_DIR" ] && [ -d "$CONFIG_DIR" ]; then
            for af in "$CONFIG_DIR"/oc_applied_*.txt; do
                [ -f "$af" ] || continue
                while IFS= read -r old_cidr; do
                    [ -z "$old_cidr" ] && continue
                    route -n delete -net "$old_cidr" >/dev/null 2>&1 || true
                done < "$af"
                rm -f "$af"
            done
            rm -f "$CONFIG_DIR"/openconnect-*.pid
        fi
        ;;
    reset-network)
        SB_PID="${1:-}"
        OC_PID="${2:-}"
        APPLIED_FILE="${3:-}"
        CONFIG_DIR="${4:-}"
        # 1. Force-kill all VPN processes and remove PID files
        pkill -TERM -f "sing-box run" 2>/dev/null || true
        pkill -INT openconnect 2>/dev/null || pkill -TERM openconnect 2>/dev/null || true
        sleep 0.3
        pkill -KILL -f "sing-box run" 2>/dev/null || true
        pkill -KILL openconnect 2>/dev/null || true
        [ -n "$SB_PID" ] && rm -f "$SB_PID"
        [ -n "$OC_PID" ] && rm -f "$OC_PID"
        if [ -n "$APPLIED_FILE" ] && [ -f "$APPLIED_FILE" ]; then
            while IFS= read -r old_cidr; do
                [ -z "$old_cidr" ] && continue
                route -n delete -net "$old_cidr" >/dev/null 2>&1 || true
            done < "$APPLIED_FILE"
            rm -f "$APPLIED_FILE"
        fi
        if [ -n "$CONFIG_DIR" ] && [ -d "$CONFIG_DIR" ]; then
            for af in "$CONFIG_DIR"/oc_applied_*.txt; do
                [ -f "$af" ] || continue
                while IFS= read -r old_cidr; do
                    [ -z "$old_cidr" ] && continue
                    route -n delete -net "$old_cidr" >/dev/null 2>&1 || true
                done < "$af"
                rm -f "$af"
            done
            rm -f "$CONFIG_DIR"/openconnect-*.pid
        fi

        # 2. Remove any leftover split/tunnel default routes
        route -n delete 0.0.0.0/1 2>/dev/null || true
        route -n delete 128.0.0.0/1 2>/dev/null || true
        route -n delete 172.19.0.0/30 2>/dev/null || true
        route -n delete -inet6 ::/1 2>/dev/null || true
        route -n delete -inet6 8000::/1 2>/dev/null || true

        # 3. Reset DNS, search domains, and stuck proxies on all enabled network services
        while IFS= read -r svc; do
            [ -z "$svc" ] && continue
            case "$svc" in
                "An asterisk"*|"*"*) continue ;;
            esac
            networksetup -setdnsservers "$svc" Empty 2>/dev/null || true
            networksetup -setsearchdomains "$svc" Empty 2>/dev/null || true
            networksetup -setwebproxystate "$svc" off 2>/dev/null || true
            networksetup -setsecurewebproxystate "$svc" off 2>/dev/null || true
            networksetup -setsocksfirewallproxystate "$svc" off 2>/dev/null || true
            networksetup -setautoproxystate "$svc" off 2>/dev/null || true
        done < <(networksetup -listallnetworkservices 2>/dev/null || true)

        # 4. Flush macOS DNS cache and restart mDNSResponder
        dscacheutil -flushcache 2>/dev/null || true
        killall -HUP mDNSResponder 2>/dev/null || true
        ;;
    *)
        echo "Unknown command: $CMD" >&2
        exit 1
        ;;
esac
