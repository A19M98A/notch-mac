import Foundation
import AppKit
import Network
import Combine

struct VPNLiveStatus: Equatable {
    var connected: Bool = false
    var providerLabel: String = "Disconnected"
    var providerKind: String = "none" // "sing-box" | "openconnect" | "systemVPN" | "none"
    var activeServerID: String? = nil
    var activeServiceName: String? = nil
    var activePID: Int? = nil
    var iface: String = ""
    var primaryTunnelIP: String = ""
    var primaryPublicIP: String = ""

    // Dual Simultaneous VPN (Secondary VPN #2)
    var secondaryConnected: Bool = false
    var secondaryServerID: String? = nil
    var secondaryLabel: String = ""
    var secondaryKind: String = "none" // "sing-box-mux" | "openconnect" | "none"
    var secondaryIface: String = ""
    var secondaryTunnelIP: String = ""
}

private struct ActiveVPNSession: Codable {
    let serverID: String
    let serverName: String
    let providerKind: String
    let startedAt: Date
    var secondaryServerID: String? = nil
    var secondaryServerName: String? = nil
    var secondaryKind: String? = nil
    var connections: [VPNLiveConnection]? = nil
}

enum RuleAddResult {
    case added(VPNRule)
    case duplicate(VPNRule)
    case invalid
}

final class VPNService: ObservableObject {
    @Published var store = VPNStoreData()
    @Published var systemVPNs: [VPNServerConfig] = []
    @Published var liveStatus = VPNLiveStatus()
    @Published var activeConnections: [VPNLiveConnection] = []
    @Published var pings: [String: Int] = [:] // server.id -> ms (-1 = timeout)
    @Published var isBusy: Bool = false
    @Published var isPinging: Bool = false
    @Published var isRefreshingBypass: Bool = false
    @Published var hasPendingRuleChanges: Bool = false
    @Published var lastBypassRefreshAt: Date? = nil
    @Published var resolvedIPsByRuleID: [String: [String]] = [:]
    @Published var connectionHealth: VPNConnectionHealth = .idle
    @Published var lastHealthCheckAt: Date? = nil
    @Published var isResettingNetwork: Bool = false
    @Published var isKillSwitchActive: Bool = false
    @Published var killSwitchBlockedEvent: (domain: String, at: Date)? = nil
    @Published var feedbackMessage: String? = nil
    @Published var feedbackIsError: Bool = false

    private var pollTimer: Timer?
    private var healthTimer: Timer?
    private var killSwitchLogTimer: Timer?
    private var killSwitchLogOffset: UInt64 = 0
    private var lastKillSwitchAlertAt: [String: Date] = [:]
    private var pendingAutoConnectSecondary: Bool = false
    private var autoConnectAttempted: Bool = false
    private var isHealthCheckInFlight: Bool = false
    private var consecutiveHealthFailures: Int = 0
    private var lastAutoRestartAt: Date = .distantPast
    private var isRefreshInFlight: Bool = false
    private let refreshLock = NSLock()
    private static let scutilRegex = try? NSRegularExpression(pattern: #"^\s*(\*|\s)\s*\((\w+)\)\s+\S+\s+\S+\s+\([^)]*\)\s+"([^"]*)""#)
    private let fm = FileManager.default
    private let homeDir = FileManager.default.homeDirectoryForCurrentUser.path
    private let helperPath = "/usr/local/libexec/overlay-vpn-core.sh"

    var configDir: String { "\(homeDir)/.config/overlay-vpn" }
    var storeFileURL: URL { URL(fileURLWithPath: "\(configDir)/store.json") }
    var activeSessionURL: URL { URL(fileURLWithPath: "\(configDir)/active_session.json") }
    var singBoxConfigURL: URL { URL(fileURLWithPath: "\(configDir)/sing-box.json") }
    var singBoxPIDFile: String { "\(configDir)/sing-box.pid" }
    var killSwitchConfigURL: URL { URL(fileURLWithPath: "\(configDir)/killswitch.json") }
    var killSwitchPIDFile: String { "\(configDir)/killswitch.pid" }
    var killSwitchLogPath: String { "\(configDir)/killswitch.log" }
    var openConnectPIDFile: String { "\(configDir)/openconnect.pid" }
    var ocRoutesFile: String { "\(configDir)/oc_routes.txt" }
    var ocAppliedRoutesFile: String { "\(configDir)/oc_applied_routes.txt" }

    var allServers: [VPNServerConfig] {
        store.servers + systemVPNs
    }

    var activeRules: [VPNRule] {
        store.mode == .vpnDefault ? store.bypassRules : store.vpnRules
    }

    var selectedServer: VPNServerConfig? {
        if let id = store.selectedServerID, let found = allServers.first(where: { $0.id == id }) {
            return found
        }
        return allServers.first
    }

    var activeSubscription: VPNSubscription? {
        guard let activeID = liveStatus.activeServerID,
              let srv = allServers.first(where: { $0.id == activeID }) else {
            return nil
        }
        return store.subscriptions.first(where: { $0.id == srv.groupID })
    }

    var singBoxBinaryPath: String? {
        for p in ["/opt/homebrew/bin/sing-box", "/usr/local/bin/sing-box", "/usr/bin/sing-box"] {
            if fm.isExecutableFile(atPath: p) { return p }
        }
        return nil
    }

    var openConnectBinaryPath: String? {
        for p in ["/opt/homebrew/bin/openconnect", "/usr/local/bin/openconnect", "/usr/bin/openconnect"] {
            if fm.isExecutableFile(atPath: p) { return p }
        }
        return nil
    }

    var isPasswordlessHelperInstalled: Bool {
        fm.isExecutableFile(atPath: helperPath)
    }

    var isPasswordlessHelperUpToDate: Bool {
        guard isPasswordlessHelperInstalled,
              let content = try? String(contentsOfFile: helperPath, encoding: .utf8) else {
            return false
        }
        return content.contains("# overlay-vpn-core v8")
    }

    func installPasswordlessHelper(completion: @escaping (Bool, String) -> Void) {
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self else { return }

            let bundledPath = Bundle.main.path(forResource: "overlay_vpn_core", ofType: "sh")
            let tmpHelper = "/tmp/notchpulse-overlay-vpn-core-\(UUID().uuidString).sh"
            let srcPath: String

            if let bPath = bundledPath, self.fm.fileExists(atPath: bPath) {
                srcPath = bPath
            } else {
                // Fallback: write embedded script to /tmp
                do {
                    try Self.embeddedVPNCoreScript.write(toFile: tmpHelper, atomically: true, encoding: .utf8)
                    srcPath = tmpHelper
                } catch {
                    DispatchQueue.main.async {
                        completion(false, "Could not prepare helper script: \(error.localizedDescription)")
                    }
                    return
                }
            }

            let userName = NSUserName()
            func q(_ s: String) -> String { "'\(s.replacingOccurrences(of: "'", with: "'\\''"))'" }

            let shellCmd = """
            mkdir -p /usr/local/libexec && \
            cp \(q(srcPath)) \(q(self.helperPath)) && \
            chown root:wheel \(q(self.helperPath)) && \
            chmod 755 \(q(self.helperPath)) && \
            TMP_SUD=$(mktemp) && \
            printf '%s ALL=(root) NOPASSWD: %s *\\n' \(q(userName)) \(q(self.helperPath)) > "$TMP_SUD" && \
            visudo -cf "$TMP_SUD" && \
            cp "$TMP_SUD" /etc/sudoers.d/overlay-vpn && \
            chown root:wheel /etc/sudoers.d/overlay-vpn && \
            chmod 440 /etc/sudoers.d/overlay-vpn && \
            rm -f "$TMP_SUD"
            """
            let escaped = shellCmd.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
            let appleScript = "do shell script \"\(escaped)\" with administrator privileges"
            let (rc, out) = self.runProcessWithStatus(executable: "/usr/bin/osascript", arguments: ["-e", appleScript])
            try? self.fm.removeItem(atPath: tmpHelper)

            DispatchQueue.main.async {
                self.objectWillChange.send()
                if rc == 0 {
                    self.setFeedback("Passwordless VPN helper installed", isError: false)
                    completion(true, "Installed! VPN connect/disconnect now runs without password prompts.")
                } else {
                    let msg = out.trimmingCharacters(in: .whitespacesAndNewlines)
                    completion(false, msg.isEmpty ? "Installation cancelled or failed." : msg)
                }
            }
        }
    }

    private static let secondaryVPNCScript = #"""
#!/bin/sh
case "${reason:-}" in
  connect)
    MTU="${INTERNAL_IP4_MTU:-1350}"
    if [ -n "${INTERNAL_IP4_ADDRESS:-}" ] && [ -n "${TUNDEV:-}" ]; then
      ifconfig "$TUNDEV" inet "$INTERNAL_IP4_ADDRESS" "$INTERNAL_IP4_ADDRESS" netmask 255.255.255.255 mtu "$MTU" up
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
"""#

    private static let secondaryParentVPNCScript = #"""
#!/bin/sh
case "${reason:-}" in
  connect)
    MTU="${INTERNAL_IP4_MTU:-1350}"
    if [ -n "${INTERNAL_IP4_ADDRESS:-}" ] && [ -n "${TUNDEV:-}" ]; then
      ifconfig "$TUNDEV" inet "$INTERNAL_IP4_ADDRESS" "$INTERNAL_IP4_ADDRESS" netmask 255.255.255.255 mtu "$MTU" up
      route -n delete -ifscope "$TUNDEV" default >/dev/null 2>&1 || true
      route -n add -ifscope "$TUNDEV" default -interface "$TUNDEV" >/dev/null 2>&1 || true
    fi
    ;;
esac
exit 0
"""#

    private static let embeddedVPNCoreScript = #"""
#!/usr/bin/env bash
# overlay-vpn-core v8
set -euo pipefail
CMD="${1:-}"
shift || true
case "$CMD" in
    start-singbox)
        BIN="$1"; CFG="$2"; PID_FILE="$3"; LOG_FILE="$4"
        if [ -f "$PID_FILE" ]; then
            OLD_PID="$(cat "$PID_FILE" 2>/dev/null || true)"
            [ -n "$OLD_PID" ] && kill -TERM "$OLD_PID" 2>/dev/null || true
            rm -f "$PID_FILE"
        fi
        pkill -TERM -f "killswitch.json" 2>/dev/null || true
        "$BIN" check -c "$CFG"
        trap '' HUP
        "$BIN" run -c "$CFG" >> "$LOG_FILE" 2>&1 < /dev/null &
        SB_PID=$!
        disown "$SB_PID" 2>/dev/null || true
        echo "$SB_PID" > "$PID_FILE"
        dscacheutil -flushcache 2>/dev/null || true
        killall -HUP mDNSResponder 2>/dev/null || true
        ;;
    start-openconnect)
        BIN="$1"; PID_FILE="$2"; SERVER="$3"; USER_NAME="${4:-}"; PASSWORD="${5:-}"; EXTRA_ARGS="${6:-}"; LOG_FILE="${7:-/tmp/overlay-openconnect.log}"
        if [ -f "$PID_FILE" ]; then
            OLD_PID="$(cat "$PID_FILE" 2>/dev/null || true)"
            [ -n "$OLD_PID" ] && (kill -INT "$OLD_PID" 2>/dev/null || kill -TERM "$OLD_PID" 2>/dev/null || true)
            rm -f "$PID_FILE"
        fi
        ARGS=("--background" "--non-inter" "--pid-file=$PID_FILE")
        [ -n "$USER_NAME" ] && ARGS+=("--user" "$USER_NAME")
        if [ -n "$EXTRA_ARGS" ]; then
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
        BIN="$1"; PID_FILE="$2"; SERVER="$3"; USER_NAME="${4:-}"; PASSWORD="${5:-}"; EXTRA_ARGS="${6:-}"; LOG_FILE="${7:-/tmp/overlay-openconnect.log}"; GATEWAY_IP="${8:-}"; APPLIED_FILE="${9:-}"; ROUTE_MODE="${10:-lan}"; VPNC_SEC="${11:-/tmp/overlay-vpnc-secondary.sh}"
        if [ -f "$PID_FILE" ]; then
            OLD_PID="$(cat "$PID_FILE" 2>/dev/null || true)"
            [ -n "$OLD_PID" ] && (kill -INT "$OLD_PID" 2>/dev/null || kill -TERM "$OLD_PID" 2>/dev/null || true)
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
        [ -n "$USER_NAME" ] && ARGS+=("--user" "$USER_NAME")
        if [ -n "$EXTRA_ARGS" ]; then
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
        ROUTES_FILE="$1"; APPLIED_FILE="$2"
        GW="$(netstat -rn -f inet 2>/dev/null | awk '$1 == "default" && $4 !~ /^utun/ && $4 !~ /^lo/ && $2 ~ /^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$/ { print $2; exit }')"
        [ -n "$GW" ] || { echo "Could not detect physical LAN gateway" >&2; exit 1; }
        if [ -f "$APPLIED_FILE" ]; then
            while IFS= read -r old_cidr; do [ -n "$old_cidr" ] && route -n delete -net "$old_cidr" >/dev/null 2>&1 || true; done < "$APPLIED_FILE"
            rm -f "$APPLIED_FILE"
        fi
        : > "$APPLIED_FILE"
        if [ -f "$ROUTES_FILE" ]; then
            while IFS= read -r cidr; do
                [ -z "$cidr" ] && continue
                route -n delete -net "$cidr" >/dev/null 2>&1 || true
                if route -n add -net "$cidr" "$GW" >/dev/null 2>&1; then echo "$cidr" >> "$APPLIED_FILE"; fi
            done < "$ROUTES_FILE"
        fi
        dscacheutil -flushcache 2>/dev/null || true
        killall -HUP mDNSResponder 2>/dev/null || true
        ;;
    clear-oc-routes)
        APPLIED_FILE="${1:-}"
        if [ -n "$APPLIED_FILE" ] && [ -f "$APPLIED_FILE" ]; then
            while IFS= read -r old_cidr; do [ -n "$old_cidr" ] && route -n delete -net "$old_cidr" >/dev/null 2>&1 || true; done < "$APPLIED_FILE"
            rm -f "$APPLIED_FILE"
        fi
        ;;
    stop-pid)
        PID="$1"; PID_FILE="${2:-}"; APPLIED_FILE="${3:-}"
        kill -INT "$PID" 2>/dev/null || kill -TERM "$PID" 2>/dev/null || true
        [ -n "$PID_FILE" ] && rm -f "$PID_FILE"
        if [ -n "$APPLIED_FILE" ] && [ -f "$APPLIED_FILE" ]; then
            while IFS= read -r old_cidr; do [ -n "$old_cidr" ] && route -n delete -net "$old_cidr" >/dev/null 2>&1 || true; done < "$APPLIED_FILE"
            rm -f "$APPLIED_FILE"
        fi
        ;;
    stop-all)
        SB_PID="${1:-}"; OC_PID="${2:-}"; APPLIED_FILE="${3:-}"; CONFIG_DIR="${4:-}"
        pkill -TERM -f "sing-box run" 2>/dev/null || true
        pkill -INT openconnect 2>/dev/null || pkill -TERM openconnect 2>/dev/null || true
        [ -n "$SB_PID" ] && rm -f "$SB_PID"
        [ -n "$OC_PID" ] && rm -f "$OC_PID"
        if [ -n "$APPLIED_FILE" ] && [ -f "$APPLIED_FILE" ]; then
            while IFS= read -r old_cidr; do [ -n "$old_cidr" ] && route -n delete -net "$old_cidr" >/dev/null 2>&1 || true; done < "$APPLIED_FILE"
            rm -f "$APPLIED_FILE"
        fi
        if [ -n "$CONFIG_DIR" ] && [ -d "$CONFIG_DIR" ]; then
            for af in "$CONFIG_DIR"/oc_applied_*.txt; do
                [ -f "$af" ] || continue
                while IFS= read -r old_cidr; do [ -n "$old_cidr" ] && route -n delete -net "$old_cidr" >/dev/null 2>&1 || true; done < "$af"
                rm -f "$af"
            done
            rm -f "$CONFIG_DIR"/openconnect-*.pid
        fi
        ;;
    reset-network)
        SB_PID="${1:-}"; OC_PID="${2:-}"; APPLIED_FILE="${3:-}"; CONFIG_DIR="${4:-}"
        pkill -TERM -f "sing-box run" 2>/dev/null || true
        pkill -INT openconnect 2>/dev/null || pkill -TERM openconnect 2>/dev/null || true
        sleep 0.3
        pkill -KILL -f "sing-box run" 2>/dev/null || true
        pkill -KILL openconnect 2>/dev/null || true
        [ -n "$SB_PID" ] && rm -f "$SB_PID"
        [ -n "$OC_PID" ] && rm -f "$OC_PID"
        if [ -n "$APPLIED_FILE" ] && [ -f "$APPLIED_FILE" ]; then
            while IFS= read -r old_cidr; do [ -n "$old_cidr" ] && route -n delete -net "$old_cidr" >/dev/null 2>&1 || true; done < "$APPLIED_FILE"
            rm -f "$APPLIED_FILE"
        fi
        if [ -n "$CONFIG_DIR" ] && [ -d "$CONFIG_DIR" ]; then
            for af in "$CONFIG_DIR"/oc_applied_*.txt; do
                [ -f "$af" ] || continue
                while IFS= read -r old_cidr; do [ -n "$old_cidr" ] && route -n delete -net "$old_cidr" >/dev/null 2>&1 || true; done < "$af"
                rm -f "$af"
            done
            rm -f "$CONFIG_DIR"/openconnect-*.pid
        fi
        route -n delete 0.0.0.0/1 2>/dev/null || true
        route -n delete 128.0.0.0/1 2>/dev/null || true
        route -n delete 172.19.0.0/30 2>/dev/null || true
        route -n delete -inet6 ::/1 2>/dev/null || true
        route -n delete -inet6 8000::/1 2>/dev/null || true
        while IFS= read -r svc; do
            [ -z "$svc" ] && continue
            case "$svc" in "An asterisk"*|"*"*) continue ;; esac
            networksetup -setdnsservers "$svc" Empty 2>/dev/null || true
            networksetup -setsearchdomains "$svc" Empty 2>/dev/null || true
            networksetup -setwebproxystate "$svc" off 2>/dev/null || true
            networksetup -setsecurewebproxystate "$svc" off 2>/dev/null || true
            networksetup -setsocksfirewallproxystate "$svc" off 2>/dev/null || true
            networksetup -setautoproxystate "$svc" off 2>/dev/null || true
        done < <(networksetup -listallnetworkservices 2>/dev/null || true)
        dscacheutil -flushcache 2>/dev/null || true
        killall -HUP mDNSResponder 2>/dev/null || true
        ;;
    *)
        exit 1
        ;;
