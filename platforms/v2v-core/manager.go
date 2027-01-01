package main

import (
	"encoding/json"
	"errors"
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"runtime"
	"strings"
	"sync"
)

var (
	AppVersion = "dev"
	BuildOS    = runtime.GOOS
	BuildArch  = runtime.GOARCH
)

type Manager struct {
	mu          sync.Mutex
	configDir   string
	storePath   string
	sbCfgPath   string
	sbPIDPath   string
	sbLogPath   string
	store       VPNStoreData
	active      []VPNLiveConnection
	sbCmd       *exec.Cmd
	lastMessage string
}

func NewManager() (*Manager, error) {
	home, err := os.UserHomeDir()
	if err != nil {
		return nil, err
	}
	dir := filepath.Join(home, ".config", "overlay-vpn")
	if err := os.MkdirAll(dir, 0o700); err != nil {
		return nil, err
	}
	m := &Manager{
		configDir: dir,
		storePath: filepath.Join(dir, "store.json"),
		sbCfgPath: filepath.Join(dir, "sing-box.json"),
		sbPIDPath: filepath.Join(dir, "sing-box.pid"),
		sbLogPath: filepath.Join(dir, "sing-box.log"),
	}
	_ = m.LoadStore()
	return m, nil
}

func (m *Manager) LoadStore() error {
	m.mu.Lock()
	defer m.mu.Unlock()
	data, err := os.ReadFile(m.storePath)
	if err != nil {
		var fresh VPNStoreData
		fresh.EnsureDefaults()
		m.store = fresh
		return nil
	}
	var decoded VPNStoreData
	if err := json.Unmarshal(data, &decoded); err != nil {
		return err
	}
	if decoded.EnsureDefaults() {
		m.store = decoded
		return m.saveStoreLocked()
	}
	m.store = decoded
	return nil
}

func (m *Manager) saveStoreLocked() error {
	data, err := json.MarshalIndent(m.store, "", "  ")
	if err != nil {
		return err
	}
	tmp := m.storePath + ".tmp"
	if err := os.WriteFile(tmp, data, 0o600); err != nil {
		return err
	}
	return os.Rename(tmp, m.storePath)
}

func (m *Manager) FindSingBoxBinary() string {
	if p, err := exec.LookPath("sing-box"); err == nil {
		return p
	}
	var candidates []string
	switch runtime.GOOS {
	case "windows":
		candidates = []string{
			`C:\Program Files\sing-box\sing-box.exe`,
			filepath.Join(m.configDir, "sing-box.exe"),
		}
	case "darwin":
		candidates = []string{"/opt/homebrew/bin/sing-box", "/usr/local/bin/sing-box"}
	default:
		candidates = []string{"/usr/local/bin/sing-box", "/usr/bin/sing-box", "/opt/sing-box/sing-box"}
	}
	for _, c := range candidates {
		if st, err := os.Stat(c); err == nil && !st.IsDir() {
			return c
		}
	}
	return ""
}

func (m *Manager) Snapshot() map[string]any {
	m.mu.Lock()
	defer m.mu.Unlock()
	conflicts := DetectConflicts(&m.store, m.active)
	sbBin := m.FindSingBoxBinary()
	return map[string]any{
		"version":         AppVersion,
		"os":              runtime.GOOS,
		"arch":            runtime.GOARCH,
		"configDir":       m.configDir,
		"singBoxFound":    sbBin != "",
		"singBoxPath":     sbBin,
		"store":           m.store,
		"defaultGroupID":  m.store.EffectiveDefaultGroupID(),
		"active":          m.active,
		"conflicts":       conflicts,
		"lastMessage":     m.lastMessage,
	}
}

func (m *Manager) Connect(serverID string, upstream VPNUpstream) error {
	m.mu.Lock()
	defer m.mu.Unlock()
	srv := m.store.ServerByID(serverID)
	if srv == nil {
		return fmt.Errorf("server not found: %s", serverID)
	}
	if !srv.IsSingBoxProtocol() {
		return fmt.Errorf("protocol %s requires platform OpenConnect runner", srv.Proto)
	}
	if !upstream.IsSystemNetwork() {
		if upstream.ServerID == serverID {
			return errors.New("cannot chain a VPN through itself")
		}
		m.store.ServerUpstreams[serverID] = upstream
	} else {
		delete(m.store.ServerUpstreams, serverID)
	}
	_ = m.saveStoreLocked()

	found := false
	for i := range m.active {
		if m.active[i].ServerID == serverID {
			m.active[i].Upstream = upstream
			found = true
			break
		}
	}
	if !found {
		slot := m.nextSlotLocked()
		m.active = append(m.active, VPNLiveConnection{
			ServerID:    srv.ID,
			ServerName:  srv.DisplayName(),
			Proto:       srv.Proto,
			SlotIndex:   slot,
			OutboundTag: fmt.Sprintf("vpn_%d", slot),
			DNSTag:      fmt.Sprintf("remote_%d", slot),
			Upstream:    upstream,
			Kind:        "sing-box-mux",
			IsDefault:   len(m.active) == 0,
		})
	}
	return m.restartSingBoxLocked()
}

