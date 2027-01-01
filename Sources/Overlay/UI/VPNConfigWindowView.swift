import SwiftUI

private enum VPNManagerTab: String, CaseIterable, Identifiable {
    case configs = "Configs"
    case rules = "Rules"
    case settings = "Settings"

    var id: String { rawValue }
    var icon: String {
        switch self {
        case .configs: return "lock.shield.fill"
        case .rules: return "arrow.triangle.branch"
        case .settings: return "gearshape.fill"
        }
    }
}

private enum SortMode: String {
    case ping = "Ping"
    case name = "Name"
}

private enum RuleKindFilter: String, CaseIterable, Identifiable {
    case all = "All"
    case domain = "Domain"
    case pattern = "Pattern"
    case ipCidr = "IP / CIDR"
    case service = "Service"
    case enabled = "Active"
    case disabled = "Off"

    var id: String { rawValue }
}

private enum RuleScopeTab: String, CaseIterable, Identifiable {
    case primary = "VPN 1 Rules"
    case secondary = "VPN 2 URLs"

    var id: String { rawValue }

    var accentColor: Color {
        switch self {
        case .primary: return .cyan
        case .secondary: return .purple
        }
    }
}

struct VPNConfigWindowView: View {
    private static let collapsedConfigGroupsKey = "vpn.collapsedConfigGroups"
    private static let collapsedRuleCategoriesKey = "vpn.collapsedRuleCategories"

    @EnvironmentObject var vpnService: VPNService
    @State private var activeTab: VPNManagerTab = .configs
    @State private var sortMode: SortMode = .ping
    @State private var editingServer: VPNServerConfig? = nil
    @State private var isEditingNew: Bool = false
    @State private var showAddSubSheet: Bool = false
    @State private var collapsedGroups: Set<String> = Set(UserDefaults.standard.stringArray(forKey: "vpn.collapsedConfigGroups") ?? [])
    @State private var isSelectingConfigs: Bool = false
    @State private var selectedConfigIDs: Set<String> = []
    @State private var pendingDeleteConfigIDs: Set<String> = []
    @State private var showDeleteConfigsAlert: Bool = false
    @State private var showConfigGroupSheet: Bool = false
    @State private var editingConfigGroupID: String? = nil
    @State private var configGroupDraftName: String = ""
    @State private var pendingMoveToNewGroupIDs: Set<String> = []

    // Add Subscription Sheet state
    @State private var subName: String = ""
    @State private var subURL: String = ""
    @State private var isAddingSub: Bool = false

    // Rules tab state
    @State private var selectedRuleScope: RuleScopeTab = .primary
    @State private var selectedRuleServerID: String? = nil
    @State private var selectedGroupID: String = VPNRoutingGroup.directGroupID
    @State private var showGroupEditorSheet: Bool = false
    @State private var editingGroupID: String? = nil
    @State private var groupDraftName: String = ""
    @State private var groupDraftColorHex: String = VPNRoutingGroup.presetColorHexes[1]
    @State private var showConflictDetails: Bool = false
    @State private var newRuleTarget: String = ""
    @State private var newRuleLabel: String = ""
    @State private var newRuleTag: String = ""
    @State private var newRuleTypeOverride: VPNRuleType? = nil
    @State private var ruleSearchText: String = ""
    @State private var selectedRuleCategory: String = "All"
    @State private var selectedRuleKindFilter: RuleKindFilter = .all
    @State private var collapsedRuleCategories: Set<String> = Set(UserDefaults.standard.stringArray(forKey: "vpn.collapsedRuleCategories") ?? [])
    @State private var duplicateRuleAlert: String? = nil
    @State private var duplicateExistingRule: VPNRule? = nil
    @State private var editingTagRule: VPNRule? = nil
    @State private var editingTagText: String = ""
    @FocusState private var isRuleInputFocused: Bool
    @State private var showSDRSheet: Bool = false
    @State private var sdrPops: [SDRPop] = []
    @State private var isLoadingSDR: Bool = false
    @State private var showResetNetworkAlert: Bool = false
    @State private var newKillSwitchTarget: String = ""
    #if STANDALONE_VPN
    @StateObject private var updateService = UpdateService()
    #endif
    @State private var isInstallingHelper: Bool = false

