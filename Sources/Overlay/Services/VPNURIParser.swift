import Foundation

enum VPNURIParser {
    /// Parses a single URI or a multi-line / base64 subscription body into VPNServerConfig items.
    static func parseMany(_ rawText: String, groupID: String = "local") -> [VPNServerConfig] {
        let trimmed = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }

        let decoded: String
        if !trimmed.contains("://"), let b64 = decodeBase64Flexible(trimmed), b64.contains("://") {
            decoded = b64
        } else {
            decoded = trimmed
        }

        var results: [VPNServerConfig] = []
        for rawLine in decoded.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            if line.isEmpty || !line.contains("://") { continue }
            if var cfg = parseSingle(line) {
                cfg.groupID = groupID
                results.append(cfg)
            }
        }
        return results
    }

    static func parseSingle(_ uri: String) -> VPNServerConfig? {
        let s = uri.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let schemeRange = s.range(of: "://") else { return nil }
        let scheme = String(s[..<schemeRange.lowerBound]).lowercased()

        switch scheme {
        case "vmess":
            return parseVMess(s)
        case "vless":
            return parseStandardURI(s, proto: .vless)
        case "trojan":
            return parseStandardURI(s, proto: .trojan)
        case "ss":
            return parseShadowsocks(s)
        case "ssh":
            return parseStandardURI(s, proto: .ssh)
        case "hysteria2", "hy2":
            return parseStandardURI(s, proto: .hysteria2)
        case "socks", "socks5":
            return parseStandardURI(s, proto: .socks)
        case "openconnect":
            return parseStandardURI(s, proto: .openconnect)
        case "forticlient", "fortinet":
            return parseStandardURI(s, proto: .forticlient)
        case "http", "https":
            // Only treat http(s):// as an HTTP proxy if it has no path/query (e.g. http://user:pass@host:8080).
            // URLs with a path or query (e.g. https://host:2096/token/sub) are subscription links, not HTTP proxies.
            if let comps = URLComponents(string: s) {
                let path = comps.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
                let hasQuery = !(comps.query ?? "").isEmpty
                if !path.isEmpty || hasQuery {
                    return nil
                }
            }
            return parseStandardURI(s, proto: .http)
        default:
            return nil
        }
    }

    private static func parseVMess(_ uri: String) -> VPNServerConfig? {
        let body = String(uri.dropFirst("vmess://".count))
        guard let decoded = decodeBase64Flexible(body),
              let data = decoded.data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return parseStandardURI(uri, proto: .vmess)
        }

        let address = (json["add"] as? String) ?? ""
        let port: Int
        if let p = json["port"] as? Int {
            port = p
        } else if let ps = json["port"] as? String, let p = Int(ps) {
            port = p
        } else {
            port = 443
        }
        guard !address.isEmpty else { return nil }

        let remarks = (json["ps"] as? String) ?? address
        let uuid = (json["id"] as? String) ?? ""
        let net = ((json["net"] as? String) ?? "tcp").lowercased()
        let host = (json["host"] as? String) ?? ""
        let path = (json["path"] as? String) ?? ""
        let tls = ((json["tls"] as? String) ?? "").lowercased()
        let sni = (json["sni"] as? String) ?? host
        let scy = (json["scy"] as? String) ?? "auto"

        return VPNServerConfig(
            proto: .vmess,
            remarks: remarks,
            address: address,
            port: port,
            secret: uuid,
            method: scy,
            security: tls == "tls" ? "tls" : "none",
            transport: net.isEmpty ? "tcp" : net,
            sni: sni,
            wsHost: host,
            path: path,
            rawURI: uri
        )
    }

    private static func parseShadowsocks(_ uri: String) -> VPNServerConfig? {
        // ss://BASE64(method:password)@host:port#remarks  OR  ss://BASE64(method:password@host:port)#remarks
        let afterScheme = String(uri.dropFirst("ss://".count))
        let hashParts = afterScheme.split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false)
        let mainPart = String(hashParts[0])
        let remarks = hashParts.count > 1 ? (String(hashParts[1]).removingPercentEncoding ?? String(hashParts[1])) : ""

        var method = "aes-256-gcm"
        var password = ""
        var host = ""
        var port = 8388

        if let atIdx = mainPart.lastIndex(of: "@") {
            let userInfoRaw = String(mainPart[..<atIdx])
            let hostPortRaw = String(mainPart[mainPart.index(after: atIdx)...]).split(separator: "?").first.map(String.init) ?? ""
            let userInfo = decodeBase64Flexible(userInfoRaw) ?? (userInfoRaw.removingPercentEncoding ?? userInfoRaw)
            let creds = userInfo.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
            if creds.count == 2 {
                method = String(creds[0])
                password = String(creds[1])
            }
            let hp = splitHostPort(hostPortRaw, defaultPort: 8388)
            host = hp.0
            port = hp.1
        } else if let decoded = decodeBase64Flexible(mainPart), let atIdx = decoded.lastIndex(of: "@") {
            let userInfo = String(decoded[..<atIdx])
            let hostPortRaw = String(decoded[decoded.index(after: atIdx)...])
            let creds = userInfo.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
            if creds.count == 2 {
                method = String(creds[0])
                password = String(creds[1])
            }
            let hp = splitHostPort(hostPortRaw, defaultPort: 8388)
            host = hp.0
            port = hp.1
        }

        guard !host.isEmpty else { return nil }
        return VPNServerConfig(
            proto: .shadowsocks,
            remarks: remarks.isEmpty ? host : remarks,
            address: host,
            port: port,
            secret: password,
            method: method,
            rawURI: uri
        )
    }

    private static func parseStandardURI(_ uri: String, proto: VPNProtocol) -> VPNServerConfig? {
        guard let comps = URLComponents(string: uri) else { return nil }
        guard let host = comps.host, !host.isEmpty else { return nil }
        let port = comps.port ?? proto.defaultPort
        let remarks = (comps.fragment?.removingPercentEncoding ?? comps.fragment) ?? host
        let user = comps.user?.removingPercentEncoding ?? ""
        let pass = comps.password?.removingPercentEncoding ?? ""

        var queryMap: [String: String] = [:]
        for item in comps.queryItems ?? [] {
            queryMap[item.name] = item.value ?? ""
        }

        let security = (queryMap["security"] ?? (proto == .trojan || proto == .hysteria2 ? "tls" : "none")).lowercased()
        let transport = (queryMap["type"] ?? "tcp").lowercased()
        let sni = queryMap["sni"] ?? queryMap["peer"] ?? ""
        let wsHost = queryMap["host"] ?? ""
        let path = queryMap["path"] ?? ""
        let flow = queryMap["flow"] ?? ""
        let insecure = ["1", "true", "yes"].contains((queryMap["allowInsecure"] ?? queryMap["insecure"] ?? "").lowercased())

        var username = ""
        var secret = ""
        if proto == .ssh || proto == .socks || proto == .http {
            username = user
            secret = pass.isEmpty ? (queryMap["key"] ?? queryMap["private_key"] ?? "") : pass
        } else {
            secret = pass.isEmpty ? user : "\(user):\(pass)"
        }

        return VPNServerConfig(
            proto: proto,
            remarks: remarks,
            address: host,
            port: port,
            username: username,
            secret: secret,
            security: security,
            transport: transport,
            sni: sni,
            wsHost: wsHost,
            path: path,
            flow: flow,
            allowInsecure: insecure,
            rawURI: uri
        )
    }

    /// Exports a server back to a shareable URI string.
    static func exportURI(for cfg: VPNServerConfig) -> String {
        if let raw = cfg.rawURI, !raw.isEmpty {
            return raw
        }
        let encodedRemarks = cfg.displayName.addingPercentEncoding(withAllowedCharacters: .urlFragmentAllowed) ?? cfg.displayName
        switch cfg.proto {
        case .vless:
            return "vless://\(cfg.secret)@\(cfg.address):\(cfg.port)?type=\(cfg.transport)&security=\(cfg.security)&sni=\(cfg.sni)&host=\(cfg.wsHost)&path=\(cfg.path)#\(encodedRemarks)"
        case .trojan:
            return "trojan://\(cfg.secret)@\(cfg.address):\(cfg.port)?type=\(cfg.transport)&security=\(cfg.security)&sni=\(cfg.sni)#\(encodedRemarks)"
        case .ssh:
            let auth = cfg.secret.isEmpty ? cfg.username : "\(cfg.username):\(cfg.secret)"
            return "ssh://\(auth)@\(cfg.address):\(cfg.port)#\(encodedRemarks)"
        case .hysteria2:
            return "hysteria2://\(cfg.secret)@\(cfg.address):\(cfg.port)?sni=\(cfg.sni)#\(encodedRemarks)"
        case .shadowsocks:
            let b64 = Data("\(cfg.method):\(cfg.secret)".utf8).base64EncodedString()
            return "ss://\(b64)@\(cfg.address):\(cfg.port)#\(encodedRemarks)"
        case .vmess:
            let obj: [String: Any] = [
                "v": "2", "ps": cfg.displayName, "add": cfg.address, "port": cfg.port,
                "id": cfg.secret, "aid": 0, "scy": cfg.method, "net": cfg.transport,
                "host": cfg.wsHost, "path": cfg.path, "tls": cfg.security == "tls" ? "tls" : "", "sni": cfg.sni
            ]
            if let data = try? JSONSerialization.data(withJSONObject: obj) {
                return "vmess://\(data.base64EncodedString())"
            }
            return "vmess://\(cfg.secret)@\(cfg.address):\(cfg.port)#\(encodedRemarks)"
        case .socks:
            let auth = cfg.username.isEmpty ? "" : "\(cfg.username):\(cfg.secret)@"
            return "socks5://\(auth)\(cfg.address):\(cfg.port)#\(encodedRemarks)"
        case .http:
            let auth = cfg.username.isEmpty ? "" : "\(cfg.username):\(cfg.secret)@"
            return "http://\(auth)\(cfg.address):\(cfg.port)#\(encodedRemarks)"
        case .openconnect:
            return "openconnect://\(cfg.username)@\(cfg.address):\(cfg.port)#\(encodedRemarks)"
        case .forticlient:
            return "forticlient://\(cfg.username)@\(cfg.address):\(cfg.port)#\(encodedRemarks)"
        case .systemVPN:
            return cfg.serviceName ?? cfg.displayName
        }
    }

    // MARK: - Standalone sing-box JSON Generator (Single, Dual & Multi-VPN Chained Split-Tunnel)

    /// Specification for one active VPN tunnel managed by sing-box.
    struct VPNConnectionSpec {
        let server: VPNServerConfig
        let outboundTag: String
        let dnsTag: String
        let upstream: VPNUpstream
        let bindInterface: String?
        let isDefault: Bool
    }

    /// Backwards-compatible single/dual wrapper around `buildMultiSingBoxConfig`.
    static func buildSingBoxConfig(
        server: VPNServerConfig,
        mode: VPNRouteMode,
        bypassRules: [VPNRule],
        vpnRules: [VPNRule],
        secondaryRules: [VPNRule] = [],
        secondaryServer: VPNServerConfig? = nil,
        primaryBindInterface: String? = nil,
        secondaryBindInterface: String? = nil
    ) -> [String: Any] {
        var specs: [VPNConnectionSpec] = [
            VPNConnectionSpec(
                server: server,
                outboundTag: "proxy",
                dnsTag: "remote",
                upstream: .systemNetwork,
                bindInterface: primaryBindInterface,
                isDefault: true
            )
        ]
        if let sec = secondaryServer, (secondaryBindInterface != nil || sec.proto.isSingBoxProtocol) {
            specs.append(
                VPNConnectionSpec(
                    server: sec,
                    outboundTag: "proxy2",
                    dnsTag: "remote2",
                    upstream: .systemNetwork,
                    bindInterface: secondaryBindInterface,
                    isDefault: false
                )
            )
        }
        return buildMultiSingBoxConfig(
            connections: specs,
            mode: mode,
            bypassRules: bypassRules,
            vpnRules: vpnRules,
            secondaryRules: secondaryRules
        )
    }

    /// Builds a unified sing-box configuration supporting ANY number of simultaneous VPN tunnels,
    /// optional VPN-over-VPN chaining (`detour` for sing-box protocols, parent-routed gateway rules
    /// for OpenConnect/FortiClient), and per-connection split-tunnel routing rules.
    static func buildMultiSingBoxConfig(
        connections: [VPNConnectionSpec],
        mode: VPNRouteMode,
        bypassRules: [VPNRule],
        vpnRules: [VPNRule],
        secondaryRules: [VPNRule] = []
    ) -> [String: Any] {
        guard !connections.isEmpty else {
            return [
                "log": ["level": "warn"],
                "dns": ["servers": [["tag": "local", "type": "local"]], "final": "local"],
                "inbounds": [["type": "tun", "tag": "tun-in", "address": ["172.19.0.1/30"], "auto_route": true, "strict_route": false]],
                "outbounds": [["type": "direct", "tag": "direct"]],
                "route": ["auto_detect_interface": true, "default_domain_resolver": ["server": "local"], "final": "direct", "rules": []]
            ]
        }

        let defaultSpec = connections.first(where: \.isDefault) ?? connections[0]
        let defaultOutboundTag = defaultSpec.outboundTag
        let defaultDNSTag = defaultSpec.dnsTag
        let legacySecondarySpec: VPNConnectionSpec? = connections.first(where: { !$0.isDefault })

        var specByServerID: [String: VPNConnectionSpec] = [:]
        for c in connections {
            specByServerID[c.server.id] = c
        }

        // Cycle-safe check before emitting any `detour` or parent gateway rule
        func safeParentSpec(for spec: VPNConnectionSpec) -> VPNConnectionSpec? {
            guard case .vpn(let startParentID) = spec.upstream,
                  startParentID != spec.server.id,
                  let parent = specByServerID[startParentID] else {
                return nil
            }
            var visited: Set<String> = [spec.server.id]
            var cursor: VPNConnectionSpec? = parent
            while let cur = cursor {
                if !visited.insert(cur.server.id).inserted {
                    return nil // cycle detected -> safely fall back to system network
                }
                if case .vpn(let nextID) = cur.upstream {
                    cursor = specByServerID[nextID]
                } else {
                    break
                }
            }
            return parent
        }

        var outbounds: [[String: Any]] = []
        var dnsServers: [[String: Any]] = []
        var externalGatewayRoutes: [(host: String, isIPv4: Bool, outboundTag: String, dnsTag: String)] = []

        for spec in connections {
            let parent = safeParentSpec(for: spec)
            var out: [String: Any]
            if let bindIface = spec.bindInterface, !bindIface.isEmpty {
                out = ["type": "direct", "tag": spec.outboundTag, "bind_interface": bindIface]
                // Route this external OpenConnect/FortiClient gateway through its chosen upstream:
                // either `direct` (System Network) or `<parent.outboundTag>` (VPN-over-VPN chaining).
                if let host = extractCleanGatewayHost(from: spec.server.address) {
                    let isIPv4 = VPNService.isValidIPOrCIDR(host) && !host.contains("/") && !host.contains(":")
                    let targetOut = parent?.outboundTag ?? "direct"
                    let targetDNS = parent?.dnsTag ?? "local"
                    externalGatewayRoutes.append((host: host, isIPv4: isIPv4, outboundTag: targetOut, dnsTag: targetDNS))
                }
            } else {
                out = buildOutbound(for: spec.server)
                out["tag"] = spec.outboundTag
                if let parent {
                    out["detour"] = parent.outboundTag
                }
            }
            outbounds.append(out)
            dnsServers.append([
                "tag": spec.dnsTag,
                "type": "tcp",
                "server": "1.1.1.1",
                "detour": spec.outboundTag
            ])
        }
        outbounds.append(["type": "direct", "tag": "direct"])
        dnsServers.append(["tag": "local", "type": "local"])

        struct ResolvedTarget: Equatable {
            let outboundTag: String
            let dnsTag: String
            let priority: Int // 3 = specific non-default VPN, 2 = default VPN, 1 = direct
        }

        let directTarget = ResolvedTarget(outboundTag: "direct", dnsTag: "local", priority: 1)
        let defaultVPNTarget = ResolvedTarget(outboundTag: defaultOutboundTag, dnsTag: defaultDNSTag, priority: 2)

        func resolveTarget(for rule: VPNRule, isCustomBucket: Bool) -> ResolvedTarget {
            if let sid = rule.targetServerID, !sid.isEmpty {
                if let matched = specByServerID[sid] {
                    let prio = matched.isDefault ? 2 : 3
                    return ResolvedTarget(outboundTag: matched.outboundTag, dnsTag: matched.dnsTag, priority: prio)
                }
                // Target VPN currently disconnected -> safely fall back to default VPN
                return defaultVPNTarget
            }
            if isCustomBucket || rule.routeTarget == .secondary {
                if let sec = legacySecondarySpec {
                    return ResolvedTarget(outboundTag: sec.outboundTag, dnsTag: sec.dnsTag, priority: 3)
                }
                return defaultVPNTarget
            }
            let rt = rule.resolvedTarget(for: mode)
            switch rt {
            case .direct:
                return directTarget
            case .primary, .auto, .server:
                return defaultVPNTarget
            case .secondary:
                if let sec = legacySecondarySpec {
                    return ResolvedTarget(outboundTag: sec.outboundTag, dnsTag: sec.dnsTag, priority: 3)
                }
                return defaultVPNTarget
            }
        }

        struct DomainEntry {
            enum Kind: Int { case suffix = 0, keyword = 1, regex = 2 }
            let kind: Kind
            let value: String
            let specificity: Int
            let target: ResolvedTarget
        }

        struct CIDREntry {
            let cidr: String
            let prefixLen: Int
            let target: ResolvedTarget
        }

        func cidrPrefixLen(_ cidr: String) -> Int {
            guard let slash = cidr.firstIndex(of: "/"),
                  let n = Int(cidr[cidr.index(after: slash)...]) else {
                return 32
            }
            return n
        }

        var customDomainEntries: [DomainEntry] = []
        var primaryDomainEntries: [DomainEntry] = []
        var customCIDREntries: [CIDREntry] = []
        var vpnCIDREntries: [CIDREntry] = []
        var directCIDREntries: [CIDREntry] = []

        func appendRule(_ rule: VPNRule, isCustomBucket: Bool) {
            let t = rule.target.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !t.isEmpty else { return }

            let resolved = resolveTarget(for: rule, isCustomBucket: isCustomBucket)
            let isNonDefaultVPN = (resolved.outboundTag != "direct" && resolved.outboundTag != defaultOutboundTag)

            if rule.type == .service || t.lowercased().hasPrefix("service:") {
                let key = t.lowercased().hasPrefix("service:") ? String(t.dropFirst("service:".count)) : t.lowercased()
                for r in VPNRuleServices.cachedRanges(for: key) {
                    let entry = CIDREntry(cidr: r, prefixLen: cidrPrefixLen(r), target: resolved)
                    if isNonDefaultVPN || isCustomBucket {
                        customCIDREntries.append(entry)
                    } else if resolved.outboundTag == "direct" {
                        directCIDREntries.append(entry)
                    } else {
                        vpnCIDREntries.append(entry)
                    }
                }
            } else if rule.type == .ipCidr && VPNService.isValidIPOrCIDR(t) {
                let norm = t.contains("/") ? t : "\(t)/32"
                let entry = CIDREntry(cidr: norm, prefixLen: cidrPrefixLen(norm), target: resolved)
                if isNonDefaultVPN || isCustomBucket {
                    customCIDREntries.append(entry)
                } else if resolved.outboundTag == "direct" {
                    directCIDREntries.append(entry)
                } else {
                    vpnCIDREntries.append(entry)
                }
            } else if let matcher = SingBoxDomainMatcher.compile(
                target: VPNService.normalizeRuleTarget(t),
                type: rule.type == .ipCidr ? .domain : rule.type
            ) {
                let entry: DomainEntry
                switch matcher {
                case .suffix(let s):
                    entry = DomainEntry(kind: .suffix, value: s, specificity: s.count, target: resolved)
                case .keyword(let kw):
                    entry = DomainEntry(kind: .keyword, value: kw, specificity: kw.count, target: resolved)
                case .regex(let rx):
                    entry = DomainEntry(kind: .regex, value: rx, specificity: rx.count, target: resolved)
                }
                if isNonDefaultVPN || isCustomBucket {
                    customDomainEntries.append(entry)
                } else {
                    primaryDomainEntries.append(entry)
                }
            }
        }

        // 1. Per-connection rules (VPN 2, VPN 3, ...) ALWAYS evaluated before Default/Primary rules.
        for rule in secondaryRules where rule.enabled {
            appendRule(rule, isCustomBucket: true)
        }

        // 2. Primary/Default VPN rules (mode-dependent: Bypass list in VPN Default, VPN list in Direct Default).
        let primaryList = (mode == .vpnDefault ? bypassRules : vpnRules).filter { $0.enabled }
        for rule in primaryList {
            appendRule(rule, isCustomBucket: false)
        }

        var dnsRules: [[String: Any]] = []
        var routeRules: [[String: Any]] = [
            ["action": "sniff"],
            ["protocol": "dns", "action": "hijack-dns"],
            ["port": 53, "action": "hijack-dns"]
        ]

        // Emit external OpenConnect/FortiClient gateway routes FIRST so each tunnel's own TLS traffic
        // reaches either System Network (`direct`) or its chosen parent VPN without ever looping.
        for gw in externalGatewayRoutes {
            if gw.isIPv4 {
                routeRules.append(["ip_cidr": ["\(gw.host)/32"], "outbound": gw.outboundTag])
            } else {
                dnsRules.append(["domain": [gw.host], "server": gw.dnsTag])
                routeRules.append(["domain": [gw.host], "outbound": gw.outboundTag])
            }
        }

        func emitDomainBucket(_ entries: [DomainEntry], kind: DomainEntry.Kind, fieldName: String) {
            var bestMap: [String: DomainEntry] = [:]
            for e in entries where e.kind == kind {
                if let existing = bestMap[e.value] {
                    if e.target.priority > existing.target.priority { bestMap[e.value] = e }
                } else {
                    bestMap[e.value] = e
                }
            }
            let sorted = bestMap.values.sorted { a, b in
                if a.specificity != b.specificity { return a.specificity > b.specificity }
                if a.target.priority != b.target.priority { return a.target.priority > b.target.priority }
                return a.value < b.value
            }
            var curTarget: ResolvedTarget? = nil
            var curValues: [String] = []
            func flush() {
                guard let tgt = curTarget, !curValues.isEmpty else { return }
                dnsRules.append([fieldName: curValues, "server": tgt.dnsTag])
                routeRules.append([fieldName: curValues, "outbound": tgt.outboundTag])
                curValues.removeAll()
            }
            for e in sorted {
                if curTarget != e.target {
                    flush()
                    curTarget = e.target
                }
                curValues.append(e.value)
            }
            flush()
        }

        emitDomainBucket(customDomainEntries, kind: .suffix, fieldName: "domain_suffix")
        emitDomainBucket(customDomainEntries, kind: .regex, fieldName: "domain_regex")
        emitDomainBucket(customDomainEntries, kind: .keyword, fieldName: "domain_keyword")

        emitDomainBucket(primaryDomainEntries, kind: .suffix, fieldName: "domain_suffix")
        emitDomainBucket(primaryDomainEntries, kind: .regex, fieldName: "domain_regex")
        emitDomainBucket(primaryDomainEntries, kind: .keyword, fieldName: "domain_keyword")

        func emitCIDRs(_ list: [CIDREntry]) {
            var bestMap: [String: CIDREntry] = [:]
            for e in list {
                if let ex = bestMap[e.cidr] {
                    if e.target.priority > ex.target.priority { bestMap[e.cidr] = e }
                } else {
                    bestMap[e.cidr] = e
                }
            }
            let sorted = bestMap.values.sorted { a, b in
                if a.prefixLen != b.prefixLen { return a.prefixLen > b.prefixLen }
                if a.target.priority != b.target.priority { return a.target.priority > b.target.priority }
                return a.cidr < b.cidr
            }
            var curTarget: ResolvedTarget? = nil
            var curValues: [String] = []
            func flush() {
                guard let tgt = curTarget, !curValues.isEmpty else { return }
                routeRules.append(["ip_cidr": curValues, "outbound": tgt.outboundTag])
                curValues.removeAll()
            }
            for e in sorted {
                if curTarget != e.target {
                    flush()
                    curTarget = e.target
                }
                curValues.append(e.cidr)
            }
            flush()
        }

        emitCIDRs(customCIDREntries)
        emitCIDRs(vpnCIDREntries)

        // Intercept ISP DNS-poisoning sinkhole IPs (10.10.34.34-36) before `ip_is_private: true`.
        routeRules.append(["ip_cidr": ["10.10.34.34/32", "10.10.34.35/32", "10.10.34.36/32"], "outbound": defaultOutboundTag])
        routeRules.append(["ip_is_private": true, "outbound": "direct"])

        emitCIDRs(directCIDREntries)

        // Reject QUIC/UDP 443 when the default outbound cannot carry UDP (e.g. SSH / HTTP).
        let defaultIsNoUDP = (defaultSpec.bindInterface == nil) && (defaultSpec.server.proto == .ssh || defaultSpec.server.proto == .http)
        if defaultIsNoUDP {
            routeRules.append(["network": "udp", "port": 443, "action": "reject"])
        }

        var dnsConfig: [String: Any] = [
            "servers": dnsServers,
            "final": mode == .vpnDefault ? defaultDNSTag : "local"
        ]
        if !dnsRules.isEmpty {
            dnsConfig["rules"] = dnsRules
        }

        return [
            "log": ["level": "warn"],
            "dns": dnsConfig,
            "inbounds": [
                [
                    "type": "tun",
                    "tag": "tun-in",
                    "address": ["172.19.0.1/30"],
                    "auto_route": true,
                    "strict_route": false
                ]
            ],
            "outbounds": outbounds,
            "route": [
                "auto_detect_interface": true,
                "default_domain_resolver": ["server": "local"],
                "final": mode == .vpnDefault ? defaultOutboundTag : "direct",
                "rules": routeRules
            ]
        ]
    }

    /// Builds a unified sing-box configuration directly from Routing Groups, server-to-group assignments,
    /// and a Global Default Route group (`"direct"` or any VPN group ID).
    static func buildGroupSingBoxConfig(
        connections: [VPNConnectionSpec],
        routingGroups: [VPNRoutingGroup],
        serverGroupIDs: [String: String],
        defaultRouteGroupID: String
    ) -> [String: Any] {
        guard !connections.isEmpty else {
            return [
                "log": ["level": "warn"],
                "dns": ["servers": [["tag": "local", "type": "local"]], "final": "local"],
                "inbounds": [["type": "tun", "tag": "tun-in", "address": ["172.19.0.1/30"], "auto_route": true, "strict_route": false]],
                "outbounds": [["type": "direct", "tag": "direct"]],
                "route": ["auto_detect_interface": true, "default_domain_resolver": ["server": "local"], "final": "direct", "rules": []]
            ]
        }

        var specByServerID: [String: VPNConnectionSpec] = [:]
        for c in connections {
            specByServerID[c.server.id] = c
        }

        func safeParentSpec(for spec: VPNConnectionSpec) -> VPNConnectionSpec? {
            guard case .vpn(let startParentID) = spec.upstream,
                  startParentID != spec.server.id,
                  let parent = specByServerID[startParentID] else {
                return nil
            }
            var visited: Set<String> = [spec.server.id]
            var cursor: VPNConnectionSpec? = parent
            while let cur = cursor {
                if !visited.insert(cur.server.id).inserted { return nil }
                if case .vpn(let nextID) = cur.upstream {
                    cursor = specByServerID[nextID]
                } else {
                    break
                }
            }
            return parent
        }

        var outbounds: [[String: Any]] = []
        var dnsServers: [[String: Any]] = []
        var externalGatewayRoutes: [(host: String, isIPv4: Bool, outboundTag: String, dnsTag: String)] = []

        for spec in connections {
            let parent = safeParentSpec(for: spec)
            var out: [String: Any]
            if let bindIface = spec.bindInterface, !bindIface.isEmpty {
                out = ["type": "direct", "tag": spec.outboundTag, "bind_interface": bindIface]
                if let host = extractCleanGatewayHost(from: spec.server.address) {
                    let isIPv4 = VPNService.isValidIPOrCIDR(host) && !host.contains("/") && !host.contains(":")
                    externalGatewayRoutes.append((
                        host: host,
                        isIPv4: isIPv4,
                        outboundTag: parent?.outboundTag ?? "direct",
                        dnsTag: parent?.dnsTag ?? "local"
                    ))
                }
            } else {
                out = buildOutbound(for: spec.server)
                out["tag"] = spec.outboundTag
                if let parent {
                    out["detour"] = parent.outboundTag
                }
            }
            outbounds.append(out)
            dnsServers.append([
                "tag": spec.dnsTag,
                "type": "tcp",
                "server": "1.1.1.1",
                "detour": spec.outboundTag
            ])
        }
        outbounds.append(["type": "direct", "tag": "direct"])
        dnsServers.append(["tag": "local", "type": "local"])

        // Track connection order so when two VPN groups or two servers collide,
        // the most recently connected VPN wins by default.
        var connectOrderByServerID: [String: Int] = [:]
        for (idx, c) in connections.enumerated() {
            connectOrderByServerID[c.server.id] = idx + 1
        }

        // Resolve the active owner connection for every VPN group.
        func groupID(for serverID: String) -> String {
            serverGroupIDs[serverID] ?? VPNRoutingGroup.generalGroupID
        }

        var ownerByGroupID: [String: VPNConnectionSpec] = [:]
        for group in routingGroups where !group.isDirect {
            if let preferredID = group.activeOwnerServerID,
               let live = specByServerID[preferredID],
               groupID(for: preferredID) == group.id {
                ownerByGroupID[group.id] = live
                continue
            }
            let members = connections.filter { groupID(for: $0.server.id) == group.id }
            // Default to the most recently connected server in this group
            if let picked = members.last {
                ownerByGroupID[group.id] = picked
            }
        }

        // Resolve the Global Default (`final`) outbound.
        let fallbackVPNSpec = connections.first(where: \.isDefault) ?? connections[0]
        let finalIsDirect = (defaultRouteGroupID == VPNRoutingGroup.directGroupID)
        let finalVPNSpec: VPNConnectionSpec = ownerByGroupID[defaultRouteGroupID] ?? fallbackVPNSpec
        let finalOutboundTag = finalIsDirect ? "direct" : finalVPNSpec.outboundTag
        let finalDNSTag = finalIsDirect ? "local" : finalVPNSpec.dnsTag

        struct ResolvedTarget: Equatable {
            let outboundTag: String
            let dnsTag: String
            let priority: Int // 10+order = live VPN group (last connected wins), 1 = direct
        }

        let directTarget = ResolvedTarget(outboundTag: "direct", dnsTag: "local", priority: 1)
        let defaultFallbackOrder = connectOrderByServerID[finalVPNSpec.server.id] ?? 0
        let defaultFallbackTarget = ResolvedTarget(
            outboundTag: finalOutboundTag,
            dnsTag: finalDNSTag,
            priority: finalIsDirect ? 1 : (10 + defaultFallbackOrder)
        )

        func target(for group: VPNRoutingGroup) -> ResolvedTarget {
            if group.isDirect {
                return directTarget
            }
            if let owner = ownerByGroupID[group.id] {
                let order = connectOrderByServerID[owner.server.id] ?? 0
                return ResolvedTarget(outboundTag: owner.outboundTag, dnsTag: owner.dnsTag, priority: 10 + order)
            }
            // Group's VPN is offline -> fall back to Global Default route.
            return defaultFallbackTarget
        }

        struct DomainEntry {
            enum Kind: Int { case suffix = 0, keyword = 1, regex = 2 }
            let kind: Kind
            let value: String
            let specificity: Int
            let target: ResolvedTarget
        }

        struct CIDREntry {
            let cidr: String
            let prefixLen: Int
            let target: ResolvedTarget
        }

        func cidrPrefixLen(_ cidr: String) -> Int {
            guard let slash = cidr.firstIndex(of: "/"),
                  let n = Int(cidr[cidr.index(after: slash)...]) else {
                return 32
            }
            return n
        }

        var domainEntries: [DomainEntry] = []
        var vpnCIDREntries: [CIDREntry] = []
        var directCIDREntries: [CIDREntry] = []

        for group in routingGroups {
            let resolved = target(for: group)
            for rule in group.rules where rule.enabled {
                let t = rule.target.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !t.isEmpty else { continue }

                if rule.type == .service || t.lowercased().hasPrefix("service:") {
                    let key = t.lowercased().hasPrefix("service:") ? String(t.dropFirst("service:".count)) : t.lowercased()
                    for r in VPNRuleServices.cachedRanges(for: key) {
                        let entry = CIDREntry(cidr: r, prefixLen: cidrPrefixLen(r), target: resolved)
                        if resolved.outboundTag == "direct" {
                            directCIDREntries.append(entry)
                        } else {
                            vpnCIDREntries.append(entry)
                        }
                    }
                } else if rule.type == .ipCidr && VPNService.isValidIPOrCIDR(t) {
                    let norm = t.contains("/") ? t : "\(t)/32"
                    let entry = CIDREntry(cidr: norm, prefixLen: cidrPrefixLen(norm), target: resolved)
                    if resolved.outboundTag == "direct" {
                        directCIDREntries.append(entry)
                    } else {
                        vpnCIDREntries.append(entry)
                    }
                } else if let matcher = SingBoxDomainMatcher.compile(
                    target: VPNService.normalizeRuleTarget(t),
                    type: rule.type == .ipCidr ? .domain : rule.type
                ) {
                    switch matcher {
                    case .suffix(let s):
                        domainEntries.append(DomainEntry(kind: .suffix, value: s, specificity: s.count, target: resolved))
                    case .keyword(let kw):
                        domainEntries.append(DomainEntry(kind: .keyword, value: kw, specificity: kw.count, target: resolved))
                    case .regex(let rx):
                        domainEntries.append(DomainEntry(kind: .regex, value: rx, specificity: rx.count, target: resolved))
                    }
                }
            }
        }

        var dnsRules: [[String: Any]] = []
        var routeRules: [[String: Any]] = [
            ["action": "sniff"],
            ["protocol": "dns", "action": "hijack-dns"],
            ["port": 53, "action": "hijack-dns"]
        ]

        // 1. External OpenConnect/FortiClient gateway routes FIRST (zero self-loop!)
        for gw in externalGatewayRoutes {
            if gw.isIPv4 {
                routeRules.append(["ip_cidr": ["\(gw.host)/32"], "outbound": gw.outboundTag])
            } else {
                dnsRules.append(["domain": [gw.host], "server": gw.dnsTag])
                routeRules.append(["domain": [gw.host], "outbound": gw.outboundTag])
            }
        }

        // 2. Domain rules sorted by exact specificity across ALL groups (longest match wins; VPN > Direct on tie)
        func emitDomainKind(_ kind: DomainEntry.Kind, fieldName: String) {
            var bestMap: [String: DomainEntry] = [:]
            for e in domainEntries where e.kind == kind {
                if let existing = bestMap[e.value] {
                    if e.target.priority > existing.target.priority {
                        bestMap[e.value] = e
                    }
                } else {
                    bestMap[e.value] = e
                }
            }
            let sorted = bestMap.values.sorted { a, b in
                if a.specificity != b.specificity { return a.specificity > b.specificity }
                if a.target.priority != b.target.priority { return a.target.priority > b.target.priority }
                return a.value < b.value
            }
            var curTarget: ResolvedTarget? = nil
            var curValues: [String] = []
            func flush() {
                guard let tgt = curTarget, !curValues.isEmpty else { return }
                dnsRules.append([fieldName: curValues, "server": tgt.dnsTag])
                routeRules.append([fieldName: curValues, "outbound": tgt.outboundTag])
                curValues.removeAll()
            }
            for e in sorted {
                if curTarget != e.target {
                    flush()
                    curTarget = e.target
                }
                curValues.append(e.value)
            }
            flush()
        }

        emitDomainKind(.suffix, fieldName: "domain_suffix")
        emitDomainKind(.regex, fieldName: "domain_regex")
        emitDomainKind(.keyword, fieldName: "domain_keyword")

        // 3. CIDR rules sorted by longest prefix first
        func emitCIDRs(_ list: [CIDREntry]) {
            var bestMap: [String: CIDREntry] = [:]
            for e in list {
                if let ex = bestMap[e.cidr] {
                    if e.target.priority > ex.target.priority { bestMap[e.cidr] = e }
                } else {
                    bestMap[e.cidr] = e
                }
            }
            let sorted = bestMap.values.sorted { a, b in
                if a.prefixLen != b.prefixLen { return a.prefixLen > b.prefixLen }
                if a.target.priority != b.target.priority { return a.target.priority > b.target.priority }
                return a.cidr < b.cidr
            }
            var curTarget: ResolvedTarget? = nil
            var curValues: [String] = []
            func flush() {
                guard let tgt = curTarget, !curValues.isEmpty else { return }
                routeRules.append(["ip_cidr": curValues, "outbound": tgt.outboundTag])
                curValues.removeAll()
            }
            for e in sorted {
                if curTarget != e.target {
                    flush()
                    curTarget = e.target
                }
                curValues.append(e.cidr)
            }
            flush()
        }

        emitCIDRs(vpnCIDREntries)

        // ISP DNS sinkhole protection before `ip_is_private: true`
        let sinkholeOut = finalIsDirect ? fallbackVPNSpec.outboundTag : finalOutboundTag
        routeRules.append(["ip_cidr": ["10.10.34.34/32", "10.10.34.35/32", "10.10.34.36/32"], "outbound": sinkholeOut])
        routeRules.append(["ip_is_private": true, "outbound": "direct"])

        emitCIDRs(directCIDREntries)

        // Reject QUIC/UDP 443 when the default outbound cannot carry UDP
        if !finalIsDirect && finalVPNSpec.bindInterface == nil && (finalVPNSpec.server.proto == .ssh || finalVPNSpec.server.proto == .http) {
            routeRules.append(["network": "udp", "port": 443, "action": "reject"])
        }

        var dnsConfig: [String: Any] = [
            "servers": dnsServers,
            "final": finalDNSTag
        ]
        if !dnsRules.isEmpty {
            dnsConfig["rules"] = dnsRules
        }

        return [
            "log": ["level": "warn"],
            "dns": dnsConfig,
            "inbounds": [
                [
                    "type": "tun",
                    "tag": "tun-in",
                    "address": ["172.19.0.1/30"],
                    "auto_route": true,
                    "strict_route": false
                ]
            ],
            "outbounds": outbounds,
            "route": [
                "auto_detect_interface": true,
                "default_domain_resolver": ["server": "local"],
                "final": finalOutboundTag,
                "rules": routeRules
            ]
        ]
    }

    private static func extractCleanGatewayHost(from rawAddress: String) -> String? {
        var rawHost = rawAddress.trimmingCharacters(in: .whitespacesAndNewlines)
        if let schemeRange = rawHost.range(of: "://") {
            rawHost = String(rawHost[schemeRange.upperBound...])
        }
        if let slashIdx = rawHost.firstIndex(of: "/") {
            rawHost = String(rawHost[..<slashIdx])
        }
        if let colonIdx = rawHost.firstIndex(of: ":"), !rawHost.contains("]") {
            rawHost = String(rawHost[..<colonIdx])
        }
        rawHost = rawHost.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "."))
        return rawHost.isEmpty ? nil : rawHost
    }

    /// Generates a lightweight sing-box Kill-Switch guard config used while VPN is disconnected:
    /// normal traffic passes directly, while protected domains/patterns/IPs are rejected at DNS & route layers.
    static func buildKillSwitchConfig(rules: [VPNRule], logPath: String) -> [String: Any] {
        var suffixes: [String] = []
        var keywords: [String] = []
        var regexes: [String] = []
        var cidrs: [String] = []

        for rule in rules where rule.enabled {
            let t = rule.target.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !t.isEmpty else { continue }
            if rule.type == .service || t.lowercased().hasPrefix("service:") {
                let key = t.lowercased().hasPrefix("service:") ? String(t.dropFirst("service:".count)) : t.lowercased()
                cidrs.append(contentsOf: VPNRuleServices.cachedRanges(for: key))
            } else if rule.type == .ipCidr && VPNService.isValidIPOrCIDR(t) {
                cidrs.append(t.contains("/") ? t : "\(t)/32")
            } else if let matcher = SingBoxDomainMatcher.compile(
                target: VPNService.normalizeRuleTarget(t),
                type: rule.type == .ipCidr ? .domain : rule.type
            ) {
                switch matcher {
                case .suffix(let s): suffixes.append(s)
                case .keyword(let kw): keywords.append(kw)
                case .regex(let rx): regexes.append(rx)
                }
            }
        }

        var dnsRules: [[String: Any]] = []
        var routeRules: [[String: Any]] = [
            ["action": "sniff"],
            ["protocol": "dns", "action": "hijack-dns"],
            ["port": 53, "action": "hijack-dns"]
        ]

        if !suffixes.isEmpty {
            let uniq = Array(Set(suffixes)).sorted()
            dnsRules.append(["domain_suffix": uniq, "action": "reject"])
            routeRules.append(["domain_suffix": uniq, "action": "reject"])
        }
        if !regexes.isEmpty {
            let uniq = Array(Set(regexes)).sorted()
            dnsRules.append(["domain_regex": uniq, "action": "reject"])
            routeRules.append(["domain_regex": uniq, "action": "reject"])
        }
        if !keywords.isEmpty {
            let uniq = Array(Set(keywords)).sorted()
            dnsRules.append(["domain_keyword": uniq, "action": "reject"])
            routeRules.append(["domain_keyword": uniq, "action": "reject"])
        }
        if !cidrs.isEmpty {
            let uniq = Array(Set(cidrs)).sorted()
            routeRules.append(["ip_cidr": uniq, "action": "reject"])
        }

        return [
            "log": [
                "level": "info",
                "output": logPath
            ],
            "dns": [
                "servers": [
                    ["tag": "local", "type": "local"]
                ],
                "rules": dnsRules,
                "final": "local"
            ],
            "inbounds": [
                [
                    "type": "tun",
                    "tag": "tun-in",
                    "address": ["172.19.0.1/30"],
                    "auto_route": true,
                    "strict_route": false
                ]
            ],
            "outbounds": [
                ["type": "direct", "tag": "direct"]
            ],
            "route": [
                "auto_detect_interface": true,
                "default_domain_resolver": ["server": "local"],
                "final": "direct",
                "rules": routeRules
            ]
        ]
    }

    private static func buildOutbound(for s: VPNServerConfig) -> [String: Any] {
        var out: [String: Any] = [
            "server": s.address,
            "server_port": s.port
        ]

        switch s.proto {
        case .vless:
            out["type"] = "vless"
            out["uuid"] = s.secret
            if !s.flow.isEmpty { out["flow"] = s.flow }
            attachTLSAndTransport(&out, s)
        case .vmess:
            out["type"] = "vmess"
            out["uuid"] = s.secret
            out["security"] = s.method.isEmpty ? "auto" : s.method
            out["alter_id"] = 0
            attachTLSAndTransport(&out, s)
        case .trojan:
            out["type"] = "trojan"
            out["password"] = s.secret
            attachTLSAndTransport(&out, s)
        case .shadowsocks:
            out["type"] = "shadowsocks"
            out["method"] = s.method.isEmpty ? "aes-256-gcm" : s.method
            out["password"] = s.secret
        case .ssh:
            out["type"] = "ssh"
            out["user"] = s.username.isEmpty ? "root" : s.username
            if s.secret.hasPrefix("/") || s.secret.hasPrefix("~") {
                out["private_key_path"] = (s.secret as NSString).expandingTildeInPath
            } else if !s.secret.isEmpty {
                out["password"] = s.secret
            }
        case .hysteria2:
            out["type"] = "hysteria2"
            out["password"] = s.secret
            out["tls"] = [
                "enabled": true,
                "server_name": s.sni.isEmpty ? s.address : s.sni,
                "insecure": s.allowInsecure
            ]
        case .socks:
            out["type"] = "socks"
            out["version"] = "5"
            if !s.username.isEmpty { out["username"] = s.username }
            if !s.secret.isEmpty { out["password"] = s.secret }
        case .http:
            out["type"] = "http"
            if !s.username.isEmpty { out["username"] = s.username }
            if !s.secret.isEmpty { out["password"] = s.secret }
            if s.security == "tls" {
                out["tls"] = ["enabled": true, "server_name": s.sni.isEmpty ? s.address : s.sni, "insecure": s.allowInsecure]
            }
        case .openconnect, .forticlient, .systemVPN:
            out["type"] = "direct"
        }
        return out
    }

    private static func attachTLSAndTransport(_ out: inout [String: Any], _ s: VPNServerConfig) {
        if s.security == "tls" || s.security == "reality" || s.security == "xtls" {
            out["tls"] = [
                "enabled": true,
                "server_name": s.sni.isEmpty ? (s.wsHost.isEmpty ? s.address : s.wsHost) : s.sni,
                "insecure": s.allowInsecure
            ]
        }
        if s.transport == "ws" {
            var ws: [String: Any] = ["type": "ws", "path": s.path.isEmpty ? "/" : s.path]
            if !s.wsHost.isEmpty {
                ws["headers"] = ["Host": s.wsHost]
            }
            out["transport"] = ws
        } else if s.transport == "grpc" {
            out["transport"] = ["type": "grpc", "service_name": s.path]
        }
    }

    private static func splitHostPort(_ raw: String, defaultPort: Int) -> (String, Int) {
        if let colon = raw.lastIndex(of: ":") {
            let h = String(raw[..<colon]).trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
            let p = Int(raw[raw.index(after: colon)...]) ?? defaultPort
            return (h, p)
        }
        return (raw, defaultPort)
    }

    private static func decodeBase64Flexible(_ str: String) -> String? {
        var cleaned = str.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        let rem = cleaned.count % 4
        if rem > 0 {
            cleaned += String(repeating: "=", count: 4 - rem)
        }
        guard let data = Data(base64Encoded: cleaned, options: .ignoreUnknownCharacters) else { return nil }
        return String(data: data, encoding: .utf8)
    }
}
