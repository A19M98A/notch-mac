import AppKit
import SwiftUI
import Combine
import Carbon

final class TerminalFloatingPanel: NSPanel {
    var onShortcut: ((NSEvent) -> Bool)?

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if let onShortcut, onShortcut(event) {
            return true
        }
        return super.performKeyEquivalent(with: event)
    }
}

@MainActor
final class TerminalWindowController: NSWindowController {
    private static var shared: TerminalWindowController?

    let terminalService: TerminalService
    private let appState: AppState
    private var cancellables = Set<AnyCancellable>()
    private var dragStartMouse: NSPoint? = nil
    private var dragStartOrigin: NSPoint? = nil
    private var resizeStartMouse: NSPoint? = nil
    private var resizeStartFrame: NSRect? = nil

    nonisolated static func toggle(appState: AppState) {
        Task { @MainActor in
            if let existing = shared, existing.window?.isVisible == true {
                existing.hidePanel()
            } else {
                showOnMain(appState: appState)
            }
        }
    }

    nonisolated static func show(appState: AppState) {
        Task { @MainActor in
            showOnMain(appState: appState)
        }
    }

    private static func showOnMain(appState: AppState) {
        let controller: TerminalWindowController
        if let existing = shared {
            controller = existing
        } else {
            controller = TerminalWindowController(appState: appState)
            shared = controller
        }

        appState.terminalService.ensureAtLeastOneTab()
        controller.applyWindowBehavior()
        controller.applyFrame(animated: false)

        NSApp.activate(ignoringOtherApps: true)
        controller.showWindow(nil)
        controller.window?.makeKeyAndOrderFront(nil)
        appState.terminalService.isWindowVisible = true
        appState.terminalService.activeFocusedPane?.probeWorkingDirectoryAndGit()

        // Focus the active SwiftTerm view so user can type immediately
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
            controller.focusActivePane()
        }
    }

    nonisolated static func hide() {
        Task { @MainActor in
            shared?.hidePanel()
        }
    }

    private init(appState: AppState) {
        self.appState = appState
        self.terminalService = appState.terminalService

        let w = CGFloat(appState.terminalService.prefs.panelWidth)
        let h = CGFloat(appState.terminalService.prefs.panelHeight)
        let panel = TerminalFloatingPanel(
            contentRect: NSRect(x: 0, y: 0, width: w, height: h),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.isReleasedWhenClosed = false
        panel.isMovableByWindowBackground = false

        super.init(window: panel)

        panel.onShortcut = { [weak self] event in
            self?.handlePanelKeyEquivalent(event) ?? false
        }

        let root = TerminalPanelRootView(
            terminalService: appState.terminalService,
            onSnapToNotch: { [weak self] in self?.snapToNotch() },
            onHide: { [weak self] in self?.hidePanel() },
            onDragChanged: { [weak self] in self?.handleScreenDragChanged() },
            onDragEnded: { [weak self] in self?.handleScreenDragEnded() },
            onResizeChanged: { [weak self] in self?.handleScreenResizeChanged() },
            onResizeEnded: { [weak self] in self?.handleScreenResizeEnded() },
            onBehaviorChanged: { [weak self] in self?.applyWindowBehavior() },
            onSizePreset: { [weak self] w, h in self?.setSize(width: w, height: h) },
            onFocusActivePane: { [weak self] in self?.focusActivePane() }
        )

        let hosting = NSHostingView(rootView: root)
        hosting.frame = NSRect(x: 0, y: 0, width: w, height: h)
        hosting.autoresizingMask = [.width, .height]
        panel.contentView = hosting

        applyWindowBehavior()
        applyFrame(animated: false)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func focusActivePane() {
        if let tv = terminalService.activeFocusedPane?.terminalView {
            window?.makeFirstResponder(tv)
        }
    }

    @MainActor
    private func handlePanelKeyEquivalent(_ event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        guard flags.contains(.command) else { return false }
        let hasShift = flags.contains(.shift)
        let hasOption = flags.contains(.option)
        let hasControl = flags.contains(.control)
        guard !hasOption, !hasControl else { return false }

        let chars = event.charactersIgnoringModifiers?.lowercased() ?? ""

        // Cmd+T -> New Tab
        if !hasShift && chars == "t" {
            _ = terminalService.createNewTab()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.03) { self.focusActivePane() }
            return true
        }
        // Cmd+W -> Close Split or Close Active Tab
        if !hasShift && chars == "w" {
            if let tab = terminalService.activeTab {
                if tab.splitPane != nil {
                    tab.closeSplit()
                    focusActivePane()
                } else {
                    terminalService.closeTab(tab.id)
                    if terminalService.tabs.isEmpty {
                        hidePanel()
                    } else {
                        focusActivePane()
                    }
                }
            }
            return true
        }
        // Cmd+D -> Split Right | Cmd+Shift+D -> Split Down
        if chars == "d" {
            if let tab = terminalService.activeTab {
                tab.openSplit(axis: hasShift ? .vertical : .horizontal)
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.03) { self.focusActivePane() }
            }
            return true
        }
        // Cmd+K -> Clear Buffer
        if !hasShift && chars == "k" {
            terminalService.activeFocusedPane?.clearBuffer()
            return true
        }
        // Cmd+Shift+[ or ] -> Previous / Next Tab
        if hasShift && (chars == "[" || chars == "{") {
            terminalService.selectPreviousTab()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.02) { self.focusActivePane() }
            return true
        }
        if hasShift && (chars == "]" || chars == "}") {
            terminalService.selectNextTab()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.02) { self.focusActivePane() }
            return true
        }
        // Cmd + / = / - / 0 -> Font Zoom
        if chars == "=" || chars == "+" {
            terminalService.adjustFontSize(delta: 1)
            return true
        }
        if !hasShift && chars == "-" {
            terminalService.adjustFontSize(delta: -1)
            return true
        }
        if !hasShift && chars == "0" {
            terminalService.adjustFontSize(delta: 0)
            return true
        }
        // Cmd+1 ... Cmd+9 -> Direct Tab Selection
        if !hasShift, let num = Int(chars), (1...9).contains(num) {
            let idx = num - 1
            if idx < terminalService.tabs.count {
                terminalService.activeTabID = terminalService.tabs[idx].id
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.02) { self.focusActivePane() }
            }
            return true
        }
        return false
    }

    func hidePanel() {
        window?.orderOut(nil)
        terminalService.isWindowVisible = false
    }

    func applyWindowBehavior() {
        guard let window else { return }
        let p = terminalService.prefs

        if p.alwaysOnTopFullScreen {
            window.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.statusWindow)) + 2)
        } else {
            window.level = .normal
        }

        var behavior: NSWindow.CollectionBehavior = [.stationary, .ignoresCycle]
        if p.alwaysOnTopFullScreen {
            behavior.insert(.fullScreenAuxiliary)
        }
        if p.singleScreenOnly {
            behavior.insert(.moveToActiveSpace)
        } else {
            behavior.insert(.canJoinAllSpaces)
        }
        window.collectionBehavior = behavior
    }

    func snapToNotch() {
        terminalService.updatePreferences {
            $0.isDockedUnderNotch = true
            $0.customX = nil
            $0.customY = nil
        }
        applyFrame(animated: true)
    }

    func setSize(width: Double, height: Double) {
        terminalService.updatePreferences {
            $0.panelWidth = max(460, min(1400, width))
            $0.panelHeight = max(220, min(860, height))
        }
        applyFrame(animated: true)
    }

    private func applyFrame(animated: Bool) {
        guard let window else { return }
        let screen = NSScreen.main ?? NSScreen.screens.first
        let sFrame = screen?.frame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let w = CGFloat(terminalService.prefs.panelWidth)
        let h = CGFloat(terminalService.prefs.panelHeight)

        let targetOrigin: NSPoint
        if terminalService.prefs.isDockedUnderNotch {
            let notchOffset = CGFloat(appState.prefs.idleHeight) + 8
            targetOrigin = NSPoint(
                x: sFrame.midX - w / 2,
                y: sFrame.maxY - notchOffset - h
            )
        } else if let cx = terminalService.prefs.customX, let cy = terminalService.prefs.customY {
            targetOrigin = NSPoint(x: cx, y: cy)
        } else {
            targetOrigin = NSPoint(
                x: sFrame.midX - w / 2,
                y: sFrame.maxY - 46 - h
            )
        }

        let rect = NSRect(origin: targetOrigin, size: NSSize(width: w, height: h))
        window.setFrame(rect, display: true, animate: animated)
    }

    private func handleScreenDragChanged() {
        guard let window else { return }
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
        terminalService.prefs.isDockedUnderNotch = false
        terminalService.prefs.customX = Double(newOrigin.x)
        terminalService.prefs.customY = Double(newOrigin.y)
    }

    private func handleScreenDragEnded() {
        dragStartMouse = nil
        dragStartOrigin = nil
        terminalService.updatePreferences { _ in }
    }

    private func handleScreenResizeChanged() {
        guard let window else { return }
        let mouse = NSEvent.mouseLocation
        if resizeStartMouse == nil || resizeStartFrame == nil {
            resizeStartMouse = mouse
            resizeStartFrame = window.frame
            return
        }
        guard let startMouse = resizeStartMouse, let startFrame = resizeStartFrame else { return }
        let dw = mouse.x - startMouse.x
        let dh = startMouse.y - mouse.y

        let newW = max(460, min(1400, startFrame.width + dw))
        let newH = max(220, min(860, startFrame.height + dh))
        var frame = startFrame
        frame.size = NSSize(width: newW, height: newH)
        frame.origin.y = startFrame.maxY - newH
        if terminalService.prefs.isDockedUnderNotch {
            frame.origin.x = startFrame.midX - newW / 2
        }
        window.setFrame(frame, display: true, animate: false)
        terminalService.prefs.panelWidth = Double(newW)
        terminalService.prefs.panelHeight = Double(newH)
    }

    private func handleScreenResizeEnded() {
        resizeStartMouse = nil
        resizeStartFrame = nil
        terminalService.updatePreferences { _ in }
    }
}

