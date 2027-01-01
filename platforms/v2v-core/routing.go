package main

import (
	"net/netip"
	"net/url"
	"regexp"
	"sort"
	"strings"
)

type DomainMatcherKind int

const (
	MatchSuffix DomainMatcherKind = iota
	MatchKeyword
	MatchRegex
)

type DomainMatcher struct {
	Kind  DomainMatcherKind
	Value string
}

func IsValidIPOrCIDR(s string) bool {
	s = strings.TrimSpace(s)
	if s == "" {
		return false
	}
	if _, err := netip.ParseAddr(s); err == nil {
		return true
	}
	if _, err := netip.ParsePrefix(s); err == nil {
		return true
	}
	return false
}

func NormalizeRuleTarget(raw string) string {
	s := strings.TrimSpace(raw)
	if s == "" {
		return ""
	}
	lower := strings.ToLower(s)
	if strings.HasPrefix(lower, "service:") {
		return lower
	}
	if strings.HasPrefix(lower, "regex:") || (len(s) >= 2 && strings.HasPrefix(s, "/") && strings.HasSuffix(s, "/")) {
		return s
	}
	if strings.HasPrefix(lower, "keyword:") || strings.Contains(s, "*") || strings.Contains(s, "?") || strings.HasPrefix(s, ".") {
		return lower
	}
	if u, err := url.Parse(s); err == nil && u.Host != "" {
		s = u.Hostname()
	} else if strings.Contains(s, "/") && !IsValidIPOrCIDR(s) {
		if idx := strings.IndexAny(s, "/?"); idx >= 0 {
			s = s[:idx]
		}
		s = strings.Trim(s, ".")
	} else if !strings.Contains(s, "/") {
		s = strings.Trim(s, ".")
	}
	return strings.TrimSpace(s)
}

func DetectRuleType(raw string) string {
	s := strings.TrimSpace(raw)
	lower := strings.ToLower(s)
	if strings.HasPrefix(lower, "service:") {
		return "service"
	}
	if strings.HasPrefix(lower, "regex:") || strings.HasPrefix(lower, "keyword:") ||
		(len(s) >= 2 && strings.HasPrefix(s, "/") && strings.HasSuffix(s, "/")) ||
		strings.Contains(s, "*") || strings.Contains(s, "?") || strings.HasPrefix(s, ".") {
		return "pattern"
	}
	cleaned := NormalizeRuleTarget(s)
	if cleaned != "" && IsValidIPOrCIDR(cleaned) {
		return "ip_cidr"
	}
	if cleaned != "" && !strings.Contains(cleaned, ".") {
		return "pattern"
	}
	return "domain"
}

func CompileDomainMatcher(target, ruleType string) (DomainMatcher, bool) {
	raw := strings.TrimSpace(target)
	if raw == "" {
		return DomainMatcher{}, false
	}
	lower := strings.ToLower(raw)
	if ruleType == "domain" {
		cleaned := strings.Trim(lower, "*.")
		if cleaned == "" {
			return DomainMatcher{}, false
		}
		return DomainMatcher{Kind: MatchSuffix, Value: cleaned}, true
	}
	if strings.HasPrefix(lower, "regex:") {
		expr := strings.TrimSpace(raw[len("regex:"):])
		if expr == "" {
			return DomainMatcher{}, false
		}
		return DomainMatcher{Kind: MatchRegex, Value: expr}, true
	}
	if len(raw) >= 2 && strings.HasPrefix(raw, "/") && strings.HasSuffix(raw, "/") {
		expr := raw[1 : len(raw)-1]
		if expr == "" {
			return DomainMatcher{}, false
		}
		return DomainMatcher{Kind: MatchRegex, Value: expr}, true
	}
	if strings.HasPrefix(lower, "keyword:") {
		kw := strings.TrimSpace(lower[len("keyword:"):])
		if kw == "" {
			return DomainMatcher{}, false
		}
		return DomainMatcher{Kind: MatchKeyword, Value: kw}, true
	}
	if strings.HasPrefix(lower, "*") && strings.HasSuffix(lower, "*") && len(lower) > 2 {
		inner := lower[1 : len(lower)-1]
		if !strings.ContainsAny(inner, "*?") {
			return DomainMatcher{Kind: MatchKeyword, Value: inner}, true
		}
	}
	if strings.HasPrefix(lower, "*.") {
		rest := lower[2:]
		if rest != "" && !strings.ContainsAny(rest, "*?") {
			return DomainMatcher{Kind: MatchSuffix, Value: rest}, true
		}
	}
	if strings.HasPrefix(lower, ".") {
		rest := lower[1:]
		if rest != "" && !strings.ContainsAny(rest, "*?") {
			return DomainMatcher{Kind: MatchSuffix, Value: rest}, true
		}
	}
	if strings.ContainsAny(lower, "*?") {
		var b strings.Builder
		b.WriteByte('^')
		for _, ch := range lower {
			switch ch {
			case '*':
				b.WriteString(".*")
			case '?':
				b.WriteByte('.')
			default:
				b.WriteString(regexp.QuoteMeta(string(ch)))
			}
		}
		b.WriteByte('$')
		return DomainMatcher{Kind: MatchRegex, Value: b.String()}, true
	}
	if !strings.Contains(lower, ".") {
		return DomainMatcher{Kind: MatchKeyword, Value: lower}, true
	}
	return DomainMatcher{Kind: MatchSuffix, Value: lower}, true
}

