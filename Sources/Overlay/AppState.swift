import Foundation
import Combine
import SwiftUI

enum NotchTab: String, CaseIterable, Identifiable, Codable {
    case media = "Media"
    case mixer = "Mixer"
    case output = "Output"
    case mic = "Mic"
    case vpn = "VPN"
    case timer = "Timer"
    case clipboard = "Clips"
    case notifications = "Alerts"
    case monitor = "Monitor"

    var id: String { rawValue }

    var sfSymbol: String {
        switch self {
        case .media: return "music.note"
        case .mixer: return "slider.vertical.3"
        case .output: return "airplayaudio"
        case .mic: return "mic.fill"
        case .vpn: return "lock.shield.fill"
        case .timer: return "timer"
        case .clipboard: return "doc.on.clipboard"
        case .notifications: return "bell.badge.fill"
        case .monitor: return "gauge.with.dots.needle.67percent"
        }
    }

    var descriptionText: String {
        switch self {
        case .media: return "Now Playing & multi-source media deck"
        case .mixer: return "Master & per-app volume mixer"
        case .output: return "Audio output device switcher"
        case .mic: return "Microphone selector & live voice effects"
        case .vpn: return "VPN status, quick connect & manager"
        case .timer: return "Quick timer & Pomodoro countdown"
        case .clipboard: return "Persistent clipboard history (last 100)"
        case .notifications: return "Recent macOS notifications & quick reply"
        case .monitor: return "System CPU, GPU, RAM, FPS & Top-Right HUD popup"
        }
    }
}

enum NotchDisplayState: Equatable {
    case idle       // Very slim top strip with minimal status dots
    case peek       // Medium notch pill on immediate hover
    case expanded   // Full interactive panel on click or hotkey
}