// MARK: - SwiftTerm NSViewRepresentable Wrapper

private struct SwiftTermHostView: NSViewRepresentable {
    let session: TerminalTabSession
    let isFocused: Bool

    func makeNSView(context: Context) -> NSView {
        let container = NSView()
        container.wantsLayer = true
        container.layer?.backgroundColor = NSColor.clear.cgColor
        attachTerminalView(to: container)
        return container
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        if session.terminalView.superview !== nsView {
            attachTerminalView(to: nsView)
        }
        if isFocused {
            DispatchQueue.main.async {
                if nsView.window?.firstResponder !== session.terminalView {
                    nsView.window?.makeFirstResponder(session.terminalView)
                }
            }
        }
    }

    private func attachTerminalView(to container: NSView) {
        container.subviews.forEach { $0.removeFromSuperview() }
        let tv = session.terminalView
        tv.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(tv)
        NSLayoutConstraint.activate([
            tv.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            tv.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            tv.topAnchor.constraint(equalTo: container.topAnchor),
            tv.bottomAnchor.constraint(equalTo: container.bottomAnchor)
        ])
    }
}

// MARK: - Rich Frosted Terminal Panel UI

private struct TerminalPanelRootView: View {
    @ObservedObject var terminalService: TerminalService

    let onSnapToNotch: () -> Void
    let onHide: () -> Void
    let onDragChanged: () -> Void
    let onDragEnded: () -> Void
    let onResizeChanged: () -> Void
    let onResizeEnded: () -> Void
    let onBehaviorChanged: () -> Void
    let onSizePreset: (Double, Double) -> Void
    let onFocusActivePane: () -> Void

    @State private var showOptions: Bool = false
    @State private var showAddSnippetPopover: Bool = false
    @State private var newSnippetTitle: String = ""
    @State private var newSnippetCommand: String = ""
    @State private var renamingTab: TerminalTabSession? = nil
    @State private var renameText: String = ""

    var body: some View {
        let theme = terminalService.currentTheme
        let bgColor = Color(nsColor: theme.background)
        let shape = RoundedRectangle(cornerRadius: 18, style: .continuous)

        ZStack(alignment: .bottomTrailing) {
            shape
                .fill(.ultraThinMaterial)
                .overlay(shape.fill(bgColor.opacity(terminalService.prefs.opacity)))
                .overlay(
                    shape.stroke(
                        LinearGradient(
                            colors: [Color.white.opacity(0.20), Color.white.opacity(0.06)],
                            startPoint: .top,
                            endPoint: .bottom
                        ),
                        lineWidth: 1
                    )
                )

            VStack(spacing: 0) {
                topTabAndControlBar
                Divider().overlay(Color.white.opacity(0.08))

                if terminalService.prefs.showSnippetsBar {
                    quickSnippetsBar
                    Divider().overlay(Color.white.opacity(0.06))
                }

                terminalContentArea

                if terminalService.prefs.showStatusBar, let active = terminalService.activeTab {
                    Divider().overlay(Color.white.opacity(0.08))
                    TerminalStatusBarView(
                        tab: active,
                        pane: active.focusedSession,
                        terminalService: terminalService,
                        onFocusActivePane: onFocusActivePane
                    )
                }
            }
            .clipShape(shape)

            resizeCornerHandle
        }
        .preferredColorScheme(.dark)
        .sheet(item: $renamingTab) { tab in
            VStack(alignment: .leading, spacing: 12) {
                Text("Rename Terminal Tab")
                    .font(.system(size: 13, weight: .bold))
                    .foregroundColor(.white)
                TextField("Custom tab title (leave empty for auto)", text: $renameText)
                    .textFieldStyle(.roundedBorder)
                HStack {
                    Button("Auto Title") {
                        tab.customTitle = nil
                        renamingTab = nil
                    }
                    Spacer()
                    Button("Cancel") {
                        renamingTab = nil
                    }
                    Button("Save") {
                        let clean = renameText.trimmingCharacters(in: .whitespacesAndNewlines)
                        tab.customTitle = clean.isEmpty ? nil : clean
                        renamingTab = nil
                    }
                    .buttonStyle(.borderedProminent)
                }
            }
            .padding(16)
            .frame(width: 300)
            .preferredColorScheme(.dark)
        }
    }