    var body: some View {
        let panelShape = RoundedRectangle(cornerRadius: 22, style: .continuous)

        ZStack {
            // Signature Overlay Notch frosted dark glass surface
            panelShape
                .fill(.ultraThinMaterial)
                .overlay(panelShape.fill(Color.black.opacity(0.72)))
                .overlay(
                    panelShape.stroke(
                        LinearGradient(
                            colors: [Color.white.opacity(0.18), Color.white.opacity(0.06)],
                            startPoint: .top,
                            endPoint: .bottom
                        ),
                        lineWidth: 1
                    )
                )

            if let serverToEdit = editingServer {
                let candidateParents = vpnService.store.servers.filter {
                    $0.id != serverToEdit.id && $0.proto != .systemVPN
                        && !vpnService.wouldCreateCycle(serverID: serverToEdit.id, upstream: .vpn(serverID: $0.id))
                }
                let assignableGroups = vpnService.store.routingGroups.filter { !$0.isDirect }
                ServerEditorView(
                    server: serverToEdit,
                    isNew: isEditingNew,
                    initialUpstream: vpnService.upstream(for: serverToEdit.id),
                    availableParents: candidateParents,
                    initialGroupID: vpnService.groupID(for: serverToEdit.id),
                    availableGroups: assignableGroups,
                    onCancel: { editingServer = nil },
                    onSave: { updated, chosenUpstream, chosenGroupID in
                        vpnService.saveServer(updated)
                        vpnService.setUpstream(chosenUpstream, for: updated.id)
                        vpnService.setServerGroup(chosenGroupID, for: updated.id)
                        editingServer = nil
                    },
                    onDelete: { toDelete in
                        vpnService.deleteServer(toDelete)
                        editingServer = nil
                    }
                )
                .transition(.opacity.combined(with: .scale(scale: 0.98)))
            } else {
                VStack(spacing: 12) {
                    // Notch-style Top Bar (traffic lights safe area + live status + pill tabs)
                    notchHeaderBar

                    Divider()
                        .overlay(Color.white.opacity(0.09))
                        .padding(.horizontal, 18)

                    if let msg = vpnService.feedbackMessage {
                        HStack(spacing: 6) {
                            Image(systemName: vpnService.feedbackIsError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                                .font(.system(size: 11))
                            Text(msg)
                                .font(.system(size: 11, weight: .semibold))
                                .lineLimit(1)
                            Spacer()
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(
                            Capsule().fill(vpnService.feedbackIsError ? Color.red.opacity(0.20) : Color.green.opacity(0.18))
                        )
                        .foregroundStyle(vpnService.feedbackIsError ? .red : .green)
                        .padding(.horizontal, 18)
                    }

                    // Active Tab Body
                    Group {
                        switch activeTab {
                        case .configs:
                            configsListView
                        case .rules:
                            rulesManagerView
                        case .settings:
                            settingsView
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)

                    // Compact Notch-style Bottom Action Pill
                    bottomActionPill
                }
                .padding(.top, 30) // room for transparent macOS traffic lights
                .padding(.bottom, 16)
            }
        }
        .frame(width: 560, height: 640)
        .clipShape(panelShape)
        .ignoresSafeArea(.container, edges: .top)
        .preferredColorScheme(.dark)
        .onAppear {
            vpnService.refresh()
        }
        #if STANDALONE_VPN
        .onReceive(NotificationCenter.default.publisher(for: Notification.Name("v2v.openUpdatesSettings"))) { _ in
            activeTab = .settings
            updateService.checkForUpdates(silentIfUpToDate: false)
        }
        #endif
        .onChange(of: collapsedGroups) { updated in
            UserDefaults.standard.set(Array(updated), forKey: Self.collapsedConfigGroupsKey)
        }
        .onChange(of: collapsedRuleCategories) { updated in
            UserDefaults.standard.set(Array(updated), forKey: Self.collapsedRuleCategoriesKey)
        }
        .sheet(isPresented: $showAddSubSheet) {
            addSubscriptionSheet
        }
        .sheet(isPresented: $showSDRSheet) {
            sdrPickerSheet
        }
        .alert(
            pendingDeleteConfigIDs.count == 1 ? "Delete Config?" : "Delete \(pendingDeleteConfigIDs.count) Configs?",
            isPresented: $showDeleteConfigsAlert
        ) {
            Button("Cancel", role: .cancel) {
                pendingDeleteConfigIDs.removeAll()
            }
            Button("Delete", role: .destructive) {
                let ids = pendingDeleteConfigIDs
                pendingDeleteConfigIDs.removeAll()
                vpnService.deleteServers(ids)
                selectedConfigIDs.subtract(ids)
                if vpnService.store.servers.isEmpty {
                    isSelectingConfigs = false
                }
            }
        } message: {
            Text(pendingDeleteConfigIDs.count == 1
                 ? "This removes the selected VPN server configuration from your list."
                 : "This removes \(pendingDeleteConfigIDs.count) selected VPN server configurations from your list. Active connected VPNs are skipped.")
        }
        .sheet(isPresented: $showGroupEditorSheet) {
            RoutingGroupEditorSheet(
                isEditing: editingGroupID != nil,
                name: $groupDraftName,
                colorHex: $groupDraftColorHex,
                onCancel: { showGroupEditorSheet = false },
                onSave: {
                    if let gid = editingGroupID {
                        vpnService.renameRoutingGroup(gid, name: groupDraftName, colorHex: groupDraftColorHex)
                    } else if let created = vpnService.createRoutingGroup(name: groupDraftName, colorHex: groupDraftColorHex) {
                        selectedGroupID = created.id
                    }
                    showGroupEditorSheet = false
                }
            )
        }
        .sheet(isPresented: $showConfigGroupSheet) {
            ConfigGroupEditorSheet(
                isEditing: editingConfigGroupID != nil,
                name: $configGroupDraftName,
                onCancel: {
                    pendingMoveToNewGroupIDs.removeAll()
                    showConfigGroupSheet = false
                },
                onSave: {
                    if let gid = editingConfigGroupID {
                        vpnService.renameConfigGroup(gid, name: configGroupDraftName)
                    } else if let created = vpnService.createConfigGroup(name: configGroupDraftName) {
                        if !pendingMoveToNewGroupIDs.isEmpty {
                            vpnService.moveServers(pendingMoveToNewGroupIDs, toConfigGroup: created.id)
                            selectedConfigIDs.subtract(pendingMoveToNewGroupIDs)
                            pendingMoveToNewGroupIDs.removeAll()
                        }
                    }
                    showConfigGroupSheet = false
                }
            )
        }
    }

    // MARK: - Notch-Style Header Bar

    private var notchHeaderBar: some View {
        VStack(spacing: 10) {
            // Live Tunnel Pill + Quick Actions
            HStack(spacing: 10) {
                HStack(spacing: 8) {
                    Circle()
                        .fill(vpnService.liveStatus.connected ? Color.green : Color.white.opacity(0.30))
                        .frame(width: 8, height: 8)
                        .shadow(color: vpnService.liveStatus.connected ? .green.opacity(0.7) : .clear, radius: 4)

                    Text(vpnService.liveStatus.connected ? vpnService.liveStatus.providerLabel : "VPN Disconnected")
                        .font(.system(size: 13, weight: .bold))
                        .foregroundStyle(.white)
                        .lineLimit(1)

                    if !vpnService.liveStatus.iface.isEmpty {
                        let v1ChipText: String = vpnService.liveStatus.primaryPublicIP.isEmpty
                            ? vpnService.liveStatus.iface
                            : "\(vpnService.liveStatus.iface) · \(vpnService.liveStatus.primaryPublicIP)"
                        Button {
                            let copyVal = vpnService.liveStatus.primaryPublicIP.isEmpty ? vpnService.liveStatus.iface : vpnService.liveStatus.primaryPublicIP
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(copyVal, forType: .string)
                            vpnService.setFeedback("Copied \(copyVal)")
                        } label: {
                            Text(v1ChipText)
                                .font(.system(size: 9.5, weight: .semibold, design: .monospaced))
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(Capsule().fill(Color.green.opacity(0.20)))
                                .foregroundStyle(.green)
                                .lineLimit(1)
                        }
                        .buttonStyle(.plain)
                        .help("Primary VPN interface & egress IP (click to copy)")
                    }

                    if vpnService.liveStatus.connected, !vpnService.connectionHealth.badgeText.isEmpty {
                        let hc: Color = {
                            switch vpnService.connectionHealth {
                            case .healthy(let ms): return ms < 250 ? .green : .yellow
                            case .checking, .restarting: return .orange
                            case .unhealthy: return .red
                            case .idle: return .white.opacity(0.4)
                            }
                        }()
                        Text(vpnService.connectionHealth.badgeText)
                            .font(.system(size: 10, weight: .bold, design: .monospaced))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Capsule().fill(hc.opacity(0.20)))
                            .foregroundStyle(hc)
                    }

                    if vpnService.liveStatus.secondaryConnected {
                        let v2Text: String = vpnService.liveStatus.secondaryTunnelIP.isEmpty
                            ? "+ \(vpnService.liveStatus.secondaryLabel)"
                            : "+ \(vpnService.liveStatus.secondaryLabel) · \(vpnService.liveStatus.secondaryTunnelIP)"
                        Button {
                            let copyVal = vpnService.liveStatus.secondaryTunnelIP.isEmpty ? vpnService.liveStatus.secondaryIface : vpnService.liveStatus.secondaryTunnelIP
                            guard !copyVal.isEmpty else { return }
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(copyVal, forType: .string)
                            vpnService.setFeedback("Copied V2 IP: \(copyVal)")
                        } label: {
                            Text(v2Text)
                                .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(Capsule().fill(Color.purple.opacity(0.24)))
                                .foregroundStyle(.purple)
                                .lineLimit(1)
                        }
                        .buttonStyle(.plain)
                        .help("VPN 2 (\(vpnService.liveStatus.secondaryIface)) tunnel IP (click to copy)")
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(
                    Capsule()
                        .fill(vpnService.liveStatus.connected ? Color.green.opacity(0.12) : Color.white.opacity(0.07))
                        .overlay(Capsule().stroke(Color.white.opacity(0.10), lineWidth: 1))
                )

                Spacer()

                // "+" Menu Pill (All V2BOX add/import options)
                Menu {
                    Button {
                        vpnService.importFromClipboard()
                    } label: {
                        Label("Import from clipboard", systemImage: "doc.on.clipboard")
                    }

                    Button {
                        vpnService.importJSONWithDialog()
                    } label: {
                        Label("Import config file (.json)", systemImage: "square.and.arrow.down")
                    }

                    Button {
                        subName = ""
                        subURL = ""
                        showAddSubSheet = true
                    } label: {
                        Label("Add Subscription", systemImage: "globe")
                    }

                    Button {
                        isEditingNew = true
                        editingServer = VPNServerConfig(proto: .vless, port: 443)
                    } label: {
                        Label("Add manual config", systemImage: "plus.circle")
                    }

                    Divider()

                    Button {
                        vpnService.updateAllSubscriptions()
                    } label: {
                        Label("Update all subscriptions", systemImage: "arrow.triangle.2.circlepath")
                    }

                    Button {
                        vpnService.importBypassRulesFromOCPanel()
                    } label: {
                        Label("Copy bypass rules from ocpanel", systemImage: "arrow.triangle.branch")
                    }
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "plus")
                            .font(.system(size: 11, weight: .bold))
                        Text("Add")
                            .font(.system(size: 11, weight: .bold))
                        Image(systemName: "chevron.down")
                            .font(.system(size: 8, weight: .bold))
                            .opacity(0.75)
                    }
                    .foregroundStyle(.white)
                    .padding(.horizontal, 11)
                    .padding(.vertical, 6)
                    .background(Capsule().fill(Color.white.opacity(0.14)))
                    .contentShape(Capsule())
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
            }
            .padding(.horizontal, 18)

            // Notch-Style Pill Tab Switcher
            HStack(spacing: 6) {
                ForEach(VPNManagerTab.allCases) { tab in
                    Button {
                        withAnimation(.easeInOut(duration: 0.16)) {
                            activeTab = tab
                        }
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: tab.icon)
                                .font(.system(size: 11, weight: .semibold))
                            Text(tab.rawValue)
                                .font(.system(size: 11, weight: .semibold))
                            #if STANDALONE_VPN
                            if tab == .settings && updateService.hasUpdateAvailable {
                                Circle()
                                    .fill(Color.cyan)
                                    .frame(width: 5.5, height: 5.5)
                            }
                            #endif
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(
                            Capsule()
                                .fill(activeTab == tab ? Color.white.opacity(0.18) : Color.clear)
                        )
                        .foregroundStyle(activeTab == tab ? .white : .white.opacity(0.55))
                    }
                    .buttonStyle(.plain)
                }

                Spacer()

                if activeTab == .configs {
                    Button {
                        sortMode = sortMode == .ping ? .name : .ping
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "arrow.up.arrow.down")
                                .font(.system(size: 9, weight: .bold))
                            Text(sortMode.rawValue)
                                .font(.system(size: 10, weight: .semibold))
                        }
                        .foregroundStyle(.white.opacity(0.75))
                        .padding(.horizontal, 9)
                        .padding(.vertical, 5)
                        .background(Capsule().fill(Color.white.opacity(0.08)))
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 18)
        }
    }

    // MARK: - Configs List (Notch Aesthetic + All V2BOX Features)

    private var configsListView: some View {
        ScrollView(.vertical, showsIndicators: false) {
            VStack(spacing: 10) {
                // 0. Active Connections & Upstream Chain Panel (Multi-VPN)
                if !vpnService.activeConnections.isEmpty {
                    activeConnectionsPanel
                }

                // 0.5 Multi-select / bulk delete / manual config group toolbar
                configsSelectionToolbar

                // 1. Local Configs Group (includes any ungrouped / orphaned configs)
                let knownGroupIDs: Set<String> = Set(vpnService.store.configGroups.map(\.id) + vpnService.store.subscriptions.map(\.id))
                let localServers = sorted(vpnService.store.servers.filter { $0.groupID == "local" || !knownGroupIDs.contains($0.groupID) })
                groupSection(
                    id: "local",
                    title: "Local",
                    count: localServers.count,
                    subtitle: localServers.isEmpty ? "Click + Add to paste or create a server" : "Manual & clipboard configs",
                    servers: localServers,
                    subscription: nil,
                    configGroup: nil
                )

                // 1.5 Custom Manual Config Groups
                ForEach(vpnService.store.configGroups) { cg in
                    let cgServers = sorted(vpnService.store.servers.filter { $0.groupID == cg.id })
                    groupSection(
                        id: cg.id,
                        title: cg.name,
                        count: cgServers.count,
                        subtitle: cgServers.isEmpty ? "Empty — move configs here" : "Custom group",
                        servers: cgServers,
                        subscription: nil,
                        configGroup: cg
                    )
                }

                // 2. Subscription Groups
                ForEach(vpnService.store.subscriptions) { sub in
                    let subServers = sorted(vpnService.store.servers.filter { $0.groupID == sub.id })
                    groupSection(
                        id: sub.id,
                        title: sub.name,
                        count: subServers.count,
                        subtitle: sub.lastUpdated.map { "Updated \($0.formatted(date: .abbreviated, time: .shortened))" } ?? sub.url,
                        servers: subServers,
                        subscription: sub,
                        configGroup: nil
                    )
                }

                // 3. System VPNs Group
                if !vpnService.systemVPNs.isEmpty {
                    groupSection(
                        id: "system",
                        title: "System VPNs",
                        count: vpnService.systemVPNs.count,
                        subtitle: "macOS NetworkExtension",
                        servers: vpnService.systemVPNs,
                        subscription: nil,
                        configGroup: nil
                    )
                }
            }
            .padding(.horizontal, 18)
            .padding(.bottom, 6)
        }
    }

    private var configsSelectionToolbar: some View {
        let allIDs: Set<String> = Set(vpnService.store.servers.map(\.id))
        let validSelected: Set<String> = selectedConfigIDs.intersection(allIDs)
        let allSelected: Bool = !allIDs.isEmpty && validSelected.count == allIDs.count

        return HStack(spacing: 8) {
            if isSelectingConfigs {
                Text("\(validSelected.count) selected")
                    .font(.system(size: 10.5, weight: .bold, design: .monospaced))
                    .foregroundStyle(.white.opacity(0.85))

                Button(allSelected ? "Clear All" : "Select All") {
                    if allSelected {
                        selectedConfigIDs.removeAll()
                    } else {
                        selectedConfigIDs = allIDs
                    }
                }
                .font(.system(size: 10, weight: .semibold))
                .padding(.horizontal, 8)
                .padding(.vertical, 3.5)
                .background(Capsule().fill(Color.white.opacity(0.09)))
                .foregroundStyle(.cyan)
                .buttonStyle(.plain)

                Spacer()

                Menu {
                    Button("Local") {
                        vpnService.moveServers(validSelected, toConfigGroup: "local")
                        selectedConfigIDs.removeAll()
                    }
                    if !vpnService.store.configGroups.isEmpty {
                        Divider()
                        ForEach(vpnService.store.configGroups) { cg in
                            Button(cg.name) {
                                vpnService.moveServers(validSelected, toConfigGroup: cg.id)
                                selectedConfigIDs.removeAll()
                            }
                        }
                    }
                    Divider()
                    Button("+ New Group…") {
                        editingConfigGroupID = nil
                        configGroupDraftName = ""
                        pendingMoveToNewGroupIDs = validSelected
                        showConfigGroupSheet = true
                    }
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "folder")
                            .font(.system(size: 9.5, weight: .bold))
                        Text("Move (\(validSelected.count))")
                            .font(.system(size: 10, weight: .bold))
                    }
                    .padding(.horizontal, 9)
                    .padding(.vertical, 4)
                    .background(Capsule().fill(validSelected.isEmpty ? Color.white.opacity(0.06) : Color.cyan.opacity(0.20)))
                    .foregroundStyle(validSelected.isEmpty ? Color.white.opacity(0.32) : .cyan)
                    .contentShape(Capsule())
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .disabled(validSelected.isEmpty)

                Button {
                    pendingDeleteConfigIDs = validSelected
                    showDeleteConfigsAlert = true
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "trash")
                            .font(.system(size: 9.5, weight: .bold))
                        Text("Delete (\(validSelected.count))")
                            .font(.system(size: 10, weight: .bold))
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4)
                    .background(Capsule().fill(validSelected.isEmpty ? Color.white.opacity(0.06) : Color.red.opacity(0.24)))
                    .foregroundStyle(validSelected.isEmpty ? Color.white.opacity(0.32) : .red)
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .disabled(validSelected.isEmpty)

                Button("Done") {
                    withAnimation(.easeInOut(duration: 0.14)) {
                        isSelectingConfigs = false
                        selectedConfigIDs.removeAll()
                    }
                }
                .font(.system(size: 10, weight: .bold))
                .padding(.horizontal, 9)
                .padding(.vertical, 4)
                .background(Capsule().fill(Color.white.opacity(0.11)))
                .foregroundStyle(.white)
                .buttonStyle(.plain)
            } else {
                Spacer()
                Button {
                    editingConfigGroupID = nil
                    configGroupDraftName = ""
                    pendingMoveToNewGroupIDs.removeAll()
                    showConfigGroupSheet = true
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "folder.badge.plus")
                            .font(.system(size: 10, weight: .semibold))
                        Text("Group")
                            .font(.system(size: 10, weight: .semibold))
                    }
                    .padding(.horizontal, 9)
                    .padding(.vertical, 4)
                    .background(Capsule().fill(Color.white.opacity(0.07)))
                    .foregroundStyle(.white.opacity(0.75))
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .help("Create a manual config group")

                if !vpnService.store.servers.isEmpty {
                    Button {
                        withAnimation(.easeInOut(duration: 0.14)) {
                            isSelectingConfigs = true
                            selectedConfigIDs.removeAll()
                        }
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "checkmark.circle")
                                .font(.system(size: 10, weight: .semibold))
                            Text("Select")
                                .font(.system(size: 10, weight: .semibold))
                        }
                        .padding(.horizontal, 9)
                        .padding(.vertical, 4)
                        .background(Capsule().fill(Color.white.opacity(0.07)))
                        .foregroundStyle(.white.opacity(0.75))
                        .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .help("Select multiple configs to move or delete")
                }
            }
        }
        .padding(.horizontal, 2)
    }

    private var activeConnectionsPanel: some View {
        let conns = vpnService.activeConnections.sorted { $0.slotIndex < $1.slotIndex }
        let multi = conns.count > 1

        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: "network")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(.green)
                Text(multi ? "Active Connections (\(conns.count))" : "Active Connection")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(.white.opacity(0.9))
                Spacer()
                if multi {
                    Button("Disconnect All") {
                        vpnService.disconnectAll()
                    }
                    .font(.system(size: 9.5, weight: .bold))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(Capsule().fill(Color.red.opacity(0.18)))
                    .foregroundStyle(.red)
                    .buttonStyle(.plain)
                    .disabled(vpnService.isBusy)
                }
            }
            .padding(.horizontal, 2)

            ForEach(conns) { conn in
                let assignedGroup = vpnService.routingGroup(for: conn.serverID)
                let gMembers = assignedGroup.map { vpnService.activeConnections(inGroup: $0.id) } ?? []
                let gOwner = assignedGroup.flatMap { vpnService.activeOwnerConnection(forGroup: $0.id) }
                let isGroupOwner = gOwner?.serverID == conn.serverID
                ActiveConnectionCardRow(
                    conn: conn,
                    upstreamLabel: vpnService.upstreamDisplayName(conn.upstream),
                    group: assignedGroup,
                    allVPNGroups: vpnService.store.routingGroups.filter { !$0.isDirect },
                    isSharedGroup: gMembers.count > 1,
                    isGroupOwner: isGroupOwner,
                    canSetDefault: multi && !conn.isDefault && conn.proto != .systemVPN,
                    isBusy: vpnService.isBusy,
                    onAssignGroup: { gid in vpnService.setServerGroup(gid, for: conn.serverID) },
                    onMakeGroupOwner: {
                        if let gid = assignedGroup?.id {
                            vpnService.setGroupActiveOwner(conn.serverID, for: gid)
                        }
                    },
                    onCreateGroup: {
                        editingGroupID = nil
                        groupDraftName = ""
                        groupDraftColorHex = VPNRoutingGroup.presetColorHexes[vpnService.store.routingGroups.count % VPNRoutingGroup.presetColorHexes.count]
                        showGroupEditorSheet = true
                    },
                    onSetDefault: { vpnService.setDefaultConnection(serverID: conn.serverID) },
                    onDisconnect: { vpnService.disconnectConnection(serverID: conn.serverID) }
                )
            }
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 13, style: .continuous).fill(Color.green.opacity(0.055)))
        .overlay(RoundedRectangle(cornerRadius: 13, style: .continuous).stroke(Color.green.opacity(0.22), lineWidth: 1))
    }

    @ViewBuilder
    private func groupSection(
        id: String,
        title: String,
        count: Int,
        subtitle: String,
        servers: [VPNServerConfig],
        subscription: VPNSubscription?,
        configGroup: VPNConfigGroup?
    ) -> some View {
        let isCollapsed = collapsedGroups.contains(id)

        VStack(spacing: 6) {
            VStack(spacing: 6) {
                HStack(spacing: 8) {
                    Button {
                        withAnimation(.easeInOut(duration: 0.16)) {
                            if isCollapsed { collapsedGroups.remove(id) } else { collapsedGroups.insert(id) }
                        }
                    } label: {
                        HStack(spacing: 8) {
                            Image(systemName: isCollapsed ? "chevron.right" : "chevron.down")
                                .font(.system(size: 10, weight: .bold))
                                .foregroundStyle(.white.opacity(0.55))
                                .frame(width: 12)

                            Text(title)
                                .font(.system(size: 12, weight: .bold))
                                .foregroundStyle(.white)

                            Text("\(count)")
                                .font(.system(size: 10, weight: .bold, design: .monospaced))
                                .padding(.horizontal, 6)
                                .padding(.vertical, 1)
                                .background(Capsule().fill(Color.white.opacity(0.10)))
                                .foregroundStyle(.white.opacity(0.7))

                            Text(subtitle)
                                .font(.system(size: 10))
                                .foregroundStyle(.white.opacity(0.4))
                                .lineLimit(1)

                            Spacer()
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)

                    if isSelectingConfigs && id != "system" && !servers.isEmpty {
                        let grpIDs: Set<String> = Set(servers.map(\.id))
                        let allInGrpSelected: Bool = grpIDs.isSubset(of: selectedConfigIDs)
                        Button(allInGrpSelected ? "None" : "All") {
                            if allInGrpSelected {
                                selectedConfigIDs.subtract(grpIDs)
                            } else {
                                selectedConfigIDs.formUnion(grpIDs)
                            }
                        }
                        .font(.system(size: 9.5, weight: .bold))
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2.5)
                        .background(Capsule().fill(Color.white.opacity(0.10)))
                        .foregroundStyle(allInGrpSelected ? Color.white.opacity(0.75) : .cyan)
                        .buttonStyle(.plain)
                    } else if let sub = subscription {
                        Button { vpnService.updateSubscription(sub) } label: {
                            Image(systemName: "arrow.triangle.2.circlepath")
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(.white.opacity(0.75))
                        }
                        .buttonStyle(.plain)
                        .help("Update subscription & refresh usage")

                        Button { vpnService.pingServers(in: sub.id) } label: {
                            Image(systemName: "speedometer")
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(.cyan)
                        }
                        .buttonStyle(.plain)
                        .help("Ping group")

                        Button { vpnService.deleteSubscription(sub) } label: {
                            Image(systemName: "trash")
                                .font(.system(size: 10))
                                .foregroundStyle(.red.opacity(0.75))
                        }
                        .buttonStyle(.plain)
                        .help("Delete subscription")
                    } else if let cg = configGroup {
                        if !servers.isEmpty {
                            Button { vpnService.pingServers(in: cg.id) } label: {
                                Image(systemName: "speedometer")
                                    .font(.system(size: 11, weight: .semibold))
                                    .foregroundStyle(.cyan)
                            }
                            .buttonStyle(.plain)
                            .help("Ping group")
                        }
                        Button {
                            editingConfigGroupID = cg.id
                            configGroupDraftName = cg.name
                            pendingMoveToNewGroupIDs.removeAll()
                            showConfigGroupSheet = true
                        } label: {
                            Image(systemName: "pencil")
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(.white.opacity(0.72))
                        }
                        .buttonStyle(.plain)
                        .help("Rename group")
                        Button {
                            vpnService.deleteConfigGroup(cg.id)
                        } label: {
                            Image(systemName: "trash")
                                .font(.system(size: 10))
                                .foregroundStyle(.red.opacity(0.75))
                        }
                        .buttonStyle(.plain)
                        .help("Remove group (configs move back to Local)")
                    } else if id == "local" && !servers.isEmpty {
                        Button { vpnService.pingServers(in: "local") } label: {
                            Image(systemName: "speedometer")
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(.cyan)
                        }
                        .buttonStyle(.plain)
                        .help("Ping local configs")
                    }
                }

                if let sub = subscription, sub.hasUsageInfo {
                    subscriptionUsageBar(sub)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(
                RoundedRectangle(cornerRadius: 11)
                    .fill(Color.white.opacity(0.06))
            )

            if !isCollapsed {
                ForEach(servers) { srv in
                    notchServerRow(srv)
                }
            }
        }
    }

    @ViewBuilder
    private func subscriptionUsageBar(_ sub: VPNSubscription) -> some View {
        let fraction = sub.usageFraction
        let barColor: Color = {
            if sub.isExpired { return .red }
            if let f = fraction {
                if f >= 0.90 { return .red }
                if f >= 0.75 { return .orange }
            }
            return .cyan
        }()

        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                if let total = sub.totalBytes, total > 0 {
                    Text("Used \(VPNSubscription.formatBytes(sub.usedBytes)) / \(VPNSubscription.formatBytes(total))")
                        .font(.system(size: 9.5, weight: .semibold, design: .monospaced))
                        .foregroundStyle(.white.opacity(0.78))
                } else {
                    Text("Used \(VPNSubscription.formatBytes(sub.usedBytes)) · Unlimited")
                        .font(.system(size: 9.5, weight: .semibold, design: .monospaced))
                        .foregroundStyle(.white.opacity(0.78))
                }

                Spacer()

                if let rem = sub.remainingBytes {
                    Text("\(VPNSubscription.formatBytes(rem)) left")
                        .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                        .foregroundStyle(barColor)
                }

                if let timeText = sub.remainingTimeText {
                    Text(timeText)
                        .font(.system(size: 9, weight: .bold, design: .monospaced))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1.5)
                        .background(Capsule().fill(sub.isExpired ? Color.red.opacity(0.22) : Color.white.opacity(0.09)))
                        .foregroundStyle(sub.isExpired ? .red : .white.opacity(0.75))
                }
            }

            if let f = fraction {
                GeometryReader { geo in
                    ZStack(alignment: .leading) {
                        Capsule()
                            .fill(Color.white.opacity(0.10))
                        Capsule()
                            .fill(barColor)
                            .frame(width: max(3, geo.size.width * CGFloat(f)))
                    }
                }
                .frame(height: 4)
            }
        }
        .padding(.top, 2)
    }

    private func notchServerRow(_ srv: VPNServerConfig) -> some View {
        let isSelected: Bool = vpnService.store.selectedServerID == srv.id
        let isChecked: Bool = isSelectingConfigs && selectedConfigIDs.contains(srv.id)
        let isConnected: Bool = vpnService.isServerConnected(srv)
        let pingVal: Int? = vpnService.pings[srv.id]
        let rowFill: Color = isChecked
            ? Color.red.opacity(0.10)
            : (isConnected ? Color.green.opacity(0.11) : (isSelected ? Color.white.opacity(0.11) : Color.white.opacity(0.04)))
        let rowStroke: Color = isChecked
            ? Color.red.opacity(0.45)
            : (isConnected ? Color.green.opacity(0.45) : (isSelected ? Color.white.opacity(0.22) : Color.white.opacity(0.06)))

        return HStack(spacing: 10) {
            if isSelectingConfigs && srv.proto != .systemVPN {
                Button {
                    toggleConfigSelection(srv.id)
                } label: {
                    Image(systemName: isChecked ? "checkmark.circle.fill" : "circle")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(isChecked ? Color.red : Color.white.opacity(0.35))
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
            }
            serverRowMainButton(srv, isSelected: isSelected, isConnected: isConnected, pingVal: pingVal)
            if srv.proto != .systemVPN && !isSelectingConfigs {
                serverRowActions(srv)
            }
        }
        .padding(.horizontal, 11)
        .padding(.vertical, 8)
        .background(
            RoundedRectangle(cornerRadius: 11)
                .fill(rowFill)
                .overlay(RoundedRectangle(cornerRadius: 11).stroke(rowStroke, lineWidth: 1))
        )
        .contextMenu {
            if srv.proto != .systemVPN {
                Button("Edit") {
                    isEditingNew = false
                    editingServer = srv
                }
                Button("Copy URI") {
                    let uri = VPNURIParser.exportURI(for: srv)
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(uri, forType: .string)
                    vpnService.setFeedback("Copied URI for \(srv.displayName)")
                }
                Menu("Move to Group") {
                    Button("Local") {
                        vpnService.moveServers([srv.id], toConfigGroup: "local")
                    }
                    if !vpnService.store.configGroups.isEmpty {
                        Divider()
                        ForEach(vpnService.store.configGroups) { cg in
                            Button(cg.name) {
                                vpnService.moveServers([srv.id], toConfigGroup: cg.id)
                            }
                        }
                    }
                    Divider()
                    Button("+ New Group…") {
                        editingConfigGroupID = nil
                        configGroupDraftName = ""
                        pendingMoveToNewGroupIDs = [srv.id]
                        showConfigGroupSheet = true
                    }
                }
                if vpnService.activeConnection(for: srv.id) == nil {
                    Divider()
                    Button("Delete", role: .destructive) {
                        pendingDeleteConfigIDs = [srv.id]
                        showDeleteConfigsAlert = true
                    }
                }
            }
        }
    }

    private func toggleConfigSelection(_ serverID: String) {
        if selectedConfigIDs.contains(serverID) {
            selectedConfigIDs.remove(serverID)
        } else {
            selectedConfigIDs.insert(serverID)
        }
    }

    private func serverRowMainButton(
        _ srv: VPNServerConfig,
        isSelected: Bool,
        isConnected: Bool,
        pingVal: Int?
    ) -> some View {
        let dotColor: Color = isConnected ? Color.green : (isSelected ? srv.proto.accentColor : Color.white.opacity(0.22))
        let protoFill: Color = srv.proto.accentColor.opacity(isSelected ? 0.30 : 0.16)
        let liveSlot: String? = vpnService.connectionSlotLabel(for: srv.id)
        let isDefaultLive: Bool = vpnService.activeConnection(for: srv.id)?.isDefault == true
        let slotColor: Color = isDefaultLive ? .green : .purple
        let subtitle: String = srv.proto == .systemVPN ? srv.extraArgs : srv.maskedEndpoint
        let viaParentName: String? = {
            guard srv.proto != .systemVPN, case .vpn(let pid) = vpnService.upstream(for: srv.id) else {
                return nil
            }
            return vpnService.allServers.first(where: { $0.id == pid })?.displayName ?? "VPN"
        }()

        return Button {
            if isSelectingConfigs && srv.proto != .systemVPN {
                toggleConfigSelection(srv.id)
            } else {
                vpnService.selectServer(srv)
            }
        } label: {
            HStack(spacing: 10) {
                Circle()
                    .fill(dotColor)
                    .frame(width: 7, height: 7)
                    .shadow(color: isConnected ? Color.green.opacity(0.7) : .clear, radius: 4)

                Text(srv.proto.shortLabel)
                    .font(.system(size: 9, weight: .bold, design: .monospaced))
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .background(Capsule().fill(protoFill))
                    .foregroundStyle(srv.proto.accentColor)
                    .frame(width: 48)

                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 5) {
                        Text(srv.displayName)
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(.white)
                            .lineLimit(1)
                        if let liveSlot {
                            Text(liveSlot)
                                .font(.system(size: 8.5, weight: .bold, design: .monospaced))
                                .padding(.horizontal, 5)
                                .padding(.vertical, 1)
                                .background(Capsule().fill(slotColor.opacity(0.25)))
                                .foregroundStyle(slotColor)
                        }
                        if srv.proto != .systemVPN, let grp = vpnService.routingGroup(for: srv.id) {
                            Text(grp.name)
                                .font(.system(size: 8, weight: .semibold))
                                .padding(.horizontal, 5)
                                .padding(.vertical, 1)
                                .background(Capsule().fill(grp.accentColor.opacity(0.16)))
                                .foregroundStyle(grp.accentColor.opacity(0.95))
                                .lineLimit(1)
                        }
                    }
                    HStack(spacing: 6) {
                        Text(subtitle)
                            .font(.system(size: 10, design: .monospaced))
                            .foregroundStyle(.white.opacity(0.45))
                            .lineLimit(1)
                        if let viaParentName {
                            Text("via \(viaParentName)")
                                .font(.system(size: 8.5, weight: .semibold))
                                .padding(.horizontal, 5)
                                .padding(.vertical, 0.5)
                                .background(Capsule().fill(Color.orange.opacity(0.18)))
                                .foregroundStyle(.orange)
                                .lineLimit(1)
                        }
                    }
                }

                Spacer()

                if let ms = pingVal {
                    let pColor: Color = pingColor(ms)
                    Text(ms < 0 ? "err" : "\(ms)ms")
                        .font(.system(size: 10, weight: .bold, design: .monospaced))
                        .monospacedDigit()
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Capsule().fill(pColor.opacity(0.20)))
                        .foregroundStyle(pColor)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func serverRowActions(_ srv: VPNServerConfig) -> some View {
        let liveConn: VPNLiveConnection? = vpnService.activeConnection(for: srv.id)
        let isNonDefaultConnected: Bool = (liveConn != nil && liveConn?.isDefault == false)
        let showAddChainMenu: Bool = vpnService.liveStatus.connected && liveConn == nil

        return HStack(spacing: 5) {
            if let liveConn, isNonDefaultConnected {
                Button {
                    vpnService.disconnectConnection(serverID: srv.id)
                } label: {
                    Text("\(liveConn.slotLabel) ON")
                        .font(.system(size: 9, weight: .bold, design: .monospaced))
                        .padding(.horizontal, 7)
                        .padding(.vertical, 4)
                        .background(Capsule().fill(Color.purple.opacity(0.35)))
                        .foregroundStyle(.purple)
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .disabled(vpnService.isBusy)
                .help("Disconnect \(liveConn.slotLabel) \(srv.displayName)")
            } else if showAddChainMenu {
                serverViaChainMenu(srv)
            }

            Button {
                isEditingNew = false
                editingServer = srv
            } label: {
                Image(systemName: "pencil")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.75))
                    .frame(width: 24, height: 24)
                    .background(Circle().fill(Color.white.opacity(0.09)))
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .help("Edit server")

            Button {
                let uri = VPNURIParser.exportURI(for: srv)
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(uri, forType: .string)
                vpnService.setFeedback("Copied URI for \(srv.displayName)")
            } label: {
                Image(systemName: "doc.on.doc")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.75))
                    .frame(width: 24, height: 24)
                    .background(Circle().fill(Color.white.opacity(0.09)))
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .help("Copy URI")

            Button {
                pendingDeleteConfigIDs = [srv.id]
                showDeleteConfigsAlert = true
            } label: {
                Image(systemName: "trash")
                    .font(.system(size: 9.5, weight: .semibold))
                    .foregroundStyle(.red.opacity(0.88))
                    .frame(width: 24, height: 24)
                    .background(Circle().fill(Color.red.opacity(0.14)))
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .disabled(liveConn != nil)
            .opacity(liveConn != nil ? 0.35 : 1.0)
            .help(liveConn != nil ? "Disconnect before deleting" : "Delete server")
        }
    }

    private func serverViaChainMenu(_ srv: VPNServerConfig) -> some View {
        let liveParents: [VPNLiveConnection] = vpnService.availableLiveParents(for: srv.id)

        return Menu {
            Button {
                vpnService.connectAdditionalServer(srv, upstream: .systemNetwork)
            } label: {
                Label("Connect via System Network", systemImage: "wifi")
            }
            if !liveParents.isEmpty {
                Divider()
                Text("Chain through active VPN")
                ForEach(liveParents) { parent in
                    Button {
                        vpnService.connectAdditionalServer(srv, upstream: .vpn(serverID: parent.serverID))
                    } label: {
                        Label("Via \(parent.slotLabel) · \(parent.serverName)", systemImage: "arrow.triangle.branch")
                    }
                }
            }
        } label: {
            HStack(spacing: 3) {
                Image(systemName: "plus")
                    .font(.system(size: 8.5, weight: .bold))
                Text("Via")
                    .font(.system(size: 9, weight: .bold, design: .monospaced))
            }
            .padding(.horizontal, 7)
            .padding(.vertical, 4)
            .background(Capsule().fill(Color.purple.opacity(0.20)))
            .foregroundStyle(.purple)
            .contentShape(Capsule())
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .disabled(vpnService.isBusy)
        .help("Connect simultaneously via System Network or chained through another connected VPN")
    }

    // MARK: - Rules Screen (Redesigned: Pattern Rules, Search, Grouped Collapsible Categories & Live Reload)

    private var effectiveNewRuleType: VPNRuleType {
        if let override = newRuleTypeOverride { return override }
        let trimmed = newRuleTarget.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return .domain }
        return VPNService.detectRuleType(for: trimmed)
    }

    private var livePatternPreview: String? {
        let trimmed = newRuleTarget.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, effectiveNewRuleType == .pattern else { return nil }
        return SingBoxDomainMatcher.compile(target: trimmed, type: .pattern)?.humanDescription
    }

    private var activeGroup: VPNRoutingGroup? {
        if let found = vpnService.store.routingGroups.first(where: { $0.id == selectedGroupID }) {
            return found
        }
        return vpnService.store.routingGroups.first
    }

    private var currentScopeRules: [VPNRule] {
        activeGroup?.rules ?? []
    }

    private var ruleCategories: [(name: String, count: Int)] {
        let rules = currentScopeRules
        var counts: [String: Int] = [:]
        for r in rules {
            counts[r.resolvedCategory, default: 0] += 1
        }
        // Sort user/compact categories first, large bulk IP groups (like Dota 2 / Steam) last
        let sorted = counts.keys.sorted { a, b in
            let aBulk = (a == "Dota 2 / Steam")
            let bBulk = (b == "Dota 2 / Steam")
            if aBulk != bBulk { return !aBulk }
            let ca = counts[a] ?? 0
            let cb = counts[b] ?? 0
            if ca != cb { return ca > cb }
            return a.localizedCaseInsensitiveCompare(b) == .orderedAscending
        }
        return [("All", rules.count)] + sorted.map { ($0, counts[$0] ?? 0) }
    }

    /// Returns a broader enabled Bypass domain suffix (e.g. `*.ir`) overridden by a more-specific VPN 2 rule.
    private func overriddenBypassTarget(for secondaryRule: VPNRule) -> String? {
        guard secondaryRule.enabled, vpnService.store.mode == .vpnDefault else { return nil }
        guard case .suffix(let sub) = SingBoxDomainMatcher.compile(target: secondaryRule.target, type: secondaryRule.type) else {
            return nil
        }
        var bestMatch: String? = nil
        for other in vpnService.store.bypassRules where other.enabled {
            guard other.resolvedTarget(for: .vpnDefault) == .direct else { continue }
            guard case .suffix(let base) = SingBoxDomainMatcher.compile(target: other.target, type: other.type) else {
                continue
            }
            if sub.count > base.count && sub.hasSuffix(".\(base)") {
                if bestMatch == nil || base.count > (bestMatch?.count ?? 0) {
                    bestMatch = base
                }
            }
        }
        return bestMatch.map { "*.\($0)" }
    }

    private var filteredRules: [VPNRule] {
        let q = ruleSearchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return currentScopeRules.filter { rule in
            if selectedRuleCategory != "All" && rule.resolvedCategory != selectedRuleCategory {
                return false
            }
            switch selectedRuleKindFilter {
            case .all: break
            case .domain: if rule.type != .domain { return false }
            case .pattern: if rule.type != .pattern { return false }
            case .ipCidr: if rule.type != .ipCidr { return false }
            case .service: if rule.type != .service { return false }
            case .enabled: if !rule.enabled { return false }
            case .disabled: if rule.enabled { return false }
            }
            if !q.isEmpty {
                let hay = "\(rule.target) \(rule.label) \(rule.resolvedCategory) \(rule.type.label)".lowercased()
                if !hay.contains(q) { return false }
            }
            return true
        }
    }

    private var groupedFilteredRules: [(category: String, rules: [VPNRule])] {
        var map: [String: [VPNRule]] = [:]
        for r in filteredRules {
            map[r.resolvedCategory, default: []].append(r)
        }
        let orderedKeys = map.keys.sorted { a, b in
            let aBulk = (a == "Dota 2 / Steam")
            let bBulk = (b == "Dota 2 / Steam")
            if aBulk != bBulk { return !aBulk }
            return a.localizedCaseInsensitiveCompare(b) == .orderedAscending
        }
        return orderedKeys.map { ($0, map[$0] ?? []) }
    }

    private var rulesManagerView: some View {
        let groups: [VPNRoutingGroup] = vpnService.store.routingGroups
        let currentGroup: VPNRoutingGroup = activeGroup ?? .makeDirectGroup()
        let isDirectGroup: Bool = currentGroup.isDirect
        let allRules: [VPNRule] = currentGroup.rules
        let visibleRules: [VPNRule] = filteredRules
        let shouldGroup: Bool = selectedRuleCategory == "All"
            && ruleSearchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let needsApply: Bool = vpnService.hasPendingRuleChanges && vpnService.liveStatus.connected
        let conflicts: [VPNRoutingConflict] = vpnService.detectRoutingConflicts()
        let defaultGroupID: String = vpnService.effectiveDefaultRouteGroupID
        let defaultGroupName: String = vpnService.routingGroup(id: defaultGroupID)?.name ?? "Default"

        return VStack(alignment: .leading, spacing: 9) {
            // 1. Global Default Network Selector ("All unmatched traffic → which group / Direct?") — stays pinned
            GlobalDefaultRouteCard(
                groups: groups,
                defaultGroupID: defaultGroupID,
                ownerLabel: { gid in
                    if gid == VPNRoutingGroup.directGroupID { return "System Network" }
                    if let owner = vpnService.activeOwnerConnection(forGroup: gid) {
                        return "\(owner.slotLabel) · \(owner.serverName)"
                    }
                    return "Offline"
                },
                isLive: { gid in
                    gid == VPNRoutingGroup.directGroupID || vpnService.activeOwnerConnection(forGroup: gid) != nil
                },
                onSelectDefault: { gid in
                    vpnService.setDefaultRouteGroup(gid)
                },
                needsApply: needsApply,
                isRefreshing: vpnService.isRefreshingBypass,
                onApply: { vpnService.refreshBypassAndIPs() }
            )

            // Everything below scrolls cleanly together so expanding Routing Check never hides the rules list
            ScrollView(.vertical, showsIndicators: false) {
                VStack(alignment: .leading, spacing: 9) {
                    // 2. Real-Time Conflict Banner (shown only when conflicts/overlaps/shared groups exist)
                    if !conflicts.isEmpty {
                        RoutingConflictBanner(
                            conflicts: conflicts,
                            isExpanded: $showConflictDetails,
                            onJumpToConflict: { conflict in
                                guard let gid = conflict.groupID else { return }
                                withAnimation(.easeInOut(duration: 0.14)) {
                                    selectedGroupID = gid
                                    selectedRuleCategory = "All"
                                    if let rid = conflict.ruleID,
                                       let rule = vpnService.routingGroup(id: gid)?.rules.first(where: { $0.id == rid }) {
                                        ruleSearchText = rule.target
                                    }
                                }
                            }
                        )
                    }

                    // 3. Scrollable Routing Group Tabs + [+ Group] + Overflow Menu
                    HStack(spacing: 6) {
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 4) {
                                ForEach(groups) { grp in
                                    groupTabPill(grp, isSelected: grp.id == currentGroup.id)
                                }
                                Button {
                                    editingGroupID = nil
                                    groupDraftName = ""
                                    groupDraftColorHex = VPNRoutingGroup.presetColorHexes[groups.count % VPNRoutingGroup.presetColorHexes.count]
                                    showGroupEditorSheet = true
                                } label: {
                                    HStack(spacing: 3) {
                                        Image(systemName: "plus")
                                            .font(.system(size: 8.5, weight: .bold))
                                        Text("Group")
                                            .font(.system(size: 10, weight: .semibold))
                                    }
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 5)
                                    .background(Capsule().fill(Color.white.opacity(0.08)))
                                    .foregroundStyle(.white.opacity(0.8))
                                    .contentShape(Capsule())
                                }
                                .buttonStyle(.plain)
                                .help("Create a new Routing Group (e.g. Uni, Work, Gaming)")
                            }
                            .padding(3)
                        }
                        .background(Capsule().fill(Color.white.opacity(0.05)))
                        .overlay(Capsule().stroke(Color.white.opacity(0.07), lineWidth: 1))

                        Menu {
                            Button("Enable Visible (\(visibleRules.count))") {
                                vpnService.setGroupRulesEnabled(visibleRules, inGroup: currentGroup.id, enabled: true)
                            }
                            Button("Disable Visible (\(visibleRules.count))") {
                                vpnService.setGroupRulesEnabled(visibleRules, inGroup: currentGroup.id, enabled: false)
                            }
                            if shouldGroup {
                                Divider()
                                Button("Collapse All Categories") {
                                    collapsedRuleCategories = Set(groupedFilteredRules.map(\.category))
                                }
                                Button("Expand All Categories") {
                                    collapsedRuleCategories.removeAll()
                                }
                            }
                            Divider()
                            Button("Export Backup JSON…") { vpnService.exportJSONWithDialog() }
                            Button("Import Backup JSON…") { vpnService.importJSONWithDialog() }
                            Divider()
                            Button("Delete Disabled", role: .destructive) {
                                let disabled = allRules.filter { !$0.enabled }
                                vpnService.deleteGroupRules(disabled, inGroup: currentGroup.id)
                            }
                            Button("Delete Visible (\(visibleRules.count))", role: .destructive) {
                                vpnService.deleteGroupRules(visibleRules, inGroup: currentGroup.id)
                            }
                        } label: {
                            Image(systemName: "ellipsis")
                                .font(.system(size: 11, weight: .bold))
                                .foregroundStyle(.white.opacity(0.75))
                                .frame(width: 26, height: 26)
                                .background(Circle().fill(Color.white.opacity(0.07)))
                                .overlay(Circle().stroke(Color.white.opacity(0.07), lineWidth: 1))
                                .contentShape(Circle())
                        }
                        .menuStyle(.borderlessButton)
                        .menuIndicator(.hidden)
                        .fixedSize()
                        .help("Bulk actions & JSON backup")
                    }
                    .padding(.horizontal, 18)

                    // 4. Selected Group Header Card (owner, standby, offline fallback, assign VPN, rename/delete)
                    groupSummaryCard(currentGroup, defaultGroupName: defaultGroupName)

                    // 5. Smart Add URL / Pattern / IP Bar (adds into the selected group)
                    smartAddRuleBar(isSecondaryScope: !isDirectGroup)

                    // 6. Compact Filter Toolbar
                    if !allRules.isEmpty {
                        ruleFilterToolbar(allCount: allRules.count)
                    }

                    // 7. Rules List / Empty State
                    if allRules.isEmpty {
                        rulesEmptyState(isSecondaryScope: !isDirectGroup)
                            .frame(minHeight: 160)
                    } else if visibleRules.isEmpty {
                        VStack(spacing: 8) {
                            Image(systemName: "magnifyingglass")
                                .font(.system(size: 16, weight: .semibold))
                                .foregroundStyle(.white.opacity(0.38))
                            Text("No matching rules in \(currentGroup.name)")
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(.white.opacity(0.72))
                            Button("Clear Filters") {
                                withAnimation(.easeOut(duration: 0.14)) {
                                    selectedRuleCategory = "All"
                                    selectedRuleKindFilter = .all
                                    ruleSearchText = ""
                                }
                            }
                            .font(.system(size: 10.5, weight: .bold))
                            .padding(.horizontal, 12)
                            .padding(.vertical, 5)
                            .background(Capsule().fill(Color.cyan.opacity(0.18)))
                            .foregroundStyle(.cyan)
                            .buttonStyle(.plain)
                        }
                        .frame(maxWidth: .infinity, minHeight: 140)
                    } else {
                        LazyVStack(spacing: shouldGroup ? 10 : 5) {
                            if shouldGroup {
                                ForEach(groupedFilteredRules, id: \.category) { cat in
                                    ruleCategoryGroupView(category: cat.category, rules: cat.rules)
                                }
                            } else {
                                ForEach(visibleRules) { rule in
                                    makeRuleRow(rule, isSecondaryScope: !isDirectGroup, showCategoryPill: selectedRuleCategory == "All")
                                }
                            }
                        }
                        .padding(.horizontal, 18)
                        .padding(.bottom, 8)
                    }
                }
            }
        }
        .sheet(item: $editingTagRule) { rule in
            editTagSheet(for: rule)
        }
    }

    private func groupTabPill(_ grp: VPNRoutingGroup, isSelected: Bool) -> some View {
        let accent: Color = grp.accentColor
        let liveOwner: VPNLiveConnection? = grp.isDirect ? nil : vpnService.activeOwnerConnection(forGroup: grp.id)
        let dotColor: Color = grp.isDirect ? .green : (liveOwner != nil ? .green : Color.white.opacity(0.28))
        let bg: Color = isSelected ? accent.opacity(0.24) : .clear
        let stroke: Color = isSelected ? accent.opacity(0.55) : .clear
        let fg: Color = isSelected ? accent : Color.white.opacity(0.72)

        return Button {
            withAnimation(.easeInOut(duration: 0.14)) {
                selectedGroupID = grp.id
                selectedRuleCategory = "All"
            }
        } label: {
            HStack(spacing: 4.5) {
                Circle()
                    .fill(dotColor)
                    .frame(width: 5.5, height: 5.5)
                Text(grp.name)
                    .font(.system(size: 10.5, weight: .semibold))
                    .lineLimit(1)
                Text("\(grp.rules.count)")
                    .font(.system(size: 9, weight: .bold, design: .monospaced))
                    .padding(.horizontal, 4.5)
                    .padding(.vertical, 1)
                    .background(Capsule().fill(Color.white.opacity(isSelected ? 0.22 : 0.08)))
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 5)
            .background(Capsule().fill(bg))
            .overlay(Capsule().stroke(stroke, lineWidth: 1))
            .foregroundStyle(fg)
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
    }

    private func groupSummaryCard(_ grp: VPNRoutingGroup, defaultGroupName: String) -> some View {
        let accent: Color = grp.accentColor
        let owner: VPNLiveConnection? = grp.isDirect ? nil : vpnService.activeOwnerConnection(forGroup: grp.id)
        let assignedServers: [VPNServerConfig] = grp.isDirect
            ? []
            : vpnService.store.servers.filter { $0.proto != .systemVPN && vpnService.groupID(for: $0.id) == grp.id }
        let liveMembers: [VPNLiveConnection] = grp.isDirect ? [] : vpnService.activeConnections(inGroup: grp.id)

        let statusText: String = {
            if grp.isDirect { return "Bypasses all VPNs → Original System Network" }
            if let owner {
                let extra = liveMembers.count > 1 ? " (+\(liveMembers.count - 1) standby)" : ""
                return "Live via \(owner.slotLabel) · \(owner.serverName)\(extra)"
            }
            return "Offline → falls back to \(defaultGroupName)"
        }()
        let statusColor: Color = grp.isDirect ? .green : (owner != nil ? .green : .orange)

        return HStack(spacing: 8) {
            Circle()
                .fill(statusColor)
                .frame(width: 7, height: 7)
            VStack(alignment: .leading, spacing: 1.5) {
                Text(grp.name)
                    .font(.system(size: 11.5, weight: .bold))
                    .foregroundStyle(.white)
                Text(statusText)
                    .font(.system(size: 9.5, weight: .medium))
                    .foregroundStyle(statusColor.opacity(0.9))
                    .lineLimit(1)
            }
            Spacer(minLength: 4)

            if !grp.isDirect {
                Menu {
                    Text("Assign server to \(grp.name)")
                    ForEach(vpnService.store.servers.filter { $0.proto != .systemVPN }) { srv in
                        let inGrp = assignedServers.contains(where: { $0.id == srv.id })
                        Button {
                            vpnService.setServerGroup(grp.id, for: srv.id)
                        } label: {
                            Label(srv.displayName, systemImage: inGrp ? "checkmark.circle.fill" : "circle")
                        }
                    }
                } label: {
                    HStack(spacing: 3) {
                        Image(systemName: "server.rack")
                            .font(.system(size: 9, weight: .semibold))
                        Text(assignedServers.isEmpty ? "Assign VPN" : "\(assignedServers.count) VPN")
                            .font(.system(size: 9.5, weight: .bold))
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(Capsule().fill(accent.opacity(0.18)))
                    .foregroundStyle(accent)
                    .contentShape(Capsule())
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()

                Button {
                    editingGroupID = grp.id
                    groupDraftName = grp.name
                    groupDraftColorHex = grp.colorHex
                    showGroupEditorSheet = true
                } label: {
                    Image(systemName: "pencil")
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.7))
                        .frame(width: 22, height: 22)
                        .background(Circle().fill(Color.white.opacity(0.08)))
                }
                .buttonStyle(.plain)
                .help("Rename or recolor group")

                if !grp.isBuiltIn {
                    Button {
                        let deletingID = grp.id
                        selectedGroupID = VPNRoutingGroup.directGroupID
                        vpnService.deleteRoutingGroup(deletingID)
                    } label: {
                        Image(systemName: "trash")
                            .font(.system(size: 9.5))
                            .foregroundStyle(.red.opacity(0.85))
                            .frame(width: 22, height: 22)
                            .background(Circle().fill(Color.red.opacity(0.13)))
                    }
                    .buttonStyle(.plain)
                    .help("Delete group (servers move to General VPN)")
                }
            }
        }
        .padding(.horizontal, 11)
        .padding(.vertical, 8)
        .background(RoundedRectangle(cornerRadius: 11, style: .continuous).fill(accent.opacity(0.07)))
        .overlay(RoundedRectangle(cornerRadius: 11, style: .continuous).stroke(accent.opacity(0.24), lineWidth: 1))
        .padding(.horizontal, 18)
    }

    private func applyLivePill(needsApply: Bool) -> some View {
        let bg: Color = needsApply
            ? Color.orange.opacity(0.24)
            : Color.white.opacity(vpnService.isRefreshingBypass ? 0.05 : 0.075)
        let stroke: Color = needsApply ? Color.orange.opacity(0.60) : Color.white.opacity(0.08)
        let fg: Color = needsApply ? .orange : (vpnService.isRefreshingBypass ? .white.opacity(0.45) : .white.opacity(0.82))
        let icon: String = vpnService.isRefreshingBypass ? "arrow.clockwise" : (needsApply ? "bolt.fill" : "arrow.clockwise")
        let label: String = vpnService.isRefreshingBypass ? "Applying…" : (needsApply ? "Apply Live" : "Refresh")

        return Button {
            vpnService.refreshBypassAndIPs()
        } label: {
            HStack(spacing: 4.5) {
                Image(systemName: icon)
                    .font(.system(size: 10, weight: .bold))
                Text(label)
                    .font(.system(size: 10.5, weight: .semibold))
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 5.5)
            .background(Capsule().fill(bg))
            .overlay(Capsule().stroke(stroke, lineWidth: 1))
            .foregroundStyle(fg)
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .disabled(vpnService.isRefreshingBypass)
        .help(needsApply ? "Reload live VPN tunnel with your latest rule changes" : "Flush DNS cache and refresh domain IP resolutions")
    }

    private func smartAddRuleBar(isSecondaryScope: Bool) -> some View {
        let accent: Color = isSecondaryScope ? .purple : .cyan
        let inputEmpty: Bool = newRuleTarget.trimmingCharacters(in: .whitespaces).isEmpty
        let strokeColor: Color = {
            if duplicateRuleAlert != nil { return Color.orange.opacity(0.75) }
            if isRuleInputFocused { return accent.opacity(0.65) }
            return isSecondaryScope ? Color.purple.opacity(0.28) : Color.white.opacity(0.11)
        }()
        let groupName: String = activeGroup?.name ?? "Group"
        let placeholder: String = "Add domain, pattern (*.ir), or IP to \(groupName)"
        let typeBg: Color = effectiveNewRuleType.accentColor.opacity(0.20)
        let addBtnBg: Color = inputEmpty ? Color.white.opacity(0.08) : accent.opacity(0.88)
        let addBtnFg: Color = inputEmpty ? Color.white.opacity(0.35) : Color.black

        return VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 6) {
                Menu {
                    Button("Auto-detect") { newRuleTypeOverride = nil }
                    Divider()
                    ForEach(VPNRuleType.allCases) { t in
                        Button(t.label) { newRuleTypeOverride = t }
                    }
                } label: {
                    HStack(spacing: 3) {
                        Text(effectiveNewRuleType.shortLabel)
                            .font(.system(size: 9, weight: .bold, design: .monospaced))
                        Image(systemName: "chevron.down")
                            .font(.system(size: 6.5, weight: .bold))
                            .opacity(0.75)
                    }
                    .padding(.horizontal, 7.5)
                    .padding(.vertical, 4.5)
                    .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(typeBg))
                    .foregroundStyle(effectiveNewRuleType.accentColor)
                    .contentShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .help(newRuleTypeOverride == nil ? "Auto-detected rule type (click to override)" : "Manual rule type override")

                TextField(placeholder, text: $newRuleTarget)
                    .textFieldStyle(.plain)
                    .font(.system(size: 11.5))
                    .focused($isRuleInputFocused)
                    .onSubmit { submitNewRule() }
                    .onChange(of: newRuleTarget) { _ in
                        if duplicateRuleAlert != nil {
                            duplicateRuleAlert = nil
                            duplicateExistingRule = nil
                        }
                    }

                if !newRuleTarget.isEmpty {
                    Button {
                        newRuleTarget = ""
                        duplicateRuleAlert = nil
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 11))
                            .foregroundStyle(.white.opacity(0.35))
                    }
                    .buttonStyle(.plain)
                }

                Divider()
                    .frame(height: 15)
                    .overlay(Color.white.opacity(0.11))

                TextField("Tag", text: $newRuleTag)
                    .textFieldStyle(.plain)
                    .font(.system(size: 10.5))
                    .frame(width: 58)
                    .onSubmit { submitNewRule() }

                Button {
                    submitNewRule()
                } label: {
                    HStack(spacing: 3) {
                        Image(systemName: "plus")
                            .font(.system(size: 9.5, weight: .heavy))
                        Text("Add")
                            .font(.system(size: 10.5, weight: .bold))
                    }
                    .padding(.horizontal, 9.5)
                    .padding(.vertical, 4.5)
                    .background(Capsule().fill(addBtnBg))
                    .foregroundStyle(addBtnFg)
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .disabled(inputEmpty)
                .help(isSecondaryScope ? "Add URL to VPN 2 (Return)" : "Add rule to VPN 1 (Return)")
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .background(RoundedRectangle(cornerRadius: 11, style: .continuous).fill(Color.black.opacity(0.46)))
            .overlay(RoundedRectangle(cornerRadius: 11, style: .continuous).stroke(strokeColor, lineWidth: isRuleInputFocused ? 1.2 : 1))
            .animation(.easeOut(duration: 0.14), value: isRuleInputFocused)

            if let dupMsg = duplicateRuleAlert {
                HStack(spacing: 6) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 9.5))
                        .foregroundStyle(.orange)
                    Text(dupMsg)
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.orange)
                        .lineLimit(1)
                    Spacer()
                    Button("Dismiss") {
                        duplicateRuleAlert = nil
                        duplicateExistingRule = nil
                    }
                    .font(.system(size: 9.5, weight: .bold))
                    .foregroundStyle(.white.opacity(0.65))
                    .buttonStyle(.plain)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 4.5)
                .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.orange.opacity(0.14)))
            } else if let preview = livePatternPreview {
                HStack(spacing: 5) {
                    Image(systemName: "wand.and.stars")
                        .font(.system(size: 9.5))
                        .foregroundStyle(.purple)
                    Text(preview)
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(.purple.opacity(0.92))
                }
                .padding(.horizontal, 4)
            }
        }
        .padding(.horizontal, 18)
    }

    private func ruleFilterToolbar(allCount: Int) -> some View {
        let kindActive: Bool = selectedRuleKindFilter != .all
        let kindBg: Color = kindActive ? Color.cyan.opacity(0.18) : Color.white.opacity(0.055)
        let kindFg: Color = kindActive ? .cyan : .white.opacity(0.72)
        let kindStroke: Color = kindActive ? Color.cyan.opacity(0.40) : Color.white.opacity(0.07)

        return VStack(spacing: 6) {
            HStack(spacing: 6) {
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.38))
                    TextField("Filter \(allCount) items…", text: $ruleSearchText)
                        .textFieldStyle(.plain)
                        .font(.system(size: 11))
                    if !ruleSearchText.isEmpty {
                        Button {
                            ruleSearchText = ""
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.system(size: 10.5))
                                .foregroundStyle(.white.opacity(0.40))
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 9)
                .padding(.vertical, 5)
                .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.white.opacity(0.055)))
                .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).stroke(Color.white.opacity(0.06), lineWidth: 1))

                Menu {
                    ForEach(RuleKindFilter.allCases) { f in
                        Button {
                            selectedRuleKindFilter = f
                        } label: {
                            HStack {
                                Text(f.rawValue)
                                if selectedRuleKindFilter == f {
                                    Image(systemName: "checkmark")
                                }
                            }
                        }
                    }
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "line.3.horizontal.decrease")
                            .font(.system(size: 9.5, weight: .bold))
                        Text(selectedRuleKindFilter.rawValue)
                            .font(.system(size: 10, weight: .semibold))
                        Image(systemName: "chevron.down")
                            .font(.system(size: 6.5, weight: .bold))
                            .opacity(0.7)
                    }
                    .padding(.horizontal, 9)
                    .padding(.vertical, 5)
                    .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(kindBg))
                    .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).stroke(kindStroke, lineWidth: 1))
                    .foregroundStyle(kindFg)
                    .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
            }

            if ruleCategories.count > 1 {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 5) {
                        ForEach(ruleCategories, id: \.name) { cat in
                            categoryFilterChip(name: cat.name, count: cat.count)
                        }
                    }
                }
            }
        }
        .padding(.horizontal, 18)
    }

    private func categoryFilterChip(name: String, count: Int) -> some View {
        let selected: Bool = selectedRuleCategory == name
        let accent: Color = selectedRuleScope.accentColor
        let bg: Color = selected ? accent.opacity(0.20) : Color.white.opacity(0.05)
        let stroke: Color = selected ? accent.opacity(0.45) : Color.white.opacity(0.06)
        let fg: Color = selected ? accent : Color.white.opacity(0.72)
        let countFg: Color = selected ? accent.opacity(0.9) : Color.white.opacity(0.40)

        return Button {
            withAnimation(.easeInOut(duration: 0.14)) {
                selectedRuleCategory = name
            }
        } label: {
            HStack(spacing: 4) {
                Text(name)
                    .font(.system(size: 10, weight: selected ? .bold : .medium))
                Text("\(count)")
                    .font(.system(size: 8.5, weight: .bold, design: .monospaced))
                    .foregroundStyle(countFg)
            }
            .padding(.horizontal, 8.5)
            .padding(.vertical, 3.5)
            .background(Capsule().fill(bg))
            .overlay(Capsule().stroke(stroke, lineWidth: 1))
            .foregroundStyle(fg)
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
    }

    private func rulesEmptyState(isSecondaryScope: Bool) -> some View {
        let icon: String = isSecondaryScope ? "arrow.left.arrow.right" : "arrow.triangle.branch"
        let accent: Color = isSecondaryScope ? .purple : .cyan
        let title: String = isSecondaryScope
            ? "No VPN 2 URLs yet"
            : (vpnService.store.mode == .vpnDefault ? "No bypass rules yet" : "No VPN 1 rules yet")
        let subtitle: String = isSecondaryScope
            ? "Add domains like iust.ac.ir or *.iust.ac.ir above to always route them through VPN 2."
            : "Add a domain, wildcard pattern, or IP above — or start quickly with a preset below."

        return VStack(spacing: 10) {
            ZStack {
                Circle()
                    .fill(accent.opacity(0.14))
                    .frame(width: 44, height: 44)
                Image(systemName: icon)
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(accent.opacity(0.9))
            }

            VStack(spacing: 4) {
                Text(title)
                    .font(.system(size: 13, weight: .bold))
                    .foregroundStyle(.white.opacity(0.86))
                Text(subtitle)
                    .font(.system(size: 10.5))
                    .foregroundStyle(.white.opacity(0.45))
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 320)
            }

            if !isSecondaryScope {
                HStack(spacing: 6) {
                    quickPresetChip("*.ir Domains", color: .green) {
                        vpnService.addPresetRules(service: "Iran (.ir)")
                    }
                    quickPresetChip("Google & YouTube", color: .cyan) {
                        vpnService.addGoogleServiceRule()
                    }
                    quickPresetChip("Telegram", color: .blue) {
                        vpnService.addPresetRules(service: "Telegram")
                    }
                }
                .padding(.top, 2)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(.horizontal, 24)
    }

    private func quickPresetChip(_ title: String, color: Color, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Image(systemName: "plus")
                    .font(.system(size: 8.5, weight: .bold))
                Text(title)
                    .font(.system(size: 10, weight: .semibold))
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(Capsule().fill(color.opacity(0.15)))
            .overlay(Capsule().stroke(color.opacity(0.32), lineWidth: 1))
            .foregroundStyle(color)
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
    }

    private func editTagSheet(for rule: VPNRule) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Edit Tag for \(rule.target)")
                .font(.system(size: 13, weight: .bold))
                .foregroundStyle(.white)
            Text("Leave empty to use auto-category (\(VPNRule.autoCategory(target: rule.target, label: rule.label))).")
                .font(.system(size: 10.5))
                .foregroundStyle(.white.opacity(0.55))
            TextField("Optional custom tag", text: $editingTagText)
                .textFieldStyle(.roundedBorder)
            HStack {
                Button("Auto") {
                    if let gid = activeGroup?.id {
                        vpnService.updateRuleTag(rule, inGroup: gid, tag: "")
                    }
                    editingTagRule = nil
                }
                Spacer()
                Button("Cancel") {
                    editingTagRule = nil
                }
                Button("Save") {
                    if let gid = activeGroup?.id {
                        vpnService.updateRuleTag(rule, inGroup: gid, tag: editingTagText)
                    }
                    editingTagRule = nil
                }
                .buttonStyle(.borderedProminent)
            }
        }
        .padding(16)
        .frame(width: 320)
        .preferredColorScheme(.dark)
    }

    @ViewBuilder
    private func ruleCategoryGroupView(category: String, rules: [VPNRule]) -> some View {
        let isCollapsed: Bool = collapsedRuleCategories.contains(category)
        let enabledCount: Int = rules.filter(\.enabled).count
        let allEnabled: Bool = enabledCount == rules.count

        VStack(spacing: 4) {
            RuleCategoryHeaderView(
                category: category,
                enabledCount: enabledCount,
                totalCount: rules.count,
                isCollapsed: isCollapsed,
                allEnabled: allEnabled,
                onToggleCollapse: {
                    withAnimation(.easeInOut(duration: 0.16)) {
                        if isCollapsed {
                            collapsedRuleCategories.remove(category)
                        } else {
                            collapsedRuleCategories.insert(category)
                        }
                    }
                },
                onToggleAll: {
                    vpnService.setRulesEnabled(rules, enabled: !allEnabled)
                }
            )

            if !isCollapsed {
                VStack(spacing: 3.5) {
                    ForEach(rules) { rule in
                        makeRuleRow(rule, isSecondaryScope: false, showCategoryPill: false)
                    }
                }
                .padding(.leading, 4)
            }
        }
    }

    private func makeRuleRow(_ rule: VPNRule, isSecondaryScope: Bool, showCategoryPill: Bool) -> some View {
        let currentGroup: VPNRoutingGroup = activeGroup ?? .makeDirectGroup()
        let resolvedIPs: [String] = vpnService.resolvedIPsByRuleID[rule.id] ?? []
        let conflict: (text: String, isError: Bool)? = vpnService.conflictNote(for: rule, inGroup: currentGroup.id)
        let otherGroups: [VPNRoutingGroup] = vpnService.store.routingGroups.filter { $0.id != currentGroup.id }

        return GroupRuleRowView(
            rule: rule,
            currentGroup: currentGroup,
            otherGroups: otherGroups,
            showCategoryPill: showCategoryPill,
            resolvedIPs: resolvedIPs,
            conflictNote: conflict,
            onMoveToGroup: { destID in
                vpnService.moveRule(rule, fromGroup: currentGroup.id, toGroup: destID)
            },
            onEditTag: {
                editingTagRule = rule
                editingTagText = rule.tag
            },
            onToggle: {
                vpnService.toggleRule(rule, inGroup: currentGroup.id)
            },
            onDelete: {
                vpnService.deleteRule(rule, inGroup: currentGroup.id)
            },
            onCopy: {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(rule.target, forType: .string)
                vpnService.setFeedback("Copied \(rule.target)")
            }
        )
    }

    private func customServerScopeButton(serverID sid: String) -> some View {
        let count: Int = vpnService.rulesTargeting(serverID: sid).count
        let slot: String = vpnService.connectionSlotLabel(for: sid) ?? "VPN"
        let name: String = vpnService.allServers.first(where: { $0.id == sid })?.displayName ?? "VPN"
        let shortName: String = name.count > 10 ? String(name.prefix(10)) + "…" : name
        let active: Bool = vpnService.activeConnection(for: sid) != nil
        let selected: Bool = (selectedRuleScope == .secondary && selectedRuleServerID == sid)
        let dotColor: Color = active ? .green : Color.orange.opacity(0.7)
        let bg: Color = selected ? Color.purple.opacity(0.28) : .clear
        let stroke: Color = selected ? Color.purple.opacity(0.55) : .clear
        let fg: Color = selected ? .purple : Color.white.opacity(0.68)

        return Button {
            withAnimation(.easeInOut(duration: 0.14)) {
                selectedRuleScope = .secondary
                selectedRuleServerID = sid
                selectedRuleCategory = "All"
            }
        } label: {
            HStack(spacing: 4) {
                Circle()
                    .fill(dotColor)
                    .frame(width: 5, height: 5)
                Text("\(slot) · \(shortName)")
                    .font(.system(size: 10.5, weight: .semibold))
                Text("\(count)")
                    .font(.system(size: 9, weight: .bold, design: .monospaced))
                    .padding(.horizontal, 4)
                    .padding(.vertical, 1)
                    .background(Capsule().fill(Color.white.opacity(selected ? 0.20 : 0.08)))
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background(Capsule().fill(bg))
            .overlay(Capsule().stroke(stroke, lineWidth: 1))
            .foregroundStyle(fg)
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
    }

    private func ruleScopeButton(_ scope: RuleScopeTab, count: Int) -> some View {
        let selected: Bool = selectedRuleScope == scope && (scope == .primary || selectedRuleServerID == nil)
        let accent: Color = scope.accentColor
        let bg: Color = selected ? accent.opacity(0.22) : Color.clear
        let stroke: Color = selected ? accent.opacity(0.45) : Color.clear
        let fg: Color = selected ? accent : Color.white.opacity(0.68)
        let countBg: Color = selected ? accent.opacity(0.22) : Color.white.opacity(0.08)
        let countFg: Color = selected ? accent : Color.white.opacity(0.48)

        return Button {
            withAnimation(.easeInOut(duration: 0.14)) {
                selectedRuleScope = scope
                selectedRuleServerID = nil
                selectedRuleCategory = "All"
                selectedRuleKindFilter = .all
                duplicateRuleAlert = nil
                duplicateExistingRule = nil
            }
        } label: {
            HStack(spacing: 5) {
                Circle()
                    .fill(accent.opacity(selected || count > 0 ? 0.95 : 0.35))
                    .frame(width: 5.5, height: 5.5)
                Text(scope.rawValue)
                    .font(.system(size: 10.5, weight: selected ? .bold : .semibold))
                Text("\(count)")
                    .font(.system(size: 9, weight: .bold, design: .monospaced))
                    .padding(.horizontal, 5)
                    .padding(.vertical, 1)
                    .background(Capsule().fill(countBg))
                    .foregroundStyle(countFg)
            }
            .padding(.horizontal, 9.5)
            .padding(.vertical, 4.5)
            .background(Capsule().fill(bg))
            .overlay(Capsule().stroke(stroke, lineWidth: 1))
            .foregroundStyle(fg)
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
    }

    private func primaryTrafficFlowCard(primaryRuleCount: Int) -> some View {
        let isVPNDefault: Bool = vpnService.store.mode == .vpnDefault

        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 7) {
                Picker("", selection: Binding(
                    get: { vpnService.store.mode },
                    set: {
                        vpnService.setMode($0)
                        selectedRuleCategory = "All"
                        duplicateRuleAlert = nil
                        duplicateExistingRule = nil
                    }
                )) {
                    ForEach(VPNRouteMode.allCases) { m in
                        Text(m.shortTitle).tag(m)
                    }
                }
                .pickerStyle(.segmented)

                Menu {
                    Button {
                        vpnService.addPresetRules(service: "Iran (.ir)")
                    } label: {
                        Label("All .ir Domains (*.ir)", systemImage: "asterisk.circle")
                    }

                    Button {
                        vpnService.addGoogleServiceRule()
                    } label: {
                        Label("Google & YouTube (IPs)", systemImage: "play.rectangle")
                    }

                    Button {
                        vpnService.syncAllSteamSDRRules()
                    } label: {
                        Label("Sync All Dota 2 Relays (Auto)", systemImage: "arrow.triangle.2.circlepath")
                    }

                    Button {
                        showSDRSheet = true
                        isLoadingSDR = true
                        VPNRuleServices.fetchSteamSDR { pops, err in
                            isLoadingSDR = false
                            sdrPops = pops
                            if let err, pops.isEmpty {
                                vpnService.setFeedback(err, isError: true)
                            }
                        }
                    } label: {
                        Label("Dota 2 / Steam SDR…", systemImage: "gamecontroller")
                    }

                    Divider()

                    Button {
                        vpnService.addPresetRules(service: "Telegram")
                    } label: {
                        Label("Telegram", systemImage: "paperplane")
                    }

                    Button {
                        vpnService.addPresetRules(service: "Apple & iCloud")
                    } label: {
                        Label("Apple & iCloud", systemImage: "icloud")
                    }
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "sparkles")
                            .font(.system(size: 9.5, weight: .bold))
                        Text("Presets")
                            .font(.system(size: 10, weight: .semibold))
                        Image(systemName: "chevron.down")
                            .font(.system(size: 6.5, weight: .bold))
                            .opacity(0.7)
                    }
                    .padding(.horizontal, 9)
                    .padding(.vertical, 5)
                    .background(Capsule().fill(Color.white.opacity(0.08)))
                    .foregroundStyle(.white.opacity(0.85))
                    .contentShape(Capsule())
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
            }

            HStack(spacing: 8) {
                RuleTrafficFlowBadge(
                    source: "All traffic",
                    destination: isVPNDefault ? "VPN 1" : "Direct ISP",
                    color: isVPNDefault ? .cyan : .green
                )
                RuleTrafficFlowBadge(
                    source: "\(primaryRuleCount) active",
                    destination: isVPNDefault ? "Bypass ISP" : "VPN 1",
                    color: isVPNDefault ? .green : .cyan
                )
                Spacer(minLength: 0)
            }
        }
        .padding(.horizontal, 11)
        .padding(.vertical, 9)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.white.opacity(0.04)))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(Color.white.opacity(0.07), lineWidth: 1))
        .padding(.horizontal, 18)
    }

    private func secondaryTrafficFlowCard(secondaryActive: Bool, secondaryCount: Int) -> some View {
        let statusColor: Color = secondaryActive ? .purple : .orange
        let statusText: String = secondaryActive
            ? (vpnService.liveStatus.secondaryTunnelIP.isEmpty
                ? vpnService.liveStatus.secondaryLabel
                : "\(vpnService.liveStatus.secondaryLabel) · \(vpnService.liveStatus.secondaryIface) (\(vpnService.liveStatus.secondaryTunnelIP))")
            : (secondaryCount > 0 ? "Offline → falls back to VPN 1" : "No VPN 2 connected")
        let enabledSecCount: Int = vpnService.store.secondaryRules.filter(\.enabled).count

        return VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 8) {
                HStack(spacing: 5) {
                    Circle()
                        .fill(statusColor)
                        .frame(width: 6, height: 6)
                        .shadow(color: secondaryActive ? Color.purple.opacity(0.6) : .clear, radius: 3)
                    Text(statusText)
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(statusColor.opacity(0.95))
                        .lineLimit(1)
                }
                .padding(.horizontal, 8.5)
                .padding(.vertical, 3.5)
                .background(Capsule().fill(statusColor.opacity(0.14)))

                Spacer(minLength: 4)

                Text("Mode-independent")
                    .font(.system(size: 9.5, weight: .medium))
                    .foregroundStyle(.white.opacity(0.42))
            }

            HStack(spacing: 8) {
                RuleTrafficFlowBadge(
                    source: "\(enabledSecCount) listed URL\(enabledSecCount == 1 ? "" : "s")",
                    destination: "VPN 2",
                    color: .purple
                )
                Text("Always beats VPN 1 Bypass rules")
                    .font(.system(size: 9.5))
                    .foregroundStyle(.white.opacity(0.42))
                    .lineLimit(1)
                Spacer(minLength: 0)
            }
        }
        .padding(.horizontal, 11)
        .padding(.vertical, 9)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.purple.opacity(0.065)))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(Color.purple.opacity(0.24), lineWidth: 1))
        .padding(.horizontal, 18)
    }

    private func submitNewRule() {
        let gid = activeGroup?.id ?? VPNRoutingGroup.directGroupID
        let result = vpnService.addRuleResult(
            toGroup: gid,
            target: newRuleTarget,
            type: newRuleTypeOverride,
            label: newRuleLabel,
            tag: newRuleTag
        )
        switch result {
        case .added:
            duplicateRuleAlert = nil
            duplicateExistingRule = nil
            newRuleTarget = ""
            newRuleLabel = ""
            newRuleTag = ""
            newRuleTypeOverride = nil
        case .duplicate(let existing):
            NSSound.beep()
            duplicateExistingRule = existing
            let listName = activeGroup?.name ?? existing.resolvedCategory
            duplicateRuleAlert = "'\(existing.target)' already exists in \(listName)."
        case .invalid:
            break
        }
    }

    // MARK: - Settings Screen

    private var settingsView: some View {
        ScrollView(.vertical, showsIndicators: false) {
            VStack(alignment: .leading, spacing: 12) {
                autoConnectCard
                killSwitchCard

                // Connection Health Watchdog & Network Recovery
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Text("Connection Health & Recovery")
                            .font(.system(size: 12, weight: .bold))
                            .foregroundStyle(.white.opacity(0.88))
                        Spacer()
                        if vpnService.liveStatus.connected, !vpnService.connectionHealth.badgeText.isEmpty {
                            let hc: Color = {
                                switch vpnService.connectionHealth {
                                case .healthy(let ms): return ms < 250 ? .green : .yellow
                                case .checking, .restarting: return .orange
                                case .unhealthy: return .red
                                case .idle: return .white.opacity(0.5)
                                }
                            }()
                            Text(vpnService.connectionHealth.badgeText)
                                .font(.system(size: 10, weight: .bold, design: .monospaced))
                                .padding(.horizontal, 7)
                                .padding(.vertical, 2)
                                .background(Capsule().fill(hc.opacity(0.20)))
                                .foregroundStyle(hc)
                        }
                    }

                    Toggle(isOn: Binding(
                        get: { vpnService.store.autoReconnectEnabled },
                        set: { vpnService.setAutoReconnect(enabled: $0) }
                    )) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Auto-Restart Broken Connection")
                                .font(.system(size: 11.5, weight: .semibold))
                                .foregroundStyle(.white)
                            Text("Verifies real HTTP 204 traffic through the tunnel (not fake TUN 0.3ms ICMP/SYN replies) and restarts VPN if unreachable.")
                                .font(.system(size: 10))
                                .foregroundStyle(.white.opacity(0.48))
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .toggleStyle(.switch)
                    .controlSize(.small)

                    if vpnService.store.autoReconnectEnabled {
                        HStack {
                            Text("Check Interval")
                                .font(.system(size: 11, weight: .medium))
                                .foregroundStyle(.white.opacity(0.75))
                            Spacer()
                            Picker("", selection: Binding(
                                get: { vpnService.store.healthCheckIntervalSeconds },
                                set: { vpnService.setHealthCheckInterval($0) }
                            )) {
                                Text("15s").tag(15)
                                Text("20s").tag(20)
                                Text("30s").tag(30)
                                Text("60s").tag(60)
                            }
                            .pickerStyle(.segmented)
                            .frame(width: 190)
                        }
                    }

                    HStack(spacing: 8) {
                        Button {
                            vpnService.checkConnectionHealth(autoRestartOnFailure: true, manual: true)
                        } label: {
                            Label("Check & Fix Tunnel", systemImage: "waveform.path.ecg")
                                .font(.system(size: 11, weight: .semibold))
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 7)
                                .background(Capsule().fill(Color.cyan.opacity(0.18)))
                                .foregroundStyle(.cyan)
                        }
                        .buttonStyle(.plain)
                        .disabled(!vpnService.liveStatus.connected || vpnService.isBusy)

                        Button {
                            vpnService.restartActiveConnection()
                        } label: {
                            Label("Restart VPN", systemImage: "arrow.triangle.2.circlepath")
                                .font(.system(size: 11, weight: .semibold))
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 7)
                                .background(Capsule().fill(Color.white.opacity(0.10)))
                                .foregroundStyle(.white)
                        }
                        .buttonStyle(.plain)
                        .disabled(!vpnService.liveStatus.connected || vpnService.isBusy)
                    }

                    Divider().overlay(Color.white.opacity(0.08))

                    Button {
                        showResetNetworkAlert = true
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "wifi.exclamationmark")
                                .font(.system(size: 11, weight: .bold))
                            Text(vpnService.isResettingNetwork ? "Resetting Network…" : "Kill VPN & Reset macOS Network Config")
                                .font(.system(size: 11, weight: .bold))
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 8)
                        .background(Capsule().fill(Color.red.opacity(0.22)))
                        .overlay(Capsule().stroke(Color.red.opacity(0.40), lineWidth: 1))
                        .foregroundStyle(.red)
                    }
                    .buttonStyle(.plain)
                    .disabled(vpnService.isResettingNetwork)

                    Text("Force-kills sing-box & openconnect, removes leftover split routes, clears custom DNS & proxies on all interfaces, and flushes mDNSResponder.")
                        .font(.system(size: 9.5))
                        .foregroundStyle(.white.opacity(0.42))
                }
                .padding(14)
                .background(RoundedRectangle(cornerRadius: 14).fill(Color.white.opacity(0.05)))
                .alert("Kill VPN & Reset Network Config?", isPresented: $showResetNetworkAlert) {
                    Button("Cancel", role: .cancel) {}
                    Button("Kill & Reset", role: .destructive) {
                        vpnService.killAndResetNetworkConfig()
                    }
                } message: {
                    Text("This will force-stop all VPN processes, delete stuck VPN routes, reset DNS and proxy settings on all active network interfaces to macOS defaults, and flush the DNS cache.")
                }

                VStack(alignment: .leading, spacing: 10) {
                    Text("Backup & Rules Import")
                        .font(.system(size: 12, weight: .bold))
                        .foregroundStyle(.white.opacity(0.85))

                    HStack(spacing: 8) {
                        Button {
                            vpnService.exportJSONWithDialog()
                        } label: {
                            Label("Export JSON", systemImage: "square.and.arrow.up")
                                .font(.system(size: 11, weight: .semibold))
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 7)
                                .background(Capsule().fill(Color.white.opacity(0.10)))
                                .foregroundStyle(.white)
                        }
                        .buttonStyle(.plain)

                        Button {
                            vpnService.importJSONWithDialog()
                        } label: {
                            Label("Import JSON", systemImage: "square.and.arrow.down")
                                .font(.system(size: 11, weight: .semibold))
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 7)
                                .background(Capsule().fill(Color.white.opacity(0.10)))
                                .foregroundStyle(.white)
                        }
                        .buttonStyle(.plain)
                    }

                    Button {
                        vpnService.importBypassRulesFromOCPanel()
                    } label: {
                        Label("Copy Bypass Rules Only from ocpanel", systemImage: "arrow.triangle.branch")
                            .font(.system(size: 11, weight: .bold))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 8)
                            .background(Capsule().fill(Color.cyan.opacity(0.20)))
                            .foregroundStyle(.cyan)
                    }
                    .buttonStyle(.plain)
                }
                .padding(14)
                .background(RoundedRectangle(cornerRadius: 14).fill(Color.white.opacity(0.05)))

                VStack(alignment: .leading, spacing: 8) {
                    Text("Standalone Core Status")
                        .font(.system(size: 12, weight: .bold))
                        .foregroundStyle(.white.opacity(0.85))

                    statusRow("sing-box binary", ok: vpnService.singBoxBinaryPath != nil, detail: vpnService.singBoxBinaryPath ?? "Install: brew install sing-box")
                    statusRow("openconnect binary", ok: vpnService.openConnectBinaryPath != nil, detail: vpnService.openConnectBinaryPath ?? "Optional: brew install openconnect")
                    statusRow(
                        "Passwordless helper",
                        ok: vpnService.isPasswordlessHelperUpToDate,
                        detail: vpnService.isPasswordlessHelperUpToDate
                            ? "Installed & up to date (/usr/local/libexec/overlay-vpn-core.sh)"
                            : (vpnService.isPasswordlessHelperInstalled
                                ? "Outdated — update to enable passwordless network reset"
                                : "Not installed — prompts for password on each VPN action")
                    )

                    Button {
                        isInstallingHelper = true
                        vpnService.installPasswordlessHelper { ok, msg in
                            isInstallingHelper = false
                            vpnService.setFeedback(msg, isError: !ok)
                        }
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: vpnService.isPasswordlessHelperUpToDate ? "arrow.clockwise" : "key.fill")
                                .font(.system(size: 10.5, weight: .bold))
                            Text(
                                isInstallingHelper
                                    ? "Installing Helper…"
                                    : (vpnService.isPasswordlessHelperUpToDate
                                        ? "Reinstall Passwordless Helper"
                                        : (vpnService.isPasswordlessHelperInstalled
                                            ? "Update Passwordless Helper (1-Click)"
                                            : "Install Passwordless Helper (1-Click)"))
                            )
                            .font(.system(size: 11, weight: .bold))
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 7.5)
                        .background(
                            Capsule().fill(
                                vpnService.isPasswordlessHelperUpToDate
                                    ? Color.white.opacity(0.09)
                                    : (vpnService.isPasswordlessHelperInstalled ? Color.orange.opacity(0.24) : Color.green.opacity(0.22))
                            )
                        )
                        .foregroundStyle(
                            vpnService.isPasswordlessHelperUpToDate
                                ? .white.opacity(0.8)
                                : (vpnService.isPasswordlessHelperInstalled ? .orange : .green)
                        )
                    }
                    .buttonStyle(.plain)
                    .disabled(isInstallingHelper)
                    .padding(.top, 2)
                }
                .padding(14)
                .background(RoundedRectangle(cornerRadius: 14).fill(Color.white.opacity(0.05)))

                #if STANDALONE_VPN
                standaloneUpdatesCard
                #endif
            }
            .padding(.horizontal, 18)
        }
    }

    private var autoConnectCard: some View {
        let primaryName = vpnService.selectedServer?.displayName ?? "selected server"
        let secondaryName = vpnService.secondaryServer?.displayName

        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Auto-Connect & Startup")
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(.white.opacity(0.88))
                Spacer()
            }

            Toggle(isOn: Binding(
                get: { vpnService.store.autoConnectOnLaunch },
                set: { vpnService.setAutoConnectOnLaunch($0) }
            )) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Auto-Connect VPN on App Launch")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(.white)
                    Text("Automatically connects \(primaryName) when the app starts.")
                        .font(.system(size: 10))
                        .foregroundStyle(.white.opacity(0.48))
                }
            }
            .toggleStyle(.switch)
            .controlSize(.small)

            if vpnService.store.autoConnectOnLaunch, let secondaryName {
                Toggle(isOn: Binding(
                    get: { vpnService.store.autoConnectSecondary },
                    set: { vpnService.setAutoConnectSecondary($0) }
                )) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Also Connect VPN 2 (\(secondaryName))")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(.white.opacity(0.9))
                        Text("Starts Dual VPN automatically right after VPN 1 connects.")
                            .font(.system(size: 9.5))
                            .foregroundStyle(.white.opacity(0.45))
                    }
                }
                .toggleStyle(.switch)
                .controlSize(.small)
            }

            #if STANDALONE_VPN
            Toggle(isOn: Binding(
                get: { vpnService.isStandaloneLaunchAtLoginEnabled },
                set: { vpnService.setStandaloneLaunchAtLogin($0) }
            )) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Launch v2v at Login")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(.white)
                    Text("Opens v2v automatically when you sign in to macOS.")
                        .font(.system(size: 10))
                        .foregroundStyle(.white.opacity(0.48))
                }
            }
            .toggleStyle(.switch)
            .controlSize(.small)
            #endif
        }
        .padding(14)
        .background(RoundedRectangle(cornerRadius: 14).fill(Color.white.opacity(0.05)))
    }

    private var killSwitchCard: some View {
        let enabled = vpnService.store.killSwitchEnabled
        let armed = vpnService.isKillSwitchActive
        let badgeText: String = armed ? "ARMED" : (enabled ? "STANDBY" : "OFF")
        let badgeColor: Color = armed ? .red : (enabled ? .green : .white.opacity(0.45))
        let rules = vpnService.store.killSwitchRules

        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Kill Switch on Disconnect")
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(.white.opacity(0.88))
                Spacer()
                Text(badgeText)
                    .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .background(Capsule().fill(badgeColor.opacity(0.20)))
                    .foregroundStyle(badgeColor)
            }

            Toggle(isOn: Binding(
                get: { vpnService.store.killSwitchEnabled },
                set: { vpnService.setKillSwitch(enabled: $0) }
            )) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Block Protected URLs When Disconnected")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(.white)
                    Text("Blocks resolution and connections for listed domains/IPs when VPN is off, and pops up an alert if an app tries to access them.")
                        .font(.system(size: 10))
                        .foregroundStyle(.white.opacity(0.48))
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .toggleStyle(.switch)
            .controlSize(.small)

            HStack(spacing: 6) {
                TextField("openai.com, *.google.com, or IP/CIDR", text: $newKillSwitchTarget)
                    .textFieldStyle(.plain)
                    .font(.system(size: 11))
                    .onSubmit {
                        let res = vpnService.addKillSwitchRuleResult(target: newKillSwitchTarget)
                        if case .added = res { newKillSwitchTarget = "" }
                    }

                Button {
                    let res = vpnService.addKillSwitchRuleResult(target: newKillSwitchTarget)
                    if case .added = res { newKillSwitchTarget = "" }
                } label: {
                    HStack(spacing: 3) {
                        Image(systemName: "plus")
                            .font(.system(size: 9, weight: .heavy))
                        Text("Add")
                            .font(.system(size: 10, weight: .bold))
                    }
                    .padding(.horizontal, 9)
                    .padding(.vertical, 4)
                    .background(Capsule().fill(Color.red.opacity(newKillSwitchTarget.trimmingCharacters(in: .whitespaces).isEmpty ? 0.16 : 0.78)))
                    .foregroundStyle(.white)
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .disabled(newKillSwitchTarget.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 6)
            .background(RoundedRectangle(cornerRadius: 9).fill(Color.black.opacity(0.45)))
            .overlay(RoundedRectangle(cornerRadius: 9).stroke(Color.white.opacity(0.09), lineWidth: 1))

            if rules.isEmpty {
                Text("No protected URLs yet. Add domains like openai.com or *.claude.ai to block them whenever VPN disconnects.")
                    .font(.system(size: 9.5))
                    .foregroundStyle(.white.opacity(0.42))
            } else {
                VStack(spacing: 4) {
                    ForEach(rules) { rule in
                        killSwitchRuleRow(rule)
                    }
                }
            }
        }
        .padding(14)
        .background(RoundedRectangle(cornerRadius: 14).fill(armed ? Color.red.opacity(0.07) : Color.white.opacity(0.05)))
        .overlay(RoundedRectangle(cornerRadius: 14).stroke(armed ? Color.red.opacity(0.28) : Color.clear, lineWidth: 1))
    }

    private func killSwitchRuleRow(_ rule: VPNRule) -> some View {
        HStack(spacing: 7) {
            Text(rule.type.shortLabel)
                .font(.system(size: 8, weight: .bold, design: .monospaced))
                .frame(width: 30, height: 18)
                .background(RoundedRectangle(cornerRadius: 4).fill(Color.red.opacity(rule.enabled ? 0.20 : 0.08)))
                .foregroundStyle(rule.enabled ? .red : .white.opacity(0.4))

            Text(rule.target)
                .font(.system(size: 11, weight: .semibold, design: .monospaced))
                .foregroundStyle(rule.enabled ? .white.opacity(0.92) : .white.opacity(0.38))
                .lineLimit(1)

            Spacer()

            Toggle("", isOn: Binding(
                get: { rule.enabled },
                set: { _ in vpnService.toggleKillSwitchRule(rule) }
            ))
            .toggleStyle(.switch)
            .controlSize(.mini)
            .labelsHidden()

            Button {
                vpnService.deleteKillSwitchRule(rule)
            } label: {
                Image(systemName: "trash")
                    .font(.system(size: 9.5))
                    .foregroundStyle(.red.opacity(0.75))
                    .frame(width: 20, height: 20)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color.white.opacity(0.035)))
    }

    #if STANDALONE_VPN
    private var standaloneUpdatesCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 1) {
                    Text("v2v Updates & About")
                        .font(.system(size: 12, weight: .bold))
                        .foregroundStyle(.white.opacity(0.88))
                    Text("Version \(updateService.currentVersion) · Universal (Intel & Apple Silicon) · macOS 12+")
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundStyle(.white.opacity(0.48))
                }
                Spacer()
                Button {
                    if let url = URL(string: "https://github.com/\(UpdateService.repo)/releases") {
                        NSWorkspace.shared.open(url)
                    }
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "link")
                            .font(.system(size: 9.5, weight: .semibold))
                        Text("Releases")
                            .font(.system(size: 10, weight: .semibold))
                    }
                    .padding(.horizontal, 9)
                    .padding(.vertical, 4)
                    .background(Capsule().fill(Color.white.opacity(0.08)))
                    .foregroundStyle(.white.opacity(0.80))
                }
                .buttonStyle(.plain)
            }

            HStack {
                Text("Update Channel")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.75))
                Spacer()
                Picker("", selection: $updateService.channel) {
                    ForEach(UpdateChannel.allCases) { ch in
                        Text(ch.title).tag(ch)
                    }
                }
                .pickerStyle(.segmented)
                .frame(width: 150)
            }

            Divider().overlay(Color.white.opacity(0.07))

            standaloneUpdateStatusRow
        }
        .padding(14)
        .background(RoundedRectangle(cornerRadius: 14).fill(Color.white.opacity(0.05)))
    }

    @ViewBuilder
    private var standaloneUpdateStatusRow: some View {
        switch updateService.state {
        case .idle:
            HStack {
                Text("Checks GitHub Releases (v2v-v* / vpn-v* tags only)")
                    .font(.system(size: 10))
                    .foregroundStyle(.white.opacity(0.5))
                Spacer()
                checkUpdatesButton("Check for Updates")
            }
        case .checking:
            HStack(spacing: 8) {
                ProgressView()
                    .controlSize(.small)
                Text("Checking GitHub for v2v updates…")
                    .font(.system(size: 10.5))
                    .foregroundStyle(.white.opacity(0.7))
                Spacer()
            }
        case .upToDate(let ver):
            HStack {
                Label("v2v \(ver) is up to date", systemImage: "checkmark.circle.fill")
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(.green)
                Spacer()
                checkUpdatesButton("Check Again")
            }
        case .available(let release):
            VStack(alignment: .leading, spacing: 7) {
                HStack {
                    Label("Update available: \(release.tagName)", systemImage: "arrow.down.circle.fill")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundStyle(.cyan)
                    Spacer()
                    Button {
                        updateService.downloadAndInstall(release)
                    } label: {
                        Text("Download & Install")
                            .font(.system(size: 10.5, weight: .bold))
                            .padding(.horizontal, 11)
                            .padding(.vertical, 5)
                            .background(Capsule().fill(Color.cyan))
                            .foregroundStyle(.black)
                    }
                    .buttonStyle(.plain)
                }
                Text("Downloads Universal .zip, replaces v2v.app in place, and relaunches automatically.")
                    .font(.system(size: 9.5))
                    .foregroundStyle(.white.opacity(0.5))
            }
        case .downloading(let progress):
            VStack(alignment: .leading, spacing: 5) {
                HStack {
                    Text("Downloading update… \(Int(progress * 100))%")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(.cyan)
                    Spacer()
                    Button("Cancel") { updateService.cancelDownload() }
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.6))
                        .buttonStyle(.plain)
                }
                ProgressView(value: progress)
                    .tint(.cyan)
            }
        case .installing:
            HStack(spacing: 8) {
                ProgressView()
                    .controlSize(.small)
                Text("Installing update & relaunching v2v…")
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(.cyan)
                Spacer()
            }
        case .error(let msg):
            HStack(spacing: 8) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 10.5))
                    .foregroundStyle(.orange)
                Text(msg)
                    .font(.system(size: 10))
                    .foregroundStyle(.orange)
                    .lineLimit(2)
                Spacer()
                checkUpdatesButton("Retry")
            }
        }
    }

    private func checkUpdatesButton(_ title: String) -> some View {
        Button {
            updateService.checkForUpdates(silentIfUpToDate: false)
        } label: {
            Text(title)
                .font(.system(size: 10.5, weight: .bold))
                .padding(.horizontal, 11)
                .padding(.vertical, 5)
                .background(Capsule().fill(Color.white.opacity(0.11)))
                .foregroundStyle(.white.opacity(0.9))
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
    }
    #endif

    private func statusRow(_ title: String, ok: Bool, detail: String) -> some View {
        HStack(spacing: 8) {
            Circle()
                .fill(ok ? Color.green : Color.orange)
                .frame(width: 7, height: 7)
            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.white)
                Text(detail)
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(.white.opacity(0.5))
                    .lineLimit(1)
            }
            Spacer()
        }
    }

    // MARK: - Notch-Style Bottom Action Pill

    private var bottomActionPill: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 1) {
                Text(vpnService.liveStatus.connected
                     ? vpnService.liveStatus.providerLabel
                     : (vpnService.selectedServer?.displayName ?? "No server selected"))
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                Text(vpnService.liveStatus.connected
                     ? "Connected · \(vpnService.store.mode.shortTitle)"
                     : "\(vpnService.allServers.count) configs · \(vpnService.activeRules.filter { $0.enabled }.count) rules")
                    .font(.system(size: 10))
                    .foregroundStyle(vpnService.liveStatus.connected ? .green : .white.opacity(0.5))
            }

            Spacer()

            Button {
                vpnService.pingAllServers()
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "speedometer")
                        .font(.system(size: 11, weight: .semibold))
                    Text(vpnService.isPinging ? "Pinging…" : "Ping")
                        .font(.system(size: 11, weight: .semibold))
                }
                .foregroundStyle(.white.opacity(0.85))
                .padding(.horizontal, 11)
                .padding(.vertical, 7)
                .background(Capsule().fill(Color.white.opacity(0.10)))
            }
            .buttonStyle(.plain)

            Button {
                if vpnService.liveStatus.connected {
                    vpnService.disconnectActive()
                } else if let sel = vpnService.selectedServer {
                    vpnService.connectServer(sel)
                } else {
                    vpnService.setFeedback("Select or add a VPN config first", isError: true)
                }
            } label: {
                Text(vpnService.isBusy ? "Working…" : (vpnService.liveStatus.connected ? "Disconnect" : "Connect"))
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(vpnService.liveStatus.connected ? .white : .black)
                    .padding(.horizontal, 18)
                    .padding(.vertical, 7)
                    .background(
                        Capsule()
                            .fill(vpnService.liveStatus.connected ? Color.red.opacity(0.85) : Color.white)
                    )
            }
            .buttonStyle(.plain)
            .disabled(vpnService.isBusy)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(
            Capsule()
                .fill(Color.white.opacity(0.08))
                .overlay(Capsule().stroke(Color.white.opacity(0.12), lineWidth: 1))
        )
        .padding(.horizontal, 18)
    }

    // MARK: - Sheets

    private var addSubscriptionSheet: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Add Subscription")
                .font(.system(size: 16, weight: .bold))
            TextField("Subscription Name", text: $subName)
                .textFieldStyle(.roundedBorder)
            TextField("Subscription URL (https://...)", text: $subURL)
                .textFieldStyle(.roundedBorder)

            HStack {
                Spacer()
                Button("Cancel") { showAddSubSheet = false }
                Button(isAddingSub ? "Fetching…" : "Add") {
                    isAddingSub = true
                    vpnService.addSubscription(name: subName, url: subURL) { ok, msg in
                        isAddingSub = false
                        vpnService.setFeedback(msg, isError: !ok)
                        if ok { showAddSubSheet = false }
                    }
                }
                .buttonStyle(.borderedProminent)
                .disabled(isAddingSub || subURL.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .padding(20)
        .frame(width: 380)
        .preferredColorScheme(.dark)
    }

    private var sdrPickerSheet: some View {
        let existingCIDRs = Set(vpnService.activeRules.map { $0.target.lowercased() })
        let missingCount = sdrPops.reduce(0) { sum, pop in
            sum + pop.cidrs.filter { !existingCIDRs.contains($0.lowercased()) }.count
        }

        return VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Valve Steam SDR Relays (Dota 2 / CS2)")
                        .font(.system(size: 15, weight: .bold))
                    Text("Adds /24 relay subnets to your active \(vpnService.store.mode.shortTitle) list")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
                Spacer()
                if !isLoadingSDR && missingCount > 0 {
                    Button("Add All Missing (\(missingCount))") {
                        vpnService.addAllMissingSDRRules(from: sdrPops)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                }
                Button("Done") { showSDRSheet = false }
            }

            if isLoadingSDR {
                ProgressView("Fetching Valve SDR directory…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if sdrPops.isEmpty {
                Text("No SDR clusters loaded.")
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    VStack(spacing: 6) {
                        ForEach(sdrPops) { pop in
                            let popMissing = pop.cidrs.filter { !existingCIDRs.contains($0.lowercased()) }.count
                            HStack {
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(pop.label)
                                        .font(.system(size: 12, weight: .semibold))
                                    Text("\(pop.cidrs.count) /24 subnet\(pop.cidrs.count == 1 ? "" : "s")")
                                        .font(.system(size: 10))
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                                if popMissing == 0 {
                                    Label("Added", systemImage: "checkmark.circle.fill")
                                        .font(.system(size: 10.5, weight: .semibold))
                                        .foregroundStyle(.green)
                                } else {
                                    Button("Add (\(popMissing))") {
                                        vpnService.addSDRPopRules(pop)
                                    }
                                    .buttonStyle(.borderedProminent)
                                    .controlSize(.small)
                                }
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(RoundedRectangle(cornerRadius: 8).fill(Color.white.opacity(0.06)))
                        }
                    }
                }
            }
        }
        .padding(16)
        .frame(width: 440, height: 440)
        .preferredColorScheme(.dark)
    }

    private func sorted(_ list: [VPNServerConfig]) -> [VPNServerConfig] {
        switch sortMode {
        case .name:
            return list.sorted { $0.displayName.localizedCaseInsensitiveCompare($1.displayName) == .orderedAscending }
        case .ping:
            return list.sorted { lhs, rhs in
                let p1 = vpnService.pings[lhs.id] ?? 99999
                let p2 = vpnService.pings[rhs.id] ?? 99999
                let v1 = p1 < 0 ? 99998 : p1
                let v2 = p2 < 0 ? 99998 : p2
                if v1 != v2 { return v1 < v2 }
                return lhs.displayName.localizedCaseInsensitiveCompare(rhs.displayName) == .orderedAscending
            }
        }
    }

    private func pingColor(_ ms: Int) -> Color {
        if ms < 0 { return .red }
        if ms < 250 { return .green }
        if ms < 500 { return .yellow }
        return .orange
    }
}

