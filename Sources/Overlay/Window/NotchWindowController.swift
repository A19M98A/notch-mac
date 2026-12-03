import AppKit
import ApplicationServices
import SwiftUI
import Combine

/// A borderless floating NSPanel that stays above the menu bar and passes mouse clicks through
/// everywhere outside the active notch/expanded pill area.
final class NotchPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

/// Ensures SwiftUI buttons inside a non-activating borderless NSPanel respond on the very first click.
final class FirstMouseHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        true
    }
}

final class NotchWindowController: NSWindowController {
    private let appState: AppState
    private var globalMouseMonitor: Any?
    private var localMouseMonitor: Any?
    private var collapseWorkItem: DispatchWorkItem?
    private var dragExpandWorkItem: DispatchWorkItem?
    private var hideOrderOutWorkItem: DispatchWorkItem?
    private var fullscreenPollTimer: Timer?
    private var workspaceObservers: [NSObjectProtocol] = []
    private var cancellables = Set<AnyCancellable>()

    static let windowWidth: CGFloat = 680
    static let windowHeight: CGFloat = 340

    // Stage 1: Very slim default idle strip (dots only)
    static let idleWidth: CGFloat = 136
    static let idleHeight: CGFloat = 14

    // Stage 2: Peek pill on immediate hover (shows live network speed/totals + mini widgets)
    static let peekWidth: CGFloat = 344
    static let peekHeight: CGFloat = 38

    // Stage 3: Full interactive panel on click
    static let expandedWidth: CGFloat = 648
    static let expandedHeight: CGFloat = 246