    // MARK: - Top Tab & Control Bar

    private var topTabAndControlBar: some View {
        HStack(spacing: 6) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 4) {
                    ForEach(terminalService.tabs) { tab in
                        TerminalTabPillView(
                            tab: tab,
                            isActive: terminalService.activeTabID == tab.id,
                            onSelect: {
                                terminalService.activeTabID = tab.id
                                onFocusActivePane()
                            },
                            onClose: {
                                terminalService.closeTab(tab.id)
                                if terminalService.tabs.isEmpty {
                                    onHide()
                                } else {
                                    onFocusActivePane()
                                }
                            },
                            onRename: {
                                renameText = tab.customTitle ?? tab.title
                                renamingTab = tab
                            },
                            onDuplicate: {
                                _ = terminalService.duplicateTab(tab)
                                onFocusActivePane()
                            },
                            onSplitRight: {
                                terminalService.activeTabID = tab.id
                                tab.openSplit(axis: .horizontal)
                                onFocusActivePane()
                            },
                            onSplitDown: {
                                terminalService.activeTabID = tab.id
                                tab.openSplit(axis: .vertical)
                                onFocusActivePane()
                            },
                            onCloseSplit: {
                                tab.closeSplit()
                                onFocusActivePane()
                            },
                            onClear: {
                                tab.focusedSession.clearBuffer()
                            },
                            onRestart: {
                                tab.focusedSession.restartShell()
                                onFocusActivePane()
                            },
                            onCloseOthers: {
                                terminalService.closeOtherTabs(keeping: tab.id)
                                onFocusActivePane()
                            }
                        )
                    }

                    Button {
                        _ = terminalService.createNewTab()
                        onFocusActivePane()
                    } label: {
                        Image(systemName: "plus")
                            .font(.system(size: 10, weight: .bold))
                            .foregroundColor(Color.white.opacity(0.75))
                            .frame(width: 22, height: 22)
                            .background(Circle().fill(Color.white.opacity(0.08)))
                    }
                    .buttonStyle(.plain)
                    .help("New Terminal Tab (⌘T)")
                }
                .padding(.vertical, 2)
            }

            Spacer(minLength: 4)

            HStack(spacing: 4) {
                // Split Pane Menu / Toggle
                Menu {
                    Button {
                        terminalService.activeTab?.openSplit(axis: .horizontal)
                        onFocusActivePane()
                    } label: {
                        Label("Split Right (⌘D)", systemImage: "rectangle.split.2x1")
                    }
                    Button {
                        terminalService.activeTab?.openSplit(axis: .vertical)
                        onFocusActivePane()
                    } label: {
                        Label("Split Down (⌘⇧D)", systemImage: "rectangle.split.1x2")
                    }
                    if terminalService.activeTab?.splitPane != nil {
                        Divider()
                        Button(role: .destructive) {
                            terminalService.activeTab?.closeSplit()
                            onFocusActivePane()
                        } label: {
                            Label("Close Split Pane", systemImage: "xmark.rectangle")
                        }
                    }
                } label: {
                    let hasSplit = terminalService.activeTab?.splitPane != nil
                    Image(systemName: "rectangle.split.2x1")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundColor(hasSplit ? .cyan : Color.white.opacity(0.7))
                        .frame(width: 24, height: 22)
                        .background(Capsule().fill(hasSplit ? Color.cyan.opacity(0.18) : Color.white.opacity(0.07)))
                }
                .menuStyle(.borderlessButton)
                .frame(width: 24, height: 22)
                .help("Split Terminal Pane (⌘D / ⌘⇧D)")

                // Toggle Quick Snippets Bar
                Button {
                    terminalService.updatePreferences { $0.showSnippetsBar.toggle() }
                } label: {
                    let on = terminalService.prefs.showSnippetsBar
                    Image(systemName: "bolt.fill")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundColor(on ? .yellow : Color.white.opacity(0.55))
                        .frame(width: 24, height: 22)
                        .background(Capsule().fill(on ? Color.yellow.opacity(0.16) : Color.white.opacity(0.07)))
                }
                .buttonStyle(.plain)
                .help("Toggle Quick Command Snippets Bar")

                // Quick Terminal Actions Menu
                Menu {
                    Button {
                        terminalService.activeFocusedPane?.clearBuffer()
                    } label: {
                        Label("Clear Screen & Scrollback (⌘K)", systemImage: "eraser")
                    }
                    Button {
                        terminalService.activeFocusedPane?.copyAllVisibleText()
                    } label: {
                        Label("Copy All Terminal Text", systemImage: "doc.on.doc")
                    }
                    Divider()
                    Button {
                        terminalService.activeFocusedPane?.sendControlByte(0x03)
                    } label: {
                        Label("Send Interrupt (Ctrl+C)", systemImage: "stop.circle")
                    }
                    Button {
                        terminalService.activeFocusedPane?.sendControlByte(0x04)
                    } label: {
                        Label("Send EOF (Ctrl+D)", systemImage: "eject")
                    }
                    Button {
                        terminalService.activeFocusedPane?.restartShell()
                        onFocusActivePane()
                    } label: {
                        Label("Restart Shell Session", systemImage: "arrow.clockwise")
                    }
                    Divider()
                    if let dir = terminalService.activeFocusedPane?.currentDirectory {
                        Button {
                            terminalService.openDirectoryInFinder(dir)
                        } label: {
                            Label("Open Working Directory in Finder", systemImage: "folder")
                        }
                        Button {
                            terminalService.copyDirectoryPath(dir)
                        } label: {
                            Label("Copy Working Directory Path", systemImage: "link")
                        }
                    }
                } label: {
                    Image(systemName: "terminal")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundColor(Color.white.opacity(0.75))
                        .frame(width: 24, height: 22)
                        .background(Capsule().fill(Color.white.opacity(0.07)))
                }
                .menuStyle(.borderlessButton)
                .frame(width: 24, height: 22)
                .help("Terminal Tools & Actions")

                if !terminalService.prefs.isDockedUnderNotch {
                    Button {
                        onSnapToNotch()
                    } label: {
                        Image(systemName: "dock.arrow.up.rectangle")
                            .font(.system(size: 10.5, weight: .semibold))
                            .foregroundColor(.cyan)
                            .frame(width: 24, height: 22)
                            .background(Capsule().fill(Color.cyan.opacity(0.16)))
                    }
                    .buttonStyle(.plain)
                    .help("Dock Under Notch")
                }

                Button {
                    terminalService.updatePreferences { $0.alwaysOnTopFullScreen.toggle() }
                    onBehaviorChanged()
                } label: {
                    let on = terminalService.prefs.alwaysOnTopFullScreen
                    Image(systemName: on ? "pin.fill" : "pin")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundColor(on ? .cyan : Color.white.opacity(0.5))
                        .frame(width: 24, height: 22)
                        .background(Capsule().fill(on ? Color.cyan.opacity(0.18) : Color.white.opacity(0.07)))
                }
                .buttonStyle(.plain)
                .help(terminalService.prefs.alwaysOnTopFullScreen ? "Always on Top (Even Full-Screen): ON" : "Always on Top: OFF")

                Button {
                    terminalService.updatePreferences { $0.singleScreenOnly.toggle() }
                    onBehaviorChanged()
                } label: {
                    let single = terminalService.prefs.singleScreenOnly
                    Image(systemName: single ? "display" : "rectangle.on.rectangle")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundColor(single ? .orange : Color.white.opacity(0.65))
                        .frame(width: 24, height: 22)
                        .background(Capsule().fill(single ? Color.orange.opacity(0.18) : Color.white.opacity(0.07)))
                }
                .buttonStyle(.plain)
                .help(terminalService.prefs.singleScreenOnly ? "Single Screen / Space Only" : "Show on All Desktops & Screens")

                Button {
                    showOptions.toggle()
                } label: {
                    Image(systemName: "slider.horizontal.3")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundColor(showOptions ? .cyan : Color.white.opacity(0.7))
                        .frame(width: 24, height: 22)
                        .background(Capsule().fill(Color.white.opacity(0.08)))
                }
                .buttonStyle(.plain)
                .popover(isPresented: $showOptions, arrowEdge: .bottom) {
                    TerminalOptionsPopover(
                        terminalService: terminalService,
                        onBehaviorChanged: onBehaviorChanged,
                        onSizePreset: onSizePreset,
                        onSnapToNotch: onSnapToNotch
                    )
                }

                Button {
                    onHide()
                } label: {
                    Image(systemName: "chevron.up")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundColor(Color.white.opacity(0.7))
                        .frame(width: 24, height: 22)
                        .background(Capsule().fill(Color.white.opacity(0.08)))
                }
                .buttonStyle(.plain)
                .help("Hide Terminal (sessions stay alive)")
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(Color.black.opacity(0.24))
        .contentShape(Rectangle())
        .gesture(
            DragGesture(minimumDistance: 2)
                .onChanged { _ in onDragChanged() }
                .onEnded { _ in onDragEnded() }
        )
    }

    // MARK: - Quick Command Snippets Bar

    private var quickSnippetsBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 5) {
                ForEach(terminalService.prefs.snippets) { snippet in
                    Button {
                        terminalService.activeFocusedPane?.sendCommand(snippet.command, execute: true)
                        onFocusActivePane()
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: snippet.icon)
                                .font(.system(size: 9, weight: .semibold))
                                .foregroundColor(.cyan)
                            Text(snippet.title)
                                .font(.system(size: 10, weight: .medium, design: .monospaced))
                                .foregroundColor(Color.white.opacity(0.85))
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3.5)
                        .background(Capsule().fill(Color.white.opacity(0.07)))
                        .overlay(Capsule().stroke(Color.white.opacity(0.08), lineWidth: 1))
                    }
                    .buttonStyle(.plain)
                    .help("Run: \(snippet.command) (Right-click to remove)")
                    .contextMenu {
                        Button("Run Command") {
                            terminalService.activeFocusedPane?.sendCommand(snippet.command, execute: true)
                            onFocusActivePane()
                        }
                        Button("Paste Without Running") {
                            terminalService.activeFocusedPane?.sendCommand(snippet.command, execute: false)
                            onFocusActivePane()
                        }
                        Divider()
                        Button("Delete Snippet", role: .destructive) {
                            terminalService.removeSnippet(snippet.id)
                        }
                    }
                }

                Button {
                    showAddSnippetPopover.toggle()
                } label: {
                    HStack(spacing: 3) {
                        Image(systemName: "plus")
                            .font(.system(size: 8.5, weight: .bold))
                        Text("Snippet")
                            .font(.system(size: 9.5, weight: .semibold))
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3.5)
                    .background(Capsule().fill(Color.cyan.opacity(0.15)))
                    .foregroundColor(.cyan)
                }
                .buttonStyle(.plain)
                .popover(isPresented: $showAddSnippetPopover, arrowEdge: .bottom) {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Add Command Snippet")
                            .font(.system(size: 11.5, weight: .bold))
                            .foregroundColor(.white)
                        TextField("Label (e.g. docker ps)", text: $newSnippetTitle)
                            .textFieldStyle(.roundedBorder)
                            .font(.system(size: 11))
                        TextField("Command (e.g. docker ps -a)", text: $newSnippetCommand)
                            .textFieldStyle(.roundedBorder)
                            .font(.system(size: 11, design: .monospaced))
                        HStack {
                            Button("Reset Defaults") {
                                terminalService.resetDefaultSnippets()
                                showAddSnippetPopover = false
                            }
                            .font(.system(size: 10))
                            Spacer()
                            Button("Add") {
                                terminalService.addSnippet(title: newSnippetTitle, command: newSnippetCommand)
                                newSnippetTitle = ""
                                newSnippetCommand = ""
                                showAddSnippetPopover = false
                            }
                            .buttonStyle(.borderedProminent)
                            .disabled(newSnippetTitle.isEmpty || newSnippetCommand.isEmpty)
                        }
                    }
                    .padding(12)
                    .frame(width: 250)
                    .preferredColorScheme(.dark)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 4)
        }
        .background(Color.black.opacity(0.14))
    }

    // MARK: - Split-Aware Terminal Content Area

    @ViewBuilder
    private var terminalContentArea: some View {
        if let active = terminalService.activeTab {
            TerminalSplitContainerView(
                tab: active,
                padding: CGFloat(terminalService.prefs.padding),
                onFocusActivePane: onFocusActivePane
            )
            .id(active.id)
        } else {
            VStack(spacing: 8) {
                Text("No terminal session open")
                    .font(.system(size: 12))
                    .foregroundColor(Color.white.opacity(0.5))
                Button("New Terminal") {
                    _ = terminalService.createNewTab()
                    onFocusActivePane()
                }
                .buttonStyle(.plain)
                .padding(.horizontal, 12)
                .padding(.vertical, 5)
                .background(Capsule().fill(Color.cyan.opacity(0.24)))
                .foregroundColor(.cyan)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private var resizeCornerHandle: some View {
        Image(systemName: "arrow.up.left.and.arrow.down.right")
            .font(.system(size: 9, weight: .bold))
            .foregroundColor(Color.white.opacity(0.35))
            .padding(7)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 1)
                    .onChanged { _ in onResizeChanged() }
                    .onEnded { _ in onResizeEnded() }
            )
    }
}