// MARK: - Notch-Style Server Add / Edit Screen

private struct ServerEditorView: View {
    @State var server: VPNServerConfig
    let isNew: Bool
    let initialUpstream: VPNUpstream
    let availableParents: [VPNServerConfig]
    let initialGroupID: String
    let availableGroups: [VPNRoutingGroup]
    let onCancel: () -> Void
    let onSave: (VPNServerConfig, VPNUpstream, String) -> Void
    let onDelete: (VPNServerConfig) -> Void

    @State private var portText: String = ""
    @State private var chosenParentID: String = "" // "" = Original System Network
    @State private var chosenGroupID: String = VPNRoutingGroup.generalGroupID

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Button {
                    onCancel()
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "chevron.left")
                            .font(.system(size: 11, weight: .bold))
                        Text("Back")
                            .font(.system(size: 12, weight: .semibold))
                    }
                    .foregroundStyle(.white)
                    .padding(.horizontal, 11)
                    .padding(.vertical, 6)
                    .background(Capsule().fill(Color.white.opacity(0.10)))
                }
                .buttonStyle(.plain)

                Spacer()
                Text(isNew ? "New Server" : "Edit Server")
                    .font(.system(size: 14, weight: .bold))
                    .foregroundStyle(.white)
                Spacer()

                Button {
                    server.port = Int(portText) ?? server.proto.defaultPort
                    server.rawURI = nil
                    let upstream: VPNUpstream = chosenParentID.isEmpty ? .systemNetwork : .vpn(serverID: chosenParentID)
                    onSave(server, upstream, chosenGroupID)
                } label: {
                    Text("Save")
                        .font(.system(size: 12, weight: .bold))
                        .foregroundStyle(.black)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 6)
                        .background(Capsule().fill(Color.white))
                }
                .buttonStyle(.plain)
                .disabled(server.address.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            .padding(.horizontal, 18)
            .padding(.top, 30)
            .padding(.bottom, 12)

            Divider().overlay(Color.white.opacity(0.09)).padding(.horizontal, 18)

            ScrollView(.vertical, showsIndicators: false) {
                VStack(alignment: .leading, spacing: 12) {
                    VStack(spacing: 11) {
                        HStack {
                            Text("Protocol")
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(.white)
                            Spacer()
                            Picker("", selection: $server.proto) {
                                ForEach(VPNProtocol.editableCases) { p in
                                    Text(p.rawValue).tag(p)
                                }
                            }
                            .pickerStyle(.menu)
                            .tint(.cyan)
                            .onChange(of: server.proto) { newProto in
                                if isNew {
                                    portText = "\(newProto.defaultPort)"
                                }
                            }
                        }

                        Divider().overlay(Color.white.opacity(0.08))

                        darkField("Remarks", placeholder: "e.g. Germany or Home SSH", text: $server.remarks)
                        HStack(spacing: 10) {
                            darkField("Address", placeholder: "example.com or 1.2.3.4", text: $server.address)
                            darkField("Port", placeholder: "\(server.proto.defaultPort)", text: $portText)
                                .frame(width: 90)
                        }

                        if [.ssh, .socks, .http, .openconnect, .forticlient].contains(server.proto) {
                            darkField("Username", placeholder: "username", text: $server.username)
                        }

                        darkField(secretLabel, placeholder: secretPlaceholder, text: $server.secret)

                        if server.proto == .shadowsocks || server.proto == .vmess {
                            darkField("Method / Cipher", placeholder: server.proto == .shadowsocks ? "aes-256-gcm" : "auto", text: $server.method)
                        }

                        if [.vless, .vmess, .trojan, .hysteria2, .http].contains(server.proto) {
                            HStack {
                                Text("Security")
                                    .font(.system(size: 12, weight: .semibold))
                                    .foregroundStyle(.white.opacity(0.85))
                                Spacer()
                                Picker("", selection: $server.security) {
                                    Text("none").tag("none")
                                    Text("tls").tag("tls")
                                    Text("reality").tag("reality")
                                }
                                .pickerStyle(.segmented)
                                .frame(width: 210)
                            }

                            if server.proto != .hysteria2 && server.proto != .http {
                                HStack {
                                    Text("Transport")
                                        .font(.system(size: 12, weight: .semibold))
                                        .foregroundStyle(.white.opacity(0.85))
                                    Spacer()
                                    Picker("", selection: $server.transport) {
                                        Text("tcp").tag("tcp")
                                        Text("ws").tag("ws")
                                        Text("grpc").tag("grpc")
                                    }
                                    .pickerStyle(.segmented)
                                    .frame(width: 210)
                                }
                            }

                            darkField("SNI", placeholder: "optional server name", text: $server.sni)

                            if server.transport == "ws" || server.transport == "grpc" {
                                darkField("WS Host", placeholder: "optional host header", text: $server.wsHost)
                                darkField("Path / Service Name", placeholder: "/", text: $server.path)
                            }

                            if server.proto == .vless {
                                darkField("Flow", placeholder: "e.g. xtls-rprx-vision", text: $server.flow)
                            }

                            Toggle("Allow Insecure TLS", isOn: $server.allowInsecure)
                                .font(.system(size: 12, weight: .semibold))
                        }

                        if server.proto == .openconnect {
                            darkField("Extra Args", placeholder: "--protocol=anyconnect", text: $server.extraArgs)
                        }

                        if server.proto == .forticlient {
                            darkField("Realm / Group (optional)", placeholder: "e.g. default or SSLVPN", text: $server.path)
                            darkField("Server Cert Pin (optional)", placeholder: "pin-sha256:... (for self-signed certs)", text: $server.sni)
                            darkField("Extra Args (optional)", placeholder: "extra openconnect flags", text: $server.extraArgs)
                            Text("Powered by OpenConnect (--protocol=fortinet). Supports split-tunnel bypass rules, DNS flush & passwordless helper.")
                                .font(.system(size: 10))
                                .foregroundStyle(.white.opacity(0.45))
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }

                        if !availableGroups.isEmpty && server.proto != .systemVPN {
                            Divider().overlay(Color.white.opacity(0.08))
                            VStack(alignment: .leading, spacing: 5) {
                                HStack {
                                    Text("Routing Group")
                                        .font(.system(size: 11, weight: .semibold))
                                        .foregroundStyle(.white.opacity(0.75))
                                    Spacer()
                                    Picker("", selection: $chosenGroupID) {
                                        ForEach(availableGroups) { g in
                                            Text(g.name).tag(g.id)
                                        }
                                    }
                                    .labelsHidden()
                                    .frame(maxWidth: 260)
                                }
                                Text("URLs in this group automatically route through this VPN when connected.")
                                    .font(.system(size: 9.5))
                                    .foregroundStyle(.white.opacity(0.45))
                            }
                        }

                        if !availableParents.isEmpty && server.proto != .systemVPN {
                            Divider().overlay(Color.white.opacity(0.08))
                            VStack(alignment: .leading, spacing: 5) {
                                HStack {
                                    Text("Network Path (Upstream)")
                                        .font(.system(size: 11, weight: .semibold))
                                        .foregroundStyle(.white.opacity(0.75))
                                    Spacer()
                                    Picker("", selection: $chosenParentID) {
                                        Text("Original System Network (Direct)").tag("")
                                        ForEach(availableParents) { p in
                                            Text("Via \(p.displayName) (\(p.proto.shortLabel))").tag(p.id)
                                        }
                                    }
                                    .labelsHidden()
                                    .frame(maxWidth: 260)
                                }
                                Text(chosenParentID.isEmpty
                                     ? "Connects straight over your physical LAN / Wi-Fi, bypassing other VPNs."
                                     : "Chains this VPN's handshake and tunnel through the selected VPN.")
                                    .font(.system(size: 9.5))
                                    .foregroundStyle(.white.opacity(0.45))
                            }
                        }
                    }
                    .padding(14)
                    .background(RoundedRectangle(cornerRadius: 14).fill(Color.white.opacity(0.05)))

                    if !isNew {
                        Button(role: .destructive) {
                            onDelete(server)
                        } label: {
                            Text("Delete Server")
                                .font(.system(size: 12, weight: .bold))
                                .foregroundStyle(.red)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 9)
                                .background(Capsule().fill(Color.red.opacity(0.16)))
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(18)
            }
        }
        .onAppear {
            portText = "\(server.port)"
            chosenParentID = initialUpstream.parentServerID ?? ""
            chosenGroupID = initialGroupID
        }
    }

    private var secretLabel: String {
        switch server.proto {
        case .vless, .vmess: return "UUID / ID"
        case .ssh: return "ID / Password / Key Path"
        default: return "Password / Key"
        }
    }

    private var secretPlaceholder: String {
        switch server.proto {
        case .vless, .vmess: return "xxxxxxxx-xxxx-xxxx-xxxx-xxxxxxxxxxxx"
        case .ssh: return "password or ~/.ssh/id_ed25519"
        default: return "password"
        }
    }

    private func darkField(_ title: String, placeholder: String, text: Binding<String>) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.white.opacity(0.7))
            TextField(placeholder, text: text)
                .textFieldStyle(.plain)
                .font(.system(size: 12))
                .foregroundStyle(.white)
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .background(RoundedRectangle(cornerRadius: 9).fill(Color.black.opacity(0.55)))
                .overlay(RoundedRectangle(cornerRadius: 9).stroke(Color.white.opacity(0.09), lineWidth: 1))
        }
    }
}

