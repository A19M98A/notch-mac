import SwiftUI

struct SystemMonitorTabView: View {
    @EnvironmentObject var appState: AppState
    @EnvironmentObject var monitor: SystemMonitorService
    @EnvironmentObject var network: NetworkMonitorService

    @State private var showCustomizePopover: Bool = false

    var body: some View {
        VStack(spacing: 8) {
            // Top Control Strip: GPU/Uptime summary + Top-Right HUD Popup toggle + Customize
            HStack(spacing: 8) {
                HStack(spacing: 5) {
                    Image(systemName: "cpu.fill")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.cyan)
                    Text("\(monitor.gpuName) · Up \(monitor.uptimeFormatted)")
                        .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                        .foregroundStyle(.white.opacity(0.75))
                        .lineLimit(1)
                }

                Spacer()

                // Toggle Top-Right Mini HUD Popup Window
                Button {
                    SystemHUDWindowController.toggle(appState: appState)
                } label: {
                    let on = monitor.prefs.hudEnabled
                    HStack(spacing: 5) {
                        Circle()
                            .fill(on ? Color.green : Color.white.opacity(0.35))
                            .frame(width: 6, height: 6)
                        Image(systemName: "pip.fill")
                            .font(.system(size: 10, weight: .semibold))
                        Text(on ? "Top-Right HUD: ON" : "Top-Right HUD")
                            .font(.system(size: 10, weight: .bold))
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(Capsule().fill(on ? Color.green.opacity(0.22) : Color.white.opacity(0.10)))
                    .overlay(Capsule().stroke(on ? Color.green.opacity(0.5) : Color.white.opacity(0.10), lineWidth: 1))
                    .foregroundStyle(on ? .green : .white)
                }
                .buttonStyle(.plain)
                .help("Toggle minimal Top-Right screen overlay popup (FPS, CPU, GPU, RAM)")

                // Customize What Shows in Notch & Top-Right HUD
                Button {
                    showCustomizePopover.toggle()
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "slider.horizontal.3")
                            .font(.system(size: 10, weight: .bold))
                        Text("Options")
                            .font(.system(size: 10, weight: .semibold))
                    }
                    .padding(.horizontal, 9)
                    .padding(.vertical, 5)
                    .background(Capsule().fill(showCustomizePopover ? Color.cyan.opacity(0.22) : Color.white.opacity(0.10)))
                    .foregroundStyle(showCustomizePopover ? .cyan : .white.opacity(0.85))
                }
                .buttonStyle(.plain)
                .popover(isPresented: $showCustomizePopover, arrowEdge: .bottom) {
                    SystemMonitorOptionsPopover(appState: appState, monitor: monitor)
                }
            }
            .padding(.horizontal, 4)

