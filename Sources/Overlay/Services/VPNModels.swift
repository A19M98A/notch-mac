import Foundation
import SwiftUI

enum VPNProtocol: String, CaseIterable, Codable, Identifiable {
    case vless = "VLESS"
    case vmess = "VMESS"
    case trojan = "TROJAN"
    case shadowsocks = "SHADOWSOCKS"
    case ssh = "SSH"
    case hysteria2 = "HYSTERIA2"
    case socks = "SOCKS"
    case http = "HTTP"
    case openconnect = "OPENCONNECT"
    case forticlient = "FORTICLIENT"
    case systemVPN = "SYSTEM"

    var id: String { rawValue }

    /// Protocols the user can manually create in the Server Add/Edit screen
    static var editableCases: [VPNProtocol] {
        [.vless, .vmess, .trojan, .shadowsocks, .ssh, .hysteria2, .socks, .http, .openconnect, .forticlient]
    }

    var shortLabel: String {
        switch self {
        case .vless: return "VLESS"
        case .vmess: return "VMESS"
        case .trojan: return "TROJAN"
        case .shadowsocks: return "SS"
        case .ssh: return "SSH"
        case .hysteria2: return "HY2"
        case .socks: return "SOCKS"
        case .http: return "HTTP"
        case .openconnect: return "OC"
        case .forticlient: return "FORTI"
        case .systemVPN: return "SYS"
        }
    }

    var accentColor: Color {
        switch self {
        case .vless: return .cyan
        case .vmess: return .purple
        case .trojan: return .pink
        case .shadowsocks: return .indigo
        case .ssh: return Color(red: 0.45, green: 0.85, blue: 0.95)
        case .hysteria2: return .mint
        case .socks: return .teal
        case .http: return .blue
        case .openconnect: return .orange
        case .forticlient: return Color(red: 0.93, green: 0.30, blue: 0.28)
        case .systemVPN: return .green
        }
    }

    var defaultPort: Int {
        switch self {
        case .vless, .vmess, .trojan, .hysteria2, .openconnect, .forticlient: return 443
        case .shadowsocks: return 8388
        case .ssh: return 22
        case .socks: return 1080
        case .http: return 8080
        case .systemVPN: return 0
        }
    }

    var isSingBoxProtocol: Bool {
        switch self {
        case .vless, .vmess, .trojan, .shadowsocks, .ssh, .hysteria2, .socks, .http:
            return true
        case .openconnect, .forticlient, .systemVPN:
            return false
        }
    }

    var isOpenConnectProtocol: Bool {
        self == .openconnect || self == .forticlient
    }
}

struct VPNServerConfig: Identifiable, Codable, Equatable {
    var id: String = UUID().uuidString
    var groupID: String = "local" // "local" or a VPNSubscription.id
    var proto: VPNProtocol = .vless
    var remarks: String = ""
    var address: String = ""
    var port: Int = 443
    var username: String = ""
    var secret: String = ""       // UUID, password, or private key path
    var method: String = "aes-256-gcm" // Shadowsocks cipher or VMess security
    var security: String = "none" // none | tls | reality
    var transport: String = "tcp" // tcp | ws | grpc
    var sni: String = ""
    var wsHost: String = ""
    var path: String = ""
    var flow: String = ""
    var allowInsecure: Bool = false
    var extraArgs: String = ""    // OpenConnect extra CLI args
    var serviceName: String? = nil // macOS NetworkExtension name (for .systemVPN)
    var rawURI: String? = nil

    var displayName: String {
        if !remarks.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return remarks
        }
        return address.isEmpty ? proto.rawValue : "\(address):\(port)"
    }

    var maskedEndpoint: String {
        guard !address.isEmpty else { return "" }
        if address.count > 10 {
            let prefix = address.prefix(4)
            let suffix = address.suffix(4)
            return "\(prefix)****\(suffix):\(port)"
        }
        return "\(address):\(port)"
    }
}

struct VPNSubscription: Identifiable, Codable, Equatable {
    var id: String = UUID().uuidString
    var name: String
    var url: String
    var lastUpdated: Date? = nil
    var uploadBytes: Int64? = nil
    var downloadBytes: Int64? = nil
    var totalBytes: Int64? = nil
    var expireTimestamp: Int64? = nil

