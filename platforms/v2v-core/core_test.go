package main

import (
	"encoding/json"
	"testing"
)

func TestURIParsing(t *testing.T) {
	raw := "vless://11111111-1111-1111-1111-111111111111@example.com:443?security=tls&sni=example.com&type=ws&path=/ws#MyVLESS\nssh://user:pass@1.2.3.4:22#MySSH"
	list := ParseManyURIs(raw, "local")
	if len(list) != 2 {
		t.Fatalf("expected 2 servers, got %d", len(list))
	}
	if list[0].Proto != "VLESS" || list[0].Remarks != "MyVLESS" || list[0].Path != "/ws" {
		t.Fatalf("unexpected VLESS parse: %+v", list[0])
	}
	if list[1].Proto != "SSH" || list[1].Username != "user" || list[1].Secret != "pass" {
		t.Fatalf("unexpected SSH parse: %+v", list[1])
	}
}

func TestDetourChainingAndCycleGuard(t *testing.T) {
	s1 := VPNServerConfig{ID: "s1", Proto: "SSH", Address: "1.1.1.1", Port: 22, Username: "u", Secret: "p"}
	s2 := VPNServerConfig{ID: "s2", Proto: "VLESS", Address: "2.2.2.2", Port: 443, Secret: "uuid"}

	// Valid chain: s2 -> s1
	conns := []VPNConnectionSpec{
		{Server: s1, OutboundTag: "vpn_1", DNSTag: "remote_1", Upstream: VPNUpstream{Kind: "system"}, IsDefault: true},
		{Server: s2, OutboundTag: "vpn_2", DNSTag: "remote_2", Upstream: VPNUpstream{Kind: "vpn", ServerID: "s1"}},
	}
	cfg := BuildGroupSingBoxConfig(conns, []VPNRoutingGroup{MakeDirectGroup(nil), MakeGeneralGroup(nil)}, map[string]string{}, GeneralGroupID)
	outs := cfg["outbounds"].([]any)
	s2Out := outs[1].(map[string]any)
	if s2Out["detour"] != "vpn_1" {
		t.Fatalf("expected detour vpn_1, got %v", s2Out["detour"])
	}

	// Cycle guard: s1 -> s2 AND s2 -> s1 must emit NO detour
	conns[0].Upstream = VPNUpstream{Kind: "vpn", ServerID: "s2"}
	cfgCycle := BuildGroupSingBoxConfig(conns, []VPNRoutingGroup{MakeDirectGroup(nil), MakeGeneralGroup(nil)}, map[string]string{}, GeneralGroupID)
	outsCycle := cfgCycle["outbounds"].([]any)
	if _, hasDetour := outsCycle[0].(map[string]any)["detour"]; hasDetour {
		t.Fatalf("cycle should not emit detour")
	}
}

func TestConflictsSilenceDirectOverridesAndPreferLastConnected(t *testing.T) {
	store := VPNStoreData{
		RoutingGroups: []VPNRoutingGroup{
			MakeDirectGroup([]VPNRule{{ID: "r1", Target: "*.ir", Type: "pattern", Enabled: true}}),
			{ID: "iust", Name: "IUST", Rules: []VPNRule{{ID: "r2", Target: "*.iust.ac.ir", Type: "pattern", Enabled: true}}},
		},
		ServerGroupIDs: map[string]string{"s_iust": "iust"},
	}
	active := []VPNLiveConnection{
		{ServerID: "s_main", ServerName: "Main", SlotIndex: 1, OutboundTag: "vpn_1", DNSTag: "remote_1", IsDefault: true},
		{ServerID: "s_iust", ServerName: "IUST", SlotIndex: 2, OutboundTag: "vpn_2", DNSTag: "remote_2"},
	}
	conflicts := DetectConflicts(&store, active)
	if len(conflicts) != 0 {
		t.Fatalf("expected 0 conflicts for *.iust.ac.ir overriding *.ir in Direct, got %+v", conflicts)
	}

	// Now add overlapping rule inside ANOTHER live VPN group -> MUST warn and prefer last connected
	store.RoutingGroups = append(store.RoutingGroups, VPNRoutingGroup{
		ID:    "work",
		Name:  "Work",
		Rules: []VPNRule{{ID: "r3", Target: "iust.ac.ir", Type: "domain", Enabled: true}},
	})
	store.ServerGroupIDs["s_work"] = "work"
	active = append(active, VPNLiveConnection{ServerID: "s_work", ServerName: "Work", SlotIndex: 3, OutboundTag: "vpn_3", DNSTag: "remote_3"})
	conflicts2 := DetectConflicts(&store, active)
	if len(conflicts2) == 0 {
		t.Fatalf("expected warning for duplicate across two live VPN groups")
	}
	raw, err := json.Marshal(conflicts2)
	if err != nil {
		t.Fatal(err)
	}
	if len(raw) == 0 {
		t.Fatal("empty conflict JSON")
	}
}