            // Live Telemetry Cards Grid
            ScrollView(.vertical, showsIndicators: false) {
                LazyVGrid(
                    columns: [
                        GridItem(.flexible(), spacing: 8),
                        GridItem(.flexible(), spacing: 8),
                        GridItem(.flexible(), spacing: 8)
                    ],
                    spacing: 8
                ) {
                    if monitor.prefs.showCPU {
                        metricSparkCard(
                            title: "CPU UTIL",
                            value: "\(Int(round(monitor.cpuUsagePercent)))%",
                            subtitle: monitor.cpuUsagePercent < 65 ? "Normal load" : "High load",
                            percent: monitor.cpuUsagePercent,
                            history: monitor.cpuHistory,
                            color: monitor.cpuUsagePercent < 65 ? .cyan : (monitor.cpuUsagePercent < 85 ? .orange : .red),
                            icon: "cpu"
                        )
                    }

                    if monitor.prefs.showGPU {
                        metricSparkCard(
                            title: "GPU UTIL",
                            value: "\(Int(round(monitor.gpuUsagePercent)))%",
                            subtitle: monitor.gpuName,
                            percent: monitor.gpuUsagePercent,
                            history: monitor.gpuHistory,
                            color: monitor.gpuUsagePercent < 65 ? .purple : (monitor.gpuUsagePercent < 85 ? .orange : .red),
                            icon: "sparkles.tv"
                        )
                    }

                    if monitor.prefs.showFPS {
                        metricBarCard(
                            title: "DISPLAY FPS",
                            value: "\(monitor.currentFPS) FPS",
                            subtitle: "Max \(monitor.maxRefreshRate) Hz",
                            percent: (Double(monitor.currentFPS) / Double(max(60, monitor.maxRefreshRate))) * 100.0,
                            color: monitor.currentFPS >= 50 ? .green : (monitor.currentFPS >= 30 ? .yellow : .red),
                            icon: "gauge.with.dots.needle.67percent"
                        )
                    }

                    if monitor.prefs.showRAM {
                        metricBarCard(
                            title: "MEMORY",
                            value: "\(Int(round(monitor.ramUsagePercent)))%",
                            subtitle: String(format: "%.1f / %.0f GB", monitor.ramUsedGB, monitor.ramTotalGB),
                            percent: monitor.ramUsagePercent,
                            color: monitor.ramUsagePercent < 75 ? .blue : (monitor.ramUsagePercent < 90 ? .orange : .red),
                            icon: "memorychip"
                        )
                    }

                    if monitor.prefs.showNetwork {
                        networkCard
                    }

                    if monitor.prefs.showDisk {
                        metricBarCard(
                            title: "DISK (/)",
                            value: "\(Int(round(monitor.diskUsagePercent)))%",
                            subtitle: String(format: "%.0f / %.0f GB", monitor.diskUsedGB, monitor.diskTotalGB),
                            percent: monitor.diskUsagePercent,
                            color: monitor.diskUsagePercent < 85 ? .mint : .orange,
                            icon: "internaldrive"
                        )
                    }

                    if monitor.prefs.showBatteryThermal {
                        thermalBatteryCard
                    }
                }
                .padding(.horizontal, 2)
                .padding(.bottom, 4)
            }
        }
    }

    // MARK: - Metric Cards

    private func metricSparkCard(
        title: String,
        value: String,
        subtitle: String,
        percent: Double,
        history: [Double],
        color: Color,
        icon: String
    ) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 5) {
                Image(systemName: icon)
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(color)
                Text(title)
                    .font(.system(size: 9, weight: .bold, design: .monospaced))
                    .foregroundStyle(.white.opacity(0.55))
                Spacer()
                Text(value)
                    .font(.system(size: 13, weight: .bold, design: .monospaced))
                    .foregroundStyle(.white)
            }

            // Mini Sparkline
            HStack(alignment: .bottom, spacing: 2) {
                ForEach(Array(history.enumerated()), id: \.offset) { _, sample in
                    let norm = max(0.08, min(1.0, sample / 100.0))
                    RoundedRectangle(cornerRadius: 1)
                        .fill(color.opacity(0.78))
                        .frame(maxWidth: .infinity)
                        .frame(height: CGFloat(norm * 18.0))
                }
            }
            .frame(height: 18, alignment: .bottom)

            Text(subtitle)
                .font(.system(size: 9.5))
                .foregroundStyle(.white.opacity(0.48))
                .lineLimit(1)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(RoundedRectangle(cornerRadius: 11).fill(Color.white.opacity(0.06)))
        .overlay(RoundedRectangle(cornerRadius: 11).stroke(Color.white.opacity(0.07), lineWidth: 1))
    }

    private func metricBarCard(
        title: String,
        value: String,
        subtitle: String,
        percent: Double,
        color: Color,
        icon: String
    ) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 5) {
                Image(systemName: icon)
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(color)
                Text(title)
                    .font(.system(size: 9, weight: .bold, design: .monospaced))
                    .foregroundStyle(.white.opacity(0.55))
                Spacer()
                Text(value)
                    .font(.system(size: 13, weight: .bold, design: .monospaced))
                    .foregroundStyle(.white)
            }

            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(Color.white.opacity(0.10))
                    Capsule()
                        .fill(color)
                        .frame(width: max(4, geo.size.width * CGFloat(min(100, max(0, percent)) / 100.0)))
                }
            }
            .frame(height: 6)
            .padding(.vertical, 4)

            Text(subtitle)
                .font(.system(size: 9.5, design: .monospaced))
                .foregroundStyle(.white.opacity(0.5))
                .lineLimit(1)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(RoundedRectangle(cornerRadius: 11).fill(Color.white.opacity(0.06)))
        .overlay(RoundedRectangle(cornerRadius: 11).stroke(Color.white.opacity(0.07), lineWidth: 1))
    }

    private var networkCard: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 5) {
                Image(systemName: "arrow.up.arrow.down.circle.fill")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(.mint)
                Text("NETWORK")
                    .font(.system(size: 9, weight: .bold, design: .monospaced))
                    .foregroundStyle(.white.opacity(0.55))
                Spacer()
            }

            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 1) {
                    Text("↓ \(network.formattedDownSpeed)")
                        .font(.system(size: 10.5, weight: .bold, design: .monospaced))
                        .foregroundStyle(.cyan)
                    Text("↑ \(network.formattedUpSpeed)")
                        .font(.system(size: 10.5, weight: .bold, design: .monospaced))
                        .foregroundStyle(.green)
                }
                Spacer()
            }

            Text("Tot ↓\(network.formattedTotalDown) · ↑\(network.formattedTotalUp)")
                .font(.system(size: 9, design: .monospaced))
                .foregroundStyle(.white.opacity(0.45))
                .lineLimit(1)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(RoundedRectangle(cornerRadius: 11).fill(Color.white.opacity(0.06)))
        .overlay(RoundedRectangle(cornerRadius: 11).stroke(Color.white.opacity(0.07), lineWidth: 1))
    }

    private var thermalBatteryCard: some View {
        let thermColor: Color = monitor.thermalLevel == 0 ? .green : (monitor.thermalLevel == 1 ? .yellow : .red)
        return VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 5) {
                Image(systemName: monitor.batteryPercent != nil ? (monitor.isCharging ? "battery.100.bolt" : "battery.100") : "thermometer.medium")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(thermColor)
                Text(monitor.batteryPercent != nil ? "POWER & THERM" : "THERMAL")
                    .font(.system(size: 9, weight: .bold, design: .monospaced))
                    .foregroundStyle(.white.opacity(0.55))
                Spacer()
                if let batt = monitor.batteryPercent {
                    Text("\(batt)%")
                        .font(.system(size: 12.5, weight: .bold, design: .monospaced))
                        .foregroundStyle(.white)
                } else {
                    Text(monitor.thermalLabel)
                        .font(.system(size: 12, weight: .bold, design: .monospaced))
                        .foregroundStyle(thermColor)
                }
            }

            HStack(spacing: 5) {
                Circle()
                    .fill(thermColor)
                    .frame(width: 6, height: 6)
                Text("Thermal: \(monitor.thermalLabel)")
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(.white.opacity(0.8))
            }
            .padding(.vertical, 2)

            Text(monitor.batteryPercent != nil ? (monitor.isCharging ? "Charging · AC Power" : "On Battery") : "Uptime: \(monitor.uptimeFormatted)")
                .font(.system(size: 9.5, design: .monospaced))
                .foregroundStyle(.white.opacity(0.48))
                .lineLimit(1)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(RoundedRectangle(cornerRadius: 11).fill(Color.white.opacity(0.06)))
        .overlay(RoundedRectangle(cornerRadius: 11).stroke(Color.white.opacity(0.07), lineWidth: 1))
    }
}