// MARK: - Tab Pill View with Context Menu

private struct TerminalTabPillView: View {
    @ObservedObject var tab: TerminalTabSession
    let isActive: Bool
    let onSelect: () -> Void
    let onClose: () -> Void
    let onRename: () -> Void
    let onDuplicate: () -> Void
    let onSplitRight: () -> Void
    let onSplitDown: () -> Void
    let onCloseSplit: () -> Void
    let onClear: () -> Void
    let onRestart: () -> Void
    let onCloseOthers: () -> Void

    var body: some View {
        let bg: Color = isActive ? Color.white.opacity(0.15) : Color.white.opacity(0.04)
        let fg: Color = isActive ? .white : Color.white.opacity(0.62)
        let dotColor: Color = tab.isRunning ? (tab.isTUIAppActive ? .cyan : .green) : .red

        HStack(spacing: 5) {
            Circle()
                .fill(dotColor)
                .frame(width: 5.5, height: 5.5)

            Button {
                onSelect()
            } label: {
                HStack(spacing: 4) {
                    Text(tab.displayTitle)
                        .font(.system(size: 10.5, weight: isActive ? .bold : .medium, design: .monospaced))
                        .foregroundColor(fg)
                        .lineLimit(1)
                        .frame(maxWidth: 135, alignment: .leading)

                    if tab.splitPane != nil {
                        Image(systemName: tab.splitAxis == .horizontal ? "rectangle.split.2x1.fill" : "rectangle.split.1x2.fill")
                            .font(.system(size: 8.5))
                            .foregroundColor(.cyan.opacity(0.85))
                    }
                }
            }
            .buttonStyle(.plain)

            Button {
                onClose()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 8, weight: .bold))
                    .foregroundColor(Color.white.opacity(0.45))
                    .frame(width: 14, height: 14)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(Capsule().fill(bg))
        .overlay(
            Capsule()
                .stroke(isActive ? Color.cyan.opacity(0.35) : Color.clear, lineWidth: 1)
        )
        .contextMenu {
            Button("Rename Tab…") { onRename() }
            Button("Duplicate Tab") { onDuplicate() }
            Divider()
            Button("Split Right (⌘D)") { onSplitRight() }
            Button("Split Down (⌘⇧D)") { onSplitDown() }
            if tab.splitPane != nil {
                Button("Close Split Pane") { onCloseSplit() }
            }
            Divider()
            Button("Clear Buffer (⌘K)") { onClear() }
            Button("Restart Shell") { onRestart() }
            Divider()
            Button("Close Other Tabs") { onCloseOthers() }
            Button("Close Tab (⌘W)", role: .destructive) { onClose() }
        }
    }
}

