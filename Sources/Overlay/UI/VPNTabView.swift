import SwiftUI

struct VPNTabView: View {
    @EnvironmentObject var vpnService: VPNService
    @EnvironmentObject var appState: AppState
    @State private var confirmNetworkReset: Bool = false

    private var healthColor: Color {
        switch vpnService.connectionHealth {
        case .healthy(let ms): return ms < 250 ? .green : .yellow
        case .checking, .restarting: return .orange
        case .unhealthy: return .red
        case .idle: return .white.opacity(0.4)
        }
    }

    var body: some View {
        VStack(spacing: 8) {
            // Compact Live Status Bar
            HStack(spacing: 10) {
                Circle()
                    .fill(vpnService.liveStatus.connected ? (vpnService.connectionHealth == .idle ? Color.green : healthColor) : Color.white.opacity(0.3))
                    .frame(width: 8, height: 8)

                VStack(alignment: .leading, spacing: 1) {
                    HStack(spacing: 5) {
                        Text(vpnService.liveStatus.connected ? vpnService.liveStatus.providerLabel : "VPN Disconnected")
                            .font(.system(size: 12, weight: .bold))
                            .foregroundStyle(.white)
                            .lineLimit(1)

                        if !vpnService.liveStatus.iface.isEmpty {
                            Text(vpnService.liveStatus.iface)
                                .font(.system(size: 9, weight: .semibold, design: .monospaced))
                                .padding(.horizontal, 5)
                                .padding(.vertical, 1)
                                .background(Capsule().fill(Color.green.opacity(0.20)))
                                .foregroundStyle(.green)
                        }

                        if vpnService.liveStatus.connected, !vpnService.connectionHealth.badgeText.isEmpty {
                            Text(vpnService.connectionHealth.badgeText)
                                .font(.system(size: 9, weight: .bold, design: .monospaced))
                                .padding(.horizontal, 5)
                                .padding(.vertical, 1)
                                .background(Capsule().fill(healthColor.opacity(0.20)))
                                .foregroundStyle(healthColor)
                        }

                        if vpnService.liveStatus.secondaryConnected {
                            let v2Badge: String = vpnService.liveStatus.secondaryTunnelIP.isEmpty
                                ? "+ V2"
                                : "+ V2 \(vpnService.liveStatus.secondaryTunnelIP)"
                            Text(v2Badge)
                                .font(.system(size: 8.5, weight: .bold, design: .monospaced))
                                .padding(.horizontal, 5)
                                .padding(.vertical, 1)
                                .background(Capsule().fill(Color.purple.opacity(0.24)))
                                .foregroundStyle(.purple)
                                .lineLimit(1)
                        }
                    }

                    HStack(spacing: 5) {
                        let ipPrefix: String = vpnService.liveStatus.primaryPublicIP.isEmpty
                            ? ""
                            : "\(vpnService.liveStatus.primaryPublicIP) · "
                        Text("\(ipPrefix)\(vpnService.store.mode.shortTitle) · \(vpnService.activeRules.filter { $0.enabled }.count) rules\(vpnService.store.autoReconnectEnabled ? " · Watchdog ON" : "")")
                            .font(.system(size: 10))
                            .foregroundStyle(.white.opacity(0.5))
                            .lineLimit(1)

                        if let usageText = vpnService.activeSubscription?.compactUsageSummary {
                            Text("· \(usageText)")
                                .font(.system(size: 9.5, weight: .semibold, design: .monospaced))
                                .foregroundStyle(.cyan.opacity(0.9))
                                .lineLimit(1)
                        }
                    }
                }

                Spacer()

                HStack(spacing: 5) {
                    if vpnService.liveStatus.connected {
                        Button {
                            vpnService.disconnectActive()
                        } label: {
                            Text("Disconnect")
                                .font(.system(size: 10, weight: .bold))
                                .padding(.horizontal, 9)
                                .padding(.vertical, 4)
                                .background(Capsule().fill(Color.red.opacity(0.24)))
                                .foregroundStyle(.red)
                        }
                        .buttonStyle(.plain)
                        .disabled(vpnService.isBusy)

                        NotchIconCircleButton(
                            symbol: "waveform.path.ecg",
                            activeColor: healthColor,
                            isActive: vpnService.connectionHealth == .checking || vpnService.connectionHealth == .restarting,
                            size: 23,
                            iconSize: 10
                        ) {
                            vpnService.checkConnectionHealth(autoRestartOnFailure: true, manual: true)
                        }
                        .disabled(vpnService.isBusy)
                        .help("Check real tunnel health (auto-restarts if broken)")
                    }

                    Button {
                        appState.isPinned = false
                        appState.setDisplayState(.idle)
                        VPNConfigWindowController.show(vpnService: vpnService)
                    } label: {
                        HStack(spacing: 3) {
                            Image(systemName: "plus")
                                .font(.system(size: 10, weight: .bold))
                            Text("Manage")
                                .font(.system(size: 10, weight: .bold))
                        }
                        .padding(.horizontal, 9)
                        .padding(.vertical, 4)
                        .background(Capsule().fill(Color.white.opacity(0.15)))
                        .foregroundStyle(.white)
                    }
                    .buttonStyle(.plain)

                    NotchIconCircleButton(
                        symbol: "arrow.clockwise",
                        activeColor: .orange,
                        isActive: vpnService.isRefreshingBypass,
                        size: 23,
                        iconSize: 10
                    ) {
                        vpnService.refreshBypassAndIPs()
                    }
                    .disabled(vpnService.isRefreshingBypass)
                    .help("Refresh DNS & reload bypass IPs")

                    NotchIconCircleButton(
                        symbol: "speedometer",
                        activeColor: vpnService.isPinging ? .orange : .cyan,
                        isActive: vpnService.isPinging,
                        size: 23,
                        iconSize: 10
                    ) {
                        vpnService.pingAllServers()
                    }
                    .help("Measure real latency for all servers")

                    NotchIconCircleButton(
                        symbol: "wifi.exclamationmark",
                        activeColor: .red,
                        isActive: vpnService.isResettingNetwork || confirmNetworkReset,
                        size: 23,
                        iconSize: 10
                    ) {
                        if confirmNetworkReset {
                            confirmNetworkReset = false
                            vpnService.killAndResetNetworkConfig()
                        } else {
                            confirmNetworkReset = true
                            DispatchQueue.main.asyncAfter(deadline: .now() + 4.0) {
                                confirmNetworkReset = false
                            }
                        }
                    }
                    .disabled(vpnService.isResettingNetwork)
                    .help(confirmNetworkReset ? "Click again to kill VPN & reset macOS network config" : "Kill VPN & reset system network config")
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .notchCard(
                cornerRadius: 10,
                tint: vpnService.liveStatus.connected ? .green : .white,
                fillOpacity: vpnService.liveStatus.connected ? 0.11 : 0.055,
                strokeOpacity: vpnService.liveStatus.connected ? 0.25 : 0.08
            )

            if confirmNetworkReset {
                HStack(spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 10))
                        .foregroundStyle(.red)
                    Text("Kill all VPN processes & reset macOS DNS/routes/proxies?")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.9))
                        .lineLimit(1)
                    Spacer()
                    Button("Cancel") {
                        confirmNetworkReset = false
                    }
                    .font(.system(size: 9.5, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.6))
                    .buttonStyle(.plain)

                    Button("Reset Now") {
                        confirmNetworkReset = false
                        vpnService.killAndResetNetworkConfig()
                    }
                    .font(.system(size: 9.5, weight: .bold))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(Capsule().fill(Color.red.opacity(0.85)))
                    .foregroundStyle(.white)
                    .buttonStyle(.plain)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(RoundedRectangle(cornerRadius: 8).fill(Color.red.opacity(0.16)))
            }

            if let msg = vpnService.feedbackMessage {
                Text(msg)
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(vpnService.feedbackIsError ? .red : .orange)
                    .lineLimit(1)
            }

            // Unified Config List (All Protocols + System VPNs)
            if vpnService.allServers.isEmpty {
                NotchEmptyStateView(
                    icon: "lock.shield",
                    title: "No VPN configurations yet",
                    subtitle: "Import VLESS, VMess, Trojan, SSH, OpenConnect, or Subscription links.",
                    actionTitle: "+ Add or Import Configs",
                    actionColor: .cyan
                ) {
                    appState.isPinned = false
                    appState.setDisplayState(.idle)
                    VPNConfigWindowController.show(vpnService: vpnService)
                }
            } else {
                ScrollView(.vertical, showsIndicators: false) {
                    VStack(spacing: 5) {
                        ForEach(vpnService.allServers) { srv in
                            let connected = vpnService.isServerConnected(srv)
                            let secConnected = vpnService.isSecondaryServerConnected(srv)
                            let ping = vpnService.pings[srv.id]
                            let showV2 = vpnService.liveStatus.connected && !connected && srv.proto != .systemVPN

                            HStack(spacing: 8) {
                                Circle()
                                    .fill(connected ? Color.green : (secConnected ? Color.purple : Color.white.opacity(0.25)))
                                    .frame(width: 6, height: 6)

                                Text(srv.proto.shortLabel)
                                    .font(.system(size: 9, weight: .bold))
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                                    .background(Capsule().fill(srv.proto.accentColor.opacity(0.20)))
                                    .foregroundStyle(srv.proto.accentColor)

                                VStack(alignment: .leading, spacing: 1) {
                                    Text(srv.displayName)
                                        .font(.system(size: 12, weight: .semibold))
                                        .foregroundStyle(.white)
                                        .lineLimit(1)
                                    Text(srv.proto == .systemVPN ? srv.extraArgs : srv.maskedEndpoint)
                                        .font(.system(size: 9, design: .monospaced))
                                        .foregroundStyle(.white.opacity(0.45))
                                        .lineLimit(1)
                                }

                                Spacer()

                                if let ms = ping {
                                    Text(ms < 0 ? "err" : "\(ms)ms")
                                        .font(.system(size: 9, weight: .bold, design: .monospaced))
                                        .foregroundStyle(ms < 0 ? .red : (ms < 250 ? .green : .yellow))
                                }

                                if showV2 {
                                    Button {
                                        vpnService.toggleSecondaryServer(srv)
                                    } label: {
                                        Text(secConnected ? "V2 ON" : "V2")
                                            .font(.system(size: 9, weight: .bold, design: .monospaced))
                                            .padding(.horizontal, 7)
                                            .padding(.vertical, 4)
                                            .background(Capsule().fill(secConnected ? Color.purple.opacity(0.36) : Color.purple.opacity(0.18)))
                                            .foregroundStyle(.purple)
                                    }
                                    .buttonStyle(.plain)
                                    .disabled(vpnService.isBusy)
                                    .help(secConnected ? "Disconnect VPN #2" : "Connect simultaneously as VPN #2")
                                }

                                Button {
                                    vpnService.toggleServer(srv)
                                } label: {
                                    Text(connected ? "Disconnect" : "Connect")
                                        .font(.system(size: 10, weight: .bold))
                                        .padding(.horizontal, 9)
                                        .padding(.vertical, 4)
                                        .background(
                                            Capsule().fill(connected ? Color.red.opacity(0.22) : Color.blue.opacity(0.26))
                                        )
                                        .foregroundStyle(connected ? .red : .blue)
                                }
                                .buttonStyle(.plain)
                                .disabled(vpnService.isBusy)
                            }
                            .padding(.horizontal, 9)
                            .padding(.vertical, 5)
                            .background(
                                RoundedRectangle(cornerRadius: 8)
                                    .fill(connected ? Color.green.opacity(0.09) : (secConnected ? Color.purple.opacity(0.10) : Color.white.opacity(0.05)))
                            )
                        }
                    }
                }
            }
        }
    }
}