    var hasUsageInfo: Bool {
        uploadBytes != nil || downloadBytes != nil || totalBytes != nil || expireTimestamp != nil
    }

    var usedBytes: Int64 {
        max(0, (uploadBytes ?? 0) + (downloadBytes ?? 0))
    }

    var remainingBytes: Int64? {
        guard let total = totalBytes, total > 0 else { return nil }
        return max(0, total - usedBytes)
    }

    var usageFraction: Double? {
        guard let total = totalBytes, total > 0 else { return nil }
        return min(1.0, max(0.0, Double(usedBytes) / Double(total)))
    }

    var expireDate: Date? {
        guard let ts = expireTimestamp, ts > 0 else { return nil }
        return Date(timeIntervalSince1970: TimeInterval(ts))
    }

    var isExpired: Bool {
        guard let exp = expireDate else { return false }
        return exp < Date()
    }

    var remainingTimeText: String? {
        guard let exp = expireDate else { return nil }
        let secs = exp.timeIntervalSinceNow
        if secs <= 0 { return "Expired" }
        let days = Int(secs / 86400)
        if days >= 1 { return "\(days)d left" }
        let hours = max(1, Int(secs / 3600))
        return "\(hours)h left"
    }

    static func formatBytes(_ bytes: Int64) -> String {
        let b = Double(max(0, bytes))
        let gb = b / 1_073_741_824.0
        if gb >= 1.0 {
            return gb >= 100 ? String(format: "%.0f GB", gb) : String(format: "%.2f GB", gb)
        }
        let mb = b / 1_048_576.0
        if mb >= 1.0 {
            return String(format: "%.1f MB", mb)
        }
        let kb = b / 1024.0
        return String(format: "%.0f KB", kb)
    }

    var compactUsageSummary: String? {
        guard hasUsageInfo else { return nil }
        var parts: [String] = []
        if let rem = remainingBytes {
            parts.append("\(Self.formatBytes(rem)) left")
        } else if usedBytes > 0 {
            parts.append("\(Self.formatBytes(usedBytes)) used")
        }
        if let timeText = remainingTimeText {
            parts.append(timeText)
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }
}

enum VPNRouteMode: String, Codable, CaseIterable, Identifiable {
    case vpnDefault = "vpn"       // Everything through VPN except bypass rules
    case directDefault = "direct" // Everything direct except VPN rules

    var id: String { rawValue }

    var title: String {
        switch self {
        case .vpnDefault: return "VPN Default (Bypass List)"
        case .directDefault: return "Direct Default (VPN List)"
        }
    }

    var shortTitle: String {
        switch self {
        case .vpnDefault: return "VPN Default"
        case .directDefault: return "Direct Default"
        }
    }
}

enum VPNRuleType: String, Codable, CaseIterable, Identifiable {
    case domain = "domain"
    case pattern = "pattern"
    case ipCidr = "ip_cidr"
    case service = "service"

    var id: String { rawValue }
    var label: String {
        switch self {
        case .domain: return "Domain"
        case .pattern: return "Pattern"
        case .ipCidr: return "IP / CIDR"
        case .service: return "Service"
        }
    }

    var shortLabel: String {
        switch self {
        case .domain: return "DOM"
        case .pattern: return "PAT"
        case .ipCidr: return "IP"
        case .service: return "SVC"
        }
    }

    var accentColor: Color {
        switch self {
        case .domain: return .cyan
        case .pattern: return .purple
        case .ipCidr: return .blue
        case .service: return .green
        }
    }
}

/// How a domain or pattern rule compiles into sing-box DNS & route rules.
enum SingBoxDomainMatcher: Equatable {
    case suffix(String)
    case keyword(String)
    case regex(String)