struct NotchPreferences: Codable, Equatable {
    var enabledTabs: [String] = NotchTab.allCases.map { $0.rawValue }
    var notchOpacity: Double = 0.72          // 0.45 ... 0.95
    var idleHeight: Double = 14.0            // 10 ... 22
    var expandedHeight: Double = 246.0       // 220 ... 310
    var collapseDelay: Double = 0.28         // 0.10 ... 1.00
    var fileDragOpenDelay: Double = 0.50     // 0.15 ... 1.50s hold near notch before opening Files shelf
    var showNetworkSpeedOnHover: Bool = true
    var showVolumeHUD: Bool = true
    var showVPNDotInIdle: Bool = true
    var hideIdleStrip: Bool = false
    var disableMouseTrigger: Bool = false
    var hideInFullscreen: Bool = false
    var showNotificationPopups: Bool = true
    var quietCollectNotifications: Bool = false
    var notificationDuration: Double = 3.8
    var notificationStyle: String = NotchAlertStyle.minimalCard.rawValue
    var notificationSound: String = NotchAlertSound.glassChime.rawValue
    var autoDismissMacBanner: Bool = true
    var readNotificationDatabase: Bool = true
    var detectVerificationCodes: Bool = true
    var coverChatAndApps: Bool = true
    var coverSystemNotifications: Bool = true
    var coverHardwareAlerts: Bool = true
    var coverInternalAppAlerts: Bool = true
    var clipboardLimit: Int = 100
    var autoSwitchSystemMic: Bool = true
    var launchAtLogin: Bool = false
    var updateChannel: String = "stable"

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        enabledTabs = try c.decodeIfPresent([String].self, forKey: .enabledTabs) ?? NotchTab.allCases.map { $0.rawValue }
        notchOpacity = try c.decodeIfPresent(Double.self, forKey: .notchOpacity) ?? 0.72
        idleHeight = try c.decodeIfPresent(Double.self, forKey: .idleHeight) ?? 14.0
        expandedHeight = try c.decodeIfPresent(Double.self, forKey: .expandedHeight) ?? 246.0
        collapseDelay = try c.decodeIfPresent(Double.self, forKey: .collapseDelay) ?? 0.28
        fileDragOpenDelay = try c.decodeIfPresent(Double.self, forKey: .fileDragOpenDelay) ?? 0.50
        showNetworkSpeedOnHover = try c.decodeIfPresent(Bool.self, forKey: .showNetworkSpeedOnHover) ?? true
        showVolumeHUD = try c.decodeIfPresent(Bool.self, forKey: .showVolumeHUD) ?? true
        showVPNDotInIdle = try c.decodeIfPresent(Bool.self, forKey: .showVPNDotInIdle) ?? true
        hideIdleStrip = try c.decodeIfPresent(Bool.self, forKey: .hideIdleStrip) ?? false
        disableMouseTrigger = try c.decodeIfPresent(Bool.self, forKey: .disableMouseTrigger) ?? false
        hideInFullscreen = try c.decodeIfPresent(Bool.self, forKey: .hideInFullscreen) ?? false
        showNotificationPopups = try c.decodeIfPresent(Bool.self, forKey: .showNotificationPopups) ?? true
        quietCollectNotifications = try c.decodeIfPresent(Bool.self, forKey: .quietCollectNotifications) ?? false
        notificationDuration = try c.decodeIfPresent(Double.self, forKey: .notificationDuration) ?? 3.8
        notificationStyle = try c.decodeIfPresent(String.self, forKey: .notificationStyle) ?? NotchAlertStyle.minimalCard.rawValue
        notificationSound = try c.decodeIfPresent(String.self, forKey: .notificationSound) ?? NotchAlertSound.glassChime.rawValue
        autoDismissMacBanner = try c.decodeIfPresent(Bool.self, forKey: .autoDismissMacBanner) ?? true
        readNotificationDatabase = try c.decodeIfPresent(Bool.self, forKey: .readNotificationDatabase) ?? true
        detectVerificationCodes = try c.decodeIfPresent(Bool.self, forKey: .detectVerificationCodes) ?? true
        coverChatAndApps = try c.decodeIfPresent(Bool.self, forKey: .coverChatAndApps) ?? true
        coverSystemNotifications = try c.decodeIfPresent(Bool.self, forKey: .coverSystemNotifications) ?? true
        coverHardwareAlerts = try c.decodeIfPresent(Bool.self, forKey: .coverHardwareAlerts) ?? true
        coverInternalAppAlerts = try c.decodeIfPresent(Bool.self, forKey: .coverInternalAppAlerts) ?? true
        clipboardLimit = try c.decodeIfPresent(Int.self, forKey: .clipboardLimit) ?? 100
        autoSwitchSystemMic = try c.decodeIfPresent(Bool.self, forKey: .autoSwitchSystemMic) ?? true
        launchAtLogin = try c.decodeIfPresent(Bool.self, forKey: .launchAtLogin) ?? false
        updateChannel = try c.decodeIfPresent(String.self, forKey: .updateChannel) ?? "stable"
    }
}

final class AppState: ObservableObject {
    @Published var displayState: NotchDisplayState = .idle
    @Published var isPinned: Bool = false
    @Published var isManuallyHidden: Bool = false
    @Published var isFullscreenAppActive: Bool = false
    @Published var isForceShownInFullscreen: Bool = false
    @Published var selectedTab: NotchTab = .media
    @Published var enabledTabs: Set<NotchTab> = Set(NotchTab.allCases)
    @Published var prefs = NotchPreferences()
    @Published var showVolumeHUD: Bool = false

    var isExpanded: Bool { displayState == .expanded }
    var isHiddenByFullscreen: Bool {
        prefs.hideInFullscreen && isFullscreenAppActive && !isForceShownInFullscreen
    }
    var isOverlaySuppressed: Bool {
        if isManuallyHidden { return true }
        if isHiddenByFullscreen {
            return displayState != .expanded
        }
        return false
    }

    var visibleTabs: [NotchTab] {
        let filtered = NotchTab.allCases.filter { enabledTabs.contains($0) }
        return filtered.isEmpty ? [.media] : filtered
    }

    private let settingsURL: URL = {
        let dir = "\(FileManager.default.homeDirectoryForCurrentUser.path)/.config/overlay"
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        return URL(fileURLWithPath: "\(dir)/settings.json")
    }()

