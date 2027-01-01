package main

const (
	DirectGroupID  = "direct"
	GeneralGroupID = "general"
	VPN2GroupID    = "vpn2"
)

var PresetColorHexes = []string{
	"06b6d4", "a855f7", "f97316", "ec4899", "3b82f6", "10b981", "eab308",
}

// VPNServerConfig mirrors macOS Swift `VPNServerConfig` JSON exactly.
type VPNServerConfig struct {
	ID            string  `json:"id"`
	GroupID       string  `json:"groupID"`
	Proto         string  `json:"proto"` // VLESS | VMESS | TROJAN | SHADOWSOCKS | SSH | HYSTERIA2 | SOCKS | HTTP | OPENCONNECT | FORTICLIENT | SYSTEM
	Remarks       string  `json:"remarks"`
	Address       string  `json:"address"`
	Port          int     `json:"port"`
	Username      string  `json:"username"`
	Secret        string  `json:"secret"`
	Method        string  `json:"method"`
	Security      string  `json:"security"`
	Transport     string  `json:"transport"`
	SNI           string  `json:"sni"`
	WSHost        string  `json:"wsHost"`
	Path          string  `json:"path"`
	Flow          string  `json:"flow"`
	AllowInsecure bool    `json:"allowInsecure"`
	ExtraArgs     string  `json:"extraArgs"`
	ServiceName   *string `json:"serviceName,omitempty"`
	RawURI        *string `json:"rawURI,omitempty"`
}

func (s VPNServerConfig) DisplayName() string {
	if s.Remarks != "" {
		return s.Remarks
	}
	if s.Address == "" {
		return s.Proto
	}
	return s.Address
}

func (s VPNServerConfig) IsSingBoxProtocol() bool {
	switch s.Proto {
	case "VLESS", "VMESS", "TROJAN", "SHADOWSOCKS", "SSH", "HYSTERIA2", "SOCKS", "HTTP":
		return true
	default:
		return false
	}
}

func (s VPNServerConfig) IsOpenConnectProtocol() bool {
	return s.Proto == "OPENCONNECT" || s.Proto == "FORTICLIENT"
}

// VPNSubscription mirrors macOS Swift `VPNSubscription`.
type VPNSubscription struct {
	ID              string   `json:"id"`
	Name            string   `json:"name"`
	URL             string   `json:"url"`
	LastUpdated     *float64 `json:"lastUpdated,omitempty"`
	UploadBytes     *int64   `json:"uploadBytes,omitempty"`
	DownloadBytes   *int64   `json:"downloadBytes,omitempty"`
	TotalBytes      *int64   `json:"totalBytes,omitempty"`
	ExpireTimestamp *int64   `json:"expireTimestamp,omitempty"`
}

// VPNUpstream mirrors macOS Swift `VPNUpstream`.
// `Kind`: "system" | "vpn"
type VPNUpstream struct {
	Kind     string `json:"kind"`
	ServerID string `json:"serverID,omitempty"`
}

func (u VPNUpstream) IsSystemNetwork() bool {
	return u.Kind != "vpn" || u.ServerID == ""
}

// VPNRule mirrors macOS Swift `VPNRule`.
type VPNRule struct {
	ID             string  `json:"id"`
	Target         string  `json:"target"`
	Type           string  `json:"type"` // domain | pattern | ip_cidr | service
	Label          string  `json:"label"`
	Tag            string  `json:"tag"`
	Enabled        bool    `json:"enabled"`
	RouteTarget    string  `json:"routeTarget"` // auto | direct | primary | secondary | server
	TargetServerID *string `json:"targetServerID,omitempty"`
}

// VPNRoutingGroup mirrors macOS Swift `VPNRoutingGroup`.
type VPNRoutingGroup struct {
	ID                  string    `json:"id"`
	Name                string    `json:"name"`
	ColorHex            string    `json:"colorHex"`
	IsBuiltIn           bool      `json:"isBuiltIn"`
	IsDirect            bool      `json:"isDirect"`
	Rules               []VPNRule `json:"rules"`
	ActiveOwnerServerID *string   `json:"activeOwnerServerID,omitempty"`
}

// VPNStoreData mirrors macOS Swift `VPNStoreData` (`~/.config/overlay-vpn/store.json`).
type VPNStoreData struct {
	Servers                    []VPNServerConfig      `json:"servers"`
	Subscriptions              []VPNSubscription      `json:"subscriptions"`
	Mode                       string                 `json:"mode"` // vpn | direct
	BypassRules                []VPNRule              `json:"bypassRules"`
	VPNRules                   []VPNRule              `json:"vpnRules"`
	SecondaryRules             []VPNRule              `json:"secondaryRules"`
	RoutingGroups              []VPNRoutingGroup      `json:"routingGroups"`
	ServerGroupIDs             map[string]string      `json:"serverGroupIDs"`
	DefaultRouteGroupID        *string                `json:"defaultRouteGroupID,omitempty"`
	SelectedServerID           *string                `json:"selectedServerID,omitempty"`
	SecondaryServerID          *string                `json:"secondaryServerID,omitempty"`
	DefaultServerID            *string                `json:"defaultServerID,omitempty"`
	ServerUpstreams            map[string]VPNUpstream `json:"serverUpstreams"`
	AutoReconnectEnabled       bool                   `json:"autoReconnectEnabled"`
	HealthCheckIntervalSeconds int                    `json:"healthCheckIntervalSeconds"`
	KillSwitchEnabled          bool                   `json:"killSwitchEnabled"`
	KillSwitchRules            []VPNRule              `json:"killSwitchRules"`
	AutoConnectOnLaunch        bool                   `json:"autoConnectOnLaunch"`
	AutoConnectSecondary       bool                   `json:"autoConnectSecondary"`
}