func (m *Manager) Disconnect(serverID string) error {
	m.mu.Lock()
	defer m.mu.Unlock()
	toRemove := map[string]bool{serverID: true}
	changed := true
	for changed {
		changed = false
		for _, c := range m.active {
			if !toRemove[c.ServerID] && !c.Upstream.IsSystemNetwork() && toRemove[c.Upstream.ServerID] {
				toRemove[c.ServerID] = true
				changed = true
			}
		}
	}
	var kept []VPNLiveConnection
	for _, c := range m.active {
		if !toRemove[c.ServerID] {
			kept = append(kept, c)
		}
	}
	m.active = kept
	if len(m.active) == 0 {
		m.stopSingBoxLocked()
		m.lastMessage = "All VPNs disconnected"
		return nil
	}
	hasDefault := false
	for _, c := range m.active {
		if c.IsDefault {
			hasDefault = true
			break
		}
	}
	if !hasDefault {
		m.active[0].IsDefault = true
	}
	return m.restartSingBoxLocked()
}

func (m *Manager) DisconnectAll() {
	m.mu.Lock()
	defer m.mu.Unlock()
	m.active = nil
	m.stopSingBoxLocked()
	m.lastMessage = "All VPNs disconnected"
}

func (m *Manager) nextSlotLocked() int {
	used := map[int]bool{}
	for _, c := range m.active {
		used[c.SlotIndex] = true
	}
	for i := 1; ; i++ {
		if !used[i] {
			return i
		}
	}
}

func (m *Manager) buildSingBoxJSONLocked() ([]byte, error) {
	specs := make([]VPNConnectionSpec, 0, len(m.active))
	for _, c := range m.active {
		srv := m.store.ServerByID(c.ServerID)
		if srv == nil {
			continue
		}
		specs = append(specs, VPNConnectionSpec{
			Server:      *srv,
			OutboundTag: c.OutboundTag,
			DNSTag:      c.DNSTag,
			Upstream:    c.Upstream,
			IsDefault:   c.IsDefault,
		})
	}
	cfg := BuildGroupSingBoxConfig(specs, m.store.RoutingGroups, m.store.ServerGroupIDs, m.store.EffectiveDefaultGroupID())
	return json.MarshalIndent(cfg, "", "  ")
}

func (m *Manager) ExportSingBoxJSON() ([]byte, error) {
	m.mu.Lock()
	defer m.mu.Unlock()
	if len(m.active) == 0 {
		var specs []VPNConnectionSpec
		for _, srv := range m.store.Servers {
			if srv.IsSingBoxProtocol() {
				specs = append(specs, VPNConnectionSpec{
					Server:      srv,
					OutboundTag: "vpn_1",
					DNSTag:      "remote_1",
					Upstream:    m.store.ServerUpstreams[srv.ID],
					IsDefault:   true,
				})
				break
			}
		}
		cfg := BuildGroupSingBoxConfig(specs, m.store.RoutingGroups, m.store.ServerGroupIDs, m.store.EffectiveDefaultGroupID())
		return json.MarshalIndent(cfg, "", "  ")
	}
	return m.buildSingBoxJSONLocked()
}