func ExtractCleanGatewayHost(raw string) string {
	h := strings.TrimSpace(raw)
	if idx := strings.Index(h, "://"); idx >= 0 {
		h = h[idx+3:]
	}
	if idx := strings.Index(h, "/"); idx >= 0 {
		h = h[:idx]
	}
	if idx := strings.Index(h, ":"); idx >= 0 && !strings.Contains(h, "]") {
		h = h[:idx]
	}
	return strings.Trim(strings.ToLower(h), ".")
}

func cidrPrefixLen(cidr string) int {
	if p, err := netip.ParsePrefix(cidr); err == nil {
		return p.Bits()
	}
	return 32
}

// BuildGroupSingBoxConfig produces the exact same sing-box JSON structure as macOS `VPNURIParser.buildGroupSingBoxConfig`.
func BuildGroupSingBoxConfig(
	connections []VPNConnectionSpec,
	routingGroups []VPNRoutingGroup,
	serverGroupIDs map[string]string,
	defaultRouteGroupID string,
) map[string]any {
	if len(connections) == 0 {
		return map[string]any{
			"log":       map[string]any{"level": "warn"},
			"dns":       map[string]any{"servers": []any{map[string]any{"tag": "local", "type": "local"}}, "final": "local"},
			"inbounds":  []any{map[string]any{"type": "tun", "tag": "tun-in", "address": []string{"172.19.0.1/30"}, "auto_route": true, "strict_route": false}},
			"outbounds": []any{map[string]any{"type": "direct", "tag": "direct"}},
			"route":     map[string]any{"auto_detect_interface": true, "default_domain_resolver": map[string]any{"server": "local"}, "final": "direct", "rules": []any{}},
		}
	}

	specByID := make(map[string]VPNConnectionSpec, len(connections))
	connectOrder := make(map[string]int, len(connections))
	for idx, c := range connections {
		specByID[c.Server.ID] = c
		connectOrder[c.Server.ID] = idx + 1
	}

	safeParent := func(spec VPNConnectionSpec) (VPNConnectionSpec, bool) {
		if spec.Upstream.IsSystemNetwork() || spec.Upstream.ServerID == spec.Server.ID {
			return VPNConnectionSpec{}, false
		}
		parent, ok := specByID[spec.Upstream.ServerID]
		if !ok {
			return VPNConnectionSpec{}, false
		}
		visited := map[string]bool{spec.Server.ID: true}
		cur := parent
		for {
			if visited[cur.Server.ID] {
				return VPNConnectionSpec{}, false
			}
			visited[cur.Server.ID] = true
			if cur.Upstream.IsSystemNetwork() {
				break
			}
			next, ok := specByID[cur.Upstream.ServerID]
			if !ok {
				break
			}
			cur = next
		}
		return parent, true
	}

	type gwRoute struct {
		host     string
		isIPv4   bool
		outbound string
		dnsTag   string
	}
	var outbounds []any
	var dnsServers []any
	var gwRoutes []gwRoute

	for _, spec := range connections {
		parent, hasParent := safeParent(spec)
		var out map[string]any
		if spec.BindInterface != "" {
			out = map[string]any{"type": "direct", "tag": spec.OutboundTag, "bind_interface": spec.BindInterface}
			if host := ExtractCleanGatewayHost(spec.Server.Address); host != "" {
				addr, err := netip.ParseAddr(host)
				targetOut, targetDNS := "direct", "local"
				if hasParent {
					targetOut = parent.OutboundTag
					targetDNS = parent.DNSTag
				}
				gwRoutes = append(gwRoutes, gwRoute{
					host:     host,
					isIPv4:   err == nil && addr.Is4(),
					outbound: targetOut,
					dnsTag:   targetDNS,
				})
			}
		} else {
			out = buildOutbound(spec.Server)
			out["tag"] = spec.OutboundTag
			if hasParent {
				out["detour"] = parent.OutboundTag
			}
		}
		outbounds = append(outbounds, out)
		dnsServers = append(dnsServers, map[string]any{
			"tag":    spec.DNSTag,
			"type":   "tcp",
			"server": "1.1.1.1",
			"detour": spec.OutboundTag,
		})
	}
	outbounds = append(outbounds, map[string]any{"type": "direct", "tag": "direct"})
	dnsServers = append(dnsServers, map[string]any{"tag": "local", "type": "local"})

	groupIDFor := func(serverID string) string {
		if gid, ok := serverGroupIDs[serverID]; ok && gid != "" {
			return gid
		}
		return GeneralGroupID
	}

	ownerByGroup := make(map[string]VPNConnectionSpec)
	for _, g := range routingGroups {
		if g.IsDirect {
			continue
		}
		if g.ActiveOwnerServerID != nil && *g.ActiveOwnerServerID != "" {
			if live, ok := specByID[*g.ActiveOwnerServerID]; ok && groupIDFor(live.Server.ID) == g.ID {
				ownerByGroup[g.ID] = live
				continue
			}
		}
		// Default to most recently connected server in this group
		for i := len(connections) - 1; i >= 0; i-- {
			if groupIDFor(connections[i].Server.ID) == g.ID {
				ownerByGroup[g.ID] = connections[i]
				break
			}
		}
	}

	fallbackSpec := connections[len(connections)-1]
	for _, c := range connections {
		if c.IsDefault {
			fallbackSpec = c
			break
		}
	}
	finalIsDirect := defaultRouteGroupID == DirectGroupID
	finalSpec := fallbackSpec
	if owner, ok := ownerByGroup[defaultRouteGroupID]; ok {
		finalSpec = owner
	}
	finalOut, finalDNS := finalSpec.OutboundTag, finalSpec.DNSTag
	if finalIsDirect {
		finalOut, finalDNS = "direct", "local"
	}

	type resolvedTarget struct {
		outbound string
		dnsTag   string
		priority int // 10 + connectOrder for live VPN groups, 1 for direct
	}
	directT := resolvedTarget{outbound: "direct", dnsTag: "local", priority: 1}
	fallbackT := resolvedTarget{outbound: finalOut, dnsTag: finalDNS, priority: 1}
	if !finalIsDirect {
		fallbackT.priority = 10 + connectOrder[finalSpec.Server.ID]
	}

	targetFor := func(g VPNRoutingGroup) resolvedTarget {
		if g.IsDirect {
			return directT
		}
		if owner, ok := ownerByGroup[g.ID]; ok {
			return resolvedTarget{outbound: owner.OutboundTag, dnsTag: owner.DNSTag, priority: 10 + connectOrder[owner.Server.ID]}
		}
		return fallbackT
	}

	type domainEntry struct {
		kind        DomainMatcherKind
		value       string
		specificity int
		target      resolvedTarget
	}
	type cidrEntry struct {
		cidr      string
		prefixLen int
		target    resolvedTarget
	}

	var domains []domainEntry
	var vpnCIDRs []cidrEntry
	var directCIDRs []cidrEntry

	for _, g := range routingGroups {
		rt := targetFor(g)
		for _, r := range g.Rules {
			if !r.Enabled {
				continue
			}
			t := strings.TrimSpace(r.Target)
			if t == "" {
				continue
			}
			if r.Type == "ip_cidr" && IsValidIPOrCIDR(t) {
				norm := t
				if !strings.Contains(norm, "/") {
					norm += "/32"
				}
				e := cidrEntry{cidr: norm, prefixLen: cidrPrefixLen(norm), target: rt}
				if rt.outbound == "direct" {
					directCIDRs = append(directCIDRs, e)
				} else {
					vpnCIDRs = append(vpnCIDRs, e)
				}
			} else if r.Type != "service" && !strings.HasPrefix(strings.ToLower(t), "service:") {
				rType := r.Type
				if rType == "ip_cidr" {
					rType = "domain"
				}
				if m, ok := CompileDomainMatcher(NormalizeRuleTarget(t), rType); ok {
					domains = append(domains, domainEntry{kind: m.Kind, value: m.Value, specificity: len(m.Value), target: rt})
				}
			}
		}
	}

	var dnsRules []any
	routeRules := []any{
		map[string]any{"action": "sniff"},
		map[string]any{"protocol": "dns", "action": "hijack-dns"},
		map[string]any{"port": 53, "action": "hijack-dns"},
	}

	for _, gw := range gwRoutes {
		if gw.isIPv4 {
			routeRules = append(routeRules, map[string]any{"ip_cidr": []string{gw.host + "/32"}, "outbound": gw.outbound})
		} else {
			dnsRules = append(dnsRules, map[string]any{"domain": []string{gw.host}, "server": gw.dnsTag})
			routeRules = append(routeRules, map[string]any{"domain": []string{gw.host}, "outbound": gw.outbound})
		}
	}

	emitDomain := func(kind DomainMatcherKind, field string) {
		best := map[string]domainEntry{}
		for _, e := range domains {
			if e.kind != kind {
				continue
			}
			if ex, ok := best[e.value]; !ok || e.target.priority > ex.target.priority {
				best[e.value] = e
			}
		}
		list := make([]domainEntry, 0, len(best))
		for _, e := range best {
			list = append(list, e)
		}
		sort.Slice(list, func(i, j int) bool {
			if list[i].specificity != list[j].specificity {
				return list[i].specificity > list[j].specificity
			}
			if list[i].target.priority != list[j].target.priority {
				return list[i].target.priority > list[j].target.priority
			}
			return list[i].value < list[j].value
		})
		var cur *resolvedTarget
		var vals []string
		flush := func() {
			if cur == nil || len(vals) == 0 {
				return
			}
			copied := append([]string(nil), vals...)
			dnsRules = append(dnsRules, map[string]any{field: copied, "server": cur.dnsTag})
			routeRules = append(routeRules, map[string]any{field: copied, "outbound": cur.outbound})
			vals = nil
		}
		for i := range list {
			if cur == nil || *cur != list[i].target {
				flush()
				tCopy := list[i].target
				cur = &tCopy
			}
			vals = append(vals, list[i].value)
		}
		flush()
	}

	emitDomain(MatchSuffix, "domain_suffix")
	emitDomain(MatchRegex, "domain_regex")
	emitDomain(MatchKeyword, "domain_keyword")

	emitCIDR := func(entries []cidrEntry) {
		best := map[string]cidrEntry{}
		for _, e := range entries {
			if ex, ok := best[e.cidr]; !ok || e.target.priority > ex.target.priority {
				best[e.cidr] = e
			}
		}
		list := make([]cidrEntry, 0, len(best))
		for _, e := range best {
			list = append(list, e)
		}
		sort.Slice(list, func(i, j int) bool {
			if list[i].prefixLen != list[j].prefixLen {
				return list[i].prefixLen > list[j].prefixLen
			}
			if list[i].target.priority != list[j].target.priority {
				return list[i].target.priority > list[j].target.priority
			}
			return list[i].cidr < list[j].cidr
		})
		var cur *resolvedTarget
		var vals []string
		flush := func() {
			if cur == nil || len(vals) == 0 {
				return
			}
			copied := append([]string(nil), vals...)
			routeRules = append(routeRules, map[string]any{"ip_cidr": copied, "outbound": cur.outbound})
			vals = nil
		}
		for i := range list {
			if cur == nil || *cur != list[i].target {
				flush()
				tCopy := list[i].target
				cur = &tCopy
			}
			vals = append(vals, list[i].cidr)
		}
		flush()
	}

	emitCIDR(vpnCIDRs)
	sinkholeOut := finalOut
	if finalIsDirect {
		sinkholeOut = fallbackSpec.OutboundTag
	}
	routeRules = append(routeRules,
		map[string]any{"ip_cidr": []string{"10.10.34.34/32", "10.10.34.35/32", "10.10.34.36/32"}, "outbound": sinkholeOut},
		map[string]any{"ip_is_private": true, "outbound": "direct"},
	)
	emitCIDR(directCIDRs)

	if !finalIsDirect && finalSpec.BindInterface == "" && (finalSpec.Server.Proto == "SSH" || finalSpec.Server.Proto == "HTTP") {
		routeRules = append(routeRules, map[string]any{"network": "udp", "port": 443, "action": "reject"})
	}

	dnsCfg := map[string]any{"servers": dnsServers, "final": finalDNS}
	if len(dnsRules) > 0 {
		dnsCfg["rules"] = dnsRules
	}

	return map[string]any{
		"log": map[string]any{"level": "warn"},
		"dns": dnsCfg,
		"inbounds": []any{
			map[string]any{
				"type":         "tun",
				"tag":          "tun-in",
				"address":      []string{"172.19.0.1/30"},
				"auto_route":   true,
				"strict_route": false,
			},
		},
		"outbounds": outbounds,
		"route": map[string]any{
			"auto_detect_interface":   true,
			"default_domain_resolver": map[string]any{"server": "local"},
			"final":                   finalOut,
			"rules":                   routeRules,
		},
	}
}