    /// Compiles a user-entered rule target (e.g. `*.ir`, `*iust*`, `*.iust.*`, `regex:^.*\\.ir$`, `colab.iust.ac.ir`)
    /// into the appropriate sing-box matcher.
    static func compile(target: String, type: VPNRuleType) -> SingBoxDomainMatcher? {
        let raw = target.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty else { return nil }
        let lower = raw.lowercased()

        if type == .domain {
            let cleaned = lower.trimmingCharacters(in: CharacterSet(charactersIn: "*."))
            return cleaned.isEmpty ? nil : .suffix(cleaned)
        }

        // Pattern matching rules:
        // 1. Explicit regex: `regex:...` or `/.../`
        if lower.hasPrefix("regex:") {
            let expr = String(raw.dropFirst("regex:".count)).trimmingCharacters(in: .whitespaces)
            return expr.isEmpty ? nil : .regex(expr)
        }
        if raw.count >= 2 && raw.hasPrefix("/") && raw.hasSuffix("/") {
            let expr = String(raw.dropFirst().dropLast())
            return expr.isEmpty ? nil : .regex(expr)
        }

        // 2. Explicit keyword: `keyword:...` or `*word*`
        if lower.hasPrefix("keyword:") {
            let kw = String(lower.dropFirst("keyword:".count)).trimmingCharacters(in: .whitespaces)
            return kw.isEmpty ? nil : .keyword(kw)
        }
        if lower.hasPrefix("*") && lower.hasSuffix("*") && lower.count > 2 {
            let inner = String(lower.dropFirst().dropLast())
            if !inner.contains("*") && !inner.contains("?") {
                return .keyword(inner)
            }
        }

        // 3. Suffix wildcard: `*.ir`, `*.iust.ac.ir`, `.ir`, `.ac.ir`
        if lower.hasPrefix("*.") {
            let rest = String(lower.dropFirst(2))
            if !rest.isEmpty && !rest.contains("*") && !rest.contains("?") {
                return .suffix(rest)
            }
        }
        if lower.hasPrefix(".") {
            let rest = String(lower.dropFirst(1))
            if !rest.isEmpty && !rest.contains("*") && !rest.contains("?") {
                return .suffix(rest)
            }
        }

        // 4. General wildcard glob containing `*` or `?` (e.g. `*.iust.*`, `colab.*.ir`, `sub?.example.com`)
        if lower.contains("*") || lower.contains("?") {
            var regex = "^"
            for ch in lower {
                switch ch {
                case "*": regex += ".*"
                case "?": regex += "."
                case ".", "+", "(", ")", "[", "]", "{", "}", "^", "$", "|", "\\":
                    regex += "\\\(ch)"
                default:
                    regex.append(ch)
                }
            }
            regex += "$"
            return .regex(regex)
        }

        // 5. Plain word with no dot (e.g. `iust`, `shaparak`) -> keyword match
        if !lower.contains(".") {
            return .keyword(lower)
        }

        // 6. Otherwise treat as domain suffix
        return .suffix(lower)
    }

    var humanDescription: String {
        switch self {
        case .suffix(let s):
            return "Matches *.\(s) & \(s)"
        case .keyword(let kw):
            return "Any domain containing \"\(kw)\""
        case .regex(let expr):
            return "Regex: \(expr)"
        }
    }
}

/// Which network path a VPN connection dials its own upstream tunnel through.
enum VPNUpstream: Codable, Equatable, Hashable {
    case systemNetwork
    case vpn(serverID: String)

    var parentServerID: String? {
        if case .vpn(let id) = self { return id }
        return nil
    }

    var isSystemNetwork: Bool {
        if case .systemNetwork = self { return true }
        return false
    }

    private enum CodingKeys: String, CodingKey {
        case kind
        case serverID
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let kind = try c.decodeIfPresent(String.self, forKey: .kind) ?? "system"
        if kind == "vpn", let id = try c.decodeIfPresent(String.self, forKey: .serverID), !id.isEmpty {
            self = .vpn(serverID: id)
        } else {
            self = .systemNetwork
        }
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .systemNetwork:
            try c.encode("system", forKey: .kind)
        case .vpn(let id):
            try c.encode("vpn", forKey: .kind)
            try c.encode(id, forKey: .serverID)
        }
    }
}

/// Live state for one active VPN tunnel inside a multi-VPN session.
struct VPNLiveConnection: Identifiable, Codable, Equatable {
    var id: String { serverID }
    var serverID: String
    var serverName: String
    var proto: VPNProtocol
    var slotIndex: Int          // 1-based display slot (V1, V2, V3...)
    var outboundTag: String     // e.g. "vpn_1", "vpn_2", "vpn_3"
    var dnsTag: String          // e.g. "remote_1", "remote_2", "remote_3"
    var upstream: VPNUpstream = .systemNetwork
    var kind: String            // "sing-box-mux" | "openconnect" | "systemVPN"
    var iface: String = ""
    var tunnelIP: String = ""
    var pid: Int? = nil
    var pidFile: String? = nil
    var appliedRoutesFile: String? = nil
    var logFile: String? = nil
    var isDefault: Bool = false

