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

private enum RuleRouteFilter: String, CaseIterable, Identifiable {
    case all = "All"
    case direct = "Bypass"
    case primary = "VPN 1"
    case secondary = "VPN 2"

    var id: String { rawValue }

    var target: VPNRuleTarget? {
        switch self {
        case .all: return nil
        case .direct: return .direct
        case .primary: return .primary
        case .secondary: return .secondary
        }
    }

    var accentColor: Color {
        switch self {
        case .all: return .white
        case .direct: return .green
        case .primary: return .cyan
        case .secondary: return .purple
        }
    }
}

struct VPNConfigWindowView: View {
    @EnvironmentObject var vpnService: VPNService
    @State private var activeTab: VPNManagerTab = .configs
    @State private var sortMode: SortMode = .ping
    @State private var editingServer: VPNServerConfig? = nil
    @State private var isEditingNew: Bool = false
    @State private var showAddSubSheet: Bool = false
    @State private var collapsedGroups: Set<String> = []

    // Add Subscription Sheet state
    @State private var subName: String = ""
    @State private var subURL: String = ""
    @State private var isAddingSub: Bool = false

    // Rules tab state
    @State private var newRuleTarget: String = ""
    @State private var newRuleLabel: String = ""
    @State private var newRuleTag: String = ""
    @State private var newRuleTypeOverride: VPNRuleType? = nil
    @State private var newRuleRouteTarget: VPNRuleTarget = .auto
    @State private var ruleSearchText: String = ""
    @State private var selectedRuleCategory: String = "All"
    @State private var selectedRuleKindFilter: RuleKindFilter = .all
    @State private var selectedRuleRouteFilter: RuleRouteFilter = .all
    @State private var collapsedRuleCategories: Set<String> = []
    @State private var duplicateRuleAlert: String? = nil
    @State private var duplicateExistingRule: VPNRule? = nil
    @State private var editingTagRule: VPNRule? = nil
    @State private var editingTagText: String = ""
    @State private var showSDRSheet: Bool = false
    @State private var sdrPops: [SDRPop] = []
    @State private var isLoadingSDR: Bool = false
    @State private var showResetNetworkAlert: Bool = false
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
                ServerEditorView(
                    server: serverToEdit,
                    isNew: isEditingNew,
                    onCancel: { editingServer = nil },
                    onSave: { updated in
                        vpnService.saveServer(updated)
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
        .sheet(isPresented: $showAddSubSheet) {
            addSubscriptionSheet
        }
        .sheet(isPresented: $showSDRSheet) {
            sdrPickerSheet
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
                        Text(vpnService.liveStatus.iface)
                            .font(.system(size: 10, weight: .semibold, design: .monospaced))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Capsule().fill(Color.green.opacity(0.20)))
                            .foregroundStyle(.green)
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
                        Text("+ \(vpnService.liveStatus.secondaryLabel)")
                            .font(.system(size: 10, weight: .bold))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Capsule().fill(Color.purple.opacity(0.24)))
                            .foregroundStyle(.purple)
                            .lineLimit(1)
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
                // 1. Local Configs Group
                let localServers = sorted(vpnService.store.servers.filter { $0.groupID == "local" })
                groupSection(
                    id: "local",
                    title: "Local",
                    count: localServers.count,
                    subtitle: localServers.isEmpty ? "Click + Add to paste or create a server" : "Manual & clipboard configs",
                    servers: localServers,
                    subscription: nil
                )

                // 2. Subscription Groups
                ForEach(vpnService.store.subscriptions) { sub in
                    let subServers = sorted(vpnService.store.servers.filter { $0.groupID == sub.id })
                    groupSection(
                        id: sub.id,
                        title: sub.name,
                        count: subServers.count,
                        subtitle: sub.lastUpdated.map { "Updated \($0.formatted(date: .abbreviated, time: .shortened))" } ?? sub.url,
                        servers: subServers,
                        subscription: sub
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
                        subscription: nil
                    )
                }
            }
            .padding(.horizontal, 18)
            .padding(.bottom, 6)
        }
    }

    @ViewBuilder
    private func groupSection(
        id: String,
        title: String,
        count: Int,
        subtitle: String,
        servers: [VPNServerConfig],
        subscription: VPNSubscription?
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

                    if let sub = subscription {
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
        let isSelected = vpnService.store.selectedServerID == srv.id
        let isConnected = vpnService.isServerConnected(srv)
        let pingVal = vpnService.pings[srv.id]

        return HStack(spacing: 10) {
            Button {
                vpnService.selectServer(srv)
            } label: {
                HStack(spacing: 10) {
                    // Status dot
                    Circle()
                        .fill(isConnected ? Color.green : (isSelected ? srv.proto.accentColor : Color.white.opacity(0.22)))
                        .frame(width: 7, height: 7)
                        .shadow(color: isConnected ? .green.opacity(0.7) : .clear, radius: 4)

                    // Protocol capsule badge
                    Text(srv.proto.shortLabel)
                        .font(.system(size: 9, weight: .bold, design: .monospaced))
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(Capsule().fill(srv.proto.accentColor.opacity(isSelected ? 0.30 : 0.16)))
                        .foregroundStyle(srv.proto.accentColor)
                        .frame(width: 48)

                    VStack(alignment: .leading, spacing: 2) {
                        Text(srv.displayName)
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(.white)
                            .lineLimit(1)
                        Text(srv.proto == .systemVPN ? srv.extraArgs : srv.maskedEndpoint)
                            .font(.system(size: 10, design: .monospaced))
                            .foregroundStyle(.white.opacity(0.45))
                            .lineLimit(1)
                    }

                    Spacer()

                    if let ms = pingVal {
                        Text(ms < 0 ? "err" : "\(ms)ms")
                            .font(.system(size: 10, weight: .bold, design: .monospaced))
                            .monospacedDigit()
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Capsule().fill(pingColor(ms).opacity(0.20)))
                            .foregroundStyle(pingColor(ms))
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            // Quick Edit, Copy URI & Secondary VPN (#2) pills
            if srv.proto != .systemVPN {
                let isSecConnected = vpnService.isSecondaryServerConnected(srv)
                let showV2Button = vpnService.liveStatus.connected && !isConnected

                HStack(spacing: 5) {
                    if showV2Button {
                        Button {
                            vpnService.toggleSecondaryServer(srv)
                        } label: {
                            Text(isSecConnected ? "V2 ON" : "V2")
                                .font(.system(size: 9, weight: .bold, design: .monospaced))
                                .padding(.horizontal, 7)
                                .padding(.vertical, 4)
                                .background(Capsule().fill(isSecConnected ? Color.purple.opacity(0.35) : Color.purple.opacity(0.16)))
                                .foregroundStyle(.purple)
                                .contentShape(Capsule())
                        }
                        .buttonStyle(.plain)
                        .disabled(vpnService.isBusy)
                        .help(isSecConnected ? "Disconnect as Secondary VPN #2" : "Connect simultaneously as Secondary VPN #2")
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
                }
            }
        }
        .padding(.horizontal, 11)
        .padding(.vertical, 8)
        .background(
            RoundedRectangle(cornerRadius: 11)
                .fill(isConnected ? Color.green.opacity(0.11) : (isSelected ? Color.white.opacity(0.11) : Color.white.opacity(0.04)))
                .overlay(
                    RoundedRectangle(cornerRadius: 11)
                        .stroke(
                            isConnected ? Color.green.opacity(0.45) : (isSelected ? Color.white.opacity(0.22) : Color.white.opacity(0.06)),
                            lineWidth: 1
                        )
                )
        )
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

    private var ruleCategories: [(name: String, count: Int)] {
        let rules = vpnService.activeRules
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

    private var effectiveNewRuleTarget: VPNRuleTarget {
        if newRuleRouteTarget == .auto {
            return vpnService.store.mode == .vpnDefault ? .direct : .primary
        }
        return newRuleRouteTarget
    }

    private func routeFilterCount(_ filter: RuleRouteFilter) -> Int {
        let rules = vpnService.activeRules
        guard let target = filter.target else { return rules.count }
        let mode = vpnService.store.mode
        return rules.filter { $0.resolvedTarget(for: mode) == target }.count
    }

    /// Returns a broader enabled Bypass domain suffix (e.g. `*.ir`) overridden by a more-specific V2/V1 rule.
    private func overriddenBypassTarget(for rule: VPNRule, in allRules: [VPNRule]) -> String? {
        guard rule.enabled else { return nil }
        let mode = vpnService.store.mode
        let target = rule.resolvedTarget(for: mode)
        guard target == .secondary || target == .primary else { return nil }
        guard case .suffix(let sub) = SingBoxDomainMatcher.compile(target: rule.target, type: rule.type) else {
            return nil
        }
        var bestMatch: String? = nil
        for other in allRules where other.id != rule.id && other.enabled {
            guard other.resolvedTarget(for: mode) == .direct else { continue }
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
        let mode = vpnService.store.mode
        return vpnService.activeRules.filter { rule in
            if selectedRuleCategory != "All" && rule.resolvedCategory != selectedRuleCategory {
                return false
            }
            if let routeTarget = selectedRuleRouteFilter.target,
               rule.resolvedTarget(for: mode) != routeTarget {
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
                let hay = "\(rule.target) \(rule.label) \(rule.resolvedCategory) \(rule.type.label) \(rule.resolvedTarget(for: mode).label)".lowercased()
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
        let allRules = vpnService.activeRules
        let visibleRules = filteredRules
        let shouldGroup = selectedRuleCategory == "All"
            && selectedRuleRouteFilter == .all
            && ruleSearchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let secondaryCount = routeFilterCount(.secondary)
        let secondaryActive = vpnService.liveStatus.secondaryConnected

        return VStack(alignment: .leading, spacing: 9) {
            // 1. Top Bar: Mode Switcher + Presets Menu + Apply/Refresh + Bulk Menu
            HStack(spacing: 7) {
                Picker("", selection: Binding(
                    get: { vpnService.store.mode },
                    set: {
                        vpnService.setMode($0)
                        selectedRuleCategory = "All"
                        selectedRuleRouteFilter = .all
                        newRuleRouteTarget = .auto
                        duplicateRuleAlert = nil
                        duplicateExistingRule = nil
                    }
                )) {
                    ForEach(VPNRouteMode.allCases) { m in
                        Text(m.shortTitle).tag(m)
                    }
                }
                .pickerStyle(.segmented)

                // Compact Presets Dropdown (frees up an entire row!)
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
                            .font(.system(size: 10, weight: .bold))
                        Text("Presets")
                            .font(.system(size: 10.5, weight: .semibold))
                        Image(systemName: "chevron.down")
                            .font(.system(size: 7.5, weight: .bold))
                            .opacity(0.7)
                    }
                    .padding(.horizontal, 9)
                    .padding(.vertical, 5.5)
                    .background(Capsule().fill(Color.white.opacity(0.09)))
                    .foregroundStyle(.white.opacity(0.85))
                    .contentShape(Capsule())
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()

                // Live Apply / Refresh Button
                let needsApply = vpnService.hasPendingRuleChanges && vpnService.liveStatus.connected
                Button {
                    vpnService.refreshBypassAndIPs()
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: needsApply ? "bolt.fill" : "arrow.clockwise")
                            .font(.system(size: 10, weight: .bold))
                        Text(vpnService.isRefreshingBypass ? "Applying…" : (needsApply ? "Apply Live" : "Refresh"))
                            .font(.system(size: 10.5, weight: .bold))
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5.5)
                    .background(
                        Capsule().fill(
                            needsApply
                                ? Color.orange.opacity(0.28)
                                : Color.green.opacity(vpnService.isRefreshingBypass ? 0.14 : 0.20)
                        )
                    )
                    .overlay(
                        Capsule().stroke(needsApply ? Color.orange.opacity(0.65) : Color.clear, lineWidth: 1)
                    )
                    .foregroundStyle(needsApply ? .orange : .green)
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .disabled(vpnService.isRefreshingBypass)
                .help("Flush DNS, refresh domain IPs & reload live VPN rules")

                Menu {
                    Button("Enable Visible (\(visibleRules.count))") {
                        vpnService.setRulesEnabled(visibleRules, enabled: true)
                    }
                    Button("Disable Visible (\(visibleRules.count))") {
                        vpnService.setRulesEnabled(visibleRules, enabled: false)
                    }
                    if shouldGroup {
                        Divider()
                        Button("Collapse All Groups") {
                            collapsedRuleCategories = Set(groupedFilteredRules.map(\.category))
                        }
                        Button("Expand All Groups") {
                            collapsedRuleCategories.removeAll()
                        }
                    }
                    Divider()
                    Button("Export Backup JSON…") {
                        vpnService.exportJSONWithDialog()
                    }
                    Button("Import Backup JSON…") {
                        vpnService.importJSONWithDialog()
                    }
                    Divider()
                    Button("Delete Disabled Rules", role: .destructive) {
                        let disabled = allRules.filter { !$0.enabled }
                        vpnService.deleteRules(disabled)
                    }
                    Button("Delete Visible (\(visibleRules.count))", role: .destructive) {
                        vpnService.deleteRules(visibleRules)
                    }
                } label: {
                    Image(systemName: "ellipsis.circle")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.75))
                        .frame(width: 26, height: 26)
                        .contentShape(Circle())
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
            }
            .padding(.horizontal, 18)

            // 1b. Route Overview & Priority Strip
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 5) {
                    ForEach(RuleRouteFilter.allCases) { filter in
                        routeFilterButton(
                            filter,
                            count: routeFilterCount(filter),
                            selected: selectedRuleRouteFilter == filter
                        )
                    }

                    Spacer(minLength: 4)

                    if secondaryActive {
                        HStack(spacing: 4) {
                            Circle()
                                .fill(Color.purple)
                                .frame(width: 5, height: 5)
                            Text("V2: \(vpnService.liveStatus.secondaryLabel)")
                                .font(.system(size: 9.5, weight: .semibold))
                                .foregroundStyle(.purple.opacity(0.9))
                                .lineLimit(1)
                        }
                    } else if secondaryCount > 0 {
                        HStack(spacing: 3) {
                            Image(systemName: "info.circle")
                                .font(.system(size: 9))
                            Text("V2 offline → V1")
                                .font(.system(size: 9, weight: .medium))
                        }
                        .foregroundStyle(.orange.opacity(0.85))
                        .help("No Secondary VPN connected. Rules targeting VPN 2 will safely route via VPN 1 until VPN 2 connects.")
                    }
                }

                let priorityHint: String = vpnService.store.mode == .vpnDefault
                    ? "Default: All → VPN 1 · Most-specific rule wins (e.g. *.iust.ac.ir → V2 overrides *.ir → DIR)"
                    : "Default: All → Direct · Most-specific rule wins (V2 > V1 > DIR on equal specificity)"
                Text(priorityHint)
                    .font(.system(size: 9.5))
                    .foregroundStyle(.white.opacity(0.45))
                    .padding(.horizontal, 2)
            }
            .padding(.horizontal, 18)

            // 2. Unified Smart Add Rule Card
            let addCardStroke: Color = {
                if duplicateRuleAlert != nil { return Color.orange.opacity(0.75) }
                if effectiveNewRuleTarget == .secondary { return Color.purple.opacity(0.45) }
                return Color.white.opacity(0.11)
            }()
            let addInputEmpty = newRuleTarget.trimmingCharacters(in: .whitespaces).isEmpty
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    // Auto-detected or manual type badge
                    Menu {
                        Button("Auto-detect") { newRuleTypeOverride = nil }
                        Divider()
                        ForEach(VPNRuleType.allCases) { t in
                            Button(t.label) { newRuleTypeOverride = t }
                        }
                    } label: {
                        HStack(spacing: 3) {
                            Text(effectiveNewRuleType.shortLabel)
                                .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                            Image(systemName: "chevron.down")
                                .font(.system(size: 7, weight: .bold))
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 5)
                        .background(Capsule().fill(effectiveNewRuleType.accentColor.opacity(0.22)))
                        .foregroundStyle(effectiveNewRuleType.accentColor)
                        .contentShape(Capsule())
                    }
                    .menuStyle(.borderlessButton)
                    .menuIndicator(.hidden)
                    .fixedSize()
                    .help(newRuleTypeOverride == nil ? "Auto-detected rule type (click to override)" : "Manual rule type override")

                    TextField("Domain, pattern (*.ir, *iust*), or IP/CIDR", text: $newRuleTarget)
                        .textFieldStyle(.plain)
                        .font(.system(size: 11.5))
                        .onSubmit { submitNewRule() }
                        .onChange(of: newRuleTarget) { _ in
                            if duplicateRuleAlert != nil {
                                duplicateRuleAlert = nil
                                duplicateExistingRule = nil
                            }
                        }

                    Divider()
                        .frame(height: 14)
                        .overlay(Color.white.opacity(0.12))

                    TextField("Tag", text: $newRuleTag)
                        .textFieldStyle(.plain)
                        .font(.system(size: 11))
                        .frame(width: 68)
                        .onSubmit { submitNewRule() }

                    Button {
                        submitNewRule()
                    } label: {
                        Image(systemName: "plus")
                            .font(.system(size: 11, weight: .bold))
                            .frame(width: 24, height: 24)
                            .background(Circle().fill(effectiveNewRuleTarget.accentColor.opacity(addInputEmpty ? 0.14 : 0.30)))
                            .foregroundStyle(effectiveNewRuleTarget.accentColor)
                            .contentShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .disabled(addInputEmpty)
                    .help("Add rule via \(effectiveNewRuleTarget.label) (Return)")
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .background(RoundedRectangle(cornerRadius: 11).fill(Color.black.opacity(0.50)))
                .overlay(RoundedRectangle(cornerRadius: 11).stroke(addCardStroke, lineWidth: 1))

                // Visible 1-click destination bar
                HStack(spacing: 6) {
                    Text("Route via:")
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.48))

                    ForEach([VPNRuleTarget.direct, VPNRuleTarget.primary, VPNRuleTarget.secondary]) { rt in
                        addRouteDestinationPill(rt)
                    }

                    Spacer(minLength: 4)

                    if effectiveNewRuleTarget == .secondary && !secondaryActive {
                        Text("Connect V2 to activate")
                            .font(.system(size: 9))
                            .foregroundStyle(.orange.opacity(0.8))
                            .lineLimit(1)
                    } else if effectiveNewRuleTarget == .secondary {
                        Text("Overrides Bypass")
                            .font(.system(size: 9, weight: .medium))
                            .foregroundStyle(.purple.opacity(0.85))
                            .lineLimit(1)
                    }
                }
                .padding(.horizontal, 3)

                if let dupMsg = duplicateRuleAlert {
                    HStack(spacing: 6) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .font(.system(size: 10))
                            .foregroundStyle(.orange)
                        Text(dupMsg)
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(.orange)
                            .lineLimit(1)
                        Spacer()
                        if let existing = duplicateExistingRule,
                           existing.resolvedTarget(for: vpnService.store.mode) != effectiveNewRuleTarget {
                            let targetToApply = effectiveNewRuleTarget
                            Button("Route to \(targetToApply.shortLabel)") {
                                vpnService.updateRuleRouteTarget(existing, target: targetToApply)
                                duplicateRuleAlert = nil
                                duplicateExistingRule = nil
                                newRuleTarget = ""
                                newRuleTag = ""
                                newRuleTypeOverride = nil
                            }
                            .font(.system(size: 9.5, weight: .bold))
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2.5)
                            .background(Capsule().fill(targetToApply.accentColor.opacity(0.24)))
                            .foregroundStyle(targetToApply.accentColor)
                            .buttonStyle(.plain)
                        }
                        Button("Dismiss") {
                            duplicateRuleAlert = nil
                            duplicateExistingRule = nil
                        }
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(.white.opacity(0.6))
                        .buttonStyle(.plain)
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(RoundedRectangle(cornerRadius: 8).fill(Color.orange.opacity(0.14)))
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

            // 3. Search + Kind Filter + Category Chips
            VStack(spacing: 7) {
                HStack(spacing: 7) {
                    HStack(spacing: 6) {
                        Image(systemName: "magnifyingglass")
                            .font(.system(size: 10.5, weight: .semibold))
                            .foregroundStyle(.white.opacity(0.4))
                        TextField("Search \(allRules.count) rules…", text: $ruleSearchText)
                            .textFieldStyle(.plain)
                            .font(.system(size: 11))
                        if !ruleSearchText.isEmpty {
                            Button {
                                ruleSearchText = ""
                            } label: {
                                Image(systemName: "xmark.circle.fill")
                                    .font(.system(size: 11))
                                    .foregroundStyle(.white.opacity(0.45))
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal, 9)
                    .padding(.vertical, 5)
                    .background(RoundedRectangle(cornerRadius: 8).fill(Color.white.opacity(0.06)))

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
                            Image(systemName: "line.3.horizontal.decrease.circle")
                                .font(.system(size: 10.5))
                            Text(selectedRuleKindFilter.rawValue)
                                .font(.system(size: 10.5, weight: .semibold))
                            Image(systemName: "chevron.down")
                                .font(.system(size: 7.5, weight: .bold))
                                .opacity(0.7)
                        }
                        .padding(.horizontal, 9)
                        .padding(.vertical, 5)
                        .background(
                            RoundedRectangle(cornerRadius: 8)
                                .fill(selectedRuleKindFilter == .all ? Color.white.opacity(0.06) : Color.cyan.opacity(0.20))
                        )
                        .foregroundStyle(selectedRuleKindFilter == .all ? .white.opacity(0.75) : .cyan)
                        .contentShape(RoundedRectangle(cornerRadius: 8))
                    }
                    .menuStyle(.borderlessButton)
                    .menuIndicator(.hidden)
                    .fixedSize()
                }

                // Category Filter Pills
                if ruleCategories.count > 1 {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 5) {
                            ForEach(ruleCategories, id: \.name) { cat in
                                let selected = selectedRuleCategory == cat.name
                                Button {
                                    withAnimation(.easeInOut(duration: 0.14)) {
                                        selectedRuleCategory = cat.name
                                    }
                                } label: {
                                    HStack(spacing: 4) {
                                        Text(cat.name)
                                            .font(.system(size: 10, weight: selected ? .bold : .medium))
                                        Text("\(cat.count)")
                                            .font(.system(size: 9, weight: .bold, design: .monospaced))
                                            .foregroundStyle(selected ? .cyan.opacity(0.9) : .white.opacity(0.45))
                                    }
                                    .padding(.horizontal, 9)
                                    .padding(.vertical, 4)
                                    .background(Capsule().fill(selected ? Color.cyan.opacity(0.22) : Color.white.opacity(0.06)))
                                    .foregroundStyle(selected ? .cyan : .white.opacity(0.75))
                                    .contentShape(Capsule())
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                }
            }
            .padding(.horizontal, 18)

            // 4. Rules List (Grouped Collapsible or Flat Filtered)
            if allRules.isEmpty {
                VStack(spacing: 6) {
                    Image(systemName: "arrow.triangle.branch")
                        .font(.system(size: 22))
                        .foregroundStyle(.white.opacity(0.25))
                    Text(vpnService.store.mode == .vpnDefault ? "No bypass rules yet" : "No VPN rules yet")
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.6))
                    Text("Add domains (colab.iust.ac.ir), patterns (*.ir, *iust*), IP/CIDRs, or pick a Preset above.")
                        .font(.system(size: 10.5))
                        .foregroundStyle(.white.opacity(0.38))
                        .multilineTextAlignment(.center)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .padding(.horizontal, 28)
            } else if visibleRules.isEmpty {
                VStack(spacing: 6) {
                    Text("No matching rules")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.55))
                    Button("Clear Filters") {
                        selectedRuleCategory = "All"
                        selectedRuleKindFilter = .all
                        selectedRuleRouteFilter = .all
                        ruleSearchText = ""
                    }
                    .font(.system(size: 10.5, weight: .bold))
                    .foregroundStyle(.cyan)
                    .buttonStyle(.plain)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView(.vertical, showsIndicators: false) {
                    LazyVStack(spacing: 8) {
                        if shouldGroup {
                            ForEach(groupedFilteredRules, id: \.category) { group in
                                ruleCategoryGroupView(category: group.category, rules: group.rules)
                            }
                        } else {
                            VStack(spacing: 5) {
                                ForEach(visibleRules) { rule in
                                    compactRuleRow(rule, showCategoryPill: selectedRuleCategory == "All")
                                }
                            }
                        }
                    }
                    .padding(.horizontal, 18)
                    .padding(.bottom, 6)
                }
            }
        }
        .sheet(item: $editingTagRule) { rule in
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
                        vpnService.updateRuleTag(rule, tag: "")
                        editingTagRule = nil
                    }
                    Spacer()
                    Button("Cancel") {
                        editingTagRule = nil
                    }
                    Button("Save") {
                        vpnService.updateRuleTag(rule, tag: editingTagText)
                        editingTagRule = nil
                    }
                    .buttonStyle(.borderedProminent)
                }
            }
            .padding(16)
            .frame(width: 320)
            .preferredColorScheme(.dark)
        }
    }

    @ViewBuilder
    private func ruleCategoryGroupView(category: String, rules: [VPNRule]) -> some View {
        let isCollapsed = collapsedRuleCategories.contains(category)
        let enabledCount = rules.filter(\.enabled).count
        let allEnabled = enabledCount == rules.count

        VStack(spacing: 5) {
            HStack(spacing: 8) {
                Button {
                    withAnimation(.easeInOut(duration: 0.15)) {
                        if isCollapsed {
                            collapsedRuleCategories.remove(category)
                        } else {
                            collapsedRuleCategories.insert(category)
                        }
                    }
                } label: {
                    HStack(spacing: 7) {
                        Image(systemName: isCollapsed ? "chevron.right" : "chevron.down")
                            .font(.system(size: 9.5, weight: .bold))
                            .foregroundStyle(.white.opacity(0.5))
                            .frame(width: 11)

                        Text(category)
                            .font(.system(size: 11.5, weight: .bold))
                            .foregroundStyle(.white.opacity(0.92))

                        Text("\(enabledCount)/\(rules.count)")
                            .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 1.5)
                            .background(Capsule().fill(enabledCount > 0 ? Color.cyan.opacity(0.15) : Color.white.opacity(0.08)))
                            .foregroundStyle(enabledCount > 0 ? .cyan : .white.opacity(0.45))

                        Spacer()
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                // Quick toggle for entire group
                Button {
                    vpnService.setRulesEnabled(rules, enabled: !allEnabled)
                } label: {
                    Text(allEnabled ? "Disable All" : "Enable All")
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.55))
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2.5)
                        .background(Capsule().fill(Color.white.opacity(0.06)))
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(RoundedRectangle(cornerRadius: 9).fill(Color.white.opacity(0.055)))

            if !isCollapsed {
                VStack(spacing: 4) {
                    ForEach(rules) { rule in
                        compactRuleRow(rule, showCategoryPill: false)
                    }
                }
            }
        }
    }

    private func routeFilterButton(_ filter: RuleRouteFilter, count: Int, selected: Bool) -> some View {
        let dotOpacity: Double = (selected || count > 0) ? 0.95 : 0.35
        let bgColor: Color = selected ? filter.accentColor.opacity(0.20) : Color.white.opacity(0.055)
        let strokeColor: Color = selected ? filter.accentColor.opacity(0.50) : Color.clear
        let labelColor: Color = selected ? (filter == .all ? Color.white : filter.accentColor) : Color.white.opacity(0.75)
        let countColor: Color = selected ? filter.accentColor.opacity(0.95) : Color.white.opacity(0.45)

        return Button {
            withAnimation(.easeInOut(duration: 0.14)) {
                selectedRuleRouteFilter = filter
            }
        } label: {
            HStack(spacing: 4) {
                if filter != .all {
                    Circle()
                        .fill(filter.accentColor.opacity(dotOpacity))
                        .frame(width: 5.5, height: 5.5)
                }
                Text(filter.rawValue)
                    .font(.system(size: 10, weight: selected ? .bold : .semibold))
                Text("\(count)")
                    .font(.system(size: 9, weight: .bold, design: .monospaced))
                    .foregroundStyle(countColor)
            }
            .padding(.horizontal, 8.5)
            .padding(.vertical, 4)
            .background(Capsule().fill(bgColor))
            .overlay(Capsule().stroke(strokeColor, lineWidth: 1))
            .foregroundStyle(labelColor)
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
    }

    private func addRouteDestinationPill(_ rt: VPNRuleTarget) -> some View {
        let isSelected: Bool = effectiveNewRuleTarget == rt
        let label: String
        switch rt {
        case .direct: label = "Bypass (DIR)"
        case .primary: label = "VPN 1 (V1)"
        case .secondary: label = "VPN 2 (V2)"
        case .auto: label = "Auto"
        }
        let bgColor: Color = rt.accentColor.opacity(isSelected ? 0.24 : 0.06)
        let strokeColor: Color = rt.accentColor.opacity(isSelected ? 0.60 : 0.14)
        let fgColor: Color = isSelected ? rt.accentColor : Color.white.opacity(0.65)
        let dotOpacity: Double = isSelected ? 1.0 : 0.4

        return Button {
            let modeDefault: VPNRuleTarget = vpnService.store.mode == .vpnDefault ? .direct : .primary
            newRuleRouteTarget = (rt == modeDefault) ? .auto : rt
        } label: {
            HStack(spacing: 4) {
                Circle()
                    .fill(rt.accentColor.opacity(dotOpacity))
                    .frame(width: 5, height: 5)
                Text(label)
                    .font(.system(size: 9.5, weight: isSelected ? .bold : .medium))
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 3.5)
            .background(Capsule().fill(bgColor))
            .overlay(Capsule().stroke(strokeColor, lineWidth: 1))
            .foregroundStyle(fgColor)
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
    }

    private func ruleTargetMenu(
        for rule: VPNRule,
        effTarget: VPNRuleTarget,
        isExplicitV2: Bool,
        isExplicitV1Override: Bool
    ) -> some View {
        let pillBg: Color = effTarget.accentColor.opacity(rule.enabled ? 0.22 : 0.08)
        let pillFg: Color = effTarget.accentColor.opacity(rule.enabled ? 1.0 : 0.45)
        let pillStroke: Color = isExplicitV2
            ? Color.purple.opacity(0.5)
            : (isExplicitV1Override ? Color.cyan.opacity(0.4) : Color.clear)

        return Menu {
            ForEach(VPNRuleTarget.allCases) { rt in
                Button {
                    vpnService.updateRuleRouteTarget(rule, target: rt)
                } label: {
                    HStack {
                        Text(rt.label)
                        if rule.routeTarget == rt {
                            Image(systemName: "checkmark")
                        }
                    }
                }
            }
        } label: {
            Text(effTarget.shortLabel)
                .font(.system(size: 8.5, weight: .bold, design: .monospaced))
                .frame(width: 30)
                .padding(.vertical, 2.5)
                .background(Capsule().fill(pillBg))
                .overlay(Capsule().stroke(pillStroke, lineWidth: 0.8))
                .foregroundStyle(pillFg)
                .contentShape(Capsule())
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("Route via \(effTarget.label) (click to change)")
    }

    private func compactRuleRow(_ rule: VPNRule, showCategoryPill: Bool) -> some View {
        let resolvedIPs: [String] = vpnService.resolvedIPsByRuleID[rule.id] ?? []
        let effTarget: VPNRuleTarget = rule.resolvedTarget(for: vpnService.store.mode)
        let overriddenBypass: String? = overriddenBypassTarget(for: rule, in: vpnService.activeRules)
        let isExplicitV2: Bool = rule.enabled && effTarget == .secondary
        let isExplicitV1Override: Bool = rule.enabled && effTarget == .primary && vpnService.store.mode == .vpnDefault

        let typeBg: Color = rule.type.accentColor.opacity(rule.enabled ? 0.20 : 0.08)
        let typeFg: Color = rule.type.accentColor.opacity(rule.enabled ? 1.0 : 0.45)
        let targetTextColor: Color = rule.enabled ? Color.white : Color.white.opacity(0.38)
        let catBg: Color = rule.tag.isEmpty ? Color.white.opacity(0.08) : Color.purple.opacity(0.20)
        let catFg: Color = rule.tag.isEmpty ? Color.white.opacity(0.55) : Color.purple
        let tagIconColor: Color = rule.tag.isEmpty ? Color.white.opacity(0.32) : Color.purple.opacity(0.85)
        let subtitle: String? = rule.patternSummary ?? (rule.label.isEmpty ? nil : rule.label)
        let subtitleColor: Color = rule.type == .pattern ? Color.purple.opacity(0.75) : Color.white.opacity(0.42)
        let extraIPCount: Int = max(0, resolvedIPs.count - 2)
        let resolvedIPText: String = resolvedIPs.prefix(2).joined(separator: ", ") + (extraIPCount > 0 ? " +\(extraIPCount)" : "")

        let rowFill: Color = {
            if isExplicitV2 { return Color.purple.opacity(0.065) }
            if isExplicitV1Override { return Color.cyan.opacity(0.05) }
            return Color.white.opacity(rule.enabled ? 0.045 : 0.02)
        }()
        let rowStroke: Color = {
            if isExplicitV2 { return Color.purple.opacity(0.28) }
            if isExplicitV1Override { return Color.cyan.opacity(0.22) }
            return Color.clear
        }()

        return HStack(spacing: 8) {
            Text(rule.type.shortLabel)
                .font(.system(size: 8.5, weight: .bold, design: .monospaced))
                .frame(width: 32)
                .padding(.vertical, 2.5)
                .background(Capsule().fill(typeBg))
                .foregroundStyle(typeFg)

            VStack(alignment: .leading, spacing: 1.5) {
                HStack(spacing: 6) {
                    Text(rule.target)
                        .font(.system(size: 11.5, weight: .semibold, design: .monospaced))
                        .foregroundStyle(targetTextColor)
                        .lineLimit(1)

                    if let overriddenBypass {
                        Text("Overrides \(overriddenBypass)")
                            .font(.system(size: 8, weight: .bold))
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(Capsule().fill(effTarget.accentColor.opacity(0.20)))
                            .foregroundStyle(effTarget.accentColor)
                            .help("More specific than \(overriddenBypass), so it routes via \(effTarget.label) instead of Bypass.")
                    }

                    if showCategoryPill {
                        Text(rule.resolvedCategory)
                            .font(.system(size: 8.5, weight: .semibold))
                            .padding(.horizontal, 5.5)
                            .padding(.vertical, 1)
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
                                .font(.system(size: 9, design: .monospaced))
                                .foregroundStyle(.green.opacity(0.75))
                                .help(resolvedIPs.joined(separator: "\n"))
                        }
                    }
                }
            }

            Spacer(minLength: 4)

            ruleTargetMenu(
                for: rule,
                effTarget: effTarget,
                isExplicitV2: isExplicitV2,
                isExplicitV1Override: isExplicitV1Override
            )

            Button {
                editingTagRule = rule
                editingTagText = rule.tag
            } label: {
                Image(systemName: "tag")
                    .font(.system(size: 9.5))
                    .foregroundStyle(tagIconColor)
                    .frame(width: 22, height: 22)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Edit tag (\(rule.resolvedCategory))")

            Toggle("", isOn: Binding(
                get: { rule.enabled },
                set: { _ in vpnService.toggleRule(rule) }
            ))
            .toggleStyle(.switch)
            .controlSize(.mini)
            .labelsHidden()

            Button {
                vpnService.deleteRule(rule)
            } label: {
                Image(systemName: "trash")
                    .font(.system(size: 9.5))
                    .foregroundStyle(.red.opacity(0.65))
                    .frame(width: 22, height: 22)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Delete rule")
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(RoundedRectangle(cornerRadius: 9).fill(rowFill))
        .overlay(RoundedRectangle(cornerRadius: 9).stroke(rowStroke, lineWidth: 1))
    }

    private func submitNewRule() {
        let result = vpnService.addRuleResult(
            target: newRuleTarget,
            type: newRuleTypeOverride,
            label: newRuleLabel,
            tag: newRuleTag,
            routeTarget: newRuleRouteTarget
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
            let existingRoute = existing.resolvedTarget(for: vpnService.store.mode).shortLabel
            duplicateRuleAlert = "'\(existing.target)' already exists (\(existingRoute) · \(existing.resolvedCategory))."
        case .invalid:
            break
        }
    }

    // MARK: - Settings Screen

    private var settingsView: some View {
        ScrollView(.vertical, showsIndicators: false) {
            VStack(alignment: .leading, spacing: 12) {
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
            }
            .padding(.horizontal, 18)
        }
    }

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
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Valve Steam SDR Relays (Dota 2 / CS2)")
                        .font(.system(size: 15, weight: .bold))
                    Text("Adds /24 relay subnets to your active \(vpnService.store.mode.shortTitle) list")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
                Spacer()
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
                            HStack {
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(pop.label)
                                        .font(.system(size: 12, weight: .semibold))
                                    Text("\(pop.cidrs.count) /24 subnet\(pop.cidrs.count == 1 ? "" : "s")")
                                        .font(.system(size: 10))
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                                Button("Add") {
                                    vpnService.addSDRPopRules(pop)
                                }
                                .buttonStyle(.borderedProminent)
                                .controlSize(.small)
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
        .frame(width: 400, height: 420)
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
    let onCancel: () -> Void
    let onSave: (VPNServerConfig) -> Void
    let onDelete: (VPNServerConfig) -> Void

    @State private var portText: String = ""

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
                    onSave(server)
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