    let systemAudio = SystemAudioManager()
    let pairPlayService = PairPlayService()
    let inputAudio = InputAudioManager()
    let virtualMicService = VirtualMicService()
    let perAppMixer = PerAppAudioMixer()
    let mediaService = MediaRemoteService()
    let notificationService = NotificationService()
    let vpnService = VPNService()
    let networkMonitor = NetworkMonitorService()
    let timerService = TimerService()
    let clipboardService = ClipboardService()
    let updateService = UpdateService()
    let systemMonitor = SystemMonitorService()

    private var cancellables = Set<AnyCancellable>()
    private var hudDismissWorkItem: DispatchWorkItem?
    private var alertsBaselineReady = false
    private var prevAudioDeviceID: UInt32 = 0
    private var prevVPNConnected: Bool = false
    private var prevPairPlayActive: Bool = false
    private var prevVirtualMicActive: Bool = false
    private var alertedUpdateVersion: String? = nil

    init() {
        pairPlayService.systemAudio = systemAudio
        systemAudio.pairPlay = pairPlayService
        virtualMicService.inputAudio = inputAudio
        virtualMicService.systemAudio = systemAudio
        virtualMicService.perAppMixer = perAppMixer
        systemAudio.refreshAll()
        virtualMicService.syncDevices()
        loadSettings()
        applyPreferencesToServices()

        // Wire per-app CoreAudio mute fallback for apps like Telegram that don't expose Pause APIs
        mediaService.onToggleAppAudioMute = { [weak self] pid in
            self?.perAppMixer.toggleMuteByPID(pid) ?? false
        }

        // Show a brief volume HUD pill in the peek notch when system volume changes
        systemAudio.$lastVolumeChangeDate
            .dropFirst()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.triggerVolumeHUD()
            }
            .store(in: &cancellables)