    var slotLabel: String { "V\(slotIndex)" }
}

enum VPNRuleTarget: String, Codable, CaseIterable, Identifiable {
    case auto = "auto"           // Follows mode default (Direct in VPN Default; Primary in Direct Default)
    case direct = "direct"       // Always Direct (Original System Network / Bypass)
    case primary = "primary"     // Always Default / Primary VPN (#1)
    case secondary = "secondary" // Legacy Secondary VPN (#2)
    case server = "server"       // Specific VPN server identified by `VPNRule.targetServerID`

    var id: String { rawValue }

    var label: String {
        switch self {
        case .auto: return "Auto (Mode Default)"
        case .direct: return "Direct (System)"
        case .primary: return "VPN 1 (Default)"
        case .secondary: return "VPN 2 (Secondary)"
        case .server: return "Specific VPN"
        }
    }

    var shortLabel: String {
        switch self {
        case .auto: return "AUTO"
        case .direct: return "DIR"
        case .primary: return "V1"
        case .secondary: return "V2"
        case .server: return "VPN"
        }
    }

    var accentColor: Color {
        switch self {
        case .auto: return .white.opacity(0.6)
        case .direct: return .green
        case .primary: return .cyan
        case .secondary: return .purple
        case .server: return .orange
        }
    }
}

struct VPNRule: Identifiable, Codable, Equatable {
    var id: String = UUID().uuidString
    var target: String
    var type: VPNRuleType = .domain
    var label: String = ""
    var tag: String = ""
    var enabled: Bool = true
    var routeTarget: VPNRuleTarget = .auto
    /// When `routeTarget == .server` (or targeting a specific connection in `secondaryRules`),
    /// specifies which VPN server ID receives matching traffic.
    var targetServerID: String? = nil

    init(
        id: String = UUID().uuidString,
        target: String,
        type: VPNRuleType = .domain,
        label: String = "",
        tag: String = "",
        enabled: Bool = true,
        routeTarget: VPNRuleTarget = .auto,
        targetServerID: String? = nil
    ) {
        self.id = id
        self.target = target
        self.type = type
        self.label = label
        self.tag = tag
        self.enabled = enabled
        self.routeTarget = routeTarget
        self.targetServerID = targetServerID
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(String.self, forKey: .id) ?? UUID().uuidString
        target = try c.decode(String.self, forKey: .target)
        type = try c.decodeIfPresent(VPNRuleType.self, forKey: .type) ?? .domain
        label = try c.decodeIfPresent(String.self, forKey: .label) ?? ""
        tag = try c.decodeIfPresent(String.self, forKey: .tag) ?? ""
        enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? true
        routeTarget = try c.decodeIfPresent(VPNRuleTarget.self, forKey: .routeTarget) ?? .auto
        targetServerID = try c.decodeIfPresent(String.self, forKey: .targetServerID)
    }

    /// Resolves `.auto` to the effective outbound target for the current route mode.
    func resolvedTarget(for mode: VPNRouteMode) -> VPNRuleTarget {
        if let sid = targetServerID, !sid.isEmpty {
            return .server
        }
        if routeTarget == .auto {
            return mode == .vpnDefault ? .direct : .primary
        }
        return routeTarget
    }

    /// Returns a subtle human-readable match hint for pattern rules.
    var patternSummary: String? {
        guard type == .pattern,
              let matcher = SingBoxDomainMatcher.compile(target: target, type: type) else {
            return nil
        }
        return matcher.humanDescription
    }

    /// Returns the user-assigned tag if present, or an auto-detected category based on target/label.
    var resolvedCategory: String {
        let custom = tag.trimmingCharacters(in: .whitespacesAndNewlines)
        if !custom.isEmpty { return custom }
        return Self.autoCategory(target: target, label: label)
    }