// MARK: - Dedicated Rules Panel Components

private struct RuleTrafficFlowBadge: View {
    let source: String
    let destination: String
    let color: Color

    var body: some View {
        HStack(spacing: 4.5) {
            Text(source)
                .font(.system(size: 9.5, weight: .medium))
                .foregroundStyle(.white.opacity(0.62))
            Image(systemName: "arrow.right")
                .font(.system(size: 8, weight: .bold))
                .foregroundStyle(color.opacity(0.85))
            Text(destination)
                .font(.system(size: 9.5, weight: .bold))
                .foregroundStyle(color)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 3.5)
        .background(Capsule().fill(color.opacity(0.11)))
        .overlay(Capsule().stroke(color.opacity(0.24), lineWidth: 0.8))
    }
}

private struct RuleCategoryHeaderView: View {
    let category: String
    let enabledCount: Int
    let totalCount: Int
    let isCollapsed: Bool
    let allEnabled: Bool
    let onToggleCollapse: () -> Void
    let onToggleAll: () -> Void

    @State private var isHovered: Bool = false

    var body: some View {
        let countColor: Color = enabledCount > 0 ? .cyan : .white.opacity(0.42)
        let countBg: Color = enabledCount > 0 ? Color.cyan.opacity(0.14) : Color.white.opacity(0.07)
        let headerFill: Color = isHovered ? Color.white.opacity(0.075) : Color.white.opacity(0.048)

        HStack(spacing: 8) {
            Button(action: onToggleCollapse) {
                HStack(spacing: 7) {
                    Image(systemName: isCollapsed ? "chevron.right" : "chevron.down")
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(.white.opacity(0.48))
                        .frame(width: 11)

                    Text(category)
                        .font(.system(size: 11.5, weight: .bold))
                        .foregroundStyle(.white.opacity(0.92))

                    Text("\(enabledCount)/\(totalCount)")
                        .font(.system(size: 9, weight: .bold, design: .monospaced))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1.5)
                        .background(Capsule().fill(countBg))
                        .foregroundStyle(countColor)

                    Spacer()
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            Button(action: onToggleAll) {
                Text(allEnabled ? "Disable All" : "Enable All")
                    .font(.system(size: 9.5, weight: .semibold))
                    .foregroundStyle(.white.opacity(isHovered ? 0.78 : 0.45))
                    .padding(.horizontal, 7.5)
                    .padding(.vertical, 2.5)
                    .background(Capsule().fill(Color.white.opacity(isHovered ? 0.11 : 0.05)))
                    .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .opacity(isHovered || !allEnabled ? 1.0 : 0.0)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(headerFill))
        .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).stroke(Color.white.opacity(isHovered ? 0.10 : 0.05), lineWidth: 0.8))
        .onHover { hovering in
            withAnimation(.easeOut(duration: 0.12)) {
                isHovered = hovering
            }
        }
    }
}