        // Coordinate active telemetry & polling rates dynamically based on what UI is visible
        Publishers.CombineLatest3($displayState, $selectedTab, $showVolumeHUD)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _, _, _ in
                self?.syncActivePollingState()
            }
            .store(in: &cancellables)

        systemMonitor.$prefs
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.syncActivePollingState()
            }
            .store(in: &cancellables)

        installUnifiedAlertBridges()
        syncActivePollingState()
    }

    private func installUnifiedAlertBridges() {
        notificationService.onOpenInternalAlert = { [weak self] notif in
            guard let self else { return }
            let key = notif.dedupeKey.lowercased()
            if key.contains("vpn") {
                self.selectedTab = .vpn
                self.isPinned = true
                self.setDisplayState(.expanded)
            } else if key.contains("pairplay") {
                PairPlayWindowController.show(appState: self, initialSection: .multiOutput)
            } else if key.contains("vmic") {
                self.selectedTab = .mic
                self.isPinned = true
                self.setDisplayState(.expanded)
            } else if key.contains("update") {
                SettingsWindowController.show(appState: self)
            } else {
                self.selectedTab = .notifications
                self.isPinned = true
                self.setDisplayState(.expanded)
            }
        }

        // Settle initial hardware & service baselines after 2.2s so launch checks never produce startup toast noise
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.2) { [weak self] in
            guard let self else { return }
            self.prevAudioDeviceID = self.systemAudio.defaultOutputDeviceID
            self.prevVPNConnected = self.vpnService.liveStatus.connected
            self.prevPairPlayActive = self.pairPlayService.isActive
            self.prevVirtualMicActive = self.virtualMicService.isActive
            self.alertsBaselineReady = true
        }

        systemAudio.$defaultOutputDeviceID
            .removeDuplicates()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] newID in
                guard let self, self.alertsBaselineReady, newID != 0, newID != self.prevAudioDeviceID else { return }
                self.prevAudioDeviceID = newID
                if let dev = self.systemAudio.outputDevices.first(where: { $0.id == newID }) {
                    self.notificationService.postHardwareSystemAlert(
                        title: dev.name,
                        body: "Audio output active",
                        sfSymbol: dev.sfSymbol,
                        severity: .info,
                        compact: true,
                        dedupeID: "audio-out-\(dev.uid)"
                    )
                }
            }
            .store(in: &cancellables)

        vpnService.$liveStatus
            .receive(on: DispatchQueue.main)
            .sink { [weak self] status in
                guard let self, self.alertsBaselineReady else { return }
                if status.connected != self.prevVPNConnected {
                    self.prevVPNConnected = status.connected
                    if status.connected {
                        self.notificationService.postAppAlert(
                            title: "VPN Connected",
                            body: status.providerLabel,
                            sfSymbol: "lock.shield.fill",
                            severity: .success,
                            compact: true,
                            dedupeID: "vpn-connected-\(status.providerLabel)"
                        )
                    } else {
                        self.notificationService.postAppAlert(
                            title: "VPN Disconnected",
                            body: "Direct connection active",
                            sfSymbol: "shield.slash.fill",
                            severity: .neutral,
                            compact: true,
                            dedupeID: "vpn-disconnected"
                        )
                    }
                }
            }
            .store(in: &cancellables)

        vpnService.$feedbackMessage
            .receive(on: DispatchQueue.main)
            .sink { [weak self] msg in
                guard let self, self.alertsBaselineReady,
                      let msg, !msg.isEmpty, self.vpnService.feedbackIsError else { return }
                self.notificationService.postAppAlert(
                    title: "VPN Error",
                    body: msg,
                    sfSymbol: "exclamationmark.shield.fill",
                    severity: .critical,
                    compact: false,
                    dedupeID: "vpn-err-\(msg)"
                )
            }
            .store(in: &cancellables)

        vpnService.$killSwitchBlockedEvent
            .compactMap { $0 }
            .receive(on: DispatchQueue.main)
            .sink { [weak self] event in
                guard let self, self.alertsBaselineReady else { return }
                self.notificationService.postAppAlert(
                    title: "Kill Switch Blocked",
                    body: "\(event.domain) was blocked — VPN is disconnected",
                    sfSymbol: "exclamationmark.shield.fill",
                    severity: .critical,
                    compact: false,
                    dedupeID: "ks-blocked-\(event.domain)"
                )
            }
            .store(in: &cancellables)

        pairPlayService.$isActive
            .removeDuplicates()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] active in
                guard let self, self.alertsBaselineReady, active != self.prevPairPlayActive else { return }
                self.prevPairPlayActive = active
                if active {
                    self.notificationService.postAppAlert(
                        title: "PairPlay Active",
                        body: "Multi-output audio streaming enabled",
                        sfSymbol: "person.2.wave.2.fill",
                        severity: .info,
                        compact: true,
                        dedupeID: "pairplay-on"
                    )
                }
            }
            .store(in: &cancellables)

        virtualMicService.$isActive
            .removeDuplicates()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] active in
                guard let self, self.alertsBaselineReady, active != self.prevVirtualMicActive else { return }
                self.prevVirtualMicActive = active
                if active {
                    self.notificationService.postAppAlert(
                        title: "Virtual Mic Active",
                        body: "Live DSP voice routing enabled",
                        sfSymbol: "mic.and.signal.meter.fill",
                        severity: .info,
                        compact: true,
                        dedupeID: "vmic-on"
                    )
                }
            }
            .store(in: &cancellables)

        updateService.$state
            .receive(on: DispatchQueue.main)
            .sink { [weak self] state in
                guard let self, case .available(let release) = state else { return }
                guard self.alertedUpdateVersion != release.version else { return }
                self.alertedUpdateVersion = release.version
                let action = NotificationActionItem(
                    title: "View Update",
                    isProminent: true
                ) { [weak self] in
                    guard let self else { return }
                    SettingsWindowController.show(appState: self)
                }
                self.notificationService.postAppAlert(
                    title: "Update Available · v\(release.version)",
                    body: release.isPrerelease ? "New pre-release build is ready" : "A newer version of NotchPulse is ready",
                    sfSymbol: "sparkles",
                    severity: .info,
                    compact: false,
                    dedupeID: "update-\(release.version)",
                    actions: [action]
                )
            }
            .store(in: &cancellables)
    }

    private func syncActivePollingState() {
        let isExpanded = displayState == .expanded
        let isPeek = displayState == .peek || (displayState == .idle && showVolumeHUD)
        let isMonitorTab = isExpanded && selectedTab == .monitor
        let isMediaTab = isExpanded && selectedTab == .media
        let isMixerOrMicTab = isExpanded && (selectedTab == .mixer || selectedTab == .mic)

        systemMonitor.setNotchTabVisible(isMonitorTab)
        mediaService.setMediaDeckVisible(isMediaTab)
        perAppMixer.setMixerVisible(isMixerOrMicTab)

        let needsNetRate = (isPeek && prefs.showNetworkSpeedOnHover) ||
                           (isMonitorTab && systemMonitor.prefs.showNetwork) ||
                           (systemMonitor.prefs.hudEnabled && systemMonitor.prefs.hudShowNetwork)
        networkMonitor.setSamplingActive(needsNetRate)
    }

    func setTabEnabled(_ tab: NotchTab, enabled: Bool) {
        if enabled {
            enabledTabs.insert(tab)
        } else {
            guard enabledTabs.count > 1 else { return }
            enabledTabs.remove(tab)
            if selectedTab == tab, let first = visibleTabs.first {
                selectedTab = first
            }
        }
        prefs.enabledTabs = visibleTabs.map { $0.rawValue }
        saveSettings()
    }

    func updatePreferences(_ update: (inout NotchPreferences) -> Void) {
        update(&prefs)
        applyPreferencesToServices()
        saveSettings()
    }

    func resetAllSettings() {
        prefs = NotchPreferences()
        enabledTabs = Set(NotchTab.allCases)
        applyPreferencesToServices()
        saveSettings()
    }

    private func applyPreferencesToServices() {
        clipboardService.setMaxItems(prefs.clipboardLimit)
        inputAudio.autoSwitchSystemMic = prefs.autoSwitchSystemMic
        notificationService.enabled = prefs.showNotificationPopups
        notificationService.quietCollectMode = prefs.quietCollectNotifications
        notificationService.popupDuration = prefs.notificationDuration
        notificationService.alertStyle = NotchAlertStyle(rawValue: prefs.notificationStyle) ?? .minimalCard
        notificationService.alertSound = NotchAlertSound(rawValue: prefs.notificationSound) ?? .glassChime
        notificationService.detectVerificationCodes = prefs.detectVerificationCodes
        notificationService.coverChatAndApps = prefs.coverChatAndApps
        notificationService.coverSystemNotifications = prefs.coverSystemNotifications
        notificationService.coverHardwareAlerts = prefs.coverHardwareAlerts
        notificationService.coverInternalAppAlerts = prefs.coverInternalAppAlerts
        notificationService.readNotificationDatabase = prefs.readNotificationDatabase
        notificationService.autoDismissMacBanner = prefs.autoDismissMacBanner
        updateService.channel = UpdateChannel(rawValue: prefs.updateChannel) ?? .stable
        updateLaunchAgent(enabled: prefs.launchAtLogin)
    }

    private func updateLaunchAgent(enabled: Bool) {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let agentsDir = "\(home)/Library/LaunchAgents"
        let plistPath = "\(agentsDir)/com.amin.NotchPulse.plist"
        if !enabled {
            try? FileManager.default.removeItem(atPath: plistPath)
            return
        }
        try? FileManager.default.createDirectory(atPath: agentsDir, withIntermediateDirectories: true)
        let execPath = Bundle.main.executablePath ?? "/Applications/NotchPulse.app/Contents/MacOS/NotchPulse"
        let plist = """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
        <plist version="1.0">
        <dict>
            <key>Label</key>
            <string>com.amin.NotchPulse</string>
            <key>ProgramArguments</key>
            <array>
                <string>\(execPath)</string>
            </array>
            <key>RunAtLoad</key>
            <true/>
        </dict>
        </plist>
        """
        try? plist.write(toFile: plistPath, atomically: true, encoding: .utf8)
    }

    private func loadSettings() {
        guard let data = try? Data(contentsOf: settingsURL) else { return }
        if let decoded = try? JSONDecoder().decode(NotchPreferences.self, from: data) {
            prefs = decoded
            var parsed = Set(decoded.enabledTabs.compactMap { NotchTab(rawValue: $0) })
            // Automatically enable newly added Monitor tab if upgrading from an older settings.json
            if !decoded.enabledTabs.contains(NotchTab.monitor.rawValue) {
                parsed.insert(.monitor)
            }
            if !parsed.isEmpty {
                enabledTabs = parsed
                if !enabledTabs.contains(selectedTab), let first = visibleTabs.first {
                    selectedTab = first
                }
            }
        } else if let legacyTabs = try? JSONDecoder().decode([String].self, from: data) {
            let parsed = Set(legacyTabs.compactMap { NotchTab(rawValue: $0) })
            if !parsed.isEmpty {
                enabledTabs = parsed
                prefs.enabledTabs = visibleTabs.map { $0.rawValue }
            }
        }
    }

    private func saveSettings() {
        prefs.enabledTabs = visibleTabs.map { $0.rawValue }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? encoder.encode(prefs) {
            try? data.write(to: settingsURL, options: .atomic)
        }
    }

    func setDisplayState(_ newState: NotchDisplayState) {
        if newState != .expanded && isPinned { return }
        if displayState != newState {
            withAnimation(.spring(response: 0.30, dampingFraction: 0.82)) {
                displayState = newState
            }
            if newState == .expanded {
                perAppMixer.refreshAudioProcesses()
                systemAudio.refreshAll()
                vpnService.refresh()
            }
        }
    }

    func setExpanded(_ expanded: Bool) {
        setDisplayState(expanded ? .expanded : .idle)
    }

    func togglePin() {
        isPinned.toggle()
        if isPinned {
            setDisplayState(.expanded)
        } else {
            withAnimation(.spring(response: 0.30, dampingFraction: 0.82)) {
                displayState = .idle
            }
        }
    }

    func setManuallyHidden(_ hidden: Bool) {
        if hidden {
            isForceShownInFullscreen = false
            isPinned = false
            showVolumeHUD = false
            if displayState != .idle {
                displayState = .idle
            }
            notificationService.dismissAllPopups()
        }
        isManuallyHidden = hidden
    }

    func toggleManualHide() {
        if isOverlaySuppressed {
            // Higher priority than Hide-in-Fullscreen: always show immediately when toggled on
            isManuallyHidden = false
            if prefs.hideInFullscreen && isFullscreenAppActive {
                isForceShownInFullscreen = true
            }
        } else {
            // Currently visible -> hide completely
            isForceShownInFullscreen = false
            isPinned = false
            showVolumeHUD = false
            if displayState != .idle {
                displayState = .idle
            }
            notificationService.dismissAllPopups()
            if !(prefs.hideInFullscreen && isFullscreenAppActive) {
                isManuallyHidden = true
            }
        }
    }

    func toggleFromHotkey() {
        if isManuallyHidden {
            isManuallyHidden = false
            isPinned = true
            setDisplayState(.expanded)
            return
        }
        if displayState == .expanded {
            isPinned = false
            withAnimation(.spring(response: 0.30, dampingFraction: 0.82)) {
                displayState = .idle
            }
        } else {
            isPinned = true
            setDisplayState(.expanded)
        }
    }

    private func triggerVolumeHUD() {
        guard prefs.showVolumeHUD, displayState != .expanded, !isOverlaySuppressed else { return }
        withAnimation(.spring(response: 0.25, dampingFraction: 0.8)) {
            showVolumeHUD = true
        }
        hudDismissWorkItem?.cancel()
        let work = DispatchWorkItem { [weak self] in
            withAnimation(.easeOut(duration: 0.25)) {
                self?.showVolumeHUD = false
            }
        }
        hudDismissWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.8, execute: work)
    }
}