// MARK: - Split Pane Container View

private struct TerminalSplitContainerView: View {
    @ObservedObject var tab: TerminalTabSession
    let padding: CGFloat
    let onFocusActivePane: () -> Void

    var body: some View {
        if let split = tab.splitPane {
            if tab.splitAxis == .horizontal {
                HStack(spacing: 0) {
                    paneWrapper(session: tab, isSplitChild: false, isFocused: !tab.isSplitPaneFocused)
                    Divider().overlay(Color.white.opacity(0.14))
                    paneWrapper(session: split, isSplitChild: true, isFocused: tab.isSplitPaneFocused)
                }
            } else {
                VStack(spacing: 0) {
                    paneWrapper(session: tab, isSplitChild: false, isFocused: !tab.isSplitPaneFocused)
                    Divider().overlay(Color.white.opacity(0.14))
                    paneWrapper(session: split, isSplitChild: true, isFocused: tab.isSplitPaneFocused)
                }
            }
        } else {
            paneWrapper(session: tab, isSplitChild: false, isFocused: true)
        }
    }

    private func paneWrapper(session: TerminalTabSession, isSplitChild: Bool, isFocused: Bool) -> some View {
        let hasSplit = tab.splitPane != nil
        return ZStack(alignment: .topTrailing) {
            SwiftTermHostView(session: session, isFocused: isFocused)
                .padding(.horizontal, padding)
                .padding(.vertical, max(4, padding - 2))
                .contentShape(Rectangle())
                .simultaneousGesture(
                    TapGesture().onEnded {
                        if tab.isSplitPaneFocused != isSplitChild {
                            tab.isSplitPaneFocused = isSplitChild
                            onFocusActivePane()
                        }
                    }
                )

            if hasSplit {
                RoundedRectangle(cornerRadius: 6)
                    .stroke(isFocused ? Color.cyan.opacity(0.35) : Color.clear, lineWidth: 1)
                    .padding(2)
                    .allowsHitTesting(false)
            }

            if isSplitChild {
                Button {
                    tab.closeSplit()
                    onFocusActivePane()
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 12))
                        .foregroundColor(Color.white.opacity(0.45))
                        .padding(6)
                }
                .buttonStyle(.plain)
                .help("Close Split Pane")
            }

            if !session.isRunning {
                VStack {
                    Spacer()
                    HStack(spacing: 8) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundColor(.orange)
                        Text("Shell exited")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundColor(.white)
                        Button("Restart Shell") {
                            session.restartShell()
                            onFocusActivePane()
                        }
                        .font(.system(size: 10.5, weight: .bold))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 4)
                        .background(Capsule().fill(Color.cyan.opacity(0.25)))
                        .foregroundColor(.cyan)
                        .buttonStyle(.plain)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 7)
                    .background(Capsule().fill(Color.black.opacity(0.75)))
                    .overlay(Capsule().stroke(Color.white.opacity(0.15), lineWidth: 1))
                    .padding(.bottom, 12)
                }
            }
        }
    }
}

// MARK: - Bottom Live Status & Tools Bar