private struct ActiveConnectionCardRow: View {
    let conn: VPNLiveConnection
    let upstreamLabel: String
    let group: VPNRoutingGroup?
    let allVPNGroups: [VPNRoutingGroup]
    let isSharedGroup: Bool
    let isGroupOwner: Bool
    let canSetDefault: Bool
    let isBusy: Bool
    let onAssignGroup: (String) -> Void
    let onMakeGroupOwner: () -> Void
    let onCreateGroup: () -> Void
    let onSetDefault: () -> Void
    let onDisconnect: () -> Void

    var body: some View {
        let isSystem = conn.upstream.isSystemNetwork
        let slotColor: Color = conn.isDefault ? .green : .purple
        let pathColor: Color = isSystem ? .cyan : .orange
        let ifaceDetail: String = conn.iface.isEmpty
            ? ""
            : (conn.tunnelIP.isEmpty ? conn.iface : "\(conn.iface) · \(conn.tunnelIP)")
        let groupColor: Color = group?.accentColor ?? .cyan
        let groupTitle: String = group?.name ?? "General"

        return HStack(spacing: 8) {
            Text(conn.slotLabel)
                .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                .padding(.horizontal, 6.5)
                .padding(.vertical, 3)
                .background(Capsule().fill(slotColor.opacity(0.24)))
                .foregroundStyle(slotColor)

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 5) {
                    Text(conn.serverName)
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                    if conn.isDefault {
                        Text("DEFAULT")
                            .font(.system(size: 7.5, weight: .bold, design: .monospaced))
                            .padding(.horizontal, 4.5)
                            .padding(.vertical, 1)
                            .background(Capsule().fill(Color.green.opacity(0.22)))
                            .foregroundStyle(.green)
                    }
                    if isSharedGroup {
                        if isGroupOwner {
                            Text("OWNER")
                                .font(.system(size: 7.5, weight: .bold, design: .monospaced))
                                .padding(.horizontal, 4.5)
                                .padding(.vertical, 1)
                                .background(Capsule().fill(groupColor.opacity(0.22)))
                                .foregroundStyle(groupColor)
                        } else {
                            Button("STANDBY", action: onMakeGroupOwner)
                                .font(.system(size: 7.5, weight: .bold, design: .monospaced))
                                .padding(.horizontal, 4.5)
                                .padding(.vertical, 1)
                                .background(Capsule().fill(Color.orange.opacity(0.20)))
                                .foregroundStyle(.orange)
                                .buttonStyle(.plain)
                                .help("Click to make \(conn.serverName) the active owner of \(groupTitle)")
                        }
                    }
                }
                HStack(spacing: 5) {
                    Text(isSystem ? "System Network" : "Via \(upstreamLabel)")
                        .font(.system(size: 9, weight: .semibold))
                        .padding(.horizontal, 5)
                        .padding(.vertical, 0.5)
                        .background(Capsule().fill(pathColor.opacity(0.16)))
                        .foregroundStyle(pathColor)
                        .lineLimit(1)
                    if !ifaceDetail.isEmpty {
                        Text(ifaceDetail)
                            .font(.system(size: 9, design: .monospaced))
                            .foregroundStyle(.white.opacity(0.45))
                            .lineLimit(1)
                    }
                }
            }