// VPNLiveConnection mirrors macOS Swift `VPNLiveConnection`.
type VPNLiveConnection struct {
	ServerID    string      `json:"serverID"`
	ServerName  string      `json:"serverName"`
	Proto       string      `json:"proto"`
	SlotIndex   int         `json:"slotIndex"`
	OutboundTag string      `json:"outboundTag"`
	DNSTag      string      `json:"dnsTag"`
	Upstream    VPNUpstream `json:"upstream"`
	Kind        string      `json:"kind"` // sing-box-mux | openconnect
	Iface       string      `json:"iface"`
	TunnelIP    string      `json:"tunnelIP"`
	PID         int         `json:"pid,omitempty"`
	IsDefault   bool        `json:"isDefault"`
}

// VPNConnectionSpec is the input descriptor for `BuildGroupSingBoxConfig`.
type VPNConnectionSpec struct {
	Server        VPNServerConfig
	OutboundTag   string
	DNSTag        string
	Upstream      VPNUpstream
	BindInterface string
	IsDefault     bool
}

// VPNRoutingConflict mirrors macOS Swift `VPNRoutingConflict`.
type VPNRoutingConflict struct {
	ID           string `json:"id"`
	Severity     string `json:"severity"` // error | warning
	Title        string `json:"title"`
	Detail       string `json:"detail"`
	RuleID       string `json:"ruleID,omitempty"`
	GroupID      string `json:"groupID,omitempty"`
	OtherGroupID string `json:"otherGroupID,omitempty"`
}

func MakeDirectGroup(rules []VPNRule) VPNRoutingGroup {
	if rules == nil {
		rules = []VPNRule{}
	}
	return VPNRoutingGroup{
		ID:        DirectGroupID,
		Name:      "Direct / Bypass",
		ColorHex:  "10b981",
		IsBuiltIn: true,
		IsDirect:  true,
		Rules:     rules,
	}
}

func MakeGeneralGroup(rules []VPNRule) VPNRoutingGroup {
	if rules == nil {
		rules = []VPNRule{}
	}
	return VPNRoutingGroup{
		ID:        GeneralGroupID,
		Name:      "General VPN",
		ColorHex:  "06b6d4",
		IsBuiltIn: true,
		IsDirect:  false,
		Rules:     rules,
	}
}

func (s *VPNStoreData) EnsureDefaults() bool {
	changed := false
	if s.Servers == nil {
		s.Servers = []VPNServerConfig{}
	}
	if s.Subscriptions == nil {
		s.Subscriptions = []VPNSubscription{}
	}
	if s.ServerGroupIDs == nil {
		s.ServerGroupIDs = map[string]string{}
	}
	if s.ServerUpstreams == nil {
		s.ServerUpstreams = map[string]VPNUpstream{}
	}
	if s.Mode == "" {
		s.Mode = "vpn"
	}
	hasDirect, hasGeneral := false, false
	for _, g := range s.RoutingGroups {
		if g.ID == DirectGroupID {
			hasDirect = true
		}
		if g.ID == GeneralGroupID {
			hasGeneral = true
		}
	}
	if !hasDirect {
		s.RoutingGroups = append([]VPNRoutingGroup{MakeDirectGroup(s.BypassRules)}, s.RoutingGroups...)
		changed = true
	}
	if !hasGeneral {
		gen := MakeGeneralGroup(s.VPNRules)
		if len(s.RoutingGroups) >= 1 {
			s.RoutingGroups = append([]VPNRoutingGroup{s.RoutingGroups[0], gen}, s.RoutingGroups[1:]...)
		} else {
			s.RoutingGroups = append(s.RoutingGroups, gen)
		}
		changed = true
	}
	if s.DefaultRouteGroupID == nil || *s.DefaultRouteGroupID == "" {
		def := GeneralGroupID
		if s.Mode == "direct" {
			def = DirectGroupID
		}
		s.DefaultRouteGroupID = &def
		changed = true
	}
	if s.HealthCheckIntervalSeconds <= 0 {
		s.HealthCheckIntervalSeconds = 20
	}
	return changed
}

func (s *VPNStoreData) EffectiveDefaultGroupID() string {
	if s.DefaultRouteGroupID != nil {
		for _, g := range s.RoutingGroups {
			if g.ID == *s.DefaultRouteGroupID {
				return g.ID
			}
		}
	}
	if s.Mode == "direct" {
		return DirectGroupID
	}
	return GeneralGroupID
}

func (s *VPNStoreData) GroupIDForServer(serverID string) string {
	if gid, ok := s.ServerGroupIDs[serverID]; ok {
		for _, g := range s.RoutingGroups {
			if g.ID == gid && !g.IsDirect {
				return gid
			}
		}
	}
	return GeneralGroupID
}

func (s *VPNStoreData) GroupByID(id string) *VPNRoutingGroup {
	for i := range s.RoutingGroups {
		if s.RoutingGroups[i].ID == id {
			return &s.RoutingGroups[i]
		}
	}
	return nil
}

func (s *VPNStoreData) ServerByID(id string) *VPNServerConfig {
	for i := range s.Servers {
		if s.Servers[i].ID == id {
			return &s.Servers[i]
		}
	}
	return nil
}