private struct TerminalStatusBarView: View {
    @ObservedObject var tab: TerminalTabSession
    @ObservedObject var pane: TerminalTabSession
    @ObservedObject var terminalService: TerminalService
    let onFocusActivePane: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            // Current Working Directory Menu
            Menu {
                Button {
                    terminalService.openDirectoryInFinder(pane.currentDirectory)
                } label: {
                    Label("Open in Finder", systemImage: "folder")
                }
                Button {
                    terminalService.copyDirectoryPath(pane.currentDirectory)
                } label: {
                    Label("Copy Path (\(pane.currentDirectory))", systemImage: "doc.on.doc")
                }
                Divider()
                Button {
                    pane.sendCommand("cd ~", execute: true)
                    onFocusActivePane()
                } label: {
                    Label("cd ~ (Home)", systemImage: "house")
                }
                Divider()
                Button {
                    terminalService.openDirectoryInEditor(pane.currentDirectory, appName: "Visual Studio Code")
                } label: {
                    Label("Open in VS Code", systemImage: "chevron.left.forwardslash.chevron.right")
                }
                Button {
                    terminalService.openDirectoryInEditor(pane.currentDirectory, appName: "Cursor")
                } label: {
                    Label("Open in Cursor", systemImage: "cursorarrow.rays")
                }
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "folder.fill")
                        .font(.system(size: 9.5))
                        .foregroundColor(.cyan.opacity(0.85))
                    Text(pane.shortDirectory)
                        .font(.system(size: 10, weight: .medium, design: .monospaced))
                        .foregroundColor(Color.white.opacity(0.75))
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .frame(maxWidth: 210, alignment: .leading)
                }
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .help("Working Directory: \(pane.currentDirectory)")

            // Git Branch Badge
            if let branch = pane.gitBranch, !branch.isEmpty {
                Button {
                    pane.sendCommand("git status -sb", execute: true)
                    onFocusActivePane()
                } label: {
                    HStack(spacing: 3) {
                        Image(systemName: "arrow.triangle.branch")
                            .font(.system(size: 9, weight: .bold))
                        Text("\(branch)\(pane.gitDirty ? "*" : "")")
                            .font(.system(size: 9.5, weight: .semibold, design: .monospaced))
                    }
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Capsule().fill((pane.gitDirty ? Color.orange : Color.green).opacity(0.16)))
                    .foregroundColor(pane.gitDirty ? .orange : .green)
                }
                .buttonStyle(.plain)
                .help(pane.gitDirty ? "Git branch '\(branch)' (uncommitted changes) — click for git status" : "Git branch '\(branch)' (clean) — click for git status")
            }

            if pane.isTUIAppActive {
                Text("TUI")
                    .font(.system(size: 8.5, weight: .bold, design: .monospaced))
                    .padding(.horizontal, 5)
                    .padding(.vertical, 1.5)
                    .background(Capsule().fill(Color.cyan.opacity(0.20)))
                    .foregroundColor(.cyan)
            }

            Spacer()

            // Quick Signal & Buffer Buttons
            HStack(spacing: 6) {
                Button {
                    pane.sendControlByte(0x03)
                    onFocusActivePane()
                } label: {
                    Text("⌃C")
                        .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Capsule().fill(Color.white.opacity(0.07)))
                        .foregroundColor(Color.white.opacity(0.7))
                }
                .buttonStyle(.plain)
                .help("Send Interrupt (Ctrl+C)")

                Button {
                    pane.clearBuffer()
                    onFocusActivePane()
                } label: {
                    Text("Clear")
                        .font(.system(size: 9.5, weight: .semibold))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Capsule().fill(Color.white.opacity(0.07)))
                        .foregroundColor(Color.white.opacity(0.7))
                }
                .buttonStyle(.plain)
                .help("Clear Buffer (⌘K)")

                // Font Zoom Mini Control
                HStack(spacing: 3) {
                    Button {
                        terminalService.adjustFontSize(delta: -1)
                    } label: {
                        Text("−")
                            .font(.system(size: 10, weight: .bold, design: .monospaced))
                            .foregroundColor(Color.white.opacity(0.65))
                    }
                    .buttonStyle(.plain)

                    Button {
                        terminalService.adjustFontSize(delta: 0)
                    } label: {
                        Text("\(Int(terminalService.prefs.fontSize))pt")
                            .font(.system(size: 9.5, weight: .medium, design: .monospaced))
                            .foregroundColor(Color.white.opacity(0.65))
                    }
                    .buttonStyle(.plain)
                    .help("Reset font size (⌘0)")

                    Button {
                        terminalService.adjustFontSize(delta: 1)
                    } label: {
                        Text("+")
                            .font(.system(size: 10, weight: .bold, design: .monospaced))
                            .foregroundColor(Color.white.opacity(0.65))
                    }
                    .buttonStyle(.plain)
                }
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(Capsule().fill(Color.white.opacity(0.06)))

                Text("\(pane.cols)×\(pane.rows)")
                    .font(.system(size: 9.5, design: .monospaced))
                    .foregroundColor(Color.white.opacity(0.4))
                    .padding(.trailing, 14) // Leave space for resize corner grip
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 4)
        .background(Color.black.opacity(0.22))
    }
}

// MARK: - Terminal Options Popover (Organized Sections)

private enum TerminalOptionTab: String, CaseIterable, Identifiable {
    case theme = "Theme"
    case fontCursor = "Font & Cursor"
    case shellTools = "Shell & UI"
    case window = "Window"

    var id: String { rawValue }
}

private struct TerminalOptionsPopover: View {
    @ObservedObject var terminalService: TerminalService
    let onBehaviorChanged: () -> Void
    let onSizePreset: (Double, Double) -> Void
    let onSnapToNotch: () -> Void