func buildOutbound(s VPNServerConfig) map[string]any {
	out := map[string]any{
		"server":      s.Address,
		"server_port": s.Port,
	}
	attachTLS := func() {
		if s.Security == "tls" || s.Security == "reality" || s.Security == "xtls" {
			sni := s.SNI
			if sni == "" {
				if s.WSHost != "" {
					sni = s.WSHost
				} else {
					sni = s.Address
				}
			}
			out["tls"] = map[string]any{"enabled": true, "server_name": sni, "insecure": s.AllowInsecure}
		}
		switch s.Transport {
		case "ws":
			p := s.Path
			if p == "" {
				p = "/"
			}
			ws := map[string]any{"type": "ws", "path": p}
			if s.WSHost != "" {
				ws["headers"] = map[string]any{"Host": s.WSHost}
			}
			out["transport"] = ws
		case "grpc":
			out["transport"] = map[string]any{"type": "grpc", "service_name": s.Path}
		}
	}
	switch s.Proto {
	case "VLESS":
		out["type"] = "vless"
		out["uuid"] = s.Secret
		if s.Flow != "" {
			out["flow"] = s.Flow
		}
		attachTLS()
	case "VMESS":
		out["type"] = "vmess"
		out["uuid"] = s.Secret
		if s.Method != "" {
			out["security"] = s.Method
		} else {
			out["security"] = "auto"
		}
		out["alter_id"] = 0
		attachTLS()
	case "TROJAN":
		out["type"] = "trojan"
		out["password"] = s.Secret
		attachTLS()
	case "SHADOWSOCKS":
		out["type"] = "shadowsocks"
		if s.Method != "" {
			out["method"] = s.Method
		} else {
			out["method"] = "aes-256-gcm"
		}
		out["password"] = s.Secret
	case "SSH":
		out["type"] = "ssh"
		if s.Username != "" {
			out["user"] = s.Username
		} else {
			out["user"] = "root"
		}
		if strings.HasPrefix(s.Secret, "/") || strings.HasPrefix(s.Secret, "~") {
			out["private_key_path"] = s.Secret
		} else if s.Secret != "" {
			out["password"] = s.Secret
		}
	case "HYSTERIA2":
		out["type"] = "hysteria2"
		out["password"] = s.Secret
		sni := s.SNI
		if sni == "" {
			sni = s.Address
		}
		out["tls"] = map[string]any{"enabled": true, "server_name": sni, "insecure": s.AllowInsecure}
	case "SOCKS":
		out["type"] = "socks"
		out["version"] = "5"
		if s.Username != "" {
			out["username"] = s.Username
		}
		if s.Secret != "" {
			out["password"] = s.Secret
		}
	case "HTTP":
		out["type"] = "http"
		if s.Username != "" {
			out["username"] = s.Username
		}
		if s.Secret != "" {
			out["password"] = s.Secret
		}
		if s.Security == "tls" {
			sni := s.SNI
			if sni == "" {
				sni = s.Address
			}
			out["tls"] = map[string]any{"enabled": true, "server_name": sni, "insecure": s.AllowInsecure}
		}
	default:
		out["type"] = "direct"
	}
	return out
}