    static func autoCategory(target: String, label: String) -> String {
        let hay = "\(target) \(label)".lowercased()
        if hay.contains("dota") || hay.contains("steam") || hay.contains("valve") || hay.contains("sdr") || hay.contains("155.133.") || hay.contains("162.254.") {
            return "Dota 2 / Steam"
        }
        if hay.contains("google") || hay.contains("youtube") || hay.contains("youtu.be") || hay.contains("gstatic") || hay.contains("ggpht") {
            return "Google / YouTube"
        }
        if hay.contains("telegram") || hay.contains("t.me") || hay.contains("91.108.") || hay.contains("149.154.") {
            return "Telegram"
        }
        if hay.contains("apple") || hay.contains("icloud") || hay.contains("mzstatic") {
            return "Apple & iCloud"
        }
        if hay.contains(".ac.ir") || hay.contains(".edu") || hay.contains("iust") {
            return "Uni"
        }
        if hay.hasSuffix(".ir") || hay == "*.ir" || hay == ".ir" || hay.contains("iran") || hay.contains("shaparak") {
            return "Iran (.ir)"
        }
        if hay.contains("openai") || hay.contains("chatgpt") || hay.contains("anthropic") || hay.contains("claude") || hay.contains("gemini") || hay.contains("perplexity") {
            return "AI"
        }
        if hay.contains("github") || hay.contains("gitlab") || hay.contains("npmjs") || hay.contains("pypi") || hay.contains("docker") || hay.contains("brew") {
            return "Dev"
        }
        if hay.contains("instagram") || hay.contains("whatsapp") || hay.contains("twitter") || hay.contains("x.com") || hay.contains("discord") || hay.contains("twitch") {
            return "Social"
        }
        if hay.contains("cloudflare") || hay.contains("1.1.1.") || hay.contains("8.8.8.") {
            return "DNS / CDN"
        }
        return "General"
    }
}

enum VPNConnectionHealth: Equatable {
    case idle
    case checking
    case healthy(latencyMs: Int)
    case unhealthy(reason: String)
    case restarting

    var badgeText: String {
        switch self {
        case .idle: return ""
        case .checking: return "Checking…"
        case .healthy(let ms): return "\(ms)ms"
        case .unhealthy: return "No Internet"
        case .restarting: return "Restarting…"
        }
    }

    var isHealthy: Bool {
        if case .healthy = self { return true }
        return false
    }
}

/// A named routing group that owns a list of URL/domain/pattern/IP rules.
/// Any VPN server assigned to this group automatically handles its traffic when connected.
struct VPNRoutingGroup: Identifiable, Codable, Equatable {
    static let directGroupID = "direct"
    static let generalGroupID = "general"
    static let vpn2GroupID = "vpn2"

    static let presetColorHexes: [String] = ["06b6d4", "a855f7", "f97316", "ec4899", "3b82f6", "10b981", "eab308"]

    var id: String = UUID().uuidString
    var name: String
    var colorHex: String = "06b6d4"
    var isBuiltIn: Bool = false
    var isDirect: Bool = false
    var rules: [VPNRule] = []
    /// When multiple connected VPNs share this group, this server owns the group's traffic.
    var activeOwnerServerID: String? = nil

    var accentColor: Color {
        if isDirect { return .green }
        return Self.color(fromHex: colorHex)
    }

    static func color(fromHex hex: String) -> Color {
        let cleaned = hex.trimmingCharacters(in: CharacterSet.alphanumerics.inverted)
        var int: UInt64 = 0
        guard Scanner(string: cleaned).scanHexInt64(&int), cleaned.count == 6 else {
            return .cyan
        }
        let r = Double((int >> 16) & 0xFF) / 255.0
        let g = Double((int >> 8) & 0xFF) / 255.0
        let b = Double(int & 0xFF) / 255.0
        return Color(red: r, green: g, blue: b)
    }

    static func makeDirectGroup(rules: [VPNRule] = []) -> VPNRoutingGroup {
        VPNRoutingGroup(
            id: directGroupID,
            name: "Direct / Bypass",
            colorHex: "10b981",
            isBuiltIn: true,
            isDirect: true,
            rules: rules
        )
    }