// MARK: - Options Popover (Configure Notch Metrics & Top-Right HUD Popup)

private struct SystemMonitorOptionsPopover: View {
    let appState: AppState
    @ObservedObject var monitor: SystemMonitorService

    var body: some View {
        VStack(alignment: .leading, spacing: 11) {
            Text("System Monitor Options")
                .font(.system(size: 12.5, weight: .bold))
                .foregroundStyle(.white)

            HStack(alignment: .top, spacing: 16) {
                // Column 1: What to show in Notch Panel
                VStack(alignment: .leading, spacing: 6) {
                    Text("NOTCH PANEL")
                        .font(.system(size: 9.5, weight: .bold))
                        .foregroundStyle(.cyan)

                    toggleBind("CPU Utilization", \.showCPU)
                    toggleBind("GPU Utilization", \.showGPU)
                    toggleBind("Display FPS", \.showFPS)
                    toggleBind("Memory (RAM)", \.showRAM)
                    toggleBind("Network Speed", \.showNetwork)
                    toggleBind("Disk Storage", \.showDisk)
                    toggleBind("Thermal & Power", \.showBatteryThermal)
                }

                Divider().overlay(Color.white.opacity(0.10))

                // Column 2: Top-Right Popup HUD Window
                VStack(alignment: .leading, spacing: 6) {
                    Text("TOP-RIGHT HUD POPUP")
                        .font(.system(size: 9.5, weight: .bold))
                        .foregroundStyle(.green)

                    Toggle("Enable Top-Right HUD", isOn: Binding(
                        get: { monitor.prefs.hudEnabled },
                        set: { v in
                            monitor.updatePreferences { $0.hudEnabled = v }
                            SystemHUDWindowController.syncWithPreferences(appState: appState)
                        }
                    ))
                    .font(.system(size: 11, weight: .semibold))

                    toggleBind("Show FPS", \.hudShowFPS)
                    toggleBind("Show CPU %", \.hudShowCPU)
                    toggleBind("Show GPU %", \.hudShowGPU)
                    toggleBind("Show RAM %", \.hudShowRAM)
                    toggleBind("Show Network", \.hudShowNetwork)
                    toggleBind("Show Thermal", \.hudShowThermal)
                }
            }

            Divider().overlay(Color.white.opacity(0.10))

            // HUD Appearance & Behavior
            VStack(alignment: .leading, spacing: 7) {
                Toggle("Compact Single-Line Pill Style", isOn: Binding(
                    get: { monitor.prefs.hudCompactSingleLine },
                    set: { v in monitor.updatePreferences { $0.hudCompactSingleLine = v } }
                ))
                .font(.system(size: 11, weight: .medium))

                Toggle("Click-Through Overlay (Ignore Mouse Clicks)", isOn: Binding(
                    get: { monitor.prefs.hudClickThrough },
                    set: { v in monitor.updatePreferences { $0.hudClickThrough = v } }
                ))
                .font(.system(size: 11, weight: .medium))

                Toggle("Always on Top (Even Full-Screen Apps)", isOn: Binding(
                    get: { monitor.prefs.hudAlwaysOnTopFullScreen },
                    set: { v in monitor.updatePreferences { $0.hudAlwaysOnTopFullScreen = v } }
                ))
                .font(.system(size: 11, weight: .medium))

                HStack(spacing: 8) {
                    Text("HUD Opacity")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.7))
                    Slider(value: Binding(
                        get: { monitor.prefs.hudOpacity },
                        set: { v in monitor.updatePreferences { $0.hudOpacity = v } }
                    ), in: 0.45...0.96)
                    .tint(.green)
                    Text("\(Int(round(monitor.prefs.hudOpacity * 100)))%")
                        .font(.system(size: 10, design: .monospaced))
                        .frame(width: 34, alignment: .trailing)
                }

                if monitor.prefs.hudCustomX != nil {
                    Button("Snap HUD Back to Top-Right Corner") {
                        monitor.updatePreferences {
                            $0.hudCustomX = nil
                            $0.hudCustomY = nil
                        }
                    }
                    .font(.system(size: 10.5, weight: .bold))
                    .foregroundStyle(.cyan)
                    .buttonStyle(.plain)
                }
            }
        }
        .padding(14)
        .frame(width: 350)
        .preferredColorScheme(.dark)
    }

    private func toggleBind(_ label: String, _ keyPath: WritableKeyPath<SystemMonitorPreferences, Bool>) -> some View {
        Toggle(label, isOn: Binding(
            get: { monitor.prefs[keyPath: keyPath] },
            set: { v in monitor.updatePreferences { $0[keyPath: keyPath] = v } }
        ))
        .font(.system(size: 11))
    }
}
