import AppKit
import SwiftUI
import Combine

final class SystemHUDPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

final class SystemHUDWindowController: NSWindowController {
    private static var shared: SystemHUDWindowController?

    private let appState: AppState
    private var cancellables = Set<AnyCancellable>()
    private var dragStartMouse: NSPoint? = nil
    private var dragStartOrigin: NSPoint? = nil

    static func syncWithPreferences(appState: AppState) {
        if appState.systemMonitor.prefs.hudEnabled {
            show(appState: appState)
        } else {
            hide(appState: appState)
        }
    }

    static func toggle(appState: AppState) {
        let next = !appState.systemMonitor.prefs.hudEnabled
        appState.systemMonitor.updatePreferences { $0.hudEnabled = next }
        syncWithPreferences(appState: appState)
    }

    static func show(appState: AppState) {
        let controller: SystemHUDWindowController
        if let existing = shared {
            controller = existing
        } else {
            controller = SystemHUDWindowController(appState: appState)
            shared = controller
        }

        if !appState.systemMonitor.prefs.hudEnabled {
            appState.systemMonitor.updatePreferences { $0.hudEnabled = true }
        }
        controller.applyBehavior()
        controller.updateSizeAndPosition(animated: false)
        controller.showWindow(nil)
        controller.window?.orderFrontRegardless()
    }

    static func hide(appState: AppState) {
        if appState.systemMonitor.prefs.hudEnabled {
            appState.systemMonitor.updatePreferences { $0.hudEnabled = false }
        }
        shared?.window?.orderOut(nil)
    }

    private init(appState: AppState) {
        self.appState = appState

        let panel = SystemHUDPanel(
            contentRect: NSRect(x: 0, y: 0, width: 220, height: 74),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.isFloatingPanel = true
        panel.isReleasedWhenClosed = false
        panel.isMovableByWindowBackground = false

        super.init(window: panel)

        let root = SystemHUDOverlayView(
            monitor: appState.systemMonitor,
            network: appState.networkMonitor,
            onClose: { [weak self] in
                guard let self else { return }
                Self.hide(appState: self.appState)
            },
            onResetPosition: { [weak self] in
                guard let self else { return }
                self.appState.systemMonitor.updatePreferences {
                    $0.hudCustomX = nil
                    $0.hudCustomY = nil
                }
                self.updateSizeAndPosition(animated: true)
            },
            onDragChanged: { [weak self] in self?.handleDragChanged() },
            onDragEnded: { [weak self] in self?.handleDragEnded() }
        )

        let hosting = NSHostingView(rootView: root)
        hosting.frame = panel.contentView?.bounds ?? NSRect(x: 0, y: 0, width: 220, height: 74)
        hosting.autoresizingMask = [.width, .height]
        panel.contentView = hosting

        appState.systemMonitor.$prefs
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.applyBehavior()
                self?.updateSizeAndPosition(animated: false)
            }
            .store(in: &cancellables)

        applyBehavior()
        updateSizeAndPosition(animated: false)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func applyBehavior() {
        guard let window else { return }
        let p = appState.systemMonitor.prefs
        window.ignoresMouseEvents = p.hudClickThrough

        if p.hudAlwaysOnTopFullScreen {
            window.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.statusWindow)) + 2)
        } else {
            window.level = .floating
        }

        var behavior: NSWindow.CollectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]
        if p.hudAlwaysOnTopFullScreen {
            behavior.insert(.fullScreenAuxiliary)
        }
        window.collectionBehavior = behavior
    }

    func updateSizeAndPosition(animated: Bool) {
        guard let window else { return }
        let p = appState.systemMonitor.prefs
        let activeCount = [p.hudShowFPS, p.hudShowCPU, p.hudShowGPU, p.hudShowRAM, p.hudShowNetwork, p.hudShowThermal].filter { $0 }.count
        let clampedCount = max(1, activeCount)

        let size: NSSize
        if p.hudCompactSingleLine {
            let w = CGFloat(clampedCount * 66 + 26)
            size = NSSize(width: max(130, min(460, w)), height: 32)
        } else {
            let rows = Int(ceil(Double(clampedCount) / 2.0))
            let h = CGFloat(24 + rows * 24 + 8)
            size = NSSize(width: 204, height: max(54, h))
        }

        let screen = NSScreen.main ?? NSScreen.screens.first
        let visibleFrame = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 875)
        let fullFrame = screen?.frame ?? visibleFrame

        let origin: NSPoint
        if let cx = p.hudCustomX, let cy = p.hudCustomY {
            origin = NSPoint(x: cx, y: cy)
        } else {
            // Default top-right corner just below the macOS menu bar
            let topY = min(visibleFrame.maxY - size.height - 8, fullFrame.maxY - 34 - size.height)
            origin = NSPoint(
                x: visibleFrame.maxX - size.width - 12,
                y: topY
            )
        }

        let targetRect = NSRect(origin: origin, size: size)
        if window.frame != targetRect {
            window.setFrame(targetRect, display: true, animate: animated)
        }
    }

    private func handleDragChanged() {
        guard let window, !appState.systemMonitor.prefs.hudClickThrough else { return }
        let mouse = NSEvent.mouseLocation
        if dragStartMouse == nil || dragStartOrigin == nil {
            dragStartMouse = mouse
            dragStartOrigin = window.frame.origin
            return
        }
        guard let startMouse = dragStartMouse, let startOrigin = dragStartOrigin else { return }
        let newOrigin = NSPoint(
            x: startOrigin.x + (mouse.x - startMouse.x),
            y: startOrigin.y + (mouse.y - startMouse.y)
        )
        window.setFrameOrigin(newOrigin)
        appState.systemMonitor.prefs.hudCustomX = Double(newOrigin.x)
        appState.systemMonitor.prefs.hudCustomY = Double(newOrigin.y)
    }

    private func handleDragEnded() {
        dragStartMouse = nil
        dragStartOrigin = nil
        appState.systemMonitor.updatePreferences { _ in }
    }
}