            Spacer(minLength: 4)

            if conn.proto != .systemVPN {
                Menu {
                    Text("Assign to Routing Group")
                    ForEach(allVPNGroups) { g in
                        Button {
                            onAssignGroup(g.id)
                        } label: {
                            Label(g.name, systemImage: g.id == group?.id ? "checkmark.circle.fill" : "circle")
                        }
                    }
                    Divider()
                    Button("+ New Group…", action: onCreateGroup)
                } label: {
                    Text(groupTitle)
                        .font(.system(size: 9, weight: .bold))
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3.5)
                        .background(Capsule().fill(groupColor.opacity(0.18)))
                        .foregroundStyle(groupColor)
                        .contentShape(Capsule())
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .help("Assign \(conn.serverName) to a Routing Group")
            }

            if canSetDefault {
                Button("Default", action: onSetDefault)
                    .font(.system(size: 9, weight: .bold))
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3.5)
                    .background(Capsule().fill(Color.white.opacity(0.09)))
                    .foregroundStyle(.white.opacity(0.8))
                    .buttonStyle(.plain)
                    .disabled(isBusy)
                    .help("Send unmatched default traffic through \(conn.serverName)")
            }

            Button(action: onDisconnect) {
                Image(systemName: "xmark")
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(.red.opacity(0.9))
                    .frame(width: 21, height: 21)
                    .background(Circle().fill(Color.red.opacity(0.16)))
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .disabled(isBusy)
            .help("Disconnect \(conn.serverName)")
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 6)
        .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Color.black.opacity(0.32)))
    }
}