func (m *Manager) restartSingBoxLocked() error {
	sbBin := m.FindSingBoxBinary()
	if sbBin == "" {
		return errors.New("sing-box not found in PATH")
	}
	data, err := m.buildSingBoxJSONLocked()
	if err != nil {
		return err
	}
	if err := os.WriteFile(m.sbCfgPath, data, 0o600); err != nil {
		return err
	}
	// Validate before stopping existing tunnel
	if out, err := exec.Command(sbBin, "check", "-c", m.sbCfgPath).CombinedOutput(); err != nil {
		return fmt.Errorf("sing-box config invalid: %s", strings.TrimSpace(string(out)))
	}
	m.stopSingBoxLocked()
	logFile, err := os.OpenFile(m.sbLogPath, os.O_CREATE|os.O_APPEND|os.O_WRONLY, 0o600)
	if err != nil {
		return err
	}
	cmd := exec.Command(sbBin, "run", "-c", m.sbCfgPath)
	cmd.Stdout = logFile
	cmd.Stderr = logFile
	if err := cmd.Start(); err != nil {
		_ = logFile.Close()
		return err
	}
	m.sbCmd = cmd
	_ = os.WriteFile(m.sbPIDPath, []byte(fmt.Sprintf("%d\n", cmd.Process.Pid)), 0o600)
	m.lastMessage = fmt.Sprintf("%d VPN(s) active", len(m.active))
	go func() {
		_ = cmd.Wait()
		_ = logFile.Close()
	}()
	return nil
}

func (m *Manager) stopSingBoxLocked() {
	if m.sbCmd != nil && m.sbCmd.Process != nil {
		_ = m.sbCmd.Process.Kill()
		m.sbCmd = nil
	}
	_ = os.Remove(m.sbPIDPath)
}

func (m *Manager) SetDefaultGroup(groupID string) error {
	m.mu.Lock()
	defer m.mu.Unlock()
	if m.store.GroupByID(groupID) == nil {
		return fmt.Errorf("group not found: %s", groupID)
	}
	m.store.DefaultRouteGroupID = &groupID
	if groupID == DirectGroupID {
		m.store.Mode = "direct"
	} else {
		m.store.Mode = "vpn"
	}
	if err := m.saveStoreLocked(); err != nil {
		return err
	}
	if len(m.active) > 0 {
		return m.restartSingBoxLocked()
	}
	return nil
}

func (m *Manager) SetServerGroup(serverID, groupID string) error {
	m.mu.Lock()
	defer m.mu.Unlock()
	g := m.store.GroupByID(groupID)
	if g == nil || g.IsDirect {
		return fmt.Errorf("invalid VPN group: %s", groupID)
	}
	m.store.ServerGroupIDs[serverID] = groupID
	if err := m.saveStoreLocked(); err != nil {
		return err
	}
	if len(m.active) > 0 {
		return m.restartSingBoxLocked()
	}
	return nil
}

func (m *Manager) CreateGroup(name, colorHex string) error {
	m.mu.Lock()
	defer m.mu.Unlock()
	name = strings.TrimSpace(name)
	if name == "" {
		return errors.New("group name required")
	}
	if colorHex == "" {
		colorHex = PresetColorHexes[len(m.store.RoutingGroups)%len(PresetColorHexes)]
	}
	m.store.RoutingGroups = append(m.store.RoutingGroups, VPNRoutingGroup{
		ID:       "grp_" + newUUID()[:8],
		Name:     name,
		ColorHex: colorHex,
		Rules:    []VPNRule{},
	})
	return m.saveStoreLocked()
}

func (m *Manager) AddRule(groupID, target string) error {
	m.mu.Lock()
	defer m.mu.Unlock()
	g := m.store.GroupByID(groupID)
	if g == nil {
		return fmt.Errorf("group not found: %s", groupID)
	}
	cleaned := NormalizeRuleTarget(target)
	if cleaned == "" {
		return errors.New("empty rule target")
	}
	lower := strings.ToLower(cleaned)
	for _, r := range g.Rules {
		if strings.ToLower(NormalizeRuleTarget(r.Target)) == lower {
			return fmt.Errorf("rule already exists in %s", g.Name)
		}
	}
	rt := "primary"
	if g.IsDirect {
		rt = "direct"
	}
	g.Rules = append(g.Rules, VPNRule{
		ID:          newUUID(),
		Target:      cleaned,
		Type:        DetectRuleType(cleaned),
		Enabled:     true,
		RouteTarget: rt,
	})
	if err := m.saveStoreLocked(); err != nil {
		return err
	}
	if len(m.active) > 0 {
		return m.restartSingBoxLocked()
	}
	return nil
}

func (m *Manager) ImportURIs(raw string) (int, error) {
	m.mu.Lock()
	defer m.mu.Unlock()
	parsed := ParseManyURIs(raw, "local")
	if len(parsed) == 0 {
		return 0, errors.New("no valid VPN URIs found")
	}
	m.store.Servers = append(m.store.Servers, parsed...)
	if err := m.saveStoreLocked(); err != nil {
		return 0, err
	}
	return len(parsed), nil
}