// MARK: - Minimal Top-Right HUD View

private struct SystemHUDOverlayView: View {
    @ObservedObject var monitor: SystemMonitorService
    @ObservedObject var network: NetworkMonitorService
    let onClose: () -> Void
    let onResetPosition: () -> Void
    let onDragChanged: () -> Void
    let onDragEnded: () -> Void

    @State private var isHovered: Bool = false

    private struct HUDChipItem: Identifiable {
        let id: String
        let label: String
        let value: String
        let color: Color
        let percent: Double?
    }

    private var items: [HUDChipItem] {
        let p = monitor.prefs
        var list: [HUDChipItem] = []

        if p.hudShowFPS {
            let fps = monitor.currentFPS
            let color: Color = fps >= 50 ? .green : (fps >= 30 ? .yellow : .red)
            list.append(HUDChipItem(id: "fps", label: "FPS", value: "\(fps)", color: color, percent: Double(fps) / Double(max(60, monitor.maxRefreshRate)) * 100.0))
        }
        if p.hudShowCPU {
            let cpu = Int(round(monitor.cpuUsagePercent))
            let color: Color = cpu < 65 ? .cyan : (cpu < 85 ? .orange : .red)
            list.append(HUDChipItem(id: "cpu", label: "CPU", value: "\(cpu)%", color: color, percent: monitor.cpuUsagePercent))
        }
        if p.hudShowGPU {
            let gpu = Int(round(monitor.gpuUsagePercent))
            let color: Color = gpu < 65 ? .purple : (gpu < 85 ? .orange : .red)
            list.append(HUDChipItem(id: "gpu", label: "GPU", value: "\(gpu)%", color: color, percent: monitor.gpuUsagePercent))
        }
        if p.hudShowRAM {
            let ram = Int(round(monitor.ramUsagePercent))
            let color: Color = ram < 75 ? .blue : (ram < 90 ? .orange : .red)
            list.append(HUDChipItem(id: "ram", label: "RAM", value: "\(ram)%", color: color, percent: monitor.ramUsagePercent))
        }
        if p.hudShowNetwork {
            let down = network.downSpeedParts
            list.append(HUDChipItem(id: "net", label: "NET", value: "\(down.value)\(down.unit.replacingOccurrences(of: "/s", with: ""))", color: .mint, percent: nil))
        }
        if p.hudShowThermal {
            let color: Color = monitor.thermalLevel == 0 ? .green : (monitor.thermalLevel == 1 ? .yellow : .red)
            list.append(HUDChipItem(id: "thm", label: "THM", value: monitor.thermalLabel, color: color, percent: nil))
        }
        if list.isEmpty {
            list.append(HUDChipItem(id: "cpu", label: "CPU", value: "\(Int(round(monitor.cpuUsagePercent)))%", color: .cyan, percent: monitor.cpuUsagePercent))
        }
        return list
    }