    @State private var selectedTab: TerminalOptionTab = .theme

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Terminal Settings")
                    .font(.system(size: 12.5, weight: .bold))
                    .foregroundColor(.white)
                Spacer()
                Text("⌘T Tab · ⌘D Split · ⌘K Clear")
                    .font(.system(size: 9.5, design: .monospaced))
                    .foregroundColor(Color.white.opacity(0.45))
            }

            Picker("", selection: $selectedTab) {
                ForEach(TerminalOptionTab.allCases) { t in
                    Text(t.rawValue).tag(t)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()

            Divider().overlay(Color.white.opacity(0.08))

            Group {
                switch selectedTab {
                case .theme:
                    themeSection
                case .fontCursor:
                    fontAndCursorSection
                case .shellTools:
                    shellAndToolsSection
                case .window:
                    windowSection
                }
            }
        }
        .padding(14)
        .frame(width: 345)
        .preferredColorScheme(.dark)
    }

    // MARK: - 1. Theme & Opacity Section

    private var themeSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 145), spacing: 6)], spacing: 6) {
                ForEach(TerminalTheme.allThemes) { theme in
                    themeButton(theme)
                }
            }

            Divider().overlay(Color.white.opacity(0.08))

            HStack(spacing: 8) {
                Text("Opacity")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundColor(Color.white.opacity(0.7))
                    .frame(width: 68, alignment: .leading)
                Slider(value: Binding(
                    get: { terminalService.prefs.opacity },
                    set: { v in terminalService.updatePreferences { $0.opacity = v } }
                ), in: 0.55...1.0)
                .tint(.cyan)
                Text("\(Int(round(terminalService.prefs.opacity * 100)))%")
                    .font(.system(size: 10, design: .monospaced))
                    .frame(width: 34, alignment: .trailing)
            }

            HStack(spacing: 8) {
                Text("Padding")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundColor(Color.white.opacity(0.7))
                    .frame(width: 68, alignment: .leading)
                Slider(value: Binding(
                    get: { terminalService.prefs.padding },
                    set: { v in terminalService.updatePreferences { $0.padding = v } }
                ), in: 4...18, step: 2)
                .tint(.cyan)
                Text("\(Int(terminalService.prefs.padding))pt")
                    .font(.system(size: 10, design: .monospaced))
                    .frame(width: 34, alignment: .trailing)
            }
        }
    }

    // MARK: - 2. Font & Cursor Section

    private var fontAndCursorSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Text("Font")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundColor(Color.white.opacity(0.7))
                    .frame(width: 68, alignment: .leading)

                Picker("", selection: Binding(
                    get: { terminalService.prefs.fontName },
                    set: { v in terminalService.updatePreferences { $0.fontName = v } }
                )) {
                    ForEach(terminalService.availableMonospaceFonts, id: \.self) { name in
                        Text(name).tag(name)
                    }
                }
                .labelsHidden()
                .frame(maxWidth: .infinity)

                Stepper("\(Int(terminalService.prefs.fontSize))pt", value: Binding(
                    get: { terminalService.prefs.fontSize },
                    set: { v in terminalService.updatePreferences { $0.fontSize = max(10, min(24, v)) } }
                ), in: 10...24, step: 1)
                .font(.system(size: 10.5, design: .monospaced))
            }

            HStack(spacing: 8) {
                Text("nvim Font")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundColor(Color.white.opacity(0.7))
                    .frame(width: 68, alignment: .leading)

                Picker("", selection: Binding(
                    get: { terminalService.prefs.tuiAppFontName },
                    set: { v in terminalService.updatePreferences { $0.tuiAppFontName = v } }
                )) {
                    Text("Same as Primary").tag("Same as Primary")
                    ForEach(terminalService.availableMonospaceFonts, id: \.self) { name in
                        Text(name).tag(name)
                    }
                }
                .labelsHidden()
                .frame(maxWidth: .infinity)
            }

            HStack(spacing: 8) {
                Text("Icon Font")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundColor(Color.white.opacity(0.7))
                    .frame(width: 68, alignment: .leading)

                Picker("", selection: Binding(
                    get: { terminalService.prefs.nerdFallbackFontName },
                    set: { v in terminalService.updatePreferences { $0.nerdFallbackFontName = v } }
                )) {
                    ForEach(terminalService.availableMonospaceFonts, id: \.self) { name in
                        Text(name).tag(name)
                    }
                }
                .labelsHidden()
                .frame(maxWidth: .infinity)
            }

            HStack(spacing: 8) {
                Text("Line Space")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundColor(Color.white.opacity(0.7))
                    .frame(width: 68, alignment: .leading)
                Slider(value: Binding(
                    get: { terminalService.prefs.lineSpacing },
                    set: { v in terminalService.updatePreferences { $0.lineSpacing = v } }
                ), in: 1.0...1.4, step: 0.05)
                .tint(.cyan)
                Text(String(format: "%.2fx", terminalService.prefs.lineSpacing))
                    .font(.system(size: 10, design: .monospaced))
                    .frame(width: 34, alignment: .trailing)
            }

            Divider().overlay(Color.white.opacity(0.08))

            HStack(spacing: 8) {
                Text("Cursor")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundColor(Color.white.opacity(0.7))
                    .frame(width: 68, alignment: .leading)

                HStack(spacing: 4) {
                    cursorShapeBtn("Block", shape: "block", glyph: "█")
                    cursorShapeBtn("Line", shape: "underline", glyph: "▁")
                    cursorShapeBtn("Bar", shape: "bar", glyph: "▏")
                }

                Spacer()

                Toggle("Blink", isOn: Binding(
                    get: { terminalService.prefs.cursorBlink },
                    set: { v in terminalService.updatePreferences { $0.cursorBlink = v } }
                ))
                .toggleStyle(.checkbox)
                .font(.system(size: 10.5, weight: .medium))
            }

            HStack(spacing: 8) {
                Text("Color")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundColor(Color.white.opacity(0.7))
                    .frame(width: 68, alignment: .leading)

                HStack(spacing: 6) {
                    cursorColorSwatch("theme", label: "Auto", color: Color(nsColor: terminalService.currentTheme.cursor))
                    cursorColorSwatch("#FFFFFF", label: "White", color: .white)
                    cursorColorSwatch("#38BDF8", label: "Cyan", color: Color(red: 0.22, green: 0.74, blue: 0.97))
                    cursorColorSwatch("#4ADE80", label: "Green", color: Color(red: 0.29, green: 0.87, blue: 0.50))
                    cursorColorSwatch("#FBBF24", label: "Amber", color: Color(red: 0.98, green: 0.75, blue: 0.14))
                    cursorColorSwatch("#FF79C6", label: "Pink", color: Color(red: 1.0, green: 0.47, blue: 0.78))
                }
                Spacer()
            }
        }
    }

    // MARK: - 3. Shell & Tools Section

    private var shellAndToolsSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Text("Shell")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundColor(Color.white.opacity(0.7))
                    .frame(width: 68, alignment: .leading)

                Picker("", selection: Binding(
                    get: { terminalService.prefs.shellPath },
                    set: { v in terminalService.updatePreferences { $0.shellPath = v } }
                )) {
                    Text("Default ($SHELL)").tag("auto")
                    Text("zsh (/bin/zsh)").tag("/bin/zsh")
                    Text("bash (/bin/bash)").tag("/bin/bash")
                    if FileManager.default.isExecutableFile(atPath: "/opt/homebrew/bin/fish") {
                        Text("fish (/opt/homebrew/bin/fish)").tag("/opt/homebrew/bin/fish")
                    }
                    if FileManager.default.isExecutableFile(atPath: "/opt/homebrew/bin/nu") {
                        Text("nushell (/opt/homebrew/bin/nu)").tag("/opt/homebrew/bin/nu")
                    }
                }
                .labelsHidden()
                .frame(maxWidth: .infinity)
            }

            HStack(spacing: 8) {
                Text("On Start")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundColor(Color.white.opacity(0.7))
                    .frame(width: 68, alignment: .leading)

                TextField("Optional startup command (e.g. fastfetch)", text: Binding(
                    get: { terminalService.prefs.startupCommand },
                    set: { v in terminalService.updatePreferences { $0.startupCommand = v } }
                ))
                .textFieldStyle(.roundedBorder)
                .font(.system(size: 11, design: .monospaced))
            }

            HStack(spacing: 8) {
                Text("Bell")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundColor(Color.white.opacity(0.7))
                    .frame(width: 68, alignment: .leading)
                Picker("", selection: Binding(
                    get: { terminalService.prefs.bellStyle },
                    set: { v in terminalService.updatePreferences { $0.bellStyle = v } }
                )) {
                    Text("Off").tag("none")
                    Text("Visual").tag("visual")
                    Text("Sound").tag("sound")
                    Text("Both").tag("soundAndVisual")
                }
                .pickerStyle(.segmented)
                .labelsHidden()
            }

            Divider().overlay(Color.white.opacity(0.08))

            Toggle("Show Bottom Status & Path Bar", isOn: Binding(
                get: { terminalService.prefs.showStatusBar },
                set: { v in terminalService.updatePreferences { $0.showStatusBar = v } }
            ))
            .font(.system(size: 11, weight: .medium))

            Toggle("Show Quick Command Snippets Bar", isOn: Binding(
                get: { terminalService.prefs.showSnippetsBar },
                set: { v in terminalService.updatePreferences { $0.showSnippetsBar = v } }
            ))
            .font(.system(size: 11, weight: .medium))

            Toggle("Copy Text Automatically on Select", isOn: Binding(
                get: { terminalService.prefs.copyOnSelect },
                set: { v in terminalService.updatePreferences { $0.copyOnSelect = v } }
            ))
            .font(.system(size: 11, weight: .medium))

            Toggle("Option (⌥) as Meta Key", isOn: Binding(
                get: { terminalService.prefs.optionAsMeta },
                set: { v in terminalService.updatePreferences { $0.optionAsMeta = v } }
            ))
            .font(.system(size: 11, weight: .medium))

            Toggle("Mouse Reporting (nvim / tmux / htop)", isOn: Binding(
                get: { terminalService.prefs.allowMouseReporting },
                set: { v in terminalService.updatePreferences { $0.allowMouseReporting = v } }
            ))
            .font(.system(size: 11, weight: .medium))
        }
    }

    // MARK: - 4. Window & Placement Section

    private var windowSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Text("Size")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundColor(Color.white.opacity(0.7))
                    .frame(width: 54, alignment: .leading)
                presetSizeBtn("Compact", 560, 280)
                presetSizeBtn("Default", 720, 380)
                presetSizeBtn("Wide", 920, 440)
                presetSizeBtn("Large", 1080, 580)
            }

            Divider().overlay(Color.white.opacity(0.08))

            Toggle("Always on Top (Even Over Full-Screen Apps)", isOn: Binding(
                get: { terminalService.prefs.alwaysOnTopFullScreen },
                set: { v in
                    terminalService.updatePreferences { $0.alwaysOnTopFullScreen = v }
                    onBehaviorChanged()
                }
            ))
            .font(.system(size: 11, weight: .medium))

            Toggle("Single Screen / Space Only", isOn: Binding(
                get: { terminalService.prefs.singleScreenOnly },
                set: { v in
                    terminalService.updatePreferences { $0.singleScreenOnly = v }
                    onBehaviorChanged()
                }
            ))
            .font(.system(size: 11, weight: .medium))

            if !terminalService.prefs.isDockedUnderNotch {
                Button("Snap Back Under Notch") {
                    onSnapToNotch()
                }
                .font(.system(size: 11, weight: .bold))
                .foregroundColor(.cyan)
                .buttonStyle(.plain)
            }
        }
    }

    // MARK: - Helper Subviews

    private func cursorShapeBtn(_ title: String, shape: String, glyph: String) -> some View {
        let selected = terminalService.prefs.cursorShape == shape
        return Button {
            terminalService.updatePreferences { $0.cursorShape = shape }
        } label: {
            HStack(spacing: 3) {
                Text(glyph)
                    .font(.system(size: 9.5, design: .monospaced))
                Text(title)
                    .font(.system(size: 10, weight: selected ? .bold : .medium))
            }
            .padding(.horizontal, 7)
            .padding(.vertical, 4)
            .background(RoundedRectangle(cornerRadius: 6).fill(Color.white.opacity(selected ? 0.16 : 0.06)))
            .overlay(RoundedRectangle(cornerRadius: 6).stroke(selected ? Color.cyan : Color.white.opacity(0.08), lineWidth: 1))
            .foregroundColor(.white)
        }
        .buttonStyle(.plain)
    }

    private func cursorColorSwatch(_ hex: String, label: String, color: Color) -> some View {
        let selected = terminalService.prefs.cursorColorHex == hex
        return Button {
            terminalService.updatePreferences { $0.cursorColorHex = hex }
        } label: {
            Circle()
                .fill(color)
                .frame(width: 15, height: 15)
                .overlay(
                    Circle()
                        .stroke(selected ? Color.white : Color.white.opacity(0.2), lineWidth: selected ? 2 : 1)
                )
                .overlay(
                    hex == "theme"
                        ? Text("A").font(.system(size: 8, weight: .bold)).foregroundColor(.black.opacity(0.75))
                        : nil
                )
        }
        .buttonStyle(.plain)
        .help(label)
    }

    private func themeButton(_ theme: TerminalTheme) -> some View {
        let selected = terminalService.prefs.themeID == theme.id
        let stroke: Color = selected ? .cyan : Color.white.opacity(0.10)
        return Button {
            terminalService.updatePreferences { $0.themeID = theme.id }
        } label: {
            HStack(spacing: 6) {
                Circle()
                    .fill(Color(nsColor: theme.background))
                    .overlay(Circle().stroke(Color(nsColor: theme.cursor), lineWidth: 1.5))
                    .frame(width: 12, height: 12)
                Text(theme.name)
                    .font(.system(size: 10, weight: selected ? .bold : .medium))
                    .foregroundColor(.white)
                    .lineLimit(1)
                Spacer()
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background(RoundedRectangle(cornerRadius: 7).fill(Color.white.opacity(selected ? 0.14 : 0.05)))
            .overlay(RoundedRectangle(cornerRadius: 7).stroke(stroke, lineWidth: 1))
        }
        .buttonStyle(.plain)
    }

    private func presetSizeBtn(_ title: String, _ w: Double, _ h: Double) -> some View {
        Button(title) {
            onSizePreset(w, h)
        }
        .font(.system(size: 10, weight: .semibold))
        .padding(.horizontal, 7)
        .padding(.vertical, 4)
        .background(Capsule().fill(Color.white.opacity(0.10)))
        .foregroundColor(.white)
        .buttonStyle(.plain)
    }
}