    static func makeGeneralGroup(rules: [VPNRule] = []) -> VPNRoutingGroup {
        VPNRoutingGroup(
            id: generalGroupID,
            name: "General VPN",
            colorHex: "06b6d4",
            isBuiltIn: true,
            isDirect: false,
            rules: rules
        )
    }
}

enum VPNConflictSeverity: Equatable {
    case error
    case warning
}

struct VPNRoutingConflict: Identifiable, Equatable {
    var id: String
    var severity: VPNConflictSeverity
    var title: String
    var detail: String
    var ruleID: String? = nil
    var groupID: String? = nil
    var otherGroupID: String? = nil
}

/// A manual folder/group for organizing VPN server configs in the Configs list.
struct VPNConfigGroup: Identifiable, Codable, Equatable {
    var id: String = "cfggrp_\(UUID().uuidString.prefix(8).lowercased())"
    var name: String
}

struct VPNStoreData: Codable {
    var servers: [VPNServerConfig] = []
    var subscriptions: [VPNSubscription] = []
    var configGroups: [VPNConfigGroup] = []
    var mode: VPNRouteMode = .vpnDefault
    var bypassRules: [VPNRule] = []
    var vpnRules: [VPNRule] = []
    var secondaryRules: [VPNRule] = []
    var routingGroups: [VPNRoutingGroup] = []
    var serverGroupIDs: [String: String] = [:]
    /// Which group handles all unmatched default traffic (`"direct"` or any VPN group ID).
    var defaultRouteGroupID: String? = nil
    var selectedServerID: String? = nil
    var secondaryServerID: String? = nil
    var defaultServerID: String? = nil
    var serverUpstreams: [String: VPNUpstream] = [:]
    var autoReconnectEnabled: Bool = false
    var healthCheckIntervalSeconds: Int = 20
    var killSwitchEnabled: Bool = false
    var killSwitchRules: [VPNRule] = []
    var autoConnectOnLaunch: Bool = false
    var autoConnectSecondary: Bool = false

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        servers = try c.decodeIfPresent([VPNServerConfig].self, forKey: .servers) ?? []
        subscriptions = try c.decodeIfPresent([VPNSubscription].self, forKey: .subscriptions) ?? []
        configGroups = try c.decodeIfPresent([VPNConfigGroup].self, forKey: .configGroups) ?? []
        mode = try c.decodeIfPresent(VPNRouteMode.self, forKey: .mode) ?? .vpnDefault
        bypassRules = try c.decodeIfPresent([VPNRule].self, forKey: .bypassRules) ?? []
        vpnRules = try c.decodeIfPresent([VPNRule].self, forKey: .vpnRules) ?? []
        secondaryRules = try c.decodeIfPresent([VPNRule].self, forKey: .secondaryRules) ?? []
        routingGroups = try c.decodeIfPresent([VPNRoutingGroup].self, forKey: .routingGroups) ?? []
        serverGroupIDs = try c.decodeIfPresent([String: String].self, forKey: .serverGroupIDs) ?? [:]
        defaultRouteGroupID = try c.decodeIfPresent(String.self, forKey: .defaultRouteGroupID)
        selectedServerID = try c.decodeIfPresent(String.self, forKey: .selectedServerID)
        secondaryServerID = try c.decodeIfPresent(String.self, forKey: .secondaryServerID)
        defaultServerID = try c.decodeIfPresent(String.self, forKey: .defaultServerID)
        serverUpstreams = try c.decodeIfPresent([String: VPNUpstream].self, forKey: .serverUpstreams) ?? [:]
        autoReconnectEnabled = try c.decodeIfPresent(Bool.self, forKey: .autoReconnectEnabled) ?? false
        healthCheckIntervalSeconds = try c.decodeIfPresent(Int.self, forKey: .healthCheckIntervalSeconds) ?? 20
        killSwitchEnabled = try c.decodeIfPresent(Bool.self, forKey: .killSwitchEnabled) ?? false
        killSwitchRules = try c.decodeIfPresent([VPNRule].self, forKey: .killSwitchRules) ?? []
        autoConnectOnLaunch = try c.decodeIfPresent(Bool.self, forKey: .autoConnectOnLaunch) ?? false
        autoConnectSecondary = try c.decodeIfPresent(Bool.self, forKey: .autoConnectSecondary) ?? false
    }
}