private struct GlobalDefaultRouteCard: View {
    let groups: [VPNRoutingGroup]
    let defaultGroupID: String
    let ownerLabel: (String) -> String
    let isLive: (String) -> Bool
    let onSelectDefault: (String) -> Void
    let needsApply: Bool
    let isRefreshing: Bool
    let onApply: () -> Void

    var body: some View {
        let selectedGroup = groups.first(where: { $0.id == defaultGroupID })
        let live = isLive(defaultGroupID)
        let accent: Color = selectedGroup?.accentColor ?? .green
        let bg: Color = needsApply ? Color.orange.opacity(0.24) : Color.white.opacity(0.08)
        let fg: Color = needsApply ? .orange : (isRefreshing ? .white.opacity(0.45) : .white.opacity(0.85))

        return HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text("ALL UNMATCHED TRAFFIC")
                    .font(.system(size: 8.5, weight: .bold, design: .monospaced))
                    .foregroundStyle(.white.opacity(0.48))
                HStack(spacing: 5) {
                    Circle()
                        .fill(live ? Color.green : Color.orange)
                        .frame(width: 6, height: 6)
                    Text(ownerLabel(defaultGroupID))
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(.white.opacity(0.82))
                        .lineLimit(1)
                }
            }

            Spacer(minLength: 4)

            Menu {
                ForEach(groups) { g in
                    Button {
                        onSelectDefault(g.id)
                    } label: {
                        Label("\(g.name) (\(ownerLabel(g.id)))", systemImage: g.id == defaultGroupID ? "checkmark.circle.fill" : "circle")
                    }
                }
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "arrow.right")
                        .font(.system(size: 8.5, weight: .bold))
                    Text(selectedGroup?.name ?? "Direct")
                        .font(.system(size: 10.5, weight: .bold))
                    Image(systemName: "chevron.down")
                        .font(.system(size: 7.5, weight: .bold))
                        .opacity(0.7)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(Capsule().fill(accent.opacity(0.20)))
                .overlay(Capsule().stroke(accent.opacity(0.45), lineWidth: 1))
                .foregroundStyle(accent)
                .contentShape(Capsule())
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()