    init(appState: AppState) {
        self.appState = appState

        let panel = NotchPanel(
            contentRect: NSRect(x: 0, y: 0, width: Self.windowWidth, height: Self.windowHeight),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )

        panel.isFloatingPanel = true
        panel.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.statusWindow)) + 3)
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = false
        panel.ignoresMouseEvents = true
        panel.collectionBehavior = [
            .canJoinAllSpaces,
            .fullScreenAuxiliary,
            .stationary,
            .ignoresCycle
        ]

        let rootView = NotchRootView()
            .environmentObject(appState)
            .environmentObject(appState.systemAudio)
            .environmentObject(appState.pairPlayService)
            .environmentObject(appState.inputAudio)
            .environmentObject(appState.virtualMicService)
            .environmentObject(appState.perAppMixer)
            .environmentObject(appState.mediaService)
            .environmentObject(appState.notificationService)
            .environmentObject(appState.vpnService)
            .environmentObject(appState.networkMonitor)
            .environmentObject(appState.timerService)
            .environmentObject(appState.clipboardService)
            .environmentObject(appState.systemMonitor)

        let hostingView = FirstMouseHostingView(rootView: rootView)
        hostingView.frame = NSRect(x: 0, y: 0, width: Self.windowWidth, height: Self.windowHeight)
        panel.contentView = hostingView

        super.init(window: panel)

        positionAtTopCenter()
        installMouseMonitors()
        observeScreenChanges()
        observeExpandState()
        installFullscreenObservers()
        syncWindowBehaviorAndVisibility()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    deinit {
        fullscreenPollTimer?.invalidate()
        for obs in workspaceObservers {
            NSWorkspace.shared.notificationCenter.removeObserver(obs)
        }
        if let m = globalMouseMonitor { NSEvent.removeMonitor(m) }
        if let m = localMouseMonitor { NSEvent.removeMonitor(m) }
    }

    func positionAtTopCenter() {
        guard let screen = NSScreen.main ?? NSScreen.screens.first, let window else { return }
        let screenFrame = screen.frame
        let x = screenFrame.midX - (Self.windowWidth / 2)
        let y = screenFrame.maxY - Self.windowHeight
        window.setFrame(NSRect(x: x, y: y, width: Self.windowWidth, height: Self.windowHeight), display: true)
    }

    private func observeScreenChanges() {
        NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.positionAtTopCenter()
        }
    }

    private func observeExpandState() {
        appState.$displayState
            .receive(on: DispatchQueue.main)
            .sink { [weak self] state in
                guard let self, let window = self.window else { return }
                if state == .expanded {
                    window.ignoresMouseEvents = false
                }
            }
            .store(in: &cancellables)

        appState.notificationService.$isReplying
            .receive(on: DispatchQueue.main)
            .sink { [weak self] replying in
                guard let self, let window = self.window else { return }
                if replying {
                    window.ignoresMouseEvents = false
                    NSApp.activate(ignoringOtherApps: true)
                    window.makeKeyAndOrderFront(nil)
                }
            }
            .store(in: &cancellables)

        Publishers.CombineLatest4(
            appState.$prefs.map(\.hideInFullscreen).removeDuplicates(),
            appState.$isManuallyHidden.removeDuplicates(),
            appState.$isFullscreenAppActive.removeDuplicates(),
            appState.$displayState.removeDuplicates()
        )
        .combineLatest(appState.$isForceShownInFullscreen.removeDuplicates())
        .receive(on: DispatchQueue.main)
        .sink { [weak self] _, _ in
            self?.syncFullscreenPollingTimer()
            self?.syncWindowBehaviorAndVisibility()
        }
        .store(in: &cancellables)

        appState.$prefs
            .map(\.disableMouseTrigger)
            .removeDuplicates()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] disabled in
                guard let self, let window = self.window else { return }
                if disabled && self.appState.displayState == .idle && self.appState.notificationService.activePopup == nil {
                    window.ignoresMouseEvents = true
                }
            }
            .store(in: &cancellables)
    }

    // MARK: - Fullscreen App Detection & Window Visibility

    private func installFullscreenObservers() {
        let wsNC = NSWorkspace.shared.notificationCenter
        let appObs = wsNC.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] _ in
            self?.refreshFullscreenState()
        }
        let spaceObs = wsNC.addObserver(forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main) { [weak self] _ in
            self?.refreshFullscreenState()
        }
        workspaceObservers = [appObs, spaceObs]
        syncFullscreenPollingTimer()
        refreshFullscreenState()
    }

    private func syncFullscreenPollingTimer() {
        if appState.prefs.hideInFullscreen {
            if fullscreenPollTimer == nil {
                fullscreenPollTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
                    self?.refreshFullscreenState()
                }
                fullscreenPollTimer?.tolerance = 0.25
            }
        } else {
            fullscreenPollTimer?.invalidate()
            fullscreenPollTimer = nil
            if appState.isFullscreenAppActive {
                appState.isFullscreenAppActive = false
            }
        }
    }

    private func refreshFullscreenState() {
        guard appState.prefs.hideInFullscreen else {
            if appState.isFullscreenAppActive {
                appState.isFullscreenAppActive = false
            }
            return
        }
        let isFS = detectFrontmostAppFullscreen()
        if appState.isFullscreenAppActive != isFS {
            if isFS && appState.prefs.hideInFullscreen {
                // Entering fullscreen resets any prior fullscreen override & collapses open notch
                appState.isForceShownInFullscreen = false
                if appState.displayState != .idle {
                    appState.isPinned = false
                    appState.displayState = .idle
                }
            } else if !isFS && appState.isForceShownInFullscreen {
                appState.isForceShownInFullscreen = false
            }
            appState.isFullscreenAppActive = isFS
        }
    }

    private func detectFrontmostAppFullscreen() -> Bool {
        guard let frontApp = NSWorkspace.shared.frontmostApplication else { return false }
        let bid = frontApp.bundleIdentifier ?? ""
        // Preserve fullscreen state while NotchPulse itself is temporarily focused inside a fullscreen Space
        if bid == Bundle.main.bundleIdentifier {
            return appState.isFullscreenAppActive
        }
        if bid == "com.apple.finder" || bid == "com.apple.loginwindow" {
            return false
        }

        let pid = frontApp.processIdentifier

        // 1. Native Accessibility AXFullScreen check (instant & exact when Accessibility is granted)
        if AXIsProcessTrusted() {
            let appElem = AXUIElementCreateApplication(pid)
            var focusedWinRef: CFTypeRef?
            if AXUIElementCopyAttributeValue(appElem, kAXFocusedWindowAttribute as CFString, &focusedWinRef) == .success,
               let focusedWin = focusedWinRef {
                var fsRef: CFTypeRef?
                if AXUIElementCopyAttributeValue(focusedWin as! AXUIElement, "AXFullScreen" as CFString, &fsRef) == .success,
                   let isFS = fsRef as? Bool, isFS {
                    return true
                }
            }
        }

        // 2. WindowServer bounds check (detects both native macOS Fullscreen Spaces AND borderless fullscreen video/games without needing AX)
        guard let targetScreen = window?.screen ?? NSScreen.main ?? NSScreen.screens.first else {
            return false
        }
        let screenFrame = targetScreen.frame
        guard let infoList = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else {
            return false
        }

        for info in infoList {
            guard let ownerPID = info[kCGWindowOwnerPID as String] as? pid_t, ownerPID == pid else { continue }
            let layer = (info[kCGWindowLayer as String] as? Int) ?? -1
            guard layer == 0 else { continue }
            let alpha = (info[kCGWindowAlpha as String] as? Double) ?? 1.0
            guard alpha > 0.05 else { continue }
            guard let boundsDict = info[kCGWindowBounds as String] as? NSDictionary,
                  let bounds = CGRect(dictionaryRepresentation: boundsDict) else { continue }

            // Normal maximized windows stay shorter than full screen height due to the menu bar;
            // fullscreen windows cover the full display height & width.
            if bounds.width >= screenFrame.width - 2 && bounds.height >= screenFrame.height - 2 {
                return true
            }
        }

        return false
    }

    private func syncWindowBehaviorAndVisibility() {
        guard let window else { return }

        // Keep .fullScreenAuxiliary enabled so pressing Toggle Notch Panel (⌥Space) can open
        // directly over a native macOS Fullscreen Space without switching Spaces, while
        // orderOut(nil) keeps it 100% hidden whenever collapsed in fullscreen.
        let behavior: NSWindow.CollectionBehavior = [
            .canJoinAllSpaces,
            .fullScreenAuxiliary,
            .stationary,
            .ignoresCycle
        ]
        if window.collectionBehavior != behavior {
            window.collectionBehavior = behavior
        }

        if appState.isOverlaySuppressed {
            collapseWorkItem?.cancel()
            collapseWorkItem = nil
            cancelPendingFileDragOpen()
            window.ignoresMouseEvents = true

            if window.isVisible {
                hideOrderOutWorkItem?.cancel()
                let delay: TimeInterval = appState.isManuallyHidden ? 0.0 : 0.22
                if delay <= 0 {
                    window.orderOut(nil)
                } else {
                    let work = DispatchWorkItem { [weak self] in
                        guard let self, let win = self.window else { return }
                        self.hideOrderOutWorkItem = nil
                        if self.appState.isOverlaySuppressed {
                            win.orderOut(nil)
                        }
                    }
                    hideOrderOutWorkItem = work
                    DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
                }
            }
        } else {
            hideOrderOutWorkItem?.cancel()
            hideOrderOutWorkItem = nil
            if !window.isVisible {
                positionAtTopCenter()
                window.orderFrontRegardless()
            }
            if appState.displayState == .expanded {
                window.ignoresMouseEvents = false
            }
        }
    }

    private func installMouseMonitors() {
        globalMouseMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.mouseMoved, .leftMouseDown, .leftMouseDragged, .leftMouseUp]) { [weak self] event in
            self?.handleMouseEvent(event)
        }
        localMouseMonitor = NSEvent.addLocalMonitorForEvents(matching: [.mouseMoved, .leftMouseDown, .leftMouseDragged, .leftMouseUp]) { [weak self] event in
            self?.handleMouseEvent(event)
            return event
        }
    }

    private func cancelPendingFileDragOpen() {
        dragExpandWorkItem?.cancel()
        dragExpandWorkItem = nil
    }

    private func isDraggingFileFromFinderOrApp() -> Bool {
        let dragPB = NSPasteboard(name: .drag)
        if let types = dragPB.types,
           types.contains(.fileURL) || types.contains(NSPasteboard.PasteboardType("NSFilenamesPboardType")) {
            return true
        }
        return dragPB.canReadObject(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true])
    }

    private func handleMouseEvent(_ event: NSEvent) {
        guard let window else { return }

        // Completely ignore mouse while manually hidden or suppressed in fullscreen mode
        if appState.isOverlaySuppressed {
            cancelPendingFileDragOpen()
            if !window.ignoresMouseEvents {
                window.ignoresMouseEvents = true
            }
            return
        }

        let mouseLocation = NSEvent.mouseLocation // Screen coordinates (origin bottom-left)
        let frame = window.frame

        // When "Disable Mouse Trigger" is ON, never react to hover or file drags while idle (unless an alert popup is active)
        let mouseTriggerDisabled = appState.prefs.disableMouseTrigger
        if mouseTriggerDisabled &&
           appState.displayState == .idle &&
           !appState.timerService.isAlarmRinging &&
           appState.notificationService.activePopup == nil {
            cancelPendingFileDragOpen()
            if !window.ignoresMouseEvents {
                window.ignoresMouseEvents = true
            }
            return
        }

        // Ultra-fast early exit on normal mouse movement anywhere outside the top notch zone while idle
        if event.type == .mouseMoved &&
           appState.displayState == .idle &&
           !appState.showVolumeHUD &&
           !appState.timerService.isAlarmRinging &&
           appState.notificationService.activePopup == nil &&
           mouseLocation.y < frame.maxY - 46 {
            if !window.ignoresMouseEvents {
                window.ignoresMouseEvents = true
            }
            return
        }

        if event.type == .leftMouseUp {
            cancelPendingFileDragOpen()
        }

        // Hold-near-notch delay before auto-opening Clips -> Files shelf during file drag
        if !mouseTriggerDisabled && event.type == .leftMouseDragged && isDraggingFileFromFinderOrApp() {
            let triggerW: CGFloat = appState.displayState == .expanded ? (Self.expandedWidth + 24) : 360
            let triggerH: CGFloat = appState.displayState == .expanded ? (CGFloat(appState.prefs.expandedHeight) + 24) : 84
            let dragTriggerRect = NSRect(
                x: frame.midX - triggerW / 2,
                y: frame.maxY - triggerH,
                width: triggerW,
                height: triggerH
            )
            if dragTriggerRect.contains(mouseLocation) {
                collapseWorkItem?.cancel()
                collapseWorkItem = nil

                if appState.displayState == .expanded {
                    window.ignoresMouseEvents = false
                    return
                }

                // Show subtle peek feedback first while holding, then expand only after fileDragOpenDelay
                if appState.displayState == .idle {
                    appState.setDisplayState(.peek)
                }

                if dragExpandWorkItem == nil {
                    let delay = max(0.15, appState.prefs.fileDragOpenDelay)
                    let work = DispatchWorkItem { [weak self] in
                        guard let self, let win = self.window else { return }
                        self.dragExpandWorkItem = nil
                        // Confirm user is STILL holding left mouse button inside the notch trigger zone with a file
                        guard (NSEvent.pressedMouseButtons & 1) != 0,
                              self.isDraggingFileFromFinderOrApp() else {
                            return
                        }
                        let curLoc = NSEvent.mouseLocation
                        let curFrame = win.frame
                        let checkRect = NSRect(x: curFrame.midX - 190, y: curFrame.maxY - 90, width: 380, height: 90)
                        guard checkRect.contains(curLoc) else { return }

                        win.ignoresMouseEvents = false
                        if self.appState.enabledTabs.contains(.clipboard) {
                            self.appState.selectedTab = .clipboard
                            self.appState.clipboardService.clipsMode = .files
                        }
                        if self.appState.displayState != .expanded {
                            self.appState.setDisplayState(.expanded)
                        }
                    }
                    dragExpandWorkItem = work
                    DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
                }
                return
            } else {
                cancelPendingFileDragOpen()
            }
        } else if event.type != .leftMouseDragged {
            cancelPendingFileDragOpen()
        }

        let state = appState.displayState
        let hasTimerAlarm = appState.timerService.isAlarmRinging && state != .expanded
        let activePopup = appState.notificationService.activePopup
        let hasNotifPopup = (activePopup != nil || hasTimerAlarm) && state != .expanded
        let topBarH: CGFloat = (state == .peek || appState.showVolumeHUD)
            ? Self.peekHeight
            : CGFloat(appState.prefs.idleHeight)

        let activeW: CGFloat
        let activeH: CGFloat
        let popupBodyH: CGFloat
        if hasNotifPopup {
            let isCompact = !hasTimerAlarm &&
                !appState.notificationService.isReplying &&
                ((activePopup?.isCompactToast == true) || appState.notificationService.alertStyle == .compactPill) &&
                activePopup?.verificationCode == nil &&
                (activePopup?.customActions.isEmpty ?? true)
            activeW = 420
            popupBodyH = appState.notificationService.isReplying ? 190 : (isCompact ? 68 : 138)
            activeH = topBarH + popupBodyH
        } else {
            popupBodyH = 0
            switch state {
            case .idle:
                activeW = Self.idleWidth + 28
                activeH = CGFloat(appState.prefs.idleHeight) + 10
            case .peek:
                activeW = Self.peekWidth + 20
                activeH = Self.peekHeight + 12
            case .expanded:
                activeW = Self.expandedWidth + 16
                activeH = CGFloat(appState.prefs.expandedHeight) + 16
            }
        }

        let activeRect = NSRect(
            x: frame.midX - activeW / 2,
            y: frame.maxY - activeH,
            width: activeW,
            height: activeH
        )

        let inside = activeRect.contains(mouseLocation)

        // Toggle click-through dynamically so windows beneath the transparent area remain clickable
        if window.ignoresMouseEvents == inside {
            window.ignoresMouseEvents = !inside
        }

        // Track hover over the under-notch notification popup to pause/resume auto-dismiss
        // and keep the card rock-steady (preventing .idle -> .peek jumps while interacting with the popup)
        if hasNotifPopup {
            let popupTopY = frame.maxY - topBarH - 2
            let popupRect = NSRect(
                x: frame.midX - 210,
                y: frame.maxY - activeH,
                width: 420,
                height: popupBodyH + 4
            )
            let insidePopup = popupRect.contains(mouseLocation) && mouseLocation.y <= popupTopY
            appState.notificationService.setHovering(insidePopup)

            if event.type == .leftMouseDown && !inside && appState.notificationService.isReplying {
                appState.notificationService.dismissPopup()
                return
            }
            if insidePopup {
                return
            }
        }

        // If user clicked outside while expanded, unpin and collapse back to idle
        if event.type == .leftMouseDown && !inside && state != .idle {
            appState.isPinned = false
            appState.setDisplayState(.idle)
            return
        }

        if inside {
            collapseWorkItem?.cancel()
            collapseWorkItem = nil
            // Immediately transition idle -> peek on hover (unless mouse trigger is disabled)
            if state == .idle && !mouseTriggerDisabled {
                appState.setDisplayState(.peek)
            }
        } else {
            if state == .peek {
                if collapseWorkItem == nil {
                    let work = DispatchWorkItem { [weak self] in
                        guard let self else { return }
                        self.collapseWorkItem = nil
                        if self.appState.displayState == .peek {
                            self.appState.setDisplayState(.idle)
                        }
                    }
                    collapseWorkItem = work
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.18, execute: work)
                }
            } else if state == .expanded && !appState.isPinned {
                if collapseWorkItem == nil {
                    let work = DispatchWorkItem { [weak self] in
                        guard let self else { return }
                        self.collapseWorkItem = nil
                        if !self.appState.isPinned {
                            self.appState.setDisplayState(.idle)
                        }
                    }
                    collapseWorkItem = work
                    DispatchQueue.main.asyncAfter(deadline: .now() + appState.prefs.collapseDelay, execute: work)
                }
            }
        }
    }
}