esac
"""#

    init() {
        ensureConfigDir()
        loadStore()
        refresh()
        pollTimer = Timer.scheduledTimer(withTimeInterval: 6.0, repeats: true) { [weak self] _ in
            self?.refresh()
        }
        pollTimer?.tolerance = 1.5
        syncHealthWatchdogTimer()
        // Check if Kill Switch should arm on startup or auto-connect VPN on launch
        DispatchQueue.main.asyncAfter(deadline: .now() + 3.0) { [weak self] in
            self?.maybeAutoConnectOnLaunch()
        }
    }

    deinit {
        pollTimer?.invalidate()
        healthTimer?.invalidate()
        killSwitchLogTimer?.invalidate()
    }

    // MARK: - Persistence

    private func ensureConfigDir() {
        try? fm.createDirectory(atPath: configDir, withIntermediateDirectories: true)
    }

    private func loadStore() {
        guard let data = try? Data(contentsOf: storeFileURL),
              var decoded = try? JSONDecoder().decode(VPNStoreData.self, from: data) else {
            var fresh = VPNStoreData()
            ensureBuiltInGroups(in: &fresh)
            self.store = fresh
            return
        }
        // Migrate any legacy rules tagged `routeTarget == .secondary` out of Primary lists
        // into the dedicated mode-independent `secondaryRules` list.
        // Avoid passing `&decoded.*` inout while mutating `decoded.secondaryRules` (Swift exclusivity).
        var migrated = false
        var migratedSecondary = decoded.secondaryRules
        var existingSecKeys = Set(migratedSecondary.map { Self.normalizeRuleTarget($0.target).lowercased() })

        func extractSecondary(from list: [VPNRule]) -> [VPNRule] {
            var kept: [VPNRule] = []
            for rule in list {
                if rule.routeTarget == .secondary {
                    let key = Self.normalizeRuleTarget(rule.target).lowercased()
                    if !existingSecKeys.contains(key) {
                        var copy = rule
                        copy.routeTarget = .secondary
                        migratedSecondary.append(copy)
                        existingSecKeys.insert(key)
                    }
                    migrated = true
                } else {
                    kept.append(rule)
                }
            }
            return kept
        }

        decoded.bypassRules = extractSecondary(from: decoded.bypassRules)
        decoded.vpnRules = extractSecondary(from: decoded.vpnRules)
        decoded.secondaryRules = migratedSecondary

        // Migrate legacy rule lists into named `routingGroups` once while keeping every rule intact.
        if migrateIntoRoutingGroups(in: &decoded) {
            migrated = true
        }
        if ensureBuiltInGroups(in: &decoded) {
            migrated = true
        }
        if decoded.defaultRouteGroupID == nil {
            decoded.defaultRouteGroupID = decoded.mode == .vpnDefault
                ? VPNRoutingGroup.generalGroupID
                : VPNRoutingGroup.directGroupID
            migrated = true
        }

        self.store = decoded
        if migrated {
            saveStore()
        }
    }

    @discardableResult
    private func ensureBuiltInGroups(in data: inout VPNStoreData) -> Bool {
        var changed = false
        if !data.routingGroups.contains(where: { $0.id == VPNRoutingGroup.directGroupID }) {
            data.routingGroups.insert(.makeDirectGroup(), at: 0)
            changed = true
        }
        if !data.routingGroups.contains(where: { $0.id == VPNRoutingGroup.generalGroupID }) {
            let insertAt = min(1, data.routingGroups.count)
            data.routingGroups.insert(.makeGeneralGroup(), at: insertAt)
            changed = true
        }
        return changed
    }

    private func migrateIntoRoutingGroups(in data: inout VPNStoreData) -> Bool {
        guard data.routingGroups.isEmpty else { return false }

        func dedupe(_ list: [VPNRule]) -> [VPNRule] {
            var seen = Set<String>()
            var out: [VPNRule] = []
            for r in list {
                let key = Self.normalizeRuleTarget(r.target).lowercased()
                guard !key.isEmpty, seen.insert(key).inserted else { continue }
                out.append(r)
            }
            return out
        }

        var groups: [VPNRoutingGroup] = [
            .makeDirectGroup(rules: dedupe(data.bypassRules)),
            .makeGeneralGroup(rules: dedupe(data.vpnRules))
        ]
        var serverGroupMap = data.serverGroupIDs

        // Bucket legacy secondary rules by explicit `targetServerID` or shared `vpn2` group
        var vpn2Rules: [VPNRule] = []
        var perServerBuckets: [String: [VPNRule]] = [:]
        for r in data.secondaryRules {
            if let sid = r.targetServerID, !sid.isEmpty, sid != data.secondaryServerID {
                perServerBuckets[sid, default: []].append(r)
            } else {
                vpn2Rules.append(r)
            }
        }

        if !vpn2Rules.isEmpty || data.secondaryServerID != nil {
            let secServer = data.secondaryServerID.flatMap { sid in data.servers.first(where: { $0.id == sid }) }
            let gName = secServer.map { "\($0.displayName)" } ?? "VPN 2"
            groups.append(VPNRoutingGroup(
                id: VPNRoutingGroup.vpn2GroupID,
                name: gName,
                colorHex: "a855f7",
                isBuiltIn: false,
                isDirect: false,
                rules: dedupe(vpn2Rules),
                activeOwnerServerID: data.secondaryServerID
            ))
            if let secID = data.secondaryServerID {
                serverGroupMap[secID] = VPNRoutingGroup.vpn2GroupID
            }
        }

        let palette = VPNRoutingGroup.presetColorHexes
        var colorIdx = 2
        for (sid, rules) in perServerBuckets.sorted(by: { $0.key < $1.key }) {
            let gid = "srv_\(sid)"
            let name = data.servers.first(where: { $0.id == sid })?.displayName ?? "Custom VPN"
            groups.append(VPNRoutingGroup(
                id: gid,
                name: name,
                colorHex: palette[colorIdx % palette.count],
                isBuiltIn: false,
                isDirect: false,
                rules: dedupe(rules),
                activeOwnerServerID: sid
            ))
            serverGroupMap[sid] = gid
            colorIdx += 1
        }

        if let selID = data.selectedServerID, serverGroupMap[selID] == nil {
            serverGroupMap[selID] = VPNRoutingGroup.generalGroupID
        }

        data.routingGroups = groups
        data.serverGroupIDs = serverGroupMap
        data.defaultRouteGroupID = data.mode == .vpnDefault
            ? VPNRoutingGroup.generalGroupID
            : VPNRoutingGroup.directGroupID
        return true
    }

    // MARK: - Routing Groups, Global Default Network & Real-Time Conflict Detection

    var effectiveDefaultRouteGroupID: String {
        if let gid = store.defaultRouteGroupID,
           store.routingGroups.contains(where: { $0.id == gid }) {
            return gid
        }
        return store.mode == .vpnDefault
            ? VPNRoutingGroup.generalGroupID
            : VPNRoutingGroup.directGroupID
    }

    func routingGroup(id: String) -> VPNRoutingGroup? {
        store.routingGroups.first(where: { $0.id == id })
    }

    func groupID(for serverID: String) -> String {
        if let assigned = store.serverGroupIDs[serverID],
           store.routingGroups.contains(where: { $0.id == assigned && !$0.isDirect }) {
            return assigned
        }
        return VPNRoutingGroup.generalGroupID
    }

    func routingGroup(for serverID: String) -> VPNRoutingGroup? {
        routingGroup(id: groupID(for: serverID))
    }

    func setServerGroup(_ groupID: String, for serverID: String) {
        guard let g = routingGroup(id: groupID), !g.isDirect else { return }
        store.serverGroupIDs[serverID] = groupID
        // Make this server the preferred owner if it's currently connected
        if activeConnection(for: serverID) != nil,
           let idx = store.routingGroups.firstIndex(where: { $0.id == groupID }) {
            store.routingGroups[idx].activeOwnerServerID = serverID
        }
        if liveStatus.connected { hasPendingRuleChanges = true }
        saveStore()
        setFeedback("Assigned to group \(g.name)")
    }

    func setGroupActiveOwner(_ serverID: String, for groupID: String) {
        guard let idx = store.routingGroups.firstIndex(where: { $0.id == groupID }) else { return }
        store.routingGroups[idx].activeOwnerServerID = serverID
        if liveStatus.connected { hasPendingRuleChanges = true }
        saveStore()
        let name = allServers.first(where: { $0.id == serverID })?.displayName ?? "VPN"
        setFeedback("\(name) now owns \(store.routingGroups[idx].name)")
    }

    func activeConnections(inGroup groupID: String) -> [VPNLiveConnection] {
        activeConnections.filter { self.groupID(for: $0.serverID) == groupID }
    }

    func activeOwnerConnection(forGroup groupID: String) -> VPNLiveConnection? {
        let members = activeConnections(inGroup: groupID)
        guard !members.isEmpty else { return nil }
        if let pref = routingGroup(id: groupID)?.activeOwnerServerID,
           let matched = members.first(where: { $0.serverID == pref }) {
            return matched
        }
        // Default to the most recently connected VPN in this group
        return members.last
    }

    func setDefaultRouteGroup(_ groupID: String) {
        guard store.routingGroups.contains(where: { $0.id == groupID }) else { return }
        store.defaultRouteGroupID = groupID
        store.mode = (groupID == VPNRoutingGroup.directGroupID) ? .directDefault : .vpnDefault
        if liveStatus.connected { hasPendingRuleChanges = true }
        saveStore()
        let gName = routingGroup(id: groupID)?.name ?? "Default"
        setFeedback("All unmatched traffic → \(gName)")
    }

    @discardableResult
    func createRoutingGroup(name: String, colorHex: String) -> VPNRoutingGroup? {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let group = VPNRoutingGroup(
            id: "grp_\(UUID().uuidString.prefix(8).lowercased())",
            name: trimmed,
            colorHex: colorHex,
            isBuiltIn: false,
            isDirect: false,
            rules: []
        )
        store.routingGroups.append(group)
        saveStore()
        setFeedback("Created group \(trimmed)")
        return group
    }

    func renameRoutingGroup(_ groupID: String, name: String, colorHex: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              let idx = store.routingGroups.firstIndex(where: { $0.id == groupID }),
              !store.routingGroups[idx].isDirect else { return }
        store.routingGroups[idx].name = trimmed
        store.routingGroups[idx].colorHex = colorHex
        saveStore()
        setFeedback("Updated group \(trimmed)")
    }

    func deleteRoutingGroup(_ groupID: String) {
        guard let idx = store.routingGroups.firstIndex(where: { $0.id == groupID }),
              !store.routingGroups[idx].isBuiltIn else { return }
        let name = store.routingGroups[idx].name
        store.routingGroups.remove(at: idx)
        for (sid, gid) in store.serverGroupIDs where gid == groupID {
            store.serverGroupIDs[sid] = VPNRoutingGroup.generalGroupID
        }
        if store.defaultRouteGroupID == groupID {
            store.defaultRouteGroupID = VPNRoutingGroup.generalGroupID
        }
        if liveStatus.connected { hasPendingRuleChanges = true }
        saveStore()
        setFeedback("Deleted group \(name)")
    }

    func addRuleResult(
        toGroup groupID: String,
        target: String,
        type: VPNRuleType? = nil,
        label: String = "",
        tag: String = ""
    ) -> RuleAddResult {
        let cleaned = Self.normalizeRuleTarget(target)
        guard !cleaned.isEmpty,
              let gIdx = store.routingGroups.firstIndex(where: { $0.id == groupID }) else {
            return .invalid
        }
        let key = cleaned.lowercased()
        if let existing = store.routingGroups[gIdx].rules.first(where: {
            Self.normalizeRuleTarget($0.target).lowercased() == key
        }) {
            setFeedback("Already in \(store.routingGroups[gIdx].name): \(existing.target)", isError: true)
            return .duplicate(existing)
        }
        let resolvedType: VPNRuleType
        if let type {
            resolvedType = (type == .domain && Self.detectRuleType(for: cleaned) == .pattern) ? .pattern : type
        } else {
            resolvedType = Self.detectRuleType(for: cleaned)
        }
        let rule = VPNRule(
            target: cleaned,
            type: resolvedType,
            label: label,
            tag: tag.trimmingCharacters(in: .whitespacesAndNewlines),
            routeTarget: store.routingGroups[gIdx].isDirect ? .direct : .primary
        )
        store.routingGroups[gIdx].rules.append(rule)
        if liveStatus.connected { hasPendingRuleChanges = true }
        saveStore()
        setFeedback("Added \(cleaned) → \(store.routingGroups[gIdx].name)")
        return .added(rule)
    }

    func toggleRule(_ rule: VPNRule, inGroup groupID: String) {
        guard let gIdx = store.routingGroups.firstIndex(where: { $0.id == groupID }),
              let rIdx = store.routingGroups[gIdx].rules.firstIndex(where: { $0.id == rule.id }) else { return }
        store.routingGroups[gIdx].rules[rIdx].enabled.toggle()
        if liveStatus.connected { hasPendingRuleChanges = true }
        saveStore()
    }

    func deleteRule(_ rule: VPNRule, inGroup groupID: String) {
        guard let gIdx = store.routingGroups.firstIndex(where: { $0.id == groupID }) else { return }
        store.routingGroups[gIdx].rules.removeAll { $0.id == rule.id }
        if liveStatus.connected { hasPendingRuleChanges = true }
        saveStore()
    }

    func moveRule(_ rule: VPNRule, fromGroup sourceID: String, toGroup destID: String) {
        guard sourceID != destID,
              let sIdx = store.routingGroups.firstIndex(where: { $0.id == sourceID }),
              let dIdx = store.routingGroups.firstIndex(where: { $0.id == destID }) else { return }
        store.routingGroups[sIdx].rules.removeAll { $0.id == rule.id }
        let key = Self.normalizeRuleTarget(rule.target).lowercased()
        if !store.routingGroups[dIdx].rules.contains(where: { Self.normalizeRuleTarget($0.target).lowercased() == key }) {
            var copy = rule
            copy.routeTarget = store.routingGroups[dIdx].isDirect ? .direct : .primary
            copy.targetServerID = nil
            store.routingGroups[dIdx].rules.append(copy)
        }
        if liveStatus.connected { hasPendingRuleChanges = true }
        saveStore()
        setFeedback("Moved \(rule.target) → \(store.routingGroups[dIdx].name)")
    }

    func updateRuleTag(_ rule: VPNRule, inGroup groupID: String, tag: String) {
        guard let gIdx = store.routingGroups.firstIndex(where: { $0.id == groupID }),
              let rIdx = store.routingGroups[gIdx].rules.firstIndex(where: { $0.id == rule.id }) else { return }
        store.routingGroups[gIdx].rules[rIdx].tag = tag.trimmingCharacters(in: .whitespacesAndNewlines)
        saveStore()
    }

    func setGroupRulesEnabled(_ rules: [VPNRule], inGroup groupID: String, enabled: Bool) {
        guard let gIdx = store.routingGroups.firstIndex(where: { $0.id == groupID }) else { return }
        let ids = Set(rules.map(\.id))
        for i in store.routingGroups[gIdx].rules.indices where ids.contains(store.routingGroups[gIdx].rules[i].id) {
            store.routingGroups[gIdx].rules[i].enabled = enabled
        }
        if liveStatus.connected { hasPendingRuleChanges = true }
        saveStore()
        setFeedback("\(enabled ? "Enabled" : "Disabled") \(ids.count) rule(s)")
    }

    func deleteGroupRules(_ rules: [VPNRule], inGroup groupID: String) {
        guard let gIdx = store.routingGroups.firstIndex(where: { $0.id == groupID }) else { return }
        let ids = Set(rules.map(\.id))
        store.routingGroups[gIdx].rules.removeAll { ids.contains($0.id) }
        if liveStatus.connected { hasPendingRuleChanges = true }
        saveStore()
        setFeedback("Removed \(ids.count) rule(s)")
    }

    func addPresetRules(service: String, toGroup groupID: String) {
        let presets: [(String, VPNRuleType, String)]
        switch service {
        case "Iran (.ir)":
            presets = [("*.ir", .pattern, "All .ir domains")]
        case "Google & YouTube":
            presets = [
                ("google.com", .domain, "Google"),
                ("youtube.com", .domain, "YouTube"),
                ("googlevideo.com", .domain, "YouTube Video"),
                ("gstatic.com", .domain, "Google Static")
            ]
        case "Steam & Gaming":
            presets = [
                ("steampowered.com", .domain, "Steam"),
                ("steamcommunity.com", .domain, "Steam"),
                ("steamstatic.com", .domain, "Steam CDN"),
                ("valve.net", .domain, "Valve")
            ]
        case "Telegram":
            presets = [
                ("telegram.org", .domain, "Telegram"),
                ("t.me", .domain, "Telegram"),
                ("91.108.4.0/22", .ipCidr, "Telegram DC"),
                ("149.154.160.0/20", .ipCidr, "Telegram DC")
            ]
        case "Apple & iCloud":
            presets = [
                ("apple.com", .domain, "Apple"),
                ("icloud.com", .domain, "iCloud"),
                ("mzstatic.com", .domain, "Apple CDN")
            ]
        default:
            presets = []
        }
        var added = 0
        for (target, type, label) in presets {
            if case .added = addRuleResult(toGroup: groupID, target: target, type: type, label: label) {
                added += 1
            }
        }
        if added > 0 {
            setFeedback("Added \(added) \(service) rule(s)")
        }
    }

    /// Detects real routing conflicts:
    /// - Exact duplicates across groups (noting which group wins — last connected between two active VPN groups).
    /// - Overlapping rules ONLY when two *non-Direct* VPN groups both have a live connected VPN at the same time
    ///   (having `*.iust.ac.ir` in a VPN group override `*.ir` in Direct / Bypass is intentional and NOT warned).
    /// - Multiple simultaneously connected VPNs assigned to the same group (last connected owns traffic by default).
    /// - Rules matching an active OpenConnect / FortiClient gateway host.
    func detectRoutingConflicts() -> [VPNRoutingConflict] {
        var conflicts: [VPNRoutingConflict] = []
        let groups = store.routingGroups

        var connectOrderByGroupID: [String: Int] = [:]
        for (idx, conn) in activeConnections.enumerated() {
            let gid = groupID(for: conn.serverID)
            connectOrderByGroupID[gid] = idx + 1
        }
        func liveOrder(_ g: VPNRoutingGroup) -> Int? {
            guard !g.isDirect else { return nil }
            return connectOrderByGroupID[g.id]
        }

        // 1. Exact duplicate rules enabled across DIFFERENT groups
        var seenTargets: [String: (group: VPNRoutingGroup, rule: VPNRule)] = [:]
        for g in groups {
            for r in g.rules where r.enabled {
                let key = Self.normalizeRuleTarget(r.target).lowercased()
                guard !key.isEmpty else { continue }
                if let prev = seenTargets[key], prev.group.id != g.id {
                    let orderA = liveOrder(prev.group)
                    let orderB = liveOrder(g)
                    let winner: String
                    if let oA = orderA, let oB = orderB {
                        winner = oB >= oA ? "\(g.name) (last connected)" : "\(prev.group.name) (last connected)"
                    } else if !g.isDirect && prev.group.isDirect {
                        winner = g.name
                    } else if g.isDirect && !prev.group.isDirect {
                        winner = prev.group.name
                    } else {
                        winner = g.name
                    }
                    conflicts.append(VPNRoutingConflict(
                        id: "dup_\(key)_\(prev.group.id)_\(g.id)",
                        severity: .error,
                        title: "Duplicate rule: \(r.target)",
                        detail: "In both \(prev.group.name) & \(g.name) — \(winner) wins.",
                        ruleID: r.id,
                        groupID: g.id,
                        otherGroupID: prev.group.id
                    ))
                } else {
                    seenTargets[key] = (g, r)
                }
            }
        }

        // 2. Overlapping domain suffix rules ONLY when BOTH groups are non-Direct VPN groups with live connections.
        //    (e.g. `*.iust.ac.ir` in IUST overriding `*.ir` in Direct / Bypass is intentional — no warning!)
        let activeVPNSuffixEntries: [(group: VPNRoutingGroup, rule: VPNRule, suffix: String, order: Int)] = groups.compactMap { g -> [(VPNRoutingGroup, VPNRule, String, Int)]? in
            guard let order = liveOrder(g) else { return nil }
            return g.rules.compactMap { r in
                guard r.enabled,
                      case .suffix(let s) = SingBoxDomainMatcher.compile(target: r.target, type: r.type) else {
                    return nil
                }
                return (g, r, s, order)
            }
        }.flatMap { $0 }

        for i in activeVPNSuffixEntries.indices {
            let a = activeVPNSuffixEntries[i]
            for j in activeVPNSuffixEntries.indices where i != j {
                let b = activeVPNSuffixEntries[j]
                guard a.group.id != b.group.id else { continue }
                if a.suffix.count > b.suffix.count && a.suffix.hasSuffix(".\(b.suffix)") {
                    let lastGroup = a.order >= b.order ? a.group.name : b.group.name
                    conflicts.append(VPNRoutingConflict(
                        id: "ovr_\(a.rule.id)_\(b.rule.id)",
                        severity: .warning,
                        title: "\(a.rule.target) (\(a.group.name)) overlaps \(b.rule.target) (\(b.group.name))",
                        detail: "Both VPN groups connected — \(a.rule.target) wins (specificity); \(lastGroup) wins ties.",
                        ruleID: a.rule.id,
                        groupID: a.group.id,
                        otherGroupID: b.group.id
                    ))
                    break
                }
            }
        }

        // 3. Multiple simultaneously connected VPNs assigned to the same group
        for g in groups where !g.isDirect {
            let live = activeConnections(inGroup: g.id)
            if live.count > 1 {
                let owner = activeOwnerConnection(forGroup: g.id)
                let standbyNames = live.filter { $0.serverID != owner?.serverID }.map(\.slotLabel).joined(separator: ", ")
                conflicts.append(VPNRoutingConflict(
                    id: "shared_\(g.id)",
                    severity: .warning,
                    title: "\(live.count) connected VPNs in \(g.name)",
                    detail: "\(owner?.slotLabel ?? "Last connected") owns traffic by default; \(standbyNames) is standby.",
                    groupID: g.id
                ))
            }
        }

        // 4. Rule matching an active OpenConnect / FortiClient gateway host
        let activeOC = activeConnections.filter { $0.kind == "openconnect" }
        for oc in activeOC {
            guard let srv = allServers.first(where: { $0.id == oc.serverID }),
                  let gwHost = Self.resolveIPv4Host(from: srv.address) ?? (srv.address.isEmpty ? nil : srv.address.lowercased()) else {
                continue
            }
            for g in groups {
                for r in g.rules where r.enabled {
                    let t = Self.normalizeRuleTarget(r.target).lowercased()
                    if t == gwHost || t == srv.address.lowercased() {
                        conflicts.append(VPNRoutingConflict(
                            id: "gw_\(oc.serverID)_\(r.id)",
                            severity: .warning,
                            title: "Gateway auto-protected: \(srv.address)",
                            detail: "\(oc.slotLabel)'s gateway ignores rule in \(g.name) to prevent loops.",
                            ruleID: r.id,
                            groupID: g.id
                        ))
                    }
                }
            }
        }

        return conflicts
    }

    /// Returns any real duplicate or live VPN-vs-VPN overlap note for a specific rule row.
    /// Does NOT warn when a VPN group rule intentionally overrides a broader `Direct / Bypass` rule.
    func conflictNote(for rule: VPNRule, inGroup groupID: String) -> (text: String, isError: Bool)? {
        guard rule.enabled else { return nil }
        let key = Self.normalizeRuleTarget(rule.target).lowercased()
        for g in store.routingGroups where g.id != groupID {
            for other in g.rules where other.enabled {
                if Self.normalizeRuleTarget(other.target).lowercased() == key {
                    return ("Dup in \(g.name)", true)
                }
            }
        }
        guard let thisGroup = routingGroup(id: groupID),
              !thisGroup.isDirect,
              activeOwnerConnection(forGroup: groupID) != nil else {
            return nil
        }
        if case .suffix(let sub) = SingBoxDomainMatcher.compile(target: rule.target, type: rule.type) {
            var bestBase: (groupName: String, suffix: String)? = nil
            for g in store.routingGroups where g.id != groupID && !g.isDirect {
                guard activeOwnerConnection(forGroup: g.id) != nil else { continue }
                for other in g.rules where other.enabled {
                    guard case .suffix(let base) = SingBoxDomainMatcher.compile(target: other.target, type: other.type) else { continue }
                    if sub.count > base.count && sub.hasSuffix(".\(base)") {
                        if bestBase == nil || base.count > (bestBase?.suffix.count ?? 0) {
                            bestBase = (g.name, base)
                        }
                    }
                }
            }
            if let bestBase {
                return ("Overrides *.\(bestBase.suffix) (\(bestBase.groupName))", false)
            }
        }
        return nil
    }

    func saveStore() {
        ensureConfigDir()
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? encoder.encode(store) {
            try? data.write(to: storeFileURL, options: .atomic)
        }
    }

    // MARK: - Live Status Polling (100% Native, Detects Already-Running VPN Across Restarts)

    private func saveActiveSession(
        server: VPNServerConfig,
        providerKind: String,
        secondary: VPNServerConfig? = nil,
        secondaryKind: String? = nil,
        connections: [VPNLiveConnection]? = nil
    ) {
        ensureConfigDir()
        let activeConns = connections ?? activeConnections
        let defaultConn = activeConns.first(where: \.isDefault) ?? activeConns.first
        let firstNonDefault = activeConns.first(where: { $0.serverID != defaultConn?.serverID })
        let session = ActiveVPNSession(
            serverID: defaultConn?.serverID ?? server.id,
            serverName: defaultConn?.serverName ?? server.displayName,
            providerKind: providerKind,
            startedAt: Date(),
            secondaryServerID: firstNonDefault?.serverID ?? secondary?.id,
            secondaryServerName: firstNonDefault?.serverName ?? secondary?.displayName,
            secondaryKind: firstNonDefault?.kind ?? secondaryKind,
            connections: activeConns.isEmpty ? nil : activeConns
        )
        if let data = try? JSONEncoder().encode(session) {
            try? data.write(to: activeSessionURL, options: .atomic)
        }
    }

    private func saveActiveSession(connections: [VPNLiveConnection], providerKind: String) {
        ensureConfigDir()
        guard let defaultConn = connections.first(where: \.isDefault) ?? connections.first else {
            clearActiveSession()
            return
        }
        let firstNonDefault = connections.first(where: { $0.serverID != defaultConn.serverID })
        let session = ActiveVPNSession(
            serverID: defaultConn.serverID,
            serverName: defaultConn.serverName,
            providerKind: providerKind,
            startedAt: Date(),
            secondaryServerID: firstNonDefault?.serverID,
            secondaryServerName: firstNonDefault?.serverName,
            secondaryKind: firstNonDefault?.kind,
            connections: connections
        )
        if let data = try? JSONEncoder().encode(session) {
            try? data.write(to: activeSessionURL, options: .atomic)
        }
    }

    private func loadActiveSession() -> ActiveVPNSession? {
        guard let data = try? Data(contentsOf: activeSessionURL),
              let session = try? JSONDecoder().decode(ActiveVPNSession.self, from: data) else {
            return nil
        }
        return session
    }

    private func clearActiveSession() {
        try? fm.removeItem(at: activeSessionURL)
    }

    func refresh() {
        refreshLock.lock()
        if isRefreshInFlight {
            refreshLock.unlock()
            return
        }
        isRefreshInFlight = true
        refreshLock.unlock()

        DispatchQueue.global(qos: .utility).async { [weak self] in
            guard let self else { return }
            defer {
                self.refreshLock.lock()
                self.isRefreshInFlight = false
                self.refreshLock.unlock()
            }

            // Fast in-process tunnel interface check (0.01ms via getifaddrs, zero subprocess)
            let tunnelIface = Self.detectActiveIPv4TunnelInterface()
            let hasActiveTunnel = !tunnelIface.isEmpty
            let neList = self.querySystemVPNs()
            let sbPID = self.findRunningPID(pidFile: self.singBoxPIDFile, processMatch: "sing-box", allowSubprocessFallback: false)
            let ksPID = self.findRunningPID(pidFile: self.killSwitchPIDFile, processMatch: "killswitch.json", allowSubprocessFallback: false)
            let ocPID = self.findRunningPID(pidFile: self.openConnectPIDFile, processMatch: "openconnect", allowSubprocessFallback: hasActiveTunnel)
            let connectedNE = neList.first(where: { $0.extraArgs == "Connected" })
            let savedSession = self.loadActiveSession()

            var status = VPNLiveStatus()
            var restoredConns: [VPNLiveConnection] = []

            if let pid = sbPID {
                status.connected = true
                status.providerKind = "sing-box"
                status.activePID = pid
                status.iface = tunnelIface
                status.primaryTunnelIP = Self.ipv4Address(forInterface: tunnelIface)

                // Restore full multi-VPN connection list when present
                if let savedList = savedSession?.connections, !savedList.isEmpty {
                    for var conn in savedList {
                        if conn.kind == "openconnect" {
                            let pidF = conn.pidFile ?? self.openConnectPIDFile
                            let alivePID = self.findRunningPID(pidFile: pidF, processMatch: "openconnect", allowSubprocessFallback: false)
                            if let alivePID {
                                conn.pid = alivePID
                                if !conn.iface.isEmpty {
                                    conn.tunnelIP = Self.ipv4Address(forInterface: conn.iface)
                                }
                                restoredConns.append(conn)
                            }
                        } else {
                            conn.iface = tunnelIface
                            conn.tunnelIP = status.primaryTunnelIP
                            conn.pid = pid
                            restoredConns.append(conn)
                        }
                    }
                } else {
                    // Legacy session format (single/dual)
                    let resolvedID = (savedSession?.providerKind == "sing-box" ? savedSession?.serverID : nil) ?? self.store.selectedServerID
                    let matchedSrv = self.store.servers.first(where: { $0.id == resolvedID })
                    if let rid = resolvedID {
                        restoredConns.append(VPNLiveConnection(
                            serverID: rid,
                            serverName: matchedSrv?.displayName ?? savedSession?.serverName ?? "sing-box",
                            proto: matchedSrv?.proto ?? .vless,
                            slotIndex: 1,
                            outboundTag: "vpn_1",
                            dnsTag: "remote_1",
                            upstream: .systemNetwork,
                            kind: "sing-box-mux",
                            iface: tunnelIface,
                            tunnelIP: status.primaryTunnelIP,
                            pid: pid,
                            isDefault: true
                        ))
                    }
                    if let secID = savedSession?.secondaryServerID,
                       let secKind = savedSession?.secondaryKind,
                       secKind != "none" {
                        let secServer = self.store.servers.first(where: { $0.id == secID })
                        if secKind == "openconnect", ocPID != nil {
                            let secIface = Self.detectNonSingBoxTunnelInterface()
                            restoredConns.append(VPNLiveConnection(
                                serverID: secID,
                                serverName: secServer?.displayName ?? savedSession?.secondaryServerName ?? "VPN 2",
                                proto: secServer?.proto ?? .openconnect,
                                slotIndex: 2,
                                outboundTag: "vpn_2",
                                dnsTag: "remote_2",
                                upstream: self.store.serverUpstreams[secID] ?? .systemNetwork,
                                kind: "openconnect",
                                iface: secIface,
                                tunnelIP: Self.ipv4Address(forInterface: secIface),
                                pid: ocPID,
                                pidFile: self.openConnectPIDFile,
                                appliedRoutesFile: self.ocAppliedRoutesFile,
                                logFile: "\(self.configDir)/openconnect.log",
                                isDefault: false
                            ))
                        } else if secKind == "sing-box-mux" {
                            restoredConns.append(VPNLiveConnection(
                                serverID: secID,
                                serverName: secServer?.displayName ?? savedSession?.secondaryServerName ?? "VPN 2",
                                proto: secServer?.proto ?? .vless,
                                slotIndex: 2,
                                outboundTag: "vpn_2",
                                dnsTag: "remote_2",
                                upstream: self.store.serverUpstreams[secID] ?? .systemNetwork,
                                kind: "sing-box-mux",
                                iface: tunnelIface,
                                tunnelIP: status.primaryTunnelIP,
                                pid: pid,
                                isDefault: false
                            ))
                        }
                    }
                }

                // Ensure slot order & default flag are consistent
                if !restoredConns.isEmpty && !restoredConns.contains(where: \.isDefault) {
                    restoredConns[0].isDefault = true
                }
                let defaultConn = restoredConns.first(where: \.isDefault) ?? restoredConns.first
                if let dc = defaultConn {
                    status.activeServerID = dc.serverID
                    status.providerLabel = dc.serverName
                } else {
                    let resolvedID = (savedSession?.providerKind == "sing-box" ? savedSession?.serverID : nil) ?? self.store.selectedServerID
                    status.activeServerID = resolvedID
                    status.providerLabel = self.store.servers.first(where: { $0.id == resolvedID })?.displayName ?? savedSession?.serverName ?? "sing-box"
                }
                if let sec = restoredConns.first(where: { $0.serverID != defaultConn?.serverID }) {
                    status.secondaryConnected = true
                    status.secondaryServerID = sec.serverID
                    status.secondaryLabel = sec.serverName
                    status.secondaryKind = sec.kind
                    status.secondaryIface = sec.iface
                    status.secondaryTunnelIP = sec.tunnelIP
                }
            } else if let pid = ocPID {
                status.connected = true
                status.providerKind = "openconnect"
                status.activePID = pid
                let resolvedID = (savedSession?.providerKind == "openconnect" ? savedSession?.serverID : nil) ?? self.store.selectedServerID
                status.activeServerID = resolvedID
                let matchedSrv = self.store.servers.first(where: { $0.id == resolvedID })
                let matchedName = matchedSrv?.displayName ?? savedSession?.serverName ?? "OpenConnect"
                status.providerLabel = matchedName
                status.iface = tunnelIface
                status.primaryTunnelIP = Self.ipv4Address(forInterface: tunnelIface)
                if let rid = resolvedID {
                    restoredConns = [VPNLiveConnection(
                        serverID: rid,
                        serverName: matchedName,
                        proto: matchedSrv?.proto ?? .openconnect,
                        slotIndex: 1,
                        outboundTag: "vpn_1",
                        dnsTag: "remote_1",
                        upstream: .systemNetwork,
                        kind: "openconnect",
                        iface: tunnelIface,
                        tunnelIP: status.primaryTunnelIP,
                        pid: pid,
                        pidFile: self.openConnectPIDFile,
                        appliedRoutesFile: self.ocAppliedRoutesFile,
                        logFile: "\(self.configDir)/openconnect.log",
                        isDefault: true
                    )]
                }
            } else if let ne = connectedNE {
                status.connected = true
                status.providerKind = "systemVPN"
                status.activeServiceName = ne.serviceName
                status.activeServerID = ne.id
                status.providerLabel = ne.displayName
                status.iface = tunnelIface
                status.primaryTunnelIP = Self.ipv4Address(forInterface: tunnelIface)
                restoredConns = [VPNLiveConnection(
                    serverID: ne.id,
                    serverName: ne.displayName,
                    proto: .systemVPN,
                    slotIndex: 1,
                    outboundTag: "vpn_1",
                    dnsTag: "remote_1",
                    upstream: .systemNetwork,
                    kind: "systemVPN",
                    iface: tunnelIface,
                    tunnelIP: status.primaryTunnelIP,
                    isDefault: true
                )]
            } else if savedSession != nil {
                self.clearActiveSession()
            }

            DispatchQueue.main.async {
                if self.systemVPNs != neList {
                    self.systemVPNs = neList
                }
                if self.activeConnections != restoredConns {
                    self.activeConnections = restoredConns
                }
                let ksRunning = (ksPID != nil) && !status.connected
                if self.isKillSwitchActive != ksRunning {
                    self.isKillSwitchActive = ksRunning
                    self.syncKillSwitchLogWatcher()
                }
                let prev = self.liveStatus
                let samePrimary = prev.connected && status.connected && prev.activeServerID == status.activeServerID && prev.iface == status.iface
                if samePrimary {
                    status.primaryPublicIP = prev.primaryPublicIP
                }
                if prev != status {
                    let wasConnected = prev.connected
                    self.liveStatus = status
                    if !status.connected {
                        self.connectionHealth = .idle
                        self.consecutiveHealthFailures = 0
                        if wasConnected {
                            self.armKillSwitchIfNeeded()
                        }
                    } else if !wasConnected || !samePrimary {
                        self.isKillSwitchActive = false
                        self.syncKillSwitchLogWatcher()
                        self.fetchPublicIP()
                        // Auto-connect VPN 2 if launch auto-connect requested it
                        if self.pendingAutoConnectSecondary {
                            self.pendingAutoConnectSecondary = false
                            if let secID = self.store.secondaryServerID,
                               let sec = self.allServers.first(where: { $0.id == secID }),
                               !status.secondaryConnected,
                               sec.id != status.activeServerID {
                                DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self = self] in
                                    self?.connectSecondaryServer(sec)
                                }
                            }
                        }
                        // Run an initial real tunnel check shortly after connecting
                        DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) { [weak self = self] in
                            self?.checkConnectionHealth(autoRestartOnFailure: false)
                        }
                    } else if status.primaryPublicIP.isEmpty {
                        self.fetchPublicIP()
                    }
                } else if status.connected && status.primaryPublicIP.isEmpty {
                    self.fetchPublicIP()
                }
                if status.connected, let activeID = status.activeServerID, self.store.selectedServerID != activeID {
                    self.store.selectedServerID = activeID
                }
            }
        }
    }

    func isServerConnected(_ server: VPNServerConfig) -> Bool {
        if server.proto == .systemVPN {
            return server.extraArgs == "Connected"
        }
        if activeConnections.contains(where: { $0.serverID == server.id }) {
            return true
        }
        return liveStatus.connected && liveStatus.activeServerID == server.id
    }

    func isSecondaryServerConnected(_ server: VPNServerConfig) -> Bool {
        if let conn = activeConnections.first(where: { $0.serverID == server.id }) {
            return !conn.isDefault
        }
        return liveStatus.secondaryConnected && liveStatus.secondaryServerID == server.id
    }

    func activeConnection(for serverID: String) -> VPNLiveConnection? {
        activeConnections.first(where: { $0.serverID == serverID })
    }

    func connectionSlotLabel(for serverID: String) -> String? {
        activeConnection(for: serverID)?.slotLabel
    }

    var secondaryServer: VPNServerConfig? {
        guard let id = liveStatus.secondaryServerID ?? store.secondaryServerID else { return nil }
        return allServers.first(where: { $0.id == id })
    }

    // MARK: - Per-Server Upstream Network (System Network vs VPN-over-VPN Chaining)

    func upstream(for serverID: String) -> VPNUpstream {
        store.serverUpstreams[serverID] ?? .systemNetwork
    }

    func setUpstream(_ upstream: VPNUpstream, for serverID: String) {
        if case .systemNetwork = upstream {
            store.serverUpstreams.removeValue(forKey: serverID)
        } else {
            if wouldCreateCycle(serverID: serverID, upstream: upstream) {
                setFeedback("Cannot chain VPNs in a loop", isError: true)
                return
            }
            store.serverUpstreams[serverID] = upstream
        }
        saveStore()
        // If this server is already live inside multi-VPN sing-box, mark pending reload
        if let idx = activeConnections.firstIndex(where: { $0.serverID == serverID }),
           activeConnections[idx].kind == "sing-box-mux" {
            activeConnections[idx].upstream = upstream
            hasPendingRuleChanges = true
        }
    }

    func wouldCreateCycle(serverID: String, upstream: VPNUpstream) -> Bool {
        guard case .vpn(let startParent) = upstream else { return false }
        if startParent == serverID { return true }
        var visited: Set<String> = [serverID]
        var cursor: String? = startParent
        while let cur = cursor {
            if !visited.insert(cur).inserted { return true }
            if let live = activeConnection(for: cur) {
                cursor = live.upstream.parentServerID
            } else {
                cursor = store.serverUpstreams[cur]?.parentServerID
            }
        }
        return false
    }

    /// Returns all active VPN connections that `serverID` can safely chain through without loops.
    func availableLiveParents(for serverID: String) -> [VPNLiveConnection] {
        activeConnections.filter { conn in
            conn.serverID != serverID
                && conn.proto != .systemVPN
                && !wouldCreateCycle(serverID: serverID, upstream: .vpn(serverID: conn.serverID))
        }
    }

    func upstreamDisplayName(_ upstream: VPNUpstream) -> String {
        switch upstream {
        case .systemNetwork:
            return "System Network"
        case .vpn(let pid):
            if let live = activeConnection(for: pid) {
                return "\(live.slotLabel) · \(live.serverName)"
            }
            if let srv = allServers.first(where: { $0.id == pid }) {
                return srv.displayName
            }
            return "VPN"
        }
    }

    // MARK: - Auto-Connect on Launch & Launch at Login (v2v)

    func setAutoConnectOnLaunch(_ enabled: Bool) {
        store.autoConnectOnLaunch = enabled
        saveStore()
        setFeedback(enabled ? "Auto-connect on launch enabled" : "Auto-connect on launch disabled")
    }

    func setAutoConnectSecondary(_ enabled: Bool) {
        store.autoConnectSecondary = enabled
        saveStore()
    }

    private func maybeAutoConnectOnLaunch() {
        guard !autoConnectAttempted else { return }
        autoConnectAttempted = true
        if store.autoConnectOnLaunch && !liveStatus.connected && !isBusy {
            if let srv = selectedServer {
                if store.autoConnectSecondary && store.secondaryServerID != nil {
                    pendingAutoConnectSecondary = true
                }
                setFeedback("Auto-connecting to \(srv.displayName)…")
                connectServer(srv)
                return
            }
        }
        // If not auto-connecting and VPN is off, ensure Kill Switch guard is armed if enabled
        if !liveStatus.connected {
            armKillSwitchIfNeeded()
        }
    }

    #if STANDALONE_VPN
    var isStandaloneLaunchAtLoginEnabled: Bool {
        let plistPath = "\(homeDir)/Library/LaunchAgents/com.amin.v2v.plist"
        return fm.fileExists(atPath: plistPath)
    }

    func setStandaloneLaunchAtLogin(_ enabled: Bool) {
        let agentsDir = "\(homeDir)/Library/LaunchAgents"
        let plistPath = "\(agentsDir)/com.amin.v2v.plist"
        objectWillChange.send()
        if !enabled {
            try? fm.removeItem(atPath: plistPath)
            setFeedback("v2v Launch at Login disabled")
            return
        }
        try? fm.createDirectory(atPath: agentsDir, withIntermediateDirectories: true)
        let execPath = Bundle.main.executablePath ?? "/Applications/v2v.app/Contents/MacOS/v2v"
        let plist = """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
        <plist version="1.0">
        <dict>
            <key>Label</key>
            <string>com.amin.v2v</string>
            <key>ProgramArguments</key>
            <array>
                <string>\(execPath)</string>
            </array>
            <key>RunAtLoad</key>
            <true/>
        </dict>
        </plist>
        """
        try? plist.write(toFile: plistPath, atomically: true, encoding: .utf8)
        setFeedback("v2v will launch automatically at login")
    }
    #endif

    // MARK: - Kill Switch on Disconnect (Domain/Pattern/IP Block + Popup Alert)

    func setKillSwitch(enabled: Bool) {
        store.killSwitchEnabled = enabled
        saveStore()
        if enabled {
            if !liveStatus.connected {
                armKillSwitchIfNeeded()
            } else {
                setFeedback("Kill Switch ready — will arm on disconnect")
            }
        } else {
            disarmKillSwitch()
        }
    }

    func addKillSwitchRuleResult(target: String, type: VPNRuleType? = nil) -> RuleAddResult {
        let cleaned = Self.normalizeRuleTarget(target)
        guard !cleaned.isEmpty else { return .invalid }
        let key = cleaned.lowercased()
        if let existing = store.killSwitchRules.first(where: { Self.normalizeRuleTarget($0.target).lowercased() == key }) {
            setFeedback("Already in Kill Switch: \(existing.target)", isError: true)
            return .duplicate(existing)
        }
        let resolvedType: VPNRuleType
        if let type {
            resolvedType = (type == .domain && Self.detectRuleType(for: cleaned) == .pattern) ? .pattern : type
        } else {
            resolvedType = Self.detectRuleType(for: cleaned)
        }
        let rule = VPNRule(target: cleaned, type: resolvedType, label: "Kill Switch", routeTarget: .direct)
        store.killSwitchRules.append(rule)
        saveStore()
        setFeedback("Kill Switch added: \(cleaned)")
        if store.killSwitchEnabled && !liveStatus.connected {
            armKillSwitchIfNeeded()
        }
        return .added(rule)
    }

    func toggleKillSwitchRule(_ rule: VPNRule) {
        if let idx = store.killSwitchRules.firstIndex(where: { $0.id == rule.id }) {
            store.killSwitchRules[idx].enabled.toggle()
            saveStore()
            if store.killSwitchEnabled && !liveStatus.connected {
                armKillSwitchIfNeeded()
            }
        }
    }

    func deleteKillSwitchRule(_ rule: VPNRule) {
        store.killSwitchRules.removeAll { $0.id == rule.id }
        saveStore()
        if store.killSwitchEnabled && !liveStatus.connected {
            armKillSwitchIfNeeded()
        }
    }

    func armKillSwitchIfNeeded() {
        let enabledRules = store.killSwitchRules.filter(\.enabled)
        guard store.killSwitchEnabled, !enabledRules.isEmpty, !liveStatus.connected else {
            if isKillSwitchActive && (!store.killSwitchEnabled || enabledRules.isEmpty) {
                disarmKillSwitch()
            }
            return
        }
        guard let sbBin = singBoxBinaryPath else {
            setFeedback("Kill Switch requires sing-box (brew install sing-box)", isError: true)
            return
        }
        ensureConfigDir()
        let cfg = VPNURIParser.buildKillSwitchConfig(rules: enabledRules, logPath: killSwitchLogPath)
        guard let data = try? JSONSerialization.data(withJSONObject: cfg, options: [.prettyPrinted]) else { return }
        do {
            try data.write(to: killSwitchConfigURL, options: .atomic)
            try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: killSwitchConfigURL.path)
            if !fm.fileExists(atPath: killSwitchLogPath) {
                fm.createFile(atPath: killSwitchLogPath, contents: Data())
            }
            let attrs = try? fm.attributesOfItem(atPath: killSwitchLogPath)
            killSwitchLogOffset = (attrs?[.size] as? UInt64) ?? 0
        } catch {
            return
        }

        runPrivilegedCoreAction(
            command: "start-singbox",
            args: [sbBin, killSwitchConfigURL.path, killSwitchPIDFile, killSwitchLogPath],
            successMessage: "Kill Switch ARMED (\(enabledRules.count) rule\(enabledRules.count == 1 ? "" : "s") blocked while disconnected)"
        ) { [weak self] in
            guard let self else { return }
            self.isKillSwitchActive = !self.liveStatus.connected
            self.syncKillSwitchLogWatcher()
        }
    }

    func disarmKillSwitch() {
        killSwitchLogTimer?.invalidate()
        killSwitchLogTimer = nil
        let ksPID = findRunningPID(pidFile: killSwitchPIDFile, processMatch: "killswitch.json", allowSubprocessFallback: false)
        isKillSwitchActive = false
        guard let pid = ksPID else { return }
        runPrivilegedCoreAction(
            command: "stop-pid",
            args: ["\(pid)", killSwitchPIDFile, ""],
            successMessage: "Kill Switch disarmed"
        )
    }

    private func syncKillSwitchLogWatcher() {
        killSwitchLogTimer?.invalidate()
        killSwitchLogTimer = nil
        guard isKillSwitchActive else { return }
        let attrs = try? fm.attributesOfItem(atPath: killSwitchLogPath)
        killSwitchLogOffset = (attrs?[.size] as? UInt64) ?? 0
        killSwitchLogTimer = Timer.scheduledTimer(withTimeInterval: 1.5, repeats: true) { [weak self] _ in
            self?.pollKillSwitchLog()
        }
        killSwitchLogTimer?.tolerance = 0.4
    }

    private func pollKillSwitchLog() {
        guard isKillSwitchActive, !liveStatus.connected else {
            killSwitchLogTimer?.invalidate()
            killSwitchLogTimer = nil
            return
        }
        guard let fh = try? FileHandle(forReadingFrom: URL(fileURLWithPath: killSwitchLogPath)) else { return }
        defer { try? fh.close() }
        let fileSize = (try? fh.seekToEnd()) ?? 0
        if fileSize < killSwitchLogOffset {
            killSwitchLogOffset = 0
        }
        guard fileSize > killSwitchLogOffset else { return }
        try? fh.seek(toOffset: killSwitchLogOffset)
        let newData = fh.readDataToEndOfFile()
        killSwitchLogOffset = fileSize
        guard let chunk = String(data: newData, encoding: .utf8), !chunk.isEmpty else { return }

        let protectedTargets = store.killSwitchRules.filter(\.enabled).map { $0.target.lowercased() }
        let now = Date()
        for line in chunk.split(separator: "\n") {
            let text = String(line)
            let lower = text.lowercased()
            guard lower.contains("reject") else { continue }
            guard let blockedHost = Self.extractBlockedHost(from: text, protectedTargets: protectedTargets) else { continue }
            let last = lastKillSwitchAlertAt[blockedHost] ?? .distantPast
            guard now.timeIntervalSince(last) >= 20.0 else { continue }
            lastKillSwitchAlertAt[blockedHost] = now
            killSwitchBlockedEvent = (domain: blockedHost, at: now)
            setFeedback("Kill Switch blocked \(blockedHost) (VPN disconnected)", isError: true)
            break
        }
    }

    private static func extractBlockedHost(from line: String, protectedTargets: [String]) -> String? {
        // 1. Prefer explicit target match (clean & human-readable, e.g. `openai.com`)
        let lower = line.lowercased()
        for target in protectedTargets {
            let needle = target.replacingOccurrences(of: "*.", with: "").trimmingCharacters(in: CharacterSet(charactersIn: "."))
            if !needle.isEmpty && lower.contains(needle) {
                return needle
            }
        }
        // 2. Fallback: extract host after "to " or "rejected ... "
        if let range = line.range(of: #"to ([A-Za-z0-9.-]+)(?::\d+)?"#, options: .regularExpression) {
            let sub = String(line[range]).replacingOccurrences(of: "to ", with: "")
            return sub.split(separator: ":").first.map { String($0).trimmingCharacters(in: CharacterSet(charactersIn: ".")) }
        }
        return nil
    }

    // MARK: - CRUD for Servers, Subscriptions, and Rules

    func selectServer(_ server: VPNServerConfig) {
        store.selectedServerID = server.id
        saveStore()
    }

    func saveServer(_ server: VPNServerConfig) {
        if let idx = store.servers.firstIndex(where: { $0.id == server.id }) {
            store.servers[idx] = server
        } else {
            store.servers.append(server)
            if store.selectedServerID == nil {
                store.selectedServerID = server.id
            }
        }
        saveStore()
        setFeedback("Saved \(server.displayName)")
    }

    func deleteServer(_ server: VPNServerConfig) {
        deleteServers([server.id])
    }

    func deleteServers(_ ids: Set<String>) {
        guard !ids.isEmpty else { return }
        // Don't delete currently connected servers without disconnecting first
        let liveIDs = Set(activeConnections.map(\.serverID))
        let blocked = ids.intersection(liveIDs)
        let deletable = ids.subtracting(liveIDs)

        guard !deletable.isEmpty else {
            setFeedback("Disconnect active VPN before deleting it", isError: true)
            return
        }

        store.servers.removeAll { deletable.contains($0.id) }
        for sid in deletable {
            store.serverGroupIDs.removeValue(forKey: sid)
            store.serverUpstreams.removeValue(forKey: sid)
        }
        for i in store.routingGroups.indices {
            if let owner = store.routingGroups[i].activeOwnerServerID, deletable.contains(owner) {
                store.routingGroups[i].activeOwnerServerID = nil
            }
        }
        if let sel = store.selectedServerID, deletable.contains(sel) {
            store.selectedServerID = allServers.first?.id
        }
        if let sec = store.secondaryServerID, deletable.contains(sec) {
            store.secondaryServerID = nil
        }
        if let def = store.defaultServerID, deletable.contains(def) {
            store.defaultServerID = nil
        }
        saveStore()
        if !blocked.isEmpty {
            setFeedback("Deleted \(deletable.count) config(s); \(blocked.count) active skipped")
        } else {
            setFeedback("Deleted \(deletable.count) config\(deletable.count == 1 ? "" : "s")")
        }
    }

    // MARK: - Manual Config Groups (Organize Servers into Custom Folders)

    @discardableResult
    func createConfigGroup(name: String) -> VPNConfigGroup? {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let grp = VPNConfigGroup(name: trimmed)
        store.configGroups.append(grp)
        saveStore()
        setFeedback("Created config group \(trimmed)")
        return grp
    }

    func renameConfigGroup(_ groupID: String, name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              let idx = store.configGroups.firstIndex(where: { $0.id == groupID }) else { return }
        store.configGroups[idx].name = trimmed
        saveStore()
        setFeedback("Renamed group to \(trimmed)")
    }

    func deleteConfigGroup(_ groupID: String) {
        guard let idx = store.configGroups.firstIndex(where: { $0.id == groupID }) else { return }
        let name = store.configGroups[idx].name
        store.configGroups.remove(at: idx)
        var moved = 0
        for i in store.servers.indices where store.servers[i].groupID == groupID {
            store.servers[i].groupID = "local"
            moved += 1
        }
        saveStore()
        setFeedback(moved > 0 ? "Removed \(name) (\(moved) config(s) moved to Local)" : "Removed group \(name)")
    }

    func moveServers(_ ids: Set<String>, toConfigGroup groupID: String) {
        guard !ids.isEmpty else { return }
        let validGroup = groupID == "local"
            || store.configGroups.contains(where: { $0.id == groupID })
            || store.subscriptions.contains(where: { $0.id == groupID })
        guard validGroup else { return }
        var moved = 0
        for i in store.servers.indices where ids.contains(store.servers[i].id) {
            if store.servers[i].groupID != groupID {
                store.servers[i].groupID = groupID
                moved += 1
            }
        }
        if moved > 0 {
            saveStore()
            let gName = groupID == "local"
                ? "Local"
                : (store.configGroups.first(where: { $0.id == groupID })?.name
                   ?? store.subscriptions.first(where: { $0.id == groupID })?.name
                   ?? "group")
            setFeedback("Moved \(moved) config\(moved == 1 ? "" : "s") to \(gName)")
        }
    }

    func importFromClipboard() {
        guard let raw = NSPasteboard.general.string(forType: .string) else {
            setFeedback("Clipboard is empty", isError: true)
            return
        }
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else {
            setFeedback("Clipboard is empty", isError: true)
            return
        }

        // Detect subscription URL(s) in clipboard (e.g. https://domain:2096/path/token)
        let lines = text.components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }

        if lines.count == 1, Self.looksLikeSubscriptionURL(lines[0]) {
            let subURL = lines[0]
            if let existing = store.subscriptions.first(where: { $0.url == subURL }) {
                setFeedback("Subscription already exists — updating \(existing.name)…")
                updateSubscription(existing)
                return
            }
            setFeedback("Importing subscription from clipboard…")
            addSubscription(name: "", url: subURL) { [weak self] ok, msg in
                self?.setFeedback(msg, isError: !ok)
            }
            return
        }

        let parsed = VPNURIParser.parseMany(text, groupID: "local")
        guard !parsed.isEmpty else {
            setFeedback("No supported VPN URI or subscription URL found in clipboard", isError: true)
            return
        }
        store.servers.append(contentsOf: parsed)
        if store.selectedServerID == nil {
            store.selectedServerID = parsed.first?.id
        }
        saveStore()
        setFeedback("Imported \(parsed.count) config\(parsed.count == 1 ? "" : "s") from clipboard")
    }

    private static func looksLikeSubscriptionURL(_ s: String) -> Bool {
        let lower = s.lowercased()
        guard lower.hasPrefix("http://") || lower.hasPrefix("https://"),
              let comps = URLComponents(string: s),
              let host = comps.host, !host.isEmpty else {
            return false
        }
        // If it has username/password and no path, treat as an HTTP proxy rather than a subscription
        let path = comps.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let hasQuery = !(comps.query ?? "").isEmpty
        if !path.isEmpty || hasQuery {
            return true
        }
        return lower.hasPrefix("https://") && (comps.user == nil || comps.user?.isEmpty == true)
    }

    func addSubscription(name: String, url: String, completion: @escaping (Bool, String) -> Void) {
        let trimmedURL = url.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let parsedURL = URL(string: trimmedURL), parsedURL.scheme?.hasPrefix("http") == true else {
            completion(false, "Invalid subscription URL")
            return
        }

        let sub = VPNSubscription(
            name: trimmedName.isEmpty ? (parsedURL.host ?? "Subscription") : trimmedName,
            url: trimmedURL
        )

        fetchSubscriptionServers(url: parsedURL, groupID: sub.id) { [weak self] servers, meta, error in
            guard let self else { return }
            if let error {
                completion(false, error)
                return
            }
            var savedSub = sub
            if trimmedName.isEmpty, let title = meta.profileTitle, !title.isEmpty {
                savedSub.name = title
            }
            savedSub.uploadBytes = meta.uploadBytes
            savedSub.downloadBytes = meta.downloadBytes
            savedSub.totalBytes = meta.totalBytes
            savedSub.expireTimestamp = meta.expireTimestamp
            savedSub.lastUpdated = Date()
            self.store.subscriptions.append(savedSub)
            self.store.servers.append(contentsOf: servers)
            if self.store.selectedServerID == nil {
                self.store.selectedServerID = servers.first?.id
            }
            self.saveStore()
            completion(true, "Added \(savedSub.name) (\(servers.count) servers)")
        }
    }

    func updateSubscription(_ sub: VPNSubscription) {
        guard let url = URL(string: sub.url) else { return }
        setFeedback("Updating \(sub.name)…")
        fetchSubscriptionServers(url: url, groupID: sub.id) { [weak self] servers, meta, error in
            guard let self else { return }
            if let error {
                self.setFeedback(error, isError: true)
                return
            }
            self.store.servers.removeAll { $0.groupID == sub.id }
            self.store.servers.append(contentsOf: servers)
            if let idx = self.store.subscriptions.firstIndex(where: { $0.id == sub.id }) {
                if let title = meta.profileTitle, !title.isEmpty, self.store.subscriptions[idx].name == (url.host ?? "") {
                    self.store.subscriptions[idx].name = title
                }
                self.store.subscriptions[idx].uploadBytes = meta.uploadBytes
                self.store.subscriptions[idx].downloadBytes = meta.downloadBytes
                self.store.subscriptions[idx].totalBytes = meta.totalBytes
                self.store.subscriptions[idx].expireTimestamp = meta.expireTimestamp
                self.store.subscriptions[idx].lastUpdated = Date()
            }
            self.saveStore()
            self.setFeedback("Updated \(sub.name) (\(servers.count) servers)")
        }
    }

    func updateAllSubscriptions() {
        guard !store.subscriptions.isEmpty else {
            setFeedback("No subscriptions to update")
            return
        }
        for sub in store.subscriptions {
            updateSubscription(sub)
        }
    }

    func deleteSubscription(_ sub: VPNSubscription) {
        store.subscriptions.removeAll { $0.id == sub.id }
        store.servers.removeAll { $0.groupID == sub.id }
        saveStore()
        setFeedback("Deleted subscription \(sub.name)")
    }

    // MARK: - Split-Tunnel Rules

    func setMode(_ mode: VPNRouteMode) {
        if store.mode != mode, liveStatus.connected {
            hasPendingRuleChanges = true
        }
        store.mode = mode
        saveStore()
    }

    static func isValidIPOrCIDR(_ s: String) -> Bool {
        let parts = s.split(separator: "/", maxSplits: 2, omittingEmptySubsequences: false)
        let addr = String(parts[0])
        guard !addr.isEmpty else { return false }
        var v4 = in_addr()
        var v6 = in6_addr()
        let isV4 = inet_pton(AF_INET, addr, &v4) == 1
        let isV6 = !isV4 && inet_pton(AF_INET6, addr, &v6) == 1
        guard isV4 || isV6 else { return false }
        if parts.count == 1 { return true }
        guard parts.count == 2, let prefix = Int(parts[1]) else { return false }
        return isV4 ? (0...32).contains(prefix) : (0...128).contains(prefix)
    }

    static func detectRuleType(for raw: String) -> VPNRuleType {
        let s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let lower = s.lowercased()
        if lower.hasPrefix("service:") {
            return .service
        }
        if lower.hasPrefix("regex:") || lower.hasPrefix("keyword:")
            || (s.count >= 2 && s.hasPrefix("/") && s.hasSuffix("/"))
            || s.contains("*") || s.contains("?") || s.hasPrefix(".") {
            return .pattern
        }
        let cleaned = normalizeRuleTarget(s)
        if !cleaned.isEmpty && isValidIPOrCIDR(cleaned) {
            return .ipCidr
        }
        if !cleaned.isEmpty && !cleaned.contains(".") {
            return .pattern
        }
        return .domain
    }

    static func normalizeRuleTarget(_ raw: String) -> String {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty else { return "" }
        let lower = s.lowercased()
        if lower.hasPrefix("service:") {
            return lower
        }
        // Preserve pattern rules intact (wildcards, regex, keyword, leading dot suffix)
        if lower.hasPrefix("regex:") || (s.count >= 2 && s.hasPrefix("/") && s.hasSuffix("/")) {
            return s
        }
        if lower.hasPrefix("keyword:") || s.contains("*") || s.contains("?") || s.hasPrefix(".") {
            return lower
        }
        // If the user pasted a full URL (e.g. https://www.youtube.com/watch?v=...), extract the host
        if let url = URL(string: s), let host = url.host, !host.isEmpty {
            s = host
        } else if lower.hasPrefix("http://") || lower.hasPrefix("https://") {
            s = s.replacingOccurrences(of: "^https?://", with: "", options: [.regularExpression, .caseInsensitive])
            if let slash = s.firstIndex(of: "/") { s = String(s[..<slash]) }
            if let q = s.firstIndex(of: "?") { s = String(s[..<q]) }
        } else if s.contains("/") && !isValidIPOrCIDR(s) {
            // Host with trailing slash or path (e.g. `pd.gigalib.org/` or `example.com/foo`) -> strip path!
            if let slash = s.firstIndex(of: "/") { s = String(s[..<slash]) }
            if let q = s.firstIndex(of: "?") { s = String(s[..<q]) }
            s = s.trimmingCharacters(in: CharacterSet(charactersIn: "."))
        } else if !s.contains("/") {
            // Domain or IP without path
            s = s.trimmingCharacters(in: CharacterSet(charactersIn: "."))
        }
        return s.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    @discardableResult
    func addSecondaryRuleResult(
        target: String,
        type: VPNRuleType? = nil,
        label: String = "",
        tag: String = ""
    ) -> RuleAddResult {
        let cleaned = Self.normalizeRuleTarget(target)
        guard !cleaned.isEmpty else { return .invalid }

        let key = cleaned.lowercased()
        if let existing = store.secondaryRules.first(where: { Self.normalizeRuleTarget($0.target).lowercased() == key }) {
            setFeedback("Already in VPN 2: \(existing.target)", isError: true)
            return .duplicate(existing)
        }

        let resolvedType: VPNRuleType
        if let type {
            resolvedType = (type == .domain && Self.detectRuleType(for: cleaned) == .pattern) ? .pattern : type
        } else {
            resolvedType = Self.detectRuleType(for: cleaned)
        }
        let cleanTag = tag.trimmingCharacters(in: .whitespacesAndNewlines)
        let rule = VPNRule(target: cleaned, type: resolvedType, label: label, tag: cleanTag, routeTarget: .secondary)
        store.secondaryRules.append(rule)
        if liveStatus.connected { hasPendingRuleChanges = true }
        saveStore()
        setFeedback("Added \(cleaned) to VPN 2")
        return .added(rule)
    }

    @discardableResult
    func addRuleForServer(
        target: String,
        type: VPNRuleType? = nil,
        serverID: String,
        label: String = "",
        tag: String = ""
    ) -> RuleAddResult {
        let cleaned = Self.normalizeRuleTarget(target)
        guard !cleaned.isEmpty else { return .invalid }

        let key = cleaned.lowercased()
        if let existing = store.secondaryRules.first(where: {
            Self.normalizeRuleTarget($0.target).lowercased() == key && $0.targetServerID == serverID
        }) {
            setFeedback("Already routed to this VPN: \(existing.target)", isError: true)
            return .duplicate(existing)
        }

        let resolvedType: VPNRuleType
        if let type {
            resolvedType = (type == .domain && Self.detectRuleType(for: cleaned) == .pattern) ? .pattern : type
        } else {
            resolvedType = Self.detectRuleType(for: cleaned)
        }
        let cleanTag = tag.trimmingCharacters(in: .whitespacesAndNewlines)
        let rule = VPNRule(
            target: cleaned,
            type: resolvedType,
            label: label,
            tag: cleanTag,
            routeTarget: .server,
            targetServerID: serverID
        )
        store.secondaryRules.append(rule)
        if liveStatus.connected { hasPendingRuleChanges = true }
        saveStore()
        let name = allServers.first(where: { $0.id == serverID })?.displayName ?? "VPN"
        setFeedback("Added \(cleaned) → \(name)")
        return .added(rule)
    }

    /// Returns custom rules assigned to a specific VPN server ID (including legacy VPN 2 rules with `targetServerID == nil`).
    func rulesTargeting(serverID: String) -> [VPNRule] {
        let legacySecID = activeConnections.first(where: { !$0.isDefault })?.serverID ?? store.secondaryServerID
        return store.secondaryRules.filter { rule in
            if let tid = rule.targetServerID, !tid.isEmpty {
                return tid == serverID
            }
            return legacySecID == serverID
        }
    }

    /// Distinct non-default VPN server IDs that are either currently connected or have custom routing rules.
    func distinctCustomTargetServerIDs() -> [String] {
        var ids: [String] = []
        var seen = Set<String>()
        for conn in activeConnections where !conn.isDefault {
            if seen.insert(conn.serverID).inserted {
                ids.append(conn.serverID)
            }
        }
        for rule in store.secondaryRules {
            if let tid = rule.targetServerID, !tid.isEmpty, seen.insert(tid).inserted {
                ids.append(tid)
            }
        }
        return ids
    }

    /// Updates a rule's destination cleanly across Direct, Default/Primary VPN, or any specific VPN server ID.
    func updateRuleDestination(_ rule: VPNRule, isCustomList: Bool, destination: VPNRuleTarget, serverID: String?) {
        let normKey = Self.normalizeRuleTarget(rule.target).lowercased()
        let targetIsCustom = (destination == .secondary || (destination == .server && serverID != nil))

        if targetIsCustom {
            if !isCustomList {
                if store.mode == .vpnDefault {
                    store.bypassRules.removeAll { $0.id == rule.id }
                } else {
                    store.vpnRules.removeAll { $0.id == rule.id }
                }
            }
            if let idx = store.secondaryRules.firstIndex(where: { $0.id == rule.id }) {
                store.secondaryRules[idx].routeTarget = destination
                store.secondaryRules[idx].targetServerID = (destination == .server ? serverID : nil)
            } else if !store.secondaryRules.contains(where: {
                Self.normalizeRuleTarget($0.target).lowercased() == normKey && $0.targetServerID == serverID
            }) {
                var copy = rule
                copy.routeTarget = destination
                copy.targetServerID = (destination == .server ? serverID : nil)
                store.secondaryRules.append(copy)
            }
        } else {
            if isCustomList {
                store.secondaryRules.removeAll { $0.id == rule.id }
            }
            let effectiveTarget: VPNRuleTarget = (destination == .auto || destination == .direct || destination == .primary) ? destination : .auto
            if store.mode == .vpnDefault {
                if let idx = store.bypassRules.firstIndex(where: { $0.id == rule.id }) {
                    store.bypassRules[idx].routeTarget = effectiveTarget
                    store.bypassRules[idx].targetServerID = nil
                } else {
                    var copy = rule
                    copy.routeTarget = effectiveTarget
                    copy.targetServerID = nil
                    store.bypassRules.append(copy)
                }
            } else {
                if let idx = store.vpnRules.firstIndex(where: { $0.id == rule.id }) {
                    store.vpnRules[idx].routeTarget = effectiveTarget
                    store.vpnRules[idx].targetServerID = nil
                } else {
                    var copy = rule
                    copy.routeTarget = effectiveTarget
                    copy.targetServerID = nil
                    store.vpnRules.append(copy)
                }
            }
        }
        if liveStatus.connected { hasPendingRuleChanges = true }
        saveStore()
        if let sid = serverID, let srv = allServers.first(where: { $0.id == sid }) {
            setFeedback("\(rule.target) → \(srv.displayName)")
        } else {
            setFeedback("\(rule.target) → \(destination.label)")
        }
    }

    func moveRuleToSecondary(_ rule: VPNRule) {
        let key = Self.normalizeRuleTarget(rule.target).lowercased()
        if store.mode == .vpnDefault {
            store.bypassRules.removeAll { $0.id == rule.id }
        } else {
            store.vpnRules.removeAll { $0.id == rule.id }
        }
        if !store.secondaryRules.contains(where: { Self.normalizeRuleTarget($0.target).lowercased() == key }) {
            var copy = rule
            copy.routeTarget = .secondary
            store.secondaryRules.append(copy)
        }
        if liveStatus.connected { hasPendingRuleChanges = true }
        saveStore()
        setFeedback("Moved \(rule.target) to VPN 2")
    }

    func moveRuleToPrimary(_ rule: VPNRule) {
        let key = Self.normalizeRuleTarget(rule.target).lowercased()
        store.secondaryRules.removeAll { $0.id == rule.id }
        if !activeRules.contains(where: { Self.normalizeRuleTarget($0.target).lowercased() == key }) {
            var copy = rule
            copy.routeTarget = .auto
            if store.mode == .vpnDefault {
                store.bypassRules.append(copy)
            } else {
                store.vpnRules.append(copy)
            }
        }
        if liveStatus.connected { hasPendingRuleChanges = true }
        saveStore()
        setFeedback("Moved \(rule.target) to VPN 1 (\(store.mode.shortTitle))")
    }

    func toggleSecondaryRule(_ rule: VPNRule) {
        if let idx = store.secondaryRules.firstIndex(where: { $0.id == rule.id }) {
            store.secondaryRules[idx].enabled.toggle()
            if liveStatus.connected { hasPendingRuleChanges = true }
            saveStore()
        }
    }

    func deleteSecondaryRule(_ rule: VPNRule) {
        store.secondaryRules.removeAll { $0.id == rule.id }
        if liveStatus.connected { hasPendingRuleChanges = true }
        saveStore()
    }

    func updateSecondaryRuleTag(_ rule: VPNRule, tag: String) {
        let cleanTag = tag.trimmingCharacters(in: .whitespacesAndNewlines)
        if let idx = store.secondaryRules.firstIndex(where: { $0.id == rule.id }) {
            store.secondaryRules[idx].tag = cleanTag
            saveStore()
        }
    }

    func setSecondaryRulesEnabled(_ rules: [VPNRule], enabled: Bool) {
        let ids = Set(rules.map(\.id))
        for i in store.secondaryRules.indices where ids.contains(store.secondaryRules[i].id) {
            store.secondaryRules[i].enabled = enabled
        }
        if liveStatus.connected { hasPendingRuleChanges = true }
        saveStore()
        setFeedback("\(enabled ? "Enabled" : "Disabled") \(ids.count) VPN 2 URL(s)")
    }

    func deleteSecondaryRules(_ rules: [VPNRule]) {
        let ids = Set(rules.map(\.id))
        store.secondaryRules.removeAll { ids.contains($0.id) }
        if liveStatus.connected { hasPendingRuleChanges = true }
        saveStore()
        setFeedback("Removed \(ids.count) VPN 2 URL(s)")
    }

    func addRuleResult(
        target: String,
        type: VPNRuleType? = nil,
        label: String = "",
        tag: String = "",
        routeTarget: VPNRuleTarget = .auto
    ) -> RuleAddResult {
        let cleaned = Self.normalizeRuleTarget(target)
        guard !cleaned.isEmpty else { return .invalid }

        let key = cleaned.lowercased()
        if let existing = activeRules.first(where: { Self.normalizeRuleTarget($0.target).lowercased() == key }) {
            setFeedback("Already exists: \(existing.target) (\(existing.resolvedCategory))", isError: true)
            return .duplicate(existing)
        }

        let resolvedType: VPNRuleType
        if let type {
            // Auto-upgrade .domain to .pattern if the user typed wildcards/regex/keyword
            if type == .domain && Self.detectRuleType(for: cleaned) == .pattern {
                resolvedType = .pattern
            } else {
                resolvedType = type
            }
        } else {
            resolvedType = Self.detectRuleType(for: cleaned)
        }

        let cleanTag = tag.trimmingCharacters(in: .whitespacesAndNewlines)
        let rule = VPNRule(target: cleaned, type: resolvedType, label: label, tag: cleanTag, routeTarget: routeTarget)
        if store.mode == .vpnDefault {
            store.bypassRules.append(rule)
        } else {
            store.vpnRules.append(rule)
        }
        if liveStatus.connected {
            hasPendingRuleChanges = true
        }
        saveStore()
        setFeedback("Added \(cleaned)")
        return .added(rule)
    }

    func addRule(target: String, type: VPNRuleType? = nil, label: String = "", tag: String = "", routeTarget: VPNRuleTarget = .auto) {
        _ = addRuleResult(target: target, type: type, label: label, tag: tag, routeTarget: routeTarget)
    }

    func updateRuleRouteTarget(_ rule: VPNRule, target: VPNRuleTarget) {
        if store.mode == .vpnDefault {
            if let idx = store.bypassRules.firstIndex(where: { $0.id == rule.id }) {
                store.bypassRules[idx].routeTarget = target
            }
        } else {
            if let idx = store.vpnRules.firstIndex(where: { $0.id == rule.id }) {
                store.vpnRules[idx].routeTarget = target
            }
        }
        if liveStatus.connected {
            hasPendingRuleChanges = true
        }
        saveStore()
        setFeedback("\(rule.target) → \(target.label)")
    }

    func updateRuleTag(_ rule: VPNRule, tag: String) {
        let cleanTag = tag.trimmingCharacters(in: .whitespacesAndNewlines)
        if store.mode == .vpnDefault {
            if let idx = store.bypassRules.firstIndex(where: { $0.id == rule.id }) {
                store.bypassRules[idx].tag = cleanTag
            }
        } else {
            if let idx = store.vpnRules.firstIndex(where: { $0.id == rule.id }) {
                store.vpnRules[idx].tag = cleanTag
            }
        }
        saveStore()
    }

    func setRulesEnabled(_ rules: [VPNRule], enabled: Bool) {
        let ids = Set(rules.map(\.id))
        if store.mode == .vpnDefault {
            for i in store.bypassRules.indices where ids.contains(store.bypassRules[i].id) {
                store.bypassRules[i].enabled = enabled
            }
        } else {
            for i in store.vpnRules.indices where ids.contains(store.vpnRules[i].id) {
                store.vpnRules[i].enabled = enabled
            }
        }
        if liveStatus.connected { hasPendingRuleChanges = true }
        saveStore()
        setFeedback("\(enabled ? "Enabled" : "Disabled") \(ids.count) rule(s)")
    }

    func deleteRules(_ rules: [VPNRule]) {
        let ids = Set(rules.map(\.id))
        if store.mode == .vpnDefault {
            store.bypassRules.removeAll { ids.contains($0.id) }
        } else {
            store.vpnRules.removeAll { ids.contains($0.id) }
        }
        if liveStatus.connected { hasPendingRuleChanges = true }
        saveStore()
        setFeedback("Removed \(ids.count) rule(s)")
    }

    /// Flushes DNS cache, resolves fresh IPs for all enabled domain rules, updates Google IP ranges if used,
    /// and reloads the active sing-box tunnel if currently connected so bypass rules take effect immediately.
    func refreshBypassAndIPs() {
        guard !isRefreshingBypass else { return }
        isRefreshingBypass = true
        setFeedback("Refreshing DNS & bypass IPs…")

        let rulesSnapshot: [VPNRule] = store.routingGroups.isEmpty
            ? (activeRules + store.secondaryRules).filter(\.enabled)
            : store.routingGroups.flatMap(\.rules).filter(\.enabled)
        let hasGoogleService = rulesSnapshot.contains { $0.target.lowercased() == "service:google" }

        if hasGoogleService {
            VPNRuleServices.fetchGoogleRanges { _, _ in }
        }

        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self else { return }
            // Flush local DNS cache so domain resolutions get fresh IPs
            _ = self.runProcess(executable: "/usr/bin/dscacheutil", arguments: ["-flushcache"])

            var resolvedMap: [String: [String]] = [:]
            var totalIPs = 0
            let domainRules = rulesSnapshot.filter { $0.type == .domain }

            for rule in domainRules {
                let ips = Self.resolveIPv4Addresses(for: rule.target)
                if !ips.isEmpty {
                    resolvedMap[rule.id] = ips
                    totalIPs += ips.count
                }
            }

            DispatchQueue.main.async {
                for (id, ips) in resolvedMap {
                    self.resolvedIPsByRuleID[id] = ips
                }
                self.lastBypassRefreshAt = Date()

                // If sing-box is currently connected, rebuild config & reload preserving ALL active connections
                if self.liveStatus.connected,
                   self.liveStatus.providerKind == "sing-box" {
                    self.isRefreshingBypass = false
                    self.hasPendingRuleChanges = false
                    if !self.activeConnections.isEmpty {
                        self.rebuildAndStartMultiSingBox(
                            connections: self.activeConnections,
                            successMessage: "Refreshed \(totalIPs) IPs (\(domainRules.count) domains) & reloaded \(self.activeConnections.count) VPN(s)"
                        )
                    } else if let activeID = self.liveStatus.activeServerID,
                              let srv = self.allServers.first(where: { $0.id == activeID }) {
                        self.connectServer(srv)
                        self.setFeedback("Refreshed \(totalIPs) IPs (\(domainRules.count) domains) & reloaded routing")
                    }
                } else if self.liveStatus.connected,
                          self.liveStatus.providerKind == "openconnect" {
                    self.applyOpenConnectSplitRoutes {
                        self.isRefreshingBypass = false
                        self.hasPendingRuleChanges = false
                    }
                } else {
                    self.isRefreshingBypass = false
                    self.hasPendingRuleChanges = false
                    self.setFeedback("Refreshed \(totalIPs) IPs across \(domainRules.count) domain(s)")
                }
            }
        }
    }

    /// Resolves enabled bypass rules (IP/CIDR, service ranges like service:google, and domain IPv4s)
    /// and installs macOS kernel routes via the physical LAN gateway so OpenConnect honors split-tunnel rules.
    func applyOpenConnectSplitRoutes(onComplete: (() -> Void)? = nil) {
        guard store.mode == .vpnDefault else {
            runPrivilegedCoreAction(
                command: "clear-oc-routes",
                args: [ocAppliedRoutesFile],
                successMessage: "Cleared OpenConnect bypass routes (Direct Default mode)"
            ) {
                onComplete?()
            }
            return
        }

        let enabledRules: [VPNRule] = routingGroup(id: VPNRoutingGroup.directGroupID)?.rules.filter(\.enabled)
            ?? store.bypassRules.filter(\.enabled)
        let cachedResolved = resolvedIPsByRuleID

        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self else { return }
            var cidrs = Set<String>()
            var resolvedDomainCount = 0

            for rule in enabledRules {
                let t = rule.target.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !t.isEmpty else { continue }
                if rule.type == .service || t.lowercased().hasPrefix("service:") {
                    let key = t.lowercased().hasPrefix("service:") ? String(t.dropFirst("service:".count)) : t.lowercased()
                    for r in VPNRuleServices.cachedRanges(for: key) {
                        cidrs.insert(r)
                    }
                } else if rule.type == .ipCidr {
                    cidrs.insert(t.contains("/") ? t : "\(t)/32")
                } else if rule.type == .domain {
                    var ips = cachedResolved[rule.id] ?? []
                    if ips.isEmpty {
                        ips = Self.resolveIPv4Addresses(for: t)
                    }
                    if !ips.isEmpty {
                        resolvedDomainCount += 1
                        for ip in ips {
                            // Never bypass Iran ISP DNS poison IPs
                            if ip == "10.10.34.34" || ip == "10.10.34.35" || ip == "10.10.34.36" { continue }
                            cidrs.insert("\(ip)/32")
                        }
                    }
                }
            }

            let sorted = cidrs.sorted()
            self.ensureConfigDir()
            let content = sorted.joined(separator: "\n") + (sorted.isEmpty ? "" : "\n")
            try? content.write(toFile: self.ocRoutesFile, atomically: true, encoding: .utf8)

            DispatchQueue.main.async {
                self.runPrivilegedCoreAction(
                    command: "apply-oc-routes",
                    args: [self.ocRoutesFile, self.ocAppliedRoutesFile],
                    successMessage: "Applied \(sorted.count) OpenConnect bypass routes (\(resolvedDomainCount) domains)"
                ) {
                    onComplete?()
                }
            }
        }
    }

    private static func resolveIPv4Addresses(for host: String) -> [String] {
        var hints = addrinfo(
            ai_flags: 0,
            ai_family: AF_INET,
            ai_socktype: SOCK_STREAM,
            ai_protocol: 0,
            ai_addrlen: 0,
            ai_canonname: nil,
            ai_addr: nil,
            ai_next: nil
        )
        var result: UnsafeMutablePointer<addrinfo>?
        guard getaddrinfo(host, nil, &hints, &result) == 0, let first = result else {
            return []
        }
        defer { freeaddrinfo(first) }

        var ips: [String] = []
        var ptr: UnsafeMutablePointer<addrinfo>? = first
        while let current = ptr {
            if let addr = current.pointee.ai_addr {
                var hostBuffer = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                if getnameinfo(addr, socklen_t(current.pointee.ai_addrlen), &hostBuffer, socklen_t(hostBuffer.count), nil, 0, NI_NUMERICHOST) == 0 {
                    let ip = String(cString: hostBuffer)
                    if !ips.contains(ip) {
                        ips.append(ip)
                    }
                }
            }
            ptr = current.pointee.ai_next
        }
        return ips
    }

    func addGoogleServiceRule(toGroup groupID: String? = nil) {
        let destGroup = groupID ?? (effectiveDefaultRouteGroupID == VPNRoutingGroup.directGroupID ? VPNRoutingGroup.generalGroupID : VPNRoutingGroup.directGroupID)
        setFeedback("Downloading Google & YouTube IP ranges…")
        VPNRuleServices.fetchGoogleRanges { [weak self] ranges, error in
            guard let self else { return }
            if let error, ranges.isEmpty {
                self.setFeedback(error, isError: true)
                return
            }
            _ = self.addRuleResult(toGroup: destGroup, target: "service:google", type: .service, label: "Google & YouTube (\(ranges.count) IPv4 ranges)")
            self.setFeedback("Google & YouTube ready (\(ranges.count) IPv4 ranges)")
        }
    }

    func addSDRPopRules(_ pop: SDRPop, toGroup groupID: String? = nil) {
        let destGroup = groupID ?? (effectiveDefaultRouteGroupID == VPNRoutingGroup.directGroupID ? VPNRoutingGroup.generalGroupID : VPNRoutingGroup.directGroupID)
        var added = 0
        for cidr in pop.cidrs {
            if case .added = addRuleResult(toGroup: destGroup, target: cidr, type: .ipCidr, label: "Dota 2 SDR · \(pop.label)") {
                added += 1
            }
        }
        setFeedback("Added \(added) SDR subnets for \(pop.code)")
    }

    @discardableResult
    func addAllMissingSDRRules(from pops: [SDRPop], toGroup groupID: String? = nil) -> Int {
        let destGroup = groupID ?? (effectiveDefaultRouteGroupID == VPNRoutingGroup.directGroupID ? VPNRoutingGroup.generalGroupID : VPNRoutingGroup.directGroupID)
        guard let gIdx = store.routingGroups.firstIndex(where: { $0.id == destGroup }) else { return 0 }
        var existing = Set(store.routingGroups[gIdx].rules.map { Self.normalizeRuleTarget($0.target).lowercased() })
        var added = 0
        for pop in pops {
            for cidr in pop.cidrs {
                let key = cidr.lowercased()
                if !existing.contains(key) {
                    let rule = VPNRule(
                        target: cidr,
                        type: .ipCidr,
                        label: "dota2 relay \(pop.label)",
                        routeTarget: store.routingGroups[gIdx].isDirect ? .direct : .primary
                    )
                    store.routingGroups[gIdx].rules.append(rule)
                    existing.insert(key)
                    added += 1
                }
            }
        }
        if added > 0 {
            if liveStatus.connected { hasPendingRuleChanges = true }
            saveStore()
            setFeedback("Synced \(added) missing Dota 2 SDR subnet\(added == 1 ? "" : "s")")
        } else {
            setFeedback("All Dota 2 SDR relays are already up to date")
        }
        return added
    }

    func syncAllSteamSDRRules() {
        setFeedback("Fetching live Dota 2 / Steam SDR relays…")
        VPNRuleServices.fetchSteamSDR { [weak self] pops, err in
            guard let self else { return }
            if let err, pops.isEmpty {
                self.setFeedback(err, isError: true)
                return
            }
            self.addAllMissingSDRRules(from: pops)
        }
    }

    func toggleRule(_ rule: VPNRule) {
        if store.mode == .vpnDefault {
            if let idx = store.bypassRules.firstIndex(where: { $0.id == rule.id }) {
                store.bypassRules[idx].enabled.toggle()
            }
        } else {
            if let idx = store.vpnRules.firstIndex(where: { $0.id == rule.id }) {
                store.vpnRules[idx].enabled.toggle()
            }
        }
        if liveStatus.connected { hasPendingRuleChanges = true }
        saveStore()
    }

    func deleteRule(_ rule: VPNRule) {
        if store.mode == .vpnDefault {
            store.bypassRules.removeAll { $0.id == rule.id }
        } else {
            store.vpnRules.removeAll { $0.id == rule.id }
        }
        if liveStatus.connected { hasPendingRuleChanges = true }
        saveStore()
    }

    func addPresetRules(service: String) {
        let presets: [(String, VPNRuleType, String)]
        switch service {
        case "Iran (.ir)":
            presets = [
                ("*.ir", .pattern, "All .ir domains")
            ]
        case "Google & YouTube":
            presets = [
                ("google.com", .domain, "Google"),
                ("youtube.com", .domain, "YouTube"),
                ("googlevideo.com", .domain, "YouTube Video"),
                ("gstatic.com", .domain, "Google Static")
            ]
        case "Steam & Gaming":
            presets = [
                ("steampowered.com", .domain, "Steam"),
                ("steamcommunity.com", .domain, "Steam"),
                ("steamstatic.com", .domain, "Steam CDN"),
                ("valve.net", .domain, "Valve")
            ]
        case "Telegram":
            presets = [
                ("telegram.org", .domain, "Telegram"),
                ("t.me", .domain, "Telegram"),
                ("91.108.4.0/22", .ipCidr, "Telegram DC"),
                ("149.154.160.0/20", .ipCidr, "Telegram DC")
            ]
        case "Apple & iCloud":
            presets = [
                ("apple.com", .domain, "Apple"),
                ("icloud.com", .domain, "iCloud"),
                ("mzstatic.com", .domain, "Apple CDN")
            ]
        default:
            presets = []
        }

        let existing = Set(activeRules.map { $0.target.lowercased() })
        for (target, type, label) in presets where !existing.contains(target.lowercased()) {
            addRule(target: target, type: type, label: label)
        }
        setFeedback("Added \(service) rules")
    }

    // MARK: - Import / Export JSON & One-Click Import from ocpanel

    func exportJSONWithDialog() {
        let panel = NSSavePanel()
        panel.title = "Export Overlay VPN Configs & Rules"
        panel.nameFieldStringValue = "overlay-vpn-backup.json"
        panel.allowedContentTypes = [.json]
        if panel.runModal() == .OK, let url = panel.url {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            if let data = try? encoder.encode(store) {
                try? data.write(to: url, options: .atomic)
                setFeedback("Exported to \(url.lastPathComponent)")
            }
        }
    }

    func importJSONWithDialog() {
        let panel = NSOpenPanel()
        panel.title = "Import Overlay VPN Configs & Rules"
        panel.allowedContentTypes = [.json]
        panel.allowsMultipleSelection = false
        if panel.runModal() == .OK, let url = panel.url {
            guard let data = try? Data(contentsOf: url) else {
                setFeedback("Could not read file", isError: true)
                return
            }
            if let decoded = try? JSONDecoder().decode(VPNStoreData.self, from: data) {
                store.servers.append(contentsOf: decoded.servers)
                store.subscriptions.append(contentsOf: decoded.subscriptions)
                store.bypassRules.append(contentsOf: decoded.bypassRules)
                store.vpnRules.append(contentsOf: decoded.vpnRules)
                store.secondaryRules.append(contentsOf: decoded.secondaryRules)
                store.mode = decoded.mode
                saveStore()
                setFeedback("Imported \(decoded.servers.count) servers & \(decoded.bypassRules.count + decoded.vpnRules.count + decoded.secondaryRules.count) rules")
            } else if let text = String(data: data, encoding: .utf8) {
                let parsed = VPNURIParser.parseMany(text)
                if !parsed.isEmpty {
                    store.servers.append(contentsOf: parsed)
                    saveStore()
                    setFeedback("Imported \(parsed.count) URI configs")
                } else {
                    setFeedback("Unrecognized config format", isError: true)
                }
            }
        }
    }

    /// Copies ONLY the bypass rules (and cached service ranges like service:google) from ~/.config/ocpanel/config.json.
    func importBypassRulesFromOCPanel() {
        let ocPath = "\(homeDir)/.config/ocpanel/config.json"
        guard let data = try? Data(contentsOf: URL(fileURLWithPath: ocPath)),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            setFeedback("No ocpanel config found at ~/.config/ocpanel/config.json", isError: true)
            return
        }

        var importedCount = 0

        func parseOCPanelRule(_ r: [String: Any]) -> VPNRule? {
            guard let target = r["target"] as? String, !target.isEmpty else { return nil }
            let note = (r["note"] as? String) ?? (r["label"] as? String) ?? ""
            let enabled = (r["enabled"] as? Bool) ?? true
            let type: VPNRuleType
            if target.lowercased().hasPrefix("service:") {
                type = .service
                _ = VPNRuleServices.cachedRanges(for: String(target.dropFirst("service:".count)))
            } else if target.contains("/") || target.allSatisfy({ $0.isNumber || $0 == "." }) {
                type = .ipCidr
            } else {
                type = .domain
            }
            return VPNRule(target: target, type: type, label: note, enabled: enabled)
        }

        let existingBypass = Set(store.bypassRules.map { $0.target.lowercased() })
        if let rules = root["rules"] as? [[String: Any]] {
            for r in rules {
                guard let parsed = parseOCPanelRule(r), !existingBypass.contains(parsed.target.lowercased()) else { continue }
                store.bypassRules.append(parsed)
                importedCount += 1
            }
        }

        saveStore()
        setFeedback(importedCount > 0 ? "Copied \(importedCount) bypass rule\(importedCount == 1 ? "" : "s") from ocpanel" : "All ocpanel bypass rules already copied")
    }

    // MARK: - Real End-to-End Tunnel Health Monitor & Auto-Restart Watchdog

    func setAutoReconnect(enabled: Bool) {
        store.autoReconnectEnabled = enabled
        saveStore()
        syncHealthWatchdogTimer()
        if enabled && liveStatus.connected {
            checkConnectionHealth(autoRestartOnFailure: true)
        }
    }

    func setHealthCheckInterval(_ seconds: Int) {
        store.healthCheckIntervalSeconds = max(10, min(120, seconds))
        saveStore()
        syncHealthWatchdogTimer()
    }

    private func syncHealthWatchdogTimer() {
        healthTimer?.invalidate()
        healthTimer = nil
        guard store.autoReconnectEnabled else { return }
        let interval = TimeInterval(max(10, store.healthCheckIntervalSeconds))
        healthTimer = Timer.scheduledTimer(withTimeInterval: interval, repeats: true) { [weak self] _ in
            guard let self, self.liveStatus.connected, !self.isBusy, !self.isResettingNetwork else { return }
            self.checkConnectionHealth(autoRestartOnFailure: true)
        }
        healthTimer?.tolerance = 2.0
    }

    /// Probes real end-to-end internet connectivity through the active VPN tunnel using HTTP 204 endpoints.
    /// Unlike ICMP `ping` or raw TCP SYN (which sing-box TUN locally ACKs in ~0.3-1ms even when SSH/proxy is dead),
    /// an HTTP 204 response proves packets actually crossed the remote VPN server and returned.
    func checkConnectionHealth(autoRestartOnFailure: Bool = false, manual: Bool = false) {
        guard liveStatus.connected else {
            connectionHealth = .idle
            if manual { setFeedback("VPN is disconnected") }
            return
        }
        guard !isHealthCheckInFlight, !isBusy, !isResettingNetwork else { return }
        isHealthCheckInFlight = true
        connectionHealth = .checking

        measureEndToEndTunnelLatency { [weak self] latencyMs, errorReason in
            DispatchQueue.main.async {
                guard let self else { return }
                self.isHealthCheckInFlight = false
                self.lastHealthCheckAt = Date()

                guard self.liveStatus.connected else {
                    self.connectionHealth = .idle
                    return
                }

                if let ms = latencyMs {
                    self.consecutiveHealthFailures = 0
                    self.connectionHealth = .healthy(latencyMs: ms)
                    if let activeID = self.liveStatus.activeServerID {
                        self.pings[activeID] = ms
                    }
                    if manual {
                        self.setFeedback("Tunnel healthy · \(ms)ms real RTT")
                    }
                } else {
                    self.consecutiveHealthFailures += 1
                    let reason = errorReason ?? "Tunnel unreachable"
                    self.connectionHealth = .unhealthy(reason: reason)
                    if let activeID = self.liveStatus.activeServerID {
                        self.pings[activeID] = -1
                    }

                    let shouldRestart = autoRestartOnFailure && (manual || self.consecutiveHealthFailures >= 2)
                    let cooldownElapsed = Date().timeIntervalSince(self.lastAutoRestartAt) >= 25.0
                    if shouldRestart && cooldownElapsed {
                        self.lastAutoRestartAt = Date()
                        self.consecutiveHealthFailures = 0
                        self.restartActiveConnection(reason: "Connection broken — restarting VPN…")
                    } else if manual {
                        self.setFeedback("Tunnel check failed: \(reason)", isError: true)
                    }
                }
            }
        }
    }

    func restartActiveConnection(reason: String = "Restarting VPN connection…") {
        guard let activeID = liveStatus.activeServerID,
              let srv = allServers.first(where: { $0.id == activeID }) else {
            if let sel = selectedServer {
                connectionHealth = .restarting
                setFeedback(reason)
                connectServer(sel)
            } else {
                setFeedback("No active server to restart", isError: true)
            }
            return
        }
        connectionHealth = .restarting
        setFeedback(reason)
        connectServer(srv)
    }

    /// Performs a real no-cache HTTP 204 request to measure true end-to-end RTT through the tunnel.
    private func measureEndToEndTunnelLatency(completion: @escaping (Int?, String?) -> Void) {
        let urls = [
            URL(string: "http://connectivitycheck.gstatic.com/generate_204")!,
            URL(string: "http://cp.cloudflare.com/generate_204")!
        ]

        func attempt(_ index: Int) {
            guard index < urls.count else {
                completion(nil, "No response through tunnel")
                return
            }
            let cfg = URLSessionConfiguration.ephemeral
            cfg.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
            cfg.timeoutIntervalForRequest = 5.0
            cfg.timeoutIntervalForResource = 5.5
            cfg.httpShouldSetCookies = false
            let session = URLSession(configuration: cfg)
            var req = URLRequest(url: urls[index], cachePolicy: .reloadIgnoringLocalAndRemoteCacheData, timeoutInterval: 5.0)
            req.httpMethod = "GET"
            let start = CFAbsoluteTimeGetCurrent()

            session.dataTask(with: req) { _, response, error in
                session.finishTasksAndInvalidate()
                if let http = response as? HTTPURLResponse, (200...399).contains(http.statusCode) {
                    let ms = max(1, Int((CFAbsoluteTimeGetCurrent() - start) * 1000.0))
                    completion(ms, nil)
                } else if index + 1 < urls.count {
                    attempt(index + 1)
                } else {
                    completion(nil, error?.localizedDescription ?? "Timeout")
                }
            }.resume()
        }

        attempt(0)
    }

    // MARK: - Real Latency Ping Tester (Tunnel-Aware & SSH Banner-Aware)

    func pingAllServers() {
        guard !isPinging else { return }
        let targets = store.servers.filter { !$0.address.isEmpty && $0.port > 0 }
        guard !targets.isEmpty else { return }
        isPinging = true
        let group = DispatchGroup()

        for srv in targets {
            group.enter()
            measureServerLatency(srv) { [weak self] ms in
                DispatchQueue.main.async {
                    self?.pings[srv.id] = ms
                }
                group.leave()
            }
        }

        group.notify(queue: .main) { [weak self] in
            self?.isPinging = false
        }
    }

    func pingServers(in groupID: String) {
        let targets = store.servers.filter { $0.groupID == groupID && !$0.address.isEmpty && $0.port > 0 }
        for srv in targets {
            measureServerLatency(srv) { [weak self] ms in
                DispatchQueue.main.async {
                    self?.pings[srv.id] = ms
                }
            }
        }
    }

    private func measureServerLatency(_ srv: VPNServerConfig, completion: @escaping (Int) -> Void) {
        // For the currently connected server, measure true end-to-end tunnel RTT via HTTP 204
        // (avoids sing-box TUN local 1ms SYN-ACK illusion)
        if isServerConnected(srv) {
            measureEndToEndTunnelLatency { [weak self] ms, reason in
                DispatchQueue.main.async {
                    if let ms {
                        self?.connectionHealth = .healthy(latencyMs: ms)
                    } else {
                        self?.connectionHealth = .unhealthy(reason: reason ?? "Unreachable")
                    }
                    self?.lastHealthCheckAt = Date()
                }
                completion(ms ?? -1)
            }
            return
        }

        // For SSH servers, wait for the remote `SSH-2.0-...` banner so local TUN SYN-ACK doesn't report 1ms
        let waitForBanner = (srv.proto == .ssh)
        measureTCPPing(host: srv.address, port: srv.port, waitForFirstByte: waitForBanner, completion: completion)
    }

    private func measureTCPPing(host: String, port: Int, waitForFirstByte: Bool = false, completion: @escaping (Int) -> Void) {
        guard let nwPort = NWEndpoint.Port(rawValue: UInt16(max(1, min(65535, port)))) else {
            completion(-1)
            return
        }
        let conn = NWConnection(host: NWEndpoint.Host(host), port: nwPort, using: .tcp)
        let start = CFAbsoluteTimeGetCurrent()
        var finished = false
        let lock = NSLock()

        func finish(_ result: Int) {
            lock.lock()
            defer { lock.unlock() }
            guard !finished else { return }
            finished = true
            conn.cancel()
            completion(result)
        }

        conn.stateUpdateHandler = { state in
            switch state {
            case .ready:
                if waitForFirstByte {
                    conn.receive(minimumIncompleteLength: 1, maximumLength: 32) { data, _, _, err in
                        if err == nil, let data, !data.isEmpty {
                            let ms = Int((CFAbsoluteTimeGetCurrent() - start) * 1000.0)
                            finish(max(1, ms))
                        } else {
                            finish(-1)
                        }
                    }
                } else {
                    let ms = Int((CFAbsoluteTimeGetCurrent() - start) * 1000.0)
                    finish(max(1, ms))
                }
            case .failed, .cancelled:
                finish(-1)
            default:
                break
            }
        }

        let queue = DispatchQueue(label: "overlay.ping.\(UUID().uuidString)")
        conn.start(queue: queue)
        queue.asyncAfter(deadline: .now() + 3.5) {
            finish(-1)
        }
    }

    // MARK: - Connect / Disconnect (100% Standalone Core)

    func toggleServer(_ server: VPNServerConfig) {
        if isServerConnected(server) {
            disconnectActive()
        } else {
            connectServer(server)
        }
    }

    func connectServer(_ server: VPNServerConfig) {
        selectServer(server)
        isBusy = true
        hasPendingRuleChanges = false
        setFeedback("Connecting to \(server.displayName)…")

        switch server.proto {
        case .systemVPN:
            guard let svc = server.serviceName else {
                isBusy = false
                return
            }
            DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                guard let self else { return }
                _ = self.runProcess(executable: "/usr/sbin/scutil", arguments: ["--nc", "start", svc])
                Thread.sleep(forTimeInterval: 1.5)
                DispatchQueue.main.async {
                    self.isBusy = false
                    self.refresh()
                }
            }

        case .openconnect, .forticlient:
            guard let ocBin = openConnectBinaryPath else {
                isBusy = false
                setFeedback("openconnect not installed (brew install openconnect)", isError: true)
                return
            }
            ensureConfigDir()
            let v1Conn = VPNLiveConnection(
                serverID: server.id,
                serverName: server.displayName,
                proto: server.proto,
                slotIndex: 1,
                outboundTag: "vpn_1",
                dnsTag: "remote_1",
                upstream: .systemNetwork,
                kind: "openconnect",
                pidFile: openConnectPIDFile,
                appliedRoutesFile: ocAppliedRoutesFile,
                logFile: "\(configDir)/openconnect.log",
                isDefault: true
            )
            activeConnections = [v1Conn]
            saveActiveSession(connections: [v1Conn], providerKind: "openconnect")
            let isForti = server.proto == .forticlient
            let ocEndpoint: String = {
                var addr = server.address.trimmingCharacters(in: .whitespacesAndNewlines)
                if addr.contains("://") || addr.contains(":") || server.port <= 0 || server.port == 443 {
                    return addr
                }
                addr = "\(addr):\(server.port)"
                return addr
            }()
            var argParts: [String] = []
            if isForti && !server.extraArgs.contains("--protocol") {
                argParts.append("--protocol=fortinet")
            }
            if isForti {
                let realm = server.path.trimmingCharacters(in: .whitespacesAndNewlines).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
                if !realm.isEmpty && !server.extraArgs.contains("--authgroup") {
                    argParts.append("--authgroup=\(realm)")
                }
                let certPin = server.sni.trimmingCharacters(in: .whitespacesAndNewlines)
                if !certPin.isEmpty && !server.extraArgs.contains("--servercert") {
                    argParts.append("--servercert=\(certPin)")
                }
            }
            let extra = server.extraArgs.trimmingCharacters(in: .whitespacesAndNewlines)
            if !extra.isEmpty {
                argParts.append(extra)
            }
            let combinedExtraArgs = argParts.joined(separator: " ")

            runPrivilegedCoreAction(
                command: "start-openconnect",
                args: [ocBin, openConnectPIDFile, ocEndpoint, server.username, server.secret, combinedExtraArgs, "\(configDir)/openconnect.log"],
                successMessage: "Connected to \(server.displayName)"
            ) {
                if self.store.mode == .vpnDefault, !self.store.bypassRules.filter(\.enabled).isEmpty {
                    // Apply split-tunnel bypass routes once OpenConnect brings up utun
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { [weak self = self] in
                        self?.applyOpenConnectSplitRoutes()
                    }
                }
            }

        default:
            guard let sbBin = singBoxBinaryPath else {
                isBusy = false
                setFeedback("sing-box not installed (brew install sing-box)", isError: true)
                return
            }
            ensureConfigDir()
            let configObj: [String: Any]
            if !store.routingGroups.isEmpty {
                let soloSpec = VPNURIParser.VPNConnectionSpec(
                    server: server,
                    outboundTag: "vpn_1",
                    dnsTag: "remote_1",
                    upstream: .systemNetwork,
                    bindInterface: nil,
                    isDefault: true
                )
                configObj = VPNURIParser.buildGroupSingBoxConfig(
                    connections: [soloSpec],
                    routingGroups: store.routingGroups,
                    serverGroupIDs: store.serverGroupIDs,
                    defaultRouteGroupID: effectiveDefaultRouteGroupID
                )
            } else {
                configObj = VPNURIParser.buildSingBoxConfig(
                    server: server,
                    mode: store.mode,
                    bypassRules: store.bypassRules,
                    vpnRules: store.vpnRules,
                    secondaryRules: store.secondaryRules
                )
            }
            guard let data = try? JSONSerialization.data(withJSONObject: configObj, options: [.prettyPrinted]) else {
                isBusy = false
                setFeedback("Failed to build sing-box config", isError: true)
                return
            }
            do {
                try data.write(to: singBoxConfigURL, options: .atomic)
                try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: singBoxConfigURL.path)
            } catch {
                isBusy = false
                setFeedback("Failed to write sing-box config", isError: true)
                return
            }

            let v1Conn = VPNLiveConnection(
                serverID: server.id,
                serverName: server.displayName,
                proto: server.proto,
                slotIndex: 1,
                outboundTag: "vpn_1",
                dnsTag: "remote_1",
                upstream: .systemNetwork,
                kind: "sing-box-mux",
                isDefault: true
            )
            activeConnections = [v1Conn]
            saveActiveSession(connections: [v1Conn], providerKind: "sing-box")
            runPrivilegedCoreAction(
                command: "start-singbox",
                args: [sbBin, singBoxConfigURL.path, singBoxPIDFile, "\(configDir)/sing-box.log"],
                successMessage: "Connected to \(server.displayName)"
            )
        }
    }

    // MARK: - Multi-VPN Simultaneous & Chained Connections (N Connections + Upstream Selection)

    private func safeFileSlug(for serverID: String) -> String {
        let allowed = serverID.filter { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" }
        if !allowed.isEmpty {
            return String(allowed.prefix(24))
        }
        return String(format: "%08x", abs(serverID.hashValue))
    }

    private func nextSlotIndex(in list: [VPNLiveConnection]) -> Int {
        let used = Set(list.map(\.slotIndex))
        var idx = 1
        while used.contains(idx) { idx += 1 }
        return idx
    }

    func toggleSecondaryServer(_ server: VPNServerConfig) {
        if isServerConnected(server) {
            disconnectConnection(serverID: server.id)
        } else {
            connectAdditionalServer(server, upstream: upstream(for: server.id))
        }
    }

    func connectSecondaryServer(_ secondary: VPNServerConfig) {
        connectAdditionalServer(secondary, upstream: upstream(for: secondary.id))
    }

    /// Connects an additional VPN alongside all currently active VPNs, using either
    /// `.systemNetwork` (original LAN/ISP) or `.vpn(serverID:)` (chained through an active parent VPN).
    func connectAdditionalServer(_ server: VPNServerConfig, upstream chosenUpstream: VPNUpstream) {
        guard server.proto != .systemVPN else {
            setFeedback("System VPNs cannot be combined with multi-VPN routing", isError: true)
            return
        }
        // If nothing is connected yet, start this server normally as V1 (always over System Network if no parent exists)
        if !liveStatus.connected || activeConnections.isEmpty {
            connectServer(server)
            return
        }
        if activeConnections.contains(where: { $0.serverID == server.id }) {
            // Already active — if upstream changed, update and reload
            let curUpstream = activeConnection(for: server.id)?.upstream ?? .systemNetwork
            if curUpstream != chosenUpstream {
                setUpstream(chosenUpstream, for: server.id)
                rebuildAndStartMultiSingBox(
                    connections: activeConnections,
                    successMessage: "Updated \(server.displayName) path → \(upstreamDisplayName(chosenUpstream))"
                )
            } else {
                setFeedback("\(server.displayName) is already connected")
            }
            return
        }

        // Validate chosen upstream (must be System Network or an active non-cyclic parent VPN)
        var effectiveUpstream: VPNUpstream = chosenUpstream
        if case .vpn(let pid) = chosenUpstream {
            if !activeConnections.contains(where: { $0.serverID == pid }) {
                effectiveUpstream = .systemNetwork
            } else if wouldCreateCycle(serverID: server.id, upstream: chosenUpstream) {
                setFeedback("Cannot chain VPNs in a loop", isError: true)
                return
            }
        }
        if activeConnections.contains(where: { $0.proto == .systemVPN }) {
            setFeedback("Multi-VPN requires sing-box, OpenConnect, or FortiClient servers", isError: true)
            return
        }

        // Persist user's upstream choice for this server
        if case .systemNetwork = effectiveUpstream {
            store.serverUpstreams.removeValue(forKey: server.id)
        } else {
            store.serverUpstreams[server.id] = effectiveUpstream
        }
        if store.secondaryServerID == nil {
            store.secondaryServerID = server.id
        }
        saveStore()

        var updated = activeConnections
        // Promote any standalone OpenConnect V1 to have its live interface recorded before starting sing-box
        let usedIfaces = Set(updated.compactMap { $0.iface.isEmpty ? nil : $0.iface })
        let slotIdx = nextSlotIndex(in: updated)
        let outTag = "vpn_\(slotIdx)"
        let dnsTag = "remote_\(slotIdx)"

        if server.proto.isSingBoxProtocol {
            let newConn = VPNLiveConnection(
                serverID: server.id,
                serverName: server.displayName,
                proto: server.proto,
                slotIndex: slotIdx,
                outboundTag: outTag,
                dnsTag: dnsTag,
                upstream: effectiveUpstream,
                kind: "sing-box-mux",
                iface: liveStatus.iface,
                tunnelIP: liveStatus.primaryTunnelIP,
                isDefault: false
            )
            updated.append(newConn)
            let pathNote = effectiveUpstream.isSystemNetwork ? "System Network" : "via \(upstreamDisplayName(effectiveUpstream))"
            rebuildAndStartMultiSingBox(
                connections: updated,
                successMessage: "Connected \(newConn.slotLabel) \(server.displayName) (\(pathNote))"
            )
            return
        }

        // OpenConnect / FortiClient additional connection (interface-only mode!)
        guard let ocBin = openConnectBinaryPath else {
            setFeedback("openconnect not installed (brew install openconnect)", isError: true)
            return
        }
        let slug = safeFileSlug(for: server.id)
        let pidF = "\(configDir)/openconnect-\(slug).pid"
        let logF = "\(configDir)/openconnect-\(slug).log"
        let appliedF = "\(configDir)/oc_applied_\(slug).txt"
        let vpncScript = "/tmp/overlay-vpnc-\(slug).sh"
        let ocEndpoint = Self.openConnectEndpoint(for: server)
        let ocArgs = Self.openConnectExtraArgs(for: server)
        let gatewayIP = Self.resolveIPv4Host(from: server.address) ?? ""

        let isParentChained: Bool = {
            if case .vpn = effectiveUpstream { return true }
            return false
        }()
        let routeMode = isParentChained ? "parent" : "lan"

        func launchOpenConnect() {
            isBusy = true
            let pathNote = isParentChained ? "via \(upstreamDisplayName(effectiveUpstream))" : "System Network"
            setFeedback("Starting V\(slotIdx) \(server.displayName) (\(pathNote))…")
            runPrivilegedCoreAction(
                command: "start-openconnect-secondary",
                args: [ocBin, pidF, ocEndpoint, server.username, server.secret, ocArgs, logF, gatewayIP, appliedF, routeMode, vpncScript],
                successMessage: "Waiting for V\(slotIdx) tunnel…",
                onlyCompleteOnSuccess: true
            ) { [weak self] in
                guard let self else { return }
                let pendingConn = VPNLiveConnection(
                    serverID: server.id,
                    serverName: server.displayName,
                    proto: server.proto,
                    slotIndex: slotIdx,
                    outboundTag: outTag,
                    dnsTag: dnsTag,
                    upstream: effectiveUpstream,
                    kind: "openconnect",
                    pidFile: pidF,
                    appliedRoutesFile: appliedF,
                    logFile: logF,
                    isDefault: false
                )
                self.waitForConnectionTunnel(
                    attemptsRemaining: 28,
                    existingConnections: updated,
                    pendingConnection: pendingConn,
                    excludedInterfaces: usedIfaces,
                    ocLogPath: logF
                )
            }
        }

        // If chaining an OpenConnect/FortiClient VPN *through* a parent VPN, make sure sing-box is already
        // running with a pre-route sending this OpenConnect server's gateway IP/domain through the parent!
        if isParentChained, case .vpn(let parentID) = effectiveUpstream,
           let parentConn = updated.first(where: { $0.serverID == parentID }) {
            let preRoutePlaceholder = VPNLiveConnection(
                serverID: server.id,
                serverName: server.displayName,
                proto: server.proto,
                slotIndex: slotIdx,
                outboundTag: outTag,
                dnsTag: dnsTag,
                upstream: effectiveUpstream,
                kind: "openconnect",
                iface: "lo0", // placeholder only for emitting gateway pre-route? NO — use explicit preRoutedGateways!
                pidFile: pidF,
                appliedRoutesFile: appliedF,
                logFile: logF,
                isDefault: false
            )
            _ = preRoutePlaceholder
            rebuildAndStartMultiSingBox(
                connections: updated,
                extraGatewayRoute: (server: server, parentOutboundTag: parentConn.outboundTag, parentDNSTag: parentConn.dnsTag),
                successMessage: "Routing \(server.displayName) gateway via \(parentConn.slotLabel)…",
                onSuccess: {
                    launchOpenConnect()
                }
            )
            return
        }

        launchOpenConnect()
    }

    /// Sets which connected VPN carries unmatched default traffic (in VPN Default mode).
    func setDefaultConnection(serverID: String) {
        guard let idx = activeConnections.firstIndex(where: { $0.serverID == serverID }) else { return }
        var updated = activeConnections
        for i in updated.indices {
            updated[i].isDefault = (i == idx)
        }
        store.defaultServerID = serverID
        store.selectedServerID = serverID
        saveStore()
        let name = updated[idx].serverName
        rebuildAndStartMultiSingBox(
            connections: updated,
            successMessage: "\(updated[idx].slotLabel) \(name) is now the default VPN"
        )
    }

    /// Disconnects a specific active VPN (and any child VPNs chained through it).
    func disconnectConnection(serverID: String) {
        guard let target = activeConnections.first(where: { $0.serverID == serverID }) else {
            if liveStatus.activeServerID == serverID {
                disconnectActive()
            }
            return
        }

        // Collect target + all transitive children chained through it
        var toRemove: Set<String> = [serverID]
        var changed = true
        while changed {
            changed = false
            for conn in activeConnections where !toRemove.contains(conn.serverID) {
                if let pid = conn.upstream.parentServerID, toRemove.contains(pid) {
                    toRemove.insert(conn.serverID)
                    changed = true
                }
            }
        }

        let removedConns = activeConnections.filter { toRemove.contains($0.serverID) }
        var remaining = activeConnections.filter { !toRemove.contains($0.serverID) }

        if remaining.isEmpty {
            disconnectAll()
            return
        }

        // Ensure remaining list has a default connection
        if !remaining.contains(where: \.isDefault) {
            remaining[0].isDefault = true
        }
        if let secID = store.secondaryServerID, toRemove.contains(secID) {
            store.secondaryServerID = remaining.first(where: { !$0.isDefault })?.serverID
            saveStore()
        }

        isBusy = true
        let ocToStop = removedConns.filter { $0.kind == "openconnect" }
        setFeedback("Disconnecting \(target.serverName)…")

        func finalizeRemaining() {
            if remaining.count == 1, remaining[0].kind == "openconnect" {
                let solo = remaining[0]
                let sbPID = findRunningPID(pidFile: singBoxPIDFile, processMatch: "sing-box", allowSubprocessFallback: false)
                if let sbPID {
                    runPrivilegedCoreAction(
                        command: "stop-pid",
                        args: ["\(sbPID)", singBoxPIDFile, ""],
                        successMessage: "Disconnected \(target.serverName) (\(solo.serverName) remains active)"
                    ) { [weak self] in
                        guard let self else { return }
                        self.activeConnections = [solo]
                        self.saveActiveSession(connections: [solo], providerKind: "openconnect")
                    }
                } else {
                    activeConnections = [solo]
                    saveActiveSession(connections: [solo], providerKind: "openconnect")
                    isBusy = false
                    refresh()
                }
            } else {
                rebuildAndStartMultiSingBox(
                    connections: remaining,
                    successMessage: "Disconnected \(target.serverName) (\(remaining.count) VPN\(remaining.count == 1 ? "" : "s") active)"
                )
            }
        }

        if ocToStop.isEmpty {
            finalizeRemaining()
            return
        }

        // Stop any OpenConnect PIDs being disconnected sequentially
        func stopNext(_ list: [VPNLiveConnection]) {
            guard let first = list.first else {
                finalizeRemaining()
                return
            }
            let pidF = first.pidFile ?? openConnectPIDFile
            let appliedF = first.appliedRoutesFile ?? ocAppliedRoutesFile
            let pid = first.pid ?? findRunningPID(pidFile: pidF, processMatch: "openconnect", allowSubprocessFallback: false) ?? 0
            runPrivilegedCoreAction(
                command: "stop-pid",
                args: ["\(pid)", pidF, appliedF],
                successMessage: "Stopped \(first.serverName)"
            ) {
                stopNext(Array(list.dropFirst()))
            }
        }
        stopNext(ocToStop)
    }

    func disconnectSecondary() {
        if let sec = activeConnections.first(where: { !$0.isDefault }) {
            disconnectConnection(serverID: sec.serverID)
        } else if let secID = liveStatus.secondaryServerID {
            disconnectConnection(serverID: secID)
        }
    }

    /// Rebuilds sing-box.json for an arbitrary list of active VPN connections (including `detour` chaining).
    func rebuildAndStartMultiSingBox(
        connections: [VPNLiveConnection],
        extraGatewayRoute: (server: VPNServerConfig, parentOutboundTag: String, parentDNSTag: String)? = nil,
        successMessage: String? = nil,
        onSuccess: (() -> Void)? = nil
    ) {
        guard let sbBin = singBoxBinaryPath else {
            isBusy = false
            setFeedback("sing-box not installed (brew install sing-box)", isError: true)
            return
        }
        var specs: [VPNURIParser.VPNConnectionSpec] = []
        for conn in connections {
            guard let srv = allServers.first(where: { $0.id == conn.serverID }) else { continue }
            let bindIface: String? = (conn.kind == "openconnect" && !conn.iface.isEmpty) ? conn.iface : nil
            specs.append(
                VPNURIParser.VPNConnectionSpec(
                    server: srv,
                    outboundTag: conn.outboundTag,
                    dnsTag: conn.dnsTag,
                    upstream: conn.upstream,
                    bindInterface: bindIface,
                    isDefault: conn.isDefault
                )
            )
        }
        guard !specs.isEmpty else {
            isBusy = false
            return
        }

        isBusy = true
        hasPendingRuleChanges = false
        ensureConfigDir()

        var configObj: [String: Any]
        if !store.routingGroups.isEmpty {
            configObj = VPNURIParser.buildGroupSingBoxConfig(
                connections: specs,
                routingGroups: store.routingGroups,
                serverGroupIDs: store.serverGroupIDs,
                defaultRouteGroupID: effectiveDefaultRouteGroupID
            )
        } else {
            configObj = VPNURIParser.buildMultiSingBoxConfig(
                connections: specs,
                mode: store.mode,
                bypassRules: store.bypassRules,
                vpnRules: store.vpnRules,
                secondaryRules: store.secondaryRules
            )
        }

        // Optional pre-route for an OpenConnect/FortiClient VPN currently connecting *through* a parent VPN
        if let extra = extraGatewayRoute,
           var routeDict = configObj["route"] as? [String: Any],
           var routeRules = routeDict["rules"] as? [[String: Any]] {
            var rawHost = extra.server.address.trimmingCharacters(in: .whitespacesAndNewlines)
            if let r = rawHost.range(of: "://") { rawHost = String(rawHost[r.upperBound...]) }
            if let s = rawHost.firstIndex(of: "/") { rawHost = String(rawHost[..<s]) }
            if let c = rawHost.firstIndex(of: ":"), !rawHost.contains("]") { rawHost = String(rawHost[..<c]) }
            rawHost = rawHost.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "."))
            if !rawHost.isEmpty {
                let isIPv4 = Self.isValidIPOrCIDR(rawHost) && !rawHost.contains("/") && !rawHost.contains(":")
                let insertIdx = min(3, routeRules.count)
                if isIPv4 {
                    routeRules.insert(["ip_cidr": ["\(rawHost)/32"], "outbound": extra.parentOutboundTag], at: insertIdx)
                } else {
                    routeRules.insert(["domain": [rawHost], "outbound": extra.parentOutboundTag], at: insertIdx)
                    if var dnsDict = configObj["dns"] as? [String: Any] {
                        var dnsRules = (dnsDict["rules"] as? [[String: Any]]) ?? []
                        dnsRules.insert(["domain": [rawHost], "server": extra.parentDNSTag], at: 0)
                        dnsDict["rules"] = dnsRules
                        configObj["dns"] = dnsDict
                    }
                }
                routeDict["rules"] = routeRules
                configObj["route"] = routeDict
            }
        }

        guard let data = try? JSONSerialization.data(withJSONObject: configObj, options: [.prettyPrinted]) else {
            isBusy = false
            setFeedback("Failed to build multi-VPN sing-box config", isError: true)
            return
        }
        do {
            try data.write(to: singBoxConfigURL, options: .atomic)
            try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: singBoxConfigURL.path)
        } catch {
            isBusy = false
            setFeedback("Failed to write sing-box config", isError: true)
            return
        }

        activeConnections = connections
        saveActiveSession(connections: connections, providerKind: "sing-box")
        let label = successMessage ?? (connections.count > 1 ? "\(connections.count) VPNs connected" : "Connected to \(connections[0].serverName)")
        runPrivilegedCoreAction(
            command: "start-singbox",
            args: [sbBin, singBoxConfigURL.path, singBoxPIDFile, "\(configDir)/sing-box.log"],
            successMessage: label,
            onlyCompleteOnSuccess: onSuccess != nil
        ) {
            onSuccess?()
        }
    }

    private func waitForConnectionTunnel(
        attemptsRemaining: Int,
        existingConnections: [VPNLiveConnection],
        pendingConnection: VPNLiveConnection,
        excludedInterfaces: Set<String>,
        ocLogPath: String
    ) {
        let newIface = Self.detectNewTunnelInterface(excluding: excludedInterfaces)
        if !newIface.isEmpty {
            var finalized = pendingConnection
            finalized.iface = newIface
            finalized.tunnelIP = Self.ipv4Address(forInterface: newIface)
            let updated = existingConnections + [finalized]
            let pathNote = finalized.upstream.isSystemNetwork ? "System Network" : "via \(upstreamDisplayName(finalized.upstream))"
            rebuildAndStartMultiSingBox(
                connections: updated,
                successMessage: "Connected \(finalized.slotLabel) \(finalized.serverName) (\(pathNote))"
            )
            return
        }
        let pidF = pendingConnection.pidFile ?? openConnectPIDFile
        let ocStillRunning = findRunningPID(pidFile: pidF, processMatch: "openconnect", allowSubprocessFallback: false) != nil
        if attemptsRemaining <= 0 || (!ocStillRunning && attemptsRemaining < 22) {
            let reason = Self.lastOpenConnectError(logPath: ocLogPath)
            let message = reason.isEmpty
                ? "\(pendingConnection.slotLabel) tunnel did not come up (check log)"
                : "\(pendingConnection.slotLabel) failed: \(reason)"
            setFeedback(message, isError: true)
            return
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
            self?.waitForConnectionTunnel(
                attemptsRemaining: attemptsRemaining - 1,
                existingConnections: existingConnections,
                pendingConnection: pendingConnection,
                excludedInterfaces: excludedInterfaces,
                ocLogPath: ocLogPath
            )
        }
    }

    func disconnectAll() {
        isBusy = true
        clearActiveSession()
        activeConnections = []
        setFeedback("Disconnecting all VPNs…")
        runPrivilegedCoreAction(
            command: "stop-all",
            args: [singBoxPIDFile, openConnectPIDFile, ocAppliedRoutesFile, configDir],
            successMessage: "All VPNs disconnected"
        ) { [weak self] in
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                self?.armKillSwitchIfNeeded()
            }
        }
    }

    private static func resolveIPv4Host(from rawAddress: String) -> String? {
        var host = rawAddress.trimmingCharacters(in: .whitespacesAndNewlines)
        if let schemeRange = host.range(of: "://") {
            host = String(host[schemeRange.upperBound...])
        }
        if let slashIdx = host.firstIndex(of: "/") {
            host = String(host[..<slashIdx])
        }
        if let colonIdx = host.firstIndex(of: ":"), !host.contains("]") {
            host = String(host[..<colonIdx])
        }
        guard !host.isEmpty else { return nil }
        if host.split(separator: ".").count == 4 && host.allSatisfy({ $0.isNumber || $0 == "." }) {
            return host
        }
        var hints = addrinfo()
        hints.ai_family = AF_INET
        hints.ai_socktype = SOCK_STREAM
        var res: UnsafeMutablePointer<addrinfo>?
        guard getaddrinfo(host, nil, &hints, &res) == 0, let first = res else {
            return nil
        }
        defer { freeaddrinfo(first) }
        var cur: UnsafeMutablePointer<addrinfo>? = first
        while let info = cur {
            if let sa = info.pointee.ai_addr {
                var buf = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                if getnameinfo(sa, socklen_t(sa.pointee.sa_len), &buf, socklen_t(buf.count), nil, 0, NI_NUMERICHOST) == 0 {
                    let ip = String(cString: buf)
                    if !ip.hasPrefix("10.10.34.") { return ip }
                }
            }
            cur = info.pointee.ai_next
        }
        return nil
    }

    private static func lastOpenConnectError(logPath: String) -> String {
        guard let content = try? String(contentsOfFile: logPath, encoding: .utf8) else {
            return ""
        }
        let lines = content.split(separator: "\n").suffix(20).map { String($0).trimmingCharacters(in: .whitespaces) }
        let errorKeywords = ["rejected", "failed", "error", "denied", "invalid", "terminated", "timeout", "unable"]
        for line in lines.reversed() {
            let lower = line.lowercased()
            if errorKeywords.contains(where: { lower.contains($0) }) {
                return String(line.prefix(90))
            }
        }
        return ""
    }

    private static func openConnectEndpoint(for server: VPNServerConfig) -> String {
        let addr = server.address.trimmingCharacters(in: .whitespacesAndNewlines)
        if addr.contains("://") || addr.contains(":") || server.port <= 0 || server.port == 443 {
            return addr
        }
        return "\(addr):\(server.port)"
    }

    private static func openConnectExtraArgs(for server: VPNServerConfig) -> String {
        var argParts: [String] = []
        let isForti = server.proto == .forticlient
        if isForti && !server.extraArgs.contains("--protocol") {
            argParts.append("--protocol=fortinet")
        }
        if isForti {
            let realm = server.path.trimmingCharacters(in: .whitespacesAndNewlines).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            if !realm.isEmpty && !server.extraArgs.contains("--authgroup") {
                argParts.append("--authgroup=\(realm)")
            }
            let certPin = server.sni.trimmingCharacters(in: .whitespacesAndNewlines)
            if !certPin.isEmpty && !server.extraArgs.contains("--servercert") {
                argParts.append("--servercert=\(certPin)")
            }
        }
        let extra = server.extraArgs.trimmingCharacters(in: .whitespacesAndNewlines)
        if !extra.isEmpty {
            argParts.append(extra)
        }
        return argParts.joined(separator: " ")
    }

    func disconnectActive() {
        let status = liveStatus
        guard status.connected else { return }
        isBusy = true
        clearActiveSession()
        setFeedback("Disconnecting \(status.providerLabel)…")

        if status.providerKind == "systemVPN", let svc = status.activeServiceName {
            DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                guard let self else { return }
                _ = self.runProcess(executable: "/usr/sbin/scutil", arguments: ["--nc", "stop", svc])
                Thread.sleep(forTimeInterval: 1.0)
                DispatchQueue.main.async {
                    self.isBusy = false
                    self.refresh()
                }
            }
            return
        }

        // If multiple VPNs are active (or any OpenConnect/FortiClient connection), stop ALL cleanly
        if activeConnections.count > 1 || (status.secondaryConnected && status.secondaryKind == "openconnect") {
            disconnectAll()
            return
        }

        if let pid = status.activePID {
            let pidFile = status.providerKind == "openconnect" ? openConnectPIDFile : singBoxPIDFile
            runPrivilegedCoreAction(
                command: "stop-pid",
                args: ["\(pid)", pidFile, ocAppliedRoutesFile],
                successMessage: "Disconnected"
            ) { [weak self] in
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                    self?.armKillSwitchIfNeeded()
                }
            }
        } else {
            // Fallback: stop any running sing-box / openconnect even if PID wasn't recorded
            runPrivilegedCoreAction(
                command: "stop-all",
                args: [singBoxPIDFile, openConnectPIDFile, ocAppliedRoutesFile],
                successMessage: "Disconnected"
            ) { [weak self] in
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                    self?.armKillSwitchIfNeeded()
                }
            }
        }
    }

    /// Force-kills all VPN daemons, removes leftover split-tunnel routes, resets DNS/proxies
    /// on all macOS network services back to system defaults, and flushes mDNSResponder.
    func killAndResetNetworkConfig() {
        guard !isResettingNetwork else { return }
        isResettingNetwork = true
        isBusy = true
        clearActiveSession()
        connectionHealth = .idle
        consecutiveHealthFailures = 0
        isKillSwitchActive = false
        killSwitchLogTimer?.invalidate()
        killSwitchLogTimer = nil
        try? fm.removeItem(atPath: killSwitchPIDFile)
        setFeedback("Killing VPN & resetting macOS network config…")

        // Also stop any connected macOS NetworkExtension VPNs first
        let connectedNEs = systemVPNs.filter { $0.extraArgs == "Connected" }.compactMap(\.serviceName)
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self else { return }
            for svc in connectedNEs {
                _ = self.runProcess(executable: "/usr/sbin/scutil", arguments: ["--nc", "stop", svc])
            }
            DispatchQueue.main.async {
                self.runPrivilegedCoreAction(
                    command: "reset-network",
                    args: [self.singBoxPIDFile, self.openConnectPIDFile, self.ocAppliedRoutesFile, self.configDir],
                    successMessage: "VPN killed & macOS network config reset to clean defaults"
                ) {
                    self.isResettingNetwork = false
                }
            }
        }
    }

    // MARK: - Privileged Core Runner (Passwordless sudoers helper -> fallback macOS admin prompt)

    private func runPrivilegedCoreAction(command: String, args: [String], successMessage: String, onlyCompleteOnSuccess: Bool = false, onComplete: (() -> Void)? = nil) {
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self else { return }

            var rc: Int32 = -1
            var out = ""

            var usedHelper = false
            // If an older helper lacks `start-openconnect-secondary`, fall through to the inline command immediately
            let helperSupportsCmd = (command != "start-openconnect-secondary") || self.isPasswordlessHelperUpToDate
            if helperSupportsCmd && self.fm.isExecutableFile(atPath: self.helperPath) {
                usedHelper = true
                let res = self.runProcessWithStatus(
                    executable: "/usr/bin/sudo",
                    arguments: ["-n", self.helperPath, command] + args
                )
                rc = res.0
                out = res.1
            }

            let needsFallback: Bool = {
                if !usedHelper { return true }
                if rc == 0 { return false }
                let lower = out.lowercased()
                return lower.contains("password is required")
                    || lower.contains("not allowed")
                    || lower.contains("unknown command")
                    || lower.contains("no such file")
            }()

            if needsFallback {
                // Fallback to macOS admin dialog using a direct shell command
                let shellCmd = self.buildFallbackShellCommand(command: command, args: args)
                let escaped = shellCmd.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
                let appleScript = "do shell script \"\(escaped)\" with administrator privileges"
                let res = self.runProcessWithStatus(executable: "/usr/bin/osascript", arguments: ["-e", appleScript])
                rc = res.0
                out = res.1
            }

            Thread.sleep(forTimeInterval: 0.9)
            DispatchQueue.main.async {
                self.isBusy = false
                if rc == 0 {
                    self.setFeedback(successMessage, isError: false)
                    onComplete?()
                } else {
                    if !onlyCompleteOnSuccess {
                        onComplete?()
                    }
                    let trimmed = out.trimmingCharacters(in: .whitespacesAndNewlines)
                    self.setFeedback(trimmed.isEmpty ? "Cancelled or failed" : String(trimmed.prefix(90)), isError: true)
                }
                self.refresh()
            }
        }
    }

    private func buildFallbackShellCommand(command: String, args: [String]) -> String {
        func q(_ s: String) -> String { "'\(s.replacingOccurrences(of: "'", with: "'\\''"))'" }
        switch command {
        case "start-singbox":
            let bin = args[0], cfg = args[1], pidF = args[2], logF = args[3]
            return "if [ -f \(q(pidF)) ]; then kill $(cat \(q(pidF))) 2>/dev/null || true; rm -f \(q(pidF)); fi; pkill -TERM -f 'killswitch.json' 2>/dev/null || true; \(q(bin)) check -c \(q(cfg)) && (trap '' HUP; \(q(bin)) run -c \(q(cfg)) >> \(q(logF)) 2>&1 < /dev/null & echo $! > \(q(pidF))); dscacheutil -flushcache 2>/dev/null || true; killall -HUP mDNSResponder 2>/dev/null || true"
        case "start-openconnect":
            let bin = args[0], pidF = args[1], srv = args[2], usr = args[3], pw = args[4], extra = args[5]
            let logF = args.count > 6 ? args[6] : "/tmp/overlay-openconnect.log"
            let userArg = usr.isEmpty ? "" : "--user \(q(usr))"
            let pwPipe = pw.isEmpty ? "" : "printf '%s\\n' \(q(pw)) | "
            let pwFlag = pw.isEmpty ? "" : "--passwd-on-stdin"
            let stdinRedir = pw.isEmpty ? " < /dev/null" : ""
            return "if [ -f \(q(pidF)) ]; then kill -INT $(cat \(q(pidF))) 2>/dev/null || kill -TERM $(cat \(q(pidF))) 2>/dev/null || true; rm -f \(q(pidF)); fi; trap '' HUP; \(pwPipe)\(q(bin)) --background --non-inter --pid-file=\(q(pidF)) \(userArg) \(pwFlag) \(extra) \(q(srv)) >> \(q(logF)) 2>&1\(stdinRedir); dscacheutil -flushcache 2>/dev/null || true; killall -HUP mDNSResponder 2>/dev/null || true"
        case "start-openconnect-secondary":
            let bin = args[0], pidF = args[1], srv = args[2], usr = args[3], pw = args[4], extra = args[5]
            let logF = args.count > 6 ? args[6] : "/tmp/overlay-openconnect.log"
            let gwIP = args.count > 7 ? args[7] : ""
            let appliedF = args.count > 8 ? args[8] : ""
            let routeMode = args.count > 9 ? args[9] : "lan"
            let vpncSec = args.count > 10 ? args[10] : "/tmp/overlay-vpnc-secondary.sh"
            let scriptBody = routeMode == "parent" ? Self.secondaryParentVPNCScript : Self.secondaryVPNCScript
            let vpncB64 = Data(scriptBody.utf8).base64EncodedString()
            let pinCmd: String
            if routeMode != "parent" && !gwIP.isEmpty {
                let rec = appliedF.isEmpty ? "" : " && echo \(q(gwIP + "/32")) >> \(q(appliedF))"
                pinCmd = "LAN_GW=$(netstat -rn -f inet 2>/dev/null | awk '$1 == \"default\" && $4 !~ /^utun/ && $4 !~ /^lo/ && $2 ~ /^[0-9]+\\.[0-9]+\\.[0-9]+\\.[0-9]+$/ { print $2; exit }'); if [ -n \"$LAN_GW\" ]; then route -n delete -host \(q(gwIP)) >/dev/null 2>&1 || true; route -n add -host \(q(gwIP)) \"$LAN_GW\" >/dev/null 2>&1\(rec); fi; "
            } else {
                pinCmd = ""
            }
            let dtlsFlag = (extra.contains("--dtls") || extra.contains("--no-dtls")) ? "" : "--no-dtls"
            let userArg = usr.isEmpty ? "" : "--user \(q(usr))"
            let pwPipe = pw.isEmpty ? "" : "printf '%s\\n' \(q(pw)) | "
            let pwFlag = pw.isEmpty ? "" : "--passwd-on-stdin"
            let stdinRedir = pw.isEmpty ? " < /dev/null" : ""
            return "if [ -f \(q(pidF)) ]; then kill -INT $(cat \(q(pidF))) 2>/dev/null || kill -TERM $(cat \(q(pidF))) 2>/dev/null || true; rm -f \(q(pidF)); sleep 0.3; fi; \(pinCmd)printf '%s' \(q(vpncB64)) | /usr/bin/base64 -d > \(q(vpncSec)) && chown root:wheel \(q(vpncSec)) && chmod 755 \(q(vpncSec)); trap '' HUP; \(pwPipe)\(q(bin)) --background --non-inter --pid-file=\(q(pidF)) --script=\(q(vpncSec)) \(dtlsFlag) \(userArg) \(pwFlag) \(extra) \(q(srv)) >> \(q(logF)) 2>&1\(stdinRedir)"
        case "apply-oc-routes":
            let routesF = args[0], appliedF = args[1]
            return "GW=$(netstat -rn -f inet 2>/dev/null | awk '$1 == \"default\" && $4 !~ /^utun/ && $4 !~ /^lo/ && $2 ~ /^[0-9]+\\.[0-9]+\\.[0-9]+\\.[0-9]+$/ { print $2; exit }'); [ -n \"$GW\" ] || exit 1; if [ -f \(q(appliedF)) ]; then while IFS= read -r c; do [ -n \"$c\" ] && route -n delete -net \"$c\" >/dev/null 2>&1 || true; done < \(q(appliedF)); rm -f \(q(appliedF)); fi; : > \(q(appliedF)); if [ -f \(q(routesF)) ]; then while IFS= read -r c; do [ -n \"$c\" ] || continue; route -n delete -net \"$c\" >/dev/null 2>&1 || true; if route -n add -net \"$c\" \"$GW\" >/dev/null 2>&1; then echo \"$c\" >> \(q(appliedF)); fi; done < \(q(routesF)); fi; dscacheutil -flushcache 2>/dev/null || true; killall -HUP mDNSResponder 2>/dev/null || true"
        case "clear-oc-routes":
            let appliedF = args[0]
            return "if [ -f \(q(appliedF)) ]; then while IFS= read -r c; do [ -n \"$c\" ] && route -n delete -net \"$c\" >/dev/null 2>&1 || true; done < \(q(appliedF)); rm -f \(q(appliedF)); fi"
        case "stop-pid":
            let pid = args[0], pidF = args[1]
            let appliedF = args.count > 2 ? args[2] : ""
            let clearCmd = appliedF.isEmpty ? "" : "; if [ -f \(q(appliedF)) ]; then while IFS= read -r c; do [ -n \"$c\" ] && route -n delete -net \"$c\" >/dev/null 2>&1 || true; done < \(q(appliedF)); rm -f \(q(appliedF)); fi"
            return "kill -INT \(q(pid)) 2>/dev/null || kill -TERM \(q(pid)) 2>/dev/null || true; rm -f \(q(pidF))\(clearCmd)"
        case "stop-all":
            let sbPid = args[0], ocPid = args[1]
            let appliedF = args.count > 2 ? args[2] : ""
            let cfgDir = args.count > 3 ? args[3] : ""
            let clearCmd = appliedF.isEmpty ? "" : "; if [ -f \(q(appliedF)) ]; then while IFS= read -r c; do [ -n \"$c\" ] && route -n delete -net \"$c\" >/dev/null 2>&1 || true; done < \(q(appliedF)); rm -f \(q(appliedF)); fi"
            let extraClear = cfgDir.isEmpty ? "" : "; for af in \(q(cfgDir))/oc_applied_*.txt; do [ -f \"$af\" ] || continue; while IFS= read -r c; do [ -n \"$c\" ] && route -n delete -net \"$c\" >/dev/null 2>&1 || true; done < \"$af\"; rm -f \"$af\"; done; rm -f \(q(cfgDir))/openconnect-*.pid"
            return "pkill -TERM -f 'sing-box run' 2>/dev/null || true; pkill -INT openconnect 2>/dev/null || pkill -TERM openconnect 2>/dev/null || true; rm -f \(q(sbPid)) \(q(ocPid))\(clearCmd)\(extraClear)"
        case "reset-network":
            let sbPid = args[0], ocPid = args[1]
            let appliedF = args.count > 2 ? args[2] : ""
            let cfgDir = args.count > 3 ? args[3] : ""
            let clearCmd = appliedF.isEmpty ? "" : "if [ -f \(q(appliedF)) ]; then while IFS= read -r c; do [ -n \"$c\" ] && route -n delete -net \"$c\" >/dev/null 2>&1 || true; done < \(q(appliedF)); rm -f \(q(appliedF)); fi; "
            let extraClear = cfgDir.isEmpty ? "" : "for af in \(q(cfgDir))/oc_applied_*.txt; do [ -f \"$af\" ] || continue; while IFS= read -r c; do [ -n \"$c\" ] && route -n delete -net \"$c\" >/dev/null 2>&1 || true; done < \"$af\"; rm -f \"$af\"; done; rm -f \(q(cfgDir))/openconnect-*.pid; "
            return "pkill -TERM -f 'sing-box run' 2>/dev/null || true; pkill -INT openconnect 2>/dev/null || pkill -TERM openconnect 2>/dev/null || true; sleep 0.3; pkill -KILL -f 'sing-box run' 2>/dev/null || true; pkill -KILL openconnect 2>/dev/null || true; rm -f \(q(sbPid)) \(q(ocPid)); \(clearCmd)\(extraClear)route -n delete 0.0.0.0/1 2>/dev/null || true; route -n delete 128.0.0.0/1 2>/dev/null || true; route -n delete 172.19.0.0/30 2>/dev/null || true; route -n delete -inet6 ::/1 2>/dev/null || true; route -n delete -inet6 8000::/1 2>/dev/null || true; networksetup -listallnetworkservices 2>/dev/null | tail -n +2 | grep -v '^\\*' | while IFS= read -r svc; do [ -n \"$svc\" ] || continue; networksetup -setdnsservers \"$svc\" Empty 2>/dev/null || true; networksetup -setsearchdomains \"$svc\" Empty 2>/dev/null || true; networksetup -setwebproxystate \"$svc\" off 2>/dev/null || true; networksetup -setsecurewebproxystate \"$svc\" off 2>/dev/null || true; networksetup -setsocksfirewallproxystate \"$svc\" off 2>/dev/null || true; networksetup -setautoproxystate \"$svc\" off 2>/dev/null || true; done; dscacheutil -flushcache 2>/dev/null || true; killall -HUP mDNSResponder 2>/dev/null || true"
        default:
            return "true"
        }
    }

    // MARK: - Helpers

    private struct SubscriptionMeta {
        var profileTitle: String? = nil
        var uploadBytes: Int64? = nil
        var downloadBytes: Int64? = nil
        var totalBytes: Int64? = nil
        var expireTimestamp: Int64? = nil
    }

    private func fetchSubscriptionServers(url: URL, groupID: String, completion: @escaping ([VPNServerConfig], SubscriptionMeta, String?) -> Void) {
        var req = URLRequest(url: url, timeoutInterval: 15)
        req.setValue("v2rayN/6.0", forHTTPHeaderField: "User-Agent")
        URLSession.shared.dataTask(with: req) { data, response, error in
            DispatchQueue.main.async {
                if let error {
                    completion([], SubscriptionMeta(), error.localizedDescription)
                    return
                }
                guard let data, let body = String(data: data, encoding: .utf8) else {
                    completion([], SubscriptionMeta(), "Empty subscription response")
                    return
                }
                var meta = SubscriptionMeta()
                if let http = response as? HTTPURLResponse {
                    for (k, v) in http.allHeaderFields {
                        let key = String(describing: k).lowercased()
                        let val = String(describing: v).trimmingCharacters(in: .whitespacesAndNewlines)
                        if key == "profile-title" {
                            if val.lowercased().hasPrefix("base64:"),
                               let rawB64 = Data(base64Encoded: String(val.dropFirst(7))),
                               let decoded = String(data: rawB64, encoding: .utf8) {
                                meta.profileTitle = decoded.trimmingCharacters(in: .whitespacesAndNewlines)
                            } else if !val.isEmpty {
                                meta.profileTitle = val
                            }
                        } else if key == "subscription-userinfo" {
                            // Standard format: upload=123; download=456; total=107374182400; expire=1799999999
                            for part in val.split(separator: ";") {
                                let kv = part.split(separator: "=", maxSplits: 1)
                                guard kv.count == 2 else { continue }
                                let field = kv[0].trimmingCharacters(in: .whitespaces).lowercased()
                                let numStr = kv[1].trimmingCharacters(in: .whitespaces)
                                let num = Int64(numStr) ?? Int64(Double(numStr) ?? -1)
                                guard num >= 0 else { continue }
                                switch field {
                                case "upload": meta.uploadBytes = num
                                case "download": meta.downloadBytes = num
                                case "total": meta.totalBytes = num
                                case "expire": meta.expireTimestamp = num
                                default: break
                                }
                            }
                        }
                    }
                }
                let servers = VPNURIParser.parseMany(body, groupID: groupID)
                if servers.isEmpty {
                    completion([], meta, "No valid servers found in subscription")
                } else {
                    completion(servers, meta, nil)
                }
            }
        }.resume()
    }

    private func querySystemVPNs() -> [VPNServerConfig] {
        guard let regex = Self.scutilRegex else { return [] }
        let out = runProcess(executable: "/usr/sbin/scutil", arguments: ["--nc", "list"])
        var list: [VPNServerConfig] = []
        for line in out.components(separatedBy: .newlines) {
            let ns = line as NSString
            guard let m = regex.firstMatch(in: line, range: NSRange(location: 0, length: ns.length)),
                  m.numberOfRanges >= 4 else { continue }
            let status = ns.substring(with: m.range(at: 2))
            let name = ns.substring(with: m.range(at: 3))
            list.append(VPNServerConfig(
                id: "sysvpn:\(name)",
                groupID: "system",
                proto: .systemVPN,
                remarks: name,
                address: status,
                port: 0,
                extraArgs: status,
                serviceName: name
            ))
        }
        return list
    }

    private func findRunningPID(pidFile: String, processMatch: String, allowSubprocessFallback: Bool = true) -> Int? {
        if let raw = try? String(contentsOfFile: pidFile, encoding: .utf8),
           let pid = Int(raw.trimmingCharacters(in: .whitespacesAndNewlines)), pid > 0 {
            if kill(pid_t(pid), 0) == 0 || errno == EPERM {
                return pid
            }
        }
        guard allowSubprocessFallback else { return nil }
        let args: [String] = processMatch == "sing-box" ? ["-f", "sing-box run"] : ["-x", processMatch]
        let (rc, out) = runProcessWithStatus(executable: "/usr/bin/pgrep", arguments: args)
        if rc == 0 {
            for line in out.components(separatedBy: .newlines) {
                if let pid = Int(line.trimmingCharacters(in: .whitespacesAndNewlines)), pid > 0 {
                    return pid
                }
            }
        }
        return nil
    }

    /// Returns the IPv4 address assigned to a specific network interface (e.g. `utun5` -> `172.29.240.6`).
    private static func ipv4Address(forInterface targetName: String) -> String {
        guard !targetName.isEmpty else { return "" }
        var ifaddrPtr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddrPtr) == 0, let firstAddr = ifaddrPtr else { return "" }
        defer { freeifaddrs(firstAddr) }
        var cursor: UnsafeMutablePointer<ifaddrs>? = firstAddr
        while let addr = cursor {
            if let namePtr = addr.pointee.ifa_name,
               let sa = addr.pointee.ifa_addr,
               Int32(sa.pointee.sa_family) == AF_INET,
               String(cString: namePtr) == targetName {
                var hostBuffer = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                if getnameinfo(sa, socklen_t(sa.pointee.sa_len), &hostBuffer, socklen_t(hostBuffer.count), nil, 0, NI_NUMERICHOST) == 0 {
                    return String(cString: hostBuffer)
                }
            }
            cursor = addr.pointee.ifa_next
        }
        return ""
    }

    private var isFetchingPublicIP: Bool = false

    func fetchPublicIP() {
        guard liveStatus.connected, !isFetchingPublicIP else { return }
        isFetchingPublicIP = true
        let expectedServerID = liveStatus.activeServerID
        let url = URL(string: "https://api.ipify.org")!
        var req = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 6)
        req.setValue("NotchPulse", forHTTPHeaderField: "User-Agent")
        URLSession.shared.dataTask(with: req) { [weak self] data, _, _ in
            guard let self else { return }
            let ip = data.flatMap { String(data: $0, encoding: .utf8) }?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let isIPv4 = ip.split(separator: ".").count == 4 && ip.allSatisfy { $0.isNumber || $0 == "." }
            DispatchQueue.main.async {
                self.isFetchingPublicIP = false
                if isIPv4 && self.liveStatus.connected && self.liveStatus.activeServerID == expectedServerID {
                    self.liveStatus.primaryPublicIP = ip
                }
            }
        }.resume()
    }

    /// Finds a newly created non-sing-box IPv4 `utun*` interface excluding any already-used interfaces.
    private static func detectNewTunnelInterface(excluding used: Set<String>) -> String {
        var ifaddrPtr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddrPtr) == 0, let firstAddr = ifaddrPtr else {
            return ""
        }
        defer { freeifaddrs(firstAddr) }

        var cursor: UnsafeMutablePointer<ifaddrs>? = firstAddr
        while let addr = cursor {
            let flags = Int32(addr.pointee.ifa_flags)
            let isUp = (flags & IFF_UP) != 0
            let isRunning = (flags & IFF_RUNNING) != 0
            if isUp && isRunning,
               let namePtr = addr.pointee.ifa_name,
               let sa = addr.pointee.ifa_addr,
               Int32(sa.pointee.sa_family) == AF_INET {
                let name = String(cString: namePtr)
                if name.hasPrefix("utun") && !used.contains(name) {
                    var hostBuffer = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                    if getnameinfo(sa, socklen_t(sa.pointee.sa_len), &hostBuffer, socklen_t(hostBuffer.count), nil, 0, NI_NUMERICHOST) == 0 {
                        let ip = String(cString: hostBuffer)
                        if ip != "172.19.0.1" && !ip.hasPrefix("169.254.") {
                            return name
                        }
                    }
                }
            }
            cursor = addr.pointee.ifa_next
        }
        return ""
    }

    /// Finds an active non-sing-box IPv4 `utun*` interface (e.g. OpenConnect / FortiClient).
    /// Excludes sing-box's `172.19.0.1` and macOS link-local `169.254.x.x` addresses.
    private static func detectNonSingBoxTunnelInterface() -> String {
        detectNewTunnelInterface(excluding: [])
    }

    /// Zero-subprocess check for an active IPv4 `utun*` interface via Darwin `getifaddrs`.
    /// Prefers sing-box's `172.19.0.1` TUN interface when multiple unrelated `utun*` interfaces exist on macOS.
    private static func detectActiveIPv4TunnelInterface() -> String {
        var ifaddrPtr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddrPtr) == 0, let firstAddr = ifaddrPtr else {
            return ""
        }
        defer { freeifaddrs(firstAddr) }

        var fallbackUtun = ""
        var cursor: UnsafeMutablePointer<ifaddrs>? = firstAddr
        while let addr = cursor {
            let flags = Int32(addr.pointee.ifa_flags)
            let isUp = (flags & IFF_UP) != 0
            let isRunning = (flags & IFF_RUNNING) != 0
            if isUp && isRunning,
               let namePtr = addr.pointee.ifa_name,
               let sa = addr.pointee.ifa_addr,
               Int32(sa.pointee.sa_family) == AF_INET {
                let name = String(cString: namePtr)
                if name.hasPrefix("utun") {
                    var hostBuffer = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                    if getnameinfo(sa, socklen_t(sa.pointee.sa_len), &hostBuffer, socklen_t(hostBuffer.count), nil, 0, NI_NUMERICHOST) == 0 {
                        let ip = String(cString: hostBuffer)
                        if ip == "172.19.0.1" {
                            return name
                        }
                        // Ignore link-local 169.254.x.x utun interfaces created by macOS / Continuity
                        if !ip.hasPrefix("169.254.") && fallbackUtun.isEmpty {
                            fallbackUtun = name
                        }
                    } else if fallbackUtun.isEmpty {
                        fallbackUtun = name
                    }
                }
            }
            cursor = addr.pointee.ifa_next
        }
        return fallbackUtun
    }

    private func readKeychainPassword(service: String, account: String) -> String? {
        let (rc, out) = runProcessWithStatus(
            executable: "/usr/bin/security",
            arguments: ["find-generic-password", "-w", "-a", account, "-s", service]
        )
        guard rc == 0 else { return nil }
        let trimmed = out.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    func setFeedback(_ text: String, isError: Bool = false) {
        DispatchQueue.main.async { [weak self] in
            self?.feedbackMessage = text
            self?.feedbackIsError = isError
            DispatchQueue.main.asyncAfter(deadline: .now() + 3.0) { [weak self] in
                if self?.feedbackMessage == text {
                    self?.feedbackMessage = nil
                }
            }
        }
    }

    private func runProcess(executable: String, arguments: [String]) -> String {
        runProcessWithStatus(executable: executable, arguments: arguments).1
    }

    private func runProcessWithStatus(executable: String, arguments: [String]) -> (Int32, String) {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: executable)
        proc.arguments = arguments
        let pipe = Pipe()
        let errPipe = Pipe()
        proc.standardOutput = pipe
        proc.standardError = errPipe
        do {
            try proc.run()
            // Drain stdout & stderr concurrently BEFORE waitUntilExit() to prevent 64KB pipe deadlock
            var outData = Data()
            var errData = Data()
            let group = DispatchGroup()
            group.enter()
            DispatchQueue.global(qos: .utility).async {
                outData = pipe.fileHandleForReading.readDataToEndOfFile()
                group.leave()
            }
            group.enter()
            DispatchQueue.global(qos: .utility).async {
                errData = errPipe.fileHandleForReading.readDataToEndOfFile()
                group.leave()
            }
            proc.waitUntilExit()
            group.wait()
            let combined = (String(data: outData, encoding: .utf8) ?? "") + (String(data: errData, encoding: .utf8) ?? "")
            return (proc.terminationStatus, combined)
        } catch {
            return (-1, error.localizedDescription)
        }
    }
}