    var body: some View {
        let p = monitor.prefs
        let radius: CGFloat = p.hudCompactSingleLine ? 16 : 14
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)

        ZStack {
            shape
                .fill(.ultraThinMaterial)
                .overlay(shape.fill(Color.black.opacity(p.hudOpacity)))
                .overlay(
                    shape.stroke(
                        LinearGradient(
                            colors: [Color.white.opacity(0.22), Color.white.opacity(0.06)],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        ),
                        lineWidth: 1
                    )
                )

            if p.hudCompactSingleLine {
                compactSingleLineBody
            } else {
                cardGridBody
            }
        }
        .onHover { hovering in
            withAnimation(.easeInOut(duration: 0.14)) {
                isHovered = hovering
            }
        }
        .contentShape(Rectangle())
        .gesture(
            DragGesture(minimumDistance: 2)
                .onChanged { _ in onDragChanged() }
                .onEnded { _ in onDragEnded() }
        )
        .contextMenu {
            Button(p.hudCompactSingleLine ? "Switch to Card Grid" : "Switch to Single-Line Pill") {
                monitor.updatePreferences { $0.hudCompactSingleLine.toggle() }
            }
            Button("Snap to Top-Right Corner") {
                onResetPosition()
            }
            Divider()
            Button("Hide HUD Overlay", role: .destructive) {
                onClose()
            }
        }
        .preferredColorScheme(.dark)
    }

    private var compactSingleLineBody: some View {
        HStack(spacing: 8) {
            ForEach(items) { item in
                HStack(spacing: 3.5) {
                    Circle()
                        .fill(item.color)
                        .frame(width: 5, height: 5)
                    Text(item.label)
                        .font(.system(size: 9, weight: .bold, design: .monospaced))
                        .foregroundColor(Color.white.opacity(0.55))
                    Text(item.value)
                        .font(.system(size: 10.5, weight: .bold, design: .monospaced))
                        .foregroundColor(.white)
                }
            }

            if isHovered && !monitor.prefs.hudClickThrough {
                Button {
                    onClose()
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 8, weight: .bold))
                        .foregroundColor(Color.white.opacity(0.6))
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
    }

    private var cardGridBody: some View {
        VStack(alignment: .leading, spacing: 5) {
            // Minimal header strip
            HStack(spacing: 5) {
                Circle()
                    .fill(Color.green)
                    .frame(width: 5.5, height: 5.5)
                Text("SYSTEM HUD")
                    .font(.system(size: 8.5, weight: .bold, design: .monospaced))
                    .foregroundColor(Color.white.opacity(0.5))
                Spacer()

                if monitor.prefs.hudCustomX != nil {
                    Button {
                        onResetPosition()
                    } label: {
                        Image(systemName: "arrow.up.right.square")
                            .font(.system(size: 9))
                            .foregroundColor(.cyan.opacity(0.8))
                    }
                    .buttonStyle(.plain)
                    .help("Snap back to Top-Right")
                }

                Button {
                    monitor.updatePreferences { $0.hudCompactSingleLine.toggle() }
                } label: {
                    Image(systemName: "rectangle.compress.vertical")
                        .font(.system(size: 9))
                        .foregroundColor(Color.white.opacity(0.5))
                }
                .buttonStyle(.plain)
                .help("Compact Single-Line Mode")

                Button {
                    onClose()
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 8.5, weight: .bold))
                        .foregroundColor(Color.white.opacity(0.55))
                }
                .buttonStyle(.plain)
                .help("Hide HUD")
            }

            LazyVGrid(columns: [GridItem(.flexible(), spacing: 6), GridItem(.flexible(), spacing: 6)], spacing: 5) {
                ForEach(items) { item in
                    HStack(spacing: 4) {
                        RoundedRectangle(cornerRadius: 1.5)
                            .fill(item.color)
                            .frame(width: 2.5, height: 14)

                        Text(item.label)
                            .font(.system(size: 9, weight: .bold, design: .monospaced))
                            .foregroundColor(Color.white.opacity(0.55))

                        Spacer(minLength: 2)

                        Text(item.value)
                            .font(.system(size: 10.5, weight: .bold, design: .monospaced))
                            .foregroundColor(.white)
                            .lineLimit(1)
                    }
                    .padding(.horizontal, 6)
                    .padding(.vertical, 3)
                    .background(RoundedRectangle(cornerRadius: 6).fill(Color.white.opacity(0.05)))
                }
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
    }
}