            Button(action: onApply) {
                HStack(spacing: 4) {
                    Image(systemName: needsApply ? "bolt.fill" : "arrow.clockwise")
                        .font(.system(size: 9.5, weight: .bold))
                    Text(isRefreshing ? "Applying…" : (needsApply ? "Apply" : "Refresh"))
                        .font(.system(size: 10, weight: .bold))
                }
                .padding(.horizontal, 9)
                .padding(.vertical, 5)
                .background(Capsule().fill(bg))
                .foregroundStyle(fg)
                .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .disabled(isRefreshing)
        }
        .padding(.horizontal, 11)
        .padding(.vertical, 8)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.white.opacity(0.045)))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(Color.white.opacity(0.08), lineWidth: 1))
        .padding(.horizontal, 18)
    }
}

private struct RoutingConflictBanner: View {
    let conflicts: [VPNRoutingConflict]
    @Binding var isExpanded: Bool
    let onJumpToConflict: (VPNRoutingConflict) -> Void

    var body: some View {
        let errorCount = conflicts.filter { $0.severity == .error }.count
        let warnCount = conflicts.count - errorCount
        let bannerColor: Color = errorCount > 0 ? .red : .orange
        let summaryParts: [String] = [
            errorCount > 0 ? "\(errorCount) duplicate\(errorCount == 1 ? "" : "s")" : "",
            warnCount > 0 ? "\(warnCount) note\(warnCount == 1 ? "" : "s")" : ""
        ].filter { !$0.isEmpty }

        return VStack(alignment: .leading, spacing: 6) {
            Button {
                withAnimation(.easeOut(duration: 0.14)) {
                    isExpanded.toggle()
                }
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: errorCount > 0 ? "exclamationmark.triangle.fill" : "info.circle.fill")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(bannerColor)
                    Text("Routing Check: \(summaryParts.joined(separator: " · "))")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(bannerColor)
                    Spacer()
                    Image(systemName: isExpanded ? "chevron.up" : "chevron.down")
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(bannerColor.opacity(0.8))
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if isExpanded {
                ScrollView(.vertical, showsIndicators: true) {
                    VStack(alignment: .leading, spacing: 5) {
                        ForEach(conflicts) { c in
                            HStack(spacing: 6) {
                                Circle()
                                    .fill(c.severity == .error ? Color.red : Color.orange)
                                    .frame(width: 5, height: 5)
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(c.title)
                                        .font(.system(size: 10, weight: .semibold))
                                        .foregroundStyle(.white.opacity(0.9))
                                        .lineLimit(1)
                                    Text(c.detail)
                                        .font(.system(size: 9))
                                        .foregroundStyle(.white.opacity(0.55))
                                        .lineLimit(2)
                                }
                                Spacer()
                                if c.groupID != nil {
                                    Button("Open") { onJumpToConflict(c) }
                                        .font(.system(size: 9, weight: .bold))
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 2)
                                        .background(Capsule().fill(Color.white.opacity(0.10)))
                                        .foregroundStyle(.white.opacity(0.85))
                                        .buttonStyle(.plain)
                                }
                            }
                        }
                    }
                    .padding(.vertical, 2)
                }
                .frame(maxHeight: 150)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(bannerColor.opacity(0.11)))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(bannerColor.opacity(0.32), lineWidth: 1))
        .padding(.horizontal, 18)
    }
}

private struct GroupRuleRowView: View {
    let rule: VPNRule
    let currentGroup: VPNRoutingGroup
    let otherGroups: [VPNRoutingGroup]
    let showCategoryPill: Bool
    let resolvedIPs: [String]
    let conflictNote: (text: String, isError: Bool)?
    let onMoveToGroup: (String) -> Void
    let onEditTag: () -> Void
    let onToggle: () -> Void
    let onDelete: () -> Void
    let onCopy: () -> Void

    @State private var isHovered: Bool = false

    var body: some View {
        let accent: Color = currentGroup.accentColor
        let typeBg: Color = rule.type.accentColor.opacity(rule.enabled ? 0.18 : 0.07)
        let typeFg: Color = rule.type.accentColor.opacity(rule.enabled ? 1.0 : 0.42)
        let targetColor: Color = rule.enabled ? Color.white.opacity(0.95) : Color.white.opacity(0.38)
        let subtitle: String? = rule.patternSummary ?? (rule.label.isEmpty ? nil : rule.label)
        let rowFill: Color = isHovered ? accent.opacity(rule.enabled ? 0.10 : 0.04) : Color.white.opacity(rule.enabled ? 0.038 : 0.018)
        let rowStroke: Color = isHovered ? accent.opacity(0.30) : Color.white.opacity(0.05)

        return HStack(spacing: 9) {
            Text(rule.type.shortLabel)
                .font(.system(size: 8.5, weight: .bold, design: .monospaced))
                .frame(width: 32, height: 22)
                .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(typeBg))
                .foregroundStyle(typeFg)

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 5) {
                    Text(rule.target)
                        .font(.system(size: 11.5, weight: .semibold, design: .monospaced))
                        .strikethrough(!rule.enabled, color: Color.white.opacity(0.32))
                        .foregroundStyle(targetColor)
                        .lineLimit(1)

                    if let conflictNote {
                        let cColor: Color = conflictNote.isError ? .red : .purple
                        Text(conflictNote.text)
                            .font(.system(size: 8, weight: .bold))
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1.5)
                            .background(Capsule().fill(cColor.opacity(0.20)))
                            .foregroundStyle(cColor)
                            .lineLimit(1)
                    }

                    if showCategoryPill {
                        Text(rule.resolvedCategory)
                            .font(.system(size: 8.5, weight: .semibold))
                            .padding(.horizontal, 5.5)
                            .padding(.vertical, 1.5)
                            .background(Capsule().fill(Color.white.opacity(0.08)))
                            .foregroundStyle(.white.opacity(0.55))
                    }
                }

                if subtitle != nil || !resolvedIPs.isEmpty {
                    HStack(spacing: 6) {
                        if let subtitle {
                            Text(subtitle)
                                .font(.system(size: 9.5))
                                .foregroundStyle(.white.opacity(0.45))
                                .lineLimit(1)
                        }
                        if !resolvedIPs.isEmpty {
                            let extra = max(0, resolvedIPs.count - 2)
                            let text = resolvedIPs.prefix(2).joined(separator: ", ") + (extra > 0 ? " +\(extra)" : "")
                            Text(text)
                                .font(.system(size: 8.5, weight: .medium, design: .monospaced))
                                .padding(.horizontal, 4.5)
                                .padding(.vertical, 0.5)
                                .background(RoundedRectangle(cornerRadius: 4, style: .continuous).fill(Color.green.opacity(0.11)))
                                .foregroundStyle(.green.opacity(0.85))
                        }
                    }
                }
            }

            Spacer(minLength: 4)

            HStack(spacing: 3) {
                if !otherGroups.isEmpty {
                    Menu {
                        Text("Move to Group")
                        ForEach(otherGroups) { g in
                            Button(g.name) { onMoveToGroup(g.id) }
                        }
                    } label: {
                        Text("Move")
                            .font(.system(size: 8.5, weight: .bold))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2.5)
                            .background(Capsule().fill(accent.opacity(0.18)))
                            .foregroundStyle(accent)
                            .contentShape(Capsule())
                    }
                    .menuStyle(.borderlessButton)
                    .menuIndicator(.hidden)
                    .fixedSize()
                }

                Button(action: onEditTag) {
                    Image(systemName: "tag")
                        .font(.system(size: 9.5))
                        .foregroundStyle(.white.opacity(0.6))
                        .frame(width: 21, height: 21)
                        .background(Circle().fill(Color.white.opacity(0.06)))
                }
                .buttonStyle(.plain)

                Button(action: onDelete) {
                    Image(systemName: "trash")
                        .font(.system(size: 9.5))
                        .foregroundStyle(.red.opacity(0.85))
                        .frame(width: 21, height: 21)
                        .background(Circle().fill(Color.red.opacity(0.11)))
                }
                .buttonStyle(.plain)
            }
            .opacity(isHovered ? 1.0 : 0.0)
            .allowsHitTesting(isHovered)

            Toggle("", isOn: Binding(get: { rule.enabled }, set: { _ in onToggle() }))
                .toggleStyle(.switch)
                .controlSize(.mini)
                .labelsHidden()
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6.5)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(rowFill))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(rowStroke, lineWidth: 0.8))
        .onHover { hovering in
            withAnimation(.easeOut(duration: 0.12)) {
                isHovered = hovering
            }
        }
        .contextMenu {
            Button("Copy Target", action: onCopy)
            Button("Edit Tag…", action: onEditTag)
            if !otherGroups.isEmpty {
                Menu("Move to Group") {
                    ForEach(otherGroups) { g in
                        Button(g.name) { onMoveToGroup(g.id) }
                    }
                }
            }
            Divider()
            Button(rule.enabled ? "Disable" : "Enable", action: onToggle)
            Button("Delete", role: .destructive, action: onDelete)
        }
    }
}

private struct ConfigGroupEditorSheet: View {
    let isEditing: Bool
    @Binding var name: String
    let onCancel: () -> Void
    let onSave: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(isEditing ? "Rename Config Group" : "New Config Group")
                .font(.system(size: 15, weight: .bold))
            TextField("Group name (e.g. Europe, Work, Backup)", text: $name)
                .textFieldStyle(.roundedBorder)
                .onSubmit {
                    if !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        onSave()
                    }
                }
            HStack {
                Spacer()
                Button("Cancel", action: onCancel)
                Button(isEditing ? "Save" : "Create", action: onSave)
                    .buttonStyle(.borderedProminent)
                    .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(20)
        .frame(width: 330)
        .preferredColorScheme(.dark)
    }
}

private struct RoutingGroupEditorSheet: View {
    let isEditing: Bool
    @Binding var name: String
    @Binding var colorHex: String
    let onCancel: () -> Void
    let onSave: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(isEditing ? "Edit Routing Group" : "New Routing Group")
                .font(.system(size: 15, weight: .bold))
            TextField("Group name (e.g. Uni, Work, Gaming)", text: $name)
                .textFieldStyle(.roundedBorder)

            VStack(alignment: .leading, spacing: 6) {
                Text("Color")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.secondary)
                HStack(spacing: 8) {
                    ForEach(VPNRoutingGroup.presetColorHexes, id: \.self) { hex in
                        let c = VPNRoutingGroup.color(fromHex: hex)
                        Button {
                            colorHex = hex
                        } label: {
                            Circle()
                                .fill(c)
                                .frame(width: 22, height: 22)
                                .overlay(
                                    Circle().stroke(Color.white, lineWidth: colorHex == hex ? 2.5 : 0)
                                )
                        }
                        .buttonStyle(.plain)
                    }
                }
            }

            HStack {
                Spacer()
                Button("Cancel", action: onCancel)
                Button(isEditing ? "Save" : "Create", action: onSave)
                    .buttonStyle(.borderedProminent)
                    .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(20)
        .frame(width: 340)
        .preferredColorScheme(.dark)
    }
}

private struct RuleRowView: View {
    let rule: VPNRule
    let isSecondaryScope: Bool
    let showCategoryPill: Bool
    let resolvedIPs: [String]
    let overriddenBypass: String?
    let targetBadge: String?
    let availableServers: [VPNServerConfig]
    let liveSlotMap: [String: String]
    let onMove: () -> Void
    let onAssignDestination: (VPNRuleTarget, String?) -> Void
    let onEditTag: () -> Void
    let onToggle: () -> Void
    let onDelete: () -> Void
    let onCopy: () -> Void

    @State private var isHovered: Bool = false

    var body: some View {
        let typeBg: Color = rule.type.accentColor.opacity(rule.enabled ? 0.18 : 0.07)
        let typeStroke: Color = rule.type.accentColor.opacity(rule.enabled ? 0.28 : 0.10)
        let typeFg: Color = rule.type.accentColor.opacity(rule.enabled ? 1.0 : 0.42)
        let targetColor: Color = rule.enabled ? Color.white.opacity(0.95) : Color.white.opacity(0.38)
        let subtitle: String? = rule.patternSummary ?? (rule.label.isEmpty ? nil : rule.label)
        let subtitleColor: Color = rule.type == .pattern ? Color.purple.opacity(0.78) : Color.white.opacity(0.42)
        let extraIPCount: Int = max(0, resolvedIPs.count - 2)
        let resolvedIPText: String = resolvedIPs.prefix(2).joined(separator: ", ") + (extraIPCount > 0 ? " +\(extraIPCount)" : "")
        let moveLabel: String = isSecondaryScope ? "→ V1" : "→ V2"
        let moveColor: Color = isSecondaryScope ? .cyan : .purple
        let catBg: Color = rule.tag.isEmpty ? Color.white.opacity(0.08) : Color.purple.opacity(0.18)
        let catFg: Color = rule.tag.isEmpty ? Color.white.opacity(0.55) : Color.purple

        let rowFill: Color = {
            if isSecondaryScope && rule.enabled {
                return Color.purple.opacity(isHovered ? 0.10 : 0.06)
            }
            if isHovered {
                return Color.white.opacity(rule.enabled ? 0.075 : 0.04)
            }
            return Color.white.opacity(rule.enabled ? 0.038 : 0.018)
        }()

        let rowStroke: Color = {
            if isSecondaryScope && rule.enabled {
                return Color.purple.opacity(isHovered ? 0.42 : 0.24)
            }
            return isHovered ? Color.white.opacity(0.11) : Color.white.opacity(0.04)
        }()

        HStack(spacing: 9) {
            Text(rule.type.shortLabel)
                .font(.system(size: 8.5, weight: .bold, design: .monospaced))
                .frame(width: 32, height: 22)
                .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(typeBg))
                .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).stroke(typeStroke, lineWidth: 0.7))
                .foregroundStyle(typeFg)

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(rule.target)
                        .font(.system(size: 11.5, weight: .semibold, design: .monospaced))
                        .strikethrough(!rule.enabled, color: Color.white.opacity(0.32))
                        .foregroundStyle(targetColor)
                        .lineLimit(1)

                    if let targetBadge, isSecondaryScope {
                        Text(targetBadge)
                            .font(.system(size: 8, weight: .bold, design: .monospaced))
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1.5)
                            .background(Capsule().fill(Color.purple.opacity(0.22)))
                            .foregroundStyle(.purple)
                    }

                    if let overriddenBypass {
                        Text("Overrides \(overriddenBypass)")
                            .font(.system(size: 8, weight: .bold))
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1.5)
                            .background(Capsule().fill(Color.purple.opacity(0.20)))
                            .foregroundStyle(.purple)
                            .help("More specific than \(overriddenBypass), so it routes via VPN 2 instead of Bypass.")
                    }

                    if showCategoryPill {
                        Text(rule.resolvedCategory)
                            .font(.system(size: 8.5, weight: .semibold))
                            .padding(.horizontal, 5.5)
                            .padding(.vertical, 1.5)
                            .background(Capsule().fill(catBg))
                            .foregroundStyle(catFg)
                    }
                }

                if subtitle != nil || !resolvedIPs.isEmpty {
                    HStack(spacing: 6) {
                        if let subtitle {
                            Text(subtitle)
                                .font(.system(size: 9.5))
                                .foregroundStyle(subtitleColor)
                                .lineLimit(1)
                        }
                        if !resolvedIPs.isEmpty {
                            Text(resolvedIPText)
                                .font(.system(size: 8.5, weight: .medium, design: .monospaced))
                                .padding(.horizontal, 4.5)
                                .padding(.vertical, 0.5)
                                .background(RoundedRectangle(cornerRadius: 4, style: .continuous).fill(Color.green.opacity(0.11)))
                                .foregroundStyle(.green.opacity(0.85))
                                .help(resolvedIPs.joined(separator: "\n"))
                        }
                    }
                }
            }

            Spacer(minLength: 4)

            // Hover-revealed secondary actions keep long lists calm and scannable
            HStack(spacing: 3) {
                Menu {
                    Button("Direct (System Network)") { onAssignDestination(.direct, nil) }
                    Button("VPN 1 (Default)") { onAssignDestination(.primary, nil) }
                    Button("VPN 2 (Legacy Slot)") { onAssignDestination(.secondary, nil) }
                    if !availableServers.isEmpty {
                        Divider()
                        ForEach(availableServers) { srv in
                            let slotPrefix = liveSlotMap[srv.id].map { "\($0) · " } ?? ""
                            Button("\(slotPrefix)\(srv.displayName)") {
                                onAssignDestination(.server, srv.id)
                            }
                        }
                    }
                } label: {
                    Text(targetBadge ?? moveLabel)
                        .font(.system(size: 8, weight: .bold, design: .monospaced))
                        .padding(.horizontal, 5.5)
                        .padding(.vertical, 2.5)
                        .background(Capsule().fill(moveColor.opacity(0.16)))
                        .foregroundStyle(moveColor)
                        .contentShape(Capsule())
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .help("Route this rule to Direct, Default VPN, or any specific VPN connection")

                Button(action: onEditTag) {
                    Image(systemName: "tag")
                        .font(.system(size: 9.5))
                        .foregroundStyle(rule.tag.isEmpty ? Color.white.opacity(0.55) : Color.purple)
                        .frame(width: 21, height: 21)
                        .background(Circle().fill(Color.white.opacity(0.06)))
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .help("Edit tag (\(rule.resolvedCategory))")

                Button(action: onDelete) {
                    Image(systemName: "trash")
                        .font(.system(size: 9.5))
                        .foregroundStyle(.red.opacity(0.85))
                        .frame(width: 21, height: 21)
                        .background(Circle().fill(Color.red.opacity(0.11)))
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .help("Delete rule")
            }
            .opacity(isHovered ? 1.0 : 0.0)
            .allowsHitTesting(isHovered)

            Toggle("", isOn: Binding(get: { rule.enabled }, set: { _ in onToggle() }))
                .toggleStyle(.switch)
                .controlSize(.mini)
                .labelsHidden()
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6.5)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(rowFill))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(rowStroke, lineWidth: 0.8))
        .onHover { hovering in
            withAnimation(.easeOut(duration: 0.12)) {
                isHovered = hovering
            }
        }
        .contextMenu {
            Button("Copy Target", action: onCopy)
            Button("Edit Tag…", action: onEditTag)
            Button(isSecondaryScope ? "Move to VPN 1 Rules" : "Move to VPN 2 URLs", action: onMove)
            Divider()
            Button(rule.enabled ? "Disable" : "Enable", action: onToggle)
            Button("Delete", role: .destructive, action: onDelete)
        }
    }
}