// DetectConflicts mirrors macOS v1.4.27 conflict rules exactly:
// - Does NOT warn when a VPN group rule overrides a broader `Direct / Bypass` rule.
// - Warns on exact duplicates across groups and overlapping rules between TWO live connected VPN groups.
// - Most recently connected VPN wins ties by default.
func DetectConflicts(store *VPNStoreData, active []VPNLiveConnection) []VPNRoutingConflict {
	var conflicts []VPNRoutingConflict
	liveOrder := map[string]int{}
	for idx, c := range active {
		liveOrder[store.GroupIDForServer(c.ServerID)] = idx + 1
	}

	type seenEntry struct {
		group VPNRoutingGroup
		rule  VPNRule
	}
	seen := map[string]seenEntry{}
	for _, g := range store.RoutingGroups {
		for _, r := range g.Rules {
			if !r.Enabled {
				continue
			}
			key := strings.ToLower(NormalizeRuleTarget(r.Target))
			if key == "" {
				continue
			}
			if r.Type != "ip_cidr" && r.Type != "service" && !strings.HasPrefix(key, "service:") {
				if m, ok := CompileDomainMatcher(r.Target, r.Type); ok {
					switch m.Kind {
					case MatchSuffix:
						key = "suffix:" + m.Value
					case MatchKeyword:
						key = "kw:" + m.Value
					case MatchRegex:
						key = "rx:" + m.Value
					}
				}
			}
			if prev, ok := seen[key]; ok && prev.group.ID != g.ID {
				oA, liveA := liveOrder[prev.group.ID]
				oB, liveB := liveOrder[g.ID]
				winner := g.Name
				switch {
				case liveA && liveB:
					if oB >= oA {
						winner = g.Name + " (last connected)"
					} else {
						winner = prev.group.Name + " (last connected)"
					}
				case !g.IsDirect && prev.group.IsDirect:
					winner = g.Name
				case g.IsDirect && !prev.group.IsDirect:
					winner = prev.group.Name
				}
				conflicts = append(conflicts, VPNRoutingConflict{
					ID:           "dup_" + key + "_" + prev.group.ID + "_" + g.ID,
					Severity:     "error",
					Title:        "Duplicate rule: " + r.Target,
					Detail:       "In both " + prev.group.Name + " & " + g.Name + " — " + winner + " wins.",
					RuleID:       r.ID,
					GroupID:      g.ID,
					OtherGroupID: prev.group.ID,
				})
			} else {
				seen[key] = seenEntry{group: g, rule: r}
			}
		}
	}

	type suffixEntry struct {
		group  VPNRoutingGroup
		rule   VPNRule
		suffix string
		order  int
	}
	var activeSuffixes []suffixEntry
	for _, g := range store.RoutingGroups {
		if g.IsDirect {
			continue
		}
		order, isLive := liveOrder[g.ID]
		if !isLive {
			continue
		}
		for _, r := range g.Rules {
			if !r.Enabled {
				continue
			}
			if m, ok := CompileDomainMatcher(r.Target, r.Type); ok && m.Kind == MatchSuffix {
				activeSuffixes = append(activeSuffixes, suffixEntry{group: g, rule: r, suffix: m.Value, order: order})
			}
		}
	}
	for i, a := range activeSuffixes {
		for j, b := range activeSuffixes {
			if i == j || a.group.ID == b.group.ID {
				continue
			}
			if len(a.suffix) > len(b.suffix) && strings.HasSuffix(a.suffix, "."+b.suffix) {
				lastGroup := a.group.Name
				if b.order > a.order {
					lastGroup = b.group.Name
				}
				conflicts = append(conflicts, VPNRoutingConflict{
					ID:           "ovr_" + a.rule.ID + "_" + b.rule.ID,
					Severity:     "warning",
					Title:        a.rule.Target + " (" + a.group.Name + ") overlaps " + b.rule.Target + " (" + b.group.Name + ")",
					Detail:       "Both VPN groups connected — " + a.rule.Target + " wins (specificity); " + lastGroup + " wins ties.",
					RuleID:       a.rule.ID,
					GroupID:      a.group.ID,
					OtherGroupID: b.group.ID,
				})
				break
			}
		}
	}

	// Shared group check
	members := map[string][]VPNLiveConnection{}
	for _, c := range active {
		gid := store.GroupIDForServer(c.ServerID)
		members[gid] = append(members[gid], c)
	}
	for _, g := range store.RoutingGroups {
		if g.IsDirect {
			continue
		}
		list := members[g.ID]
		if len(list) > 1 {
			owner := list[len(list)-1]
			if g.ActiveOwnerServerID != nil {
				for _, c := range list {
					if c.ServerID == *g.ActiveOwnerServerID {
						owner = c
						break
					}
				}
			}
			conflicts = append(conflicts, VPNRoutingConflict{
				ID:       "shared_" + g.ID,
				Severity: "warning",
				Title:    "Multiple connected VPNs in " + g.Name,
				Detail:   owner.ServerName + " owns traffic by default; others are standby.",
				GroupID:  g.ID,
			})
		}
	}

	return conflicts
}
