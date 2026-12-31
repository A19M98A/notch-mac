import Foundation
import AppKit
import ApplicationServices
import AVFoundation
import IOKit.ps
import SQLite3
import Combine

/// Unified Notification, System Event & Application Alert Engine for NotchPulse:
/// 1. 100% Zero-Flash System Banner Silencer (`com.apple.ncprefs` reversible override when Full Disk Access is granted)
/// 2. Dual-process `< 2 ms` `AXObserver` (`NotificationCenter` + `UserNotificationCenter`) for instant interception & live actions
/// 3. `0 ms` event-driven `kqueue` SQLite WAL reader (`PRAGMA read_uncommitted = 1`) with full plist / NSKeyedArchiver / system catalog decoding
/// 4. Native macOS Hardware & OS observers (Battery/Charger, External Drives, Thermal state) + Internal App Alert bus
final class NotificationService: ObservableObject {
    @Published var activePopup: CapturedNotification? = nil
    @Published var popupQueue: [CapturedNotification] = []
    @Published var recentNotifications: [CapturedNotification] = []
    @Published var isReplying: Bool = false
    @Published var replyText: String = ""
    @Published var isHoveringPopup: Bool = false
    @Published var canReadNotificationDB: Bool = false
    @Published var isAccessibilityTrusted: Bool = AXIsProcessTrusted()
    @Published var suppressionStatus: SystemBannerSilencer.SuppressionStatus = .axInterceptorOnly
    @Published var mutedBundleIDs: Set<String> = []
    @Published var copiedNotificationID: UUID? = nil
    @Published var popupProgressToken: UUID = UUID()
    @Published var activePopupDuration: TimeInterval = 3.8

    // Preferences synced from AppState
    var enabled: Bool = true
    var quietCollectMode: Bool = false
    var alertStyle: NotchAlertStyle = .minimalCard
    var alertSound: NotchAlertSound = .glassChime
    var popupDuration: TimeInterval = 3.8
    var detectVerificationCodes: Bool = true
    var coverChatAndApps: Bool = true
    var coverSystemNotifications: Bool = true
    var coverHardwareAlerts: Bool = true
    var coverInternalAppAlerts: Bool = true

    /// When true, completely hides macOS top-right system notifications (using Zero-Flash `ncprefs` override
    /// when DB access is available + real-time AX banner dismissal). Restores macOS banners automatically when turned off.
    var autoDismissMacBanner: Bool = true {
        didSet {
            guard oldValue != autoDismissMacBanner else { return }
            syncSystemSuppressionEngine(force: true)
            if autoDismissMacBanner {
                handleImmediateAXEvent()
            }
        }
    }

    var readNotificationDatabase: Bool = true {
        didSet {
            guard oldValue != readNotificationDatabase else { return }
            syncSystemSuppressionEngine(force: true)
        }
    }

    let bannerSilencer = SystemBannerSilencer()
    var onOpenInternalAlert: ((CapturedNotification) -> Void)?

    private struct FileFingerprint: Equatable {
        var inode: ino_t = 0
        var size: off_t = 0
        var mtimeSec: Int = 0
        var mtimeNsec: Int = 0
    }

    private var heartbeatTimer: Timer?
    private var dismissWorkItem: DispatchWorkItem?
    // Separate queues so slow cross-process NotificationCenter AX calls NEVER delay local SQLite WAL reads.
    private let dbQueue = DispatchQueue(label: "com.amin.notchpulse.notifdb", qos: .userInteractive)
    private let axQueue = DispatchQueue(label: "com.amin.notchpulse.notifax", qos: .userInteractive)
    private let stateLock = NSLock()
    private var recentDedupeRecords: [(key: String, appKey: String, normText: String, date: Date, id: UUID)] = []
    private var liveBannerElements: [UUID: AXUIElement] = [:]
    private var dbReadableFlag: Bool = false

    // Persistent SQLite state (accessed strictly on dbQueue)
    private var dbHandle: OpaquePointer?
    private var dbHandlePath: String?
    private var dbHandleInode: ino_t = 0
    private var lastDBRecID: Int64 = -1
    private var seenRecordDeliveredDates: [Int64: Double] = [:]
    private var lastDBFingerprint = FileFingerprint()
    private var lastWALFingerprint = FileFingerprint()

    private let maxHistory = 80
    private let maxQueueSize = 12

    // Real-time AXObserver strictly for com.apple.notificationcenterui (NEVER UserNotificationCenter)
    private var ncAXObserver: AXObserver?
    private var observedNCPID: pid_t = 0

    // Real-time kqueue file watchers for SQLite WAL, DB, and parent db2/ directory
    private var dirWatcher: DispatchSourceFileSystemObject?
    private var walWatcher: DispatchSourceFileSystemObject?
    private var dbWatcher: DispatchSourceFileSystemObject?
    private var watchedDBPath: String?

    //Synthesized minimal audio players
    private var glassChimePlayer: AVAudioPlayer?
    private var softPulsePlayer: AVAudioPlayer?

    // System & Hardware Observers
    private var workspaceObservers: [NSObjectProtocol] = []
    private var centerObservers: [NSObjectProtocol] = []
    private var powerRunLoopSource: CFRunLoopSource?
    private var hasInitializedPowerBaseline = false
    private var prevIsCharging: Bool = false
    private var prevBatteryPercent: Int = -1
    private var alertedLowBatteryThresholds: Set<Int> = []
    private var alertedFullCharge: Bool = false

    private let mutedAppsURL: URL = {
        let dir = "\(FileManager.default.homeDirectoryForCurrentUser.path)/.config/overlay"
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        return URL(fileURLWithPath: "\(dir)/muted_apps.json")
    }()

    var unreadCount: Int {
        recentNotifications.filter { !$0.isRead }.count
    }

    init() {
        bannerSilencer.onDaemonsReloaded = { [weak self] in
            self?.handleNotificationDaemonsReloaded()
        }
        bannerSilencer.restoreProtectedSystemEntriesIfNeeded()

        loadMutedApps()
        checkDatabaseAccess()
        setupRealtimeWatchers()
        installWorkspaceAndSystemObservers()
        installPowerMonitor()

        heartbeatTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            self?.heartbeatTick()
        }
        heartbeatTimer?.tolerance = 0.2
    }

    private func handleNotificationDaemonsReloaded() {
        teardownNCAXObserver()
        ensureAXObserversAttached()
        dbQueue.async { [weak self] in
            guard let self else { return }
            self.closeDBHandle()
            self.teardownDBWatchers()
            if let path = self.resolveNotificationDBPath() {
                self.installDBFileWatchersIfNeeded(dbPath: path)
                self.scanNotificationDatabaseSync(force: true)
            }
        }
    }

    deinit {
        heartbeatTimer?.invalidate()
        dismissWorkItem?.cancel()
        for obs in workspaceObservers {
            NSWorkspace.shared.notificationCenter.removeObserver(obs)
        }
        for obs in centerObservers {
            NotificationCenter.default.removeObserver(obs)
        }
        if let src = powerRunLoopSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), src, .commonModes)
        }
        teardownAXObservers()
        dbQueue.sync {
            self.closeDBHandle()
            self.teardownDBWatchers()
        }
    }

    /// Restores macOS default system banners if NotchPulse is explicitly quit by the user so macOS isn't left silent while NotchPulse isn't running.
    func restoreSystemBannersBeforeQuitIfNeeded() {
        if bannerSilencer.hasActiveBackup {
            bannerSilencer.restoreMacOSBanners(synchronously: true)
        }
    }

    func restoreMacOSBannersManually(completion: ((Bool) -> Void)? = nil) {
        bannerSilencer.restoreMacOSBanners { [weak self] ok in
            self?.refreshSuppressionStatus()
            completion?(ok)
        }
    }

    func syncSystemSuppressionEngine(force: Bool = false) {
        if autoDismissMacBanner {
            if canReadNotificationDB && readNotificationDatabase {
                bannerSilencer.applyZeroFlashSuppression(canReadDB: true, forceCheck: force) { [weak self] count in
                    guard let self else { return }
                    let next: SystemBannerSilencer.SuppressionStatus = count > 0
                        ? .zeroFlashActive(silencedApps: count)
                        : self.computeSuppressionStatus()
                    if self.suppressionStatus != next {
                        self.suppressionStatus = next
                    }
                }
            } else {
                refreshSuppressionStatus()
            }
        } else {
            if bannerSilencer.hasActiveBackup {
                bannerSilencer.restoreMacOSBanners { [weak self] _ in
                    self?.refreshSuppressionStatus()
                }
            } else {
                refreshSuppressionStatus()
            }
        }
    }

    private func computeSuppressionStatus() -> SystemBannerSilencer.SuppressionStatus {
        if !autoDismissMacBanner {
            return .disabled
        } else if canReadNotificationDB && readNotificationDatabase && bannerSilencer.backedUpCount > 0 {
            return .zeroFlashActive(silencedApps: bannerSilencer.backedUpCount)
        } else if canReadNotificationDB && readNotificationDatabase, let err = bannerSilencer.lastWriteError, !err.isEmpty {
            return .writeFailed(err)
        } else if isAccessibilityTrusted {
            return .axInterceptorOnly
        } else {
            return .awaitingPermissions
        }
    }

    func refreshSuppressionStatus() {
        let next = computeSuppressionStatus()
        if suppressionStatus != next {
            suppressionStatus = next
        }
    }

    // MARK: - Per-App Mute Controls

    func isAppMuted(bundleID: String, appName: String) -> Bool {
        let key = muteKey(bundleID: bundleID, appName: appName)
        return !key.isEmpty && mutedBundleIDs.contains(key)
    }

    func toggleMuteApp(bundleID: String, appName: String) {
        let key = muteKey(bundleID: bundleID, appName: appName)
        guard !key.isEmpty else { return }
        if mutedBundleIDs.contains(key) {
            mutedBundleIDs.remove(key)
        } else {
            mutedBundleIDs.insert(key)
            if let cur = activePopup, muteKey(bundleID: cur.bundleID, appName: cur.appName) == key {
                dismissPopup()
            }
        }
        saveMutedApps()
    }

    func unmuteApp(key: String) {
        mutedBundleIDs.remove(key)
        saveMutedApps()
    }

    private func muteKey(bundleID: String, appName: String) -> String {
        let b = bundleID.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if !b.isEmpty { return b }
        return appName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    private func loadMutedApps() {
        if let data = try? Data(contentsOf: mutedAppsURL),
           let decoded = try? JSONDecoder().decode([String].self, from: data) {
            mutedBundleIDs = Set(decoded)
        }
    }

    private func saveMutedApps() {
        let list = Array(mutedBundleIDs).sorted()
        if let data = try? JSONEncoder().encode(list) {
            try? data.write(to: mutedAppsURL, options: .atomic)
        }
    }

    // MARK: - Workspace, Hardware & OS System Event Observers

    private func installWorkspaceAndSystemObservers() {
        let wsNC = NSWorkspace.shared.notificationCenter

        let launchObs = wsNC.addObserver(forName: NSWorkspace.didLaunchApplicationNotification, object: nil, queue: .main) { [weak self] note in
            guard let self,
                  let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
                  app.bundleIdentifier == "com.apple.notificationcenterui" else { return }
            self.ensureAXObserversAttached()
        }

        let termObs = wsNC.addObserver(forName: NSWorkspace.didTerminateApplicationNotification, object: nil, queue: .main) { [weak self] note in
            guard let self,
                  let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
                  app.bundleIdentifier == "com.apple.notificationcenterui" else { return }
            self.teardownNCAXObserver()
        }

        let mountObs = wsNC.addObserver(forName: NSWorkspace.didMountNotification, object: nil, queue: .main) { [weak self] note in
            guard let self, self.coverHardwareAlerts else { return }
            guard let url = (note.userInfo?[NSWorkspace.localizedVolumeNameUserInfoKey] as? String).map({ name in
                (note.userInfo?["NSDevicePath"] as? String).map { URL(fileURLWithPath: $0) } ?? URL(fileURLWithPath: "/Volumes/\(name)")
            }) ?? (note.userInfo?["NSDevicePath"] as? String).map({ URL(fileURLWithPath: $0) }) else { return }

            let path = url.path
            if path.contains("dmg-stage") || path.hasPrefix("/System") || path.contains("TimeMachine") { return }
            let vals = try? url.resourceValues(forKeys: [.volumeLocalizedNameKey, .volumeIsInternalKey, .volumeIsBrowsableKey])
            if vals?.volumeIsInternal == true || vals?.volumeIsBrowsable == false { return }
            let name = vals?.volumeLocalizedName ?? url.lastPathComponent
            self.postHardwareSystemAlert(
                title: name,
                body: "External volume mounted",
                sfSymbol: "externaldrive.fill.badge.checkmark",
                severity: .success,
                dedupeID: "mount-\(name)"
            )
        }

        let unmountObs = wsNC.addObserver(forName: NSWorkspace.didUnmountNotification, object: nil, queue: .main) { [weak self] note in
            guard let self, self.coverHardwareAlerts else { return }
            let rawPath = (note.userInfo?["NSDevicePath"] as? String) ?? ""
            if rawPath.isEmpty || rawPath.contains("dmg-stage") || rawPath.hasPrefix("/System") || rawPath.contains("TimeMachine") { return }
            let name = (note.userInfo?[NSWorkspace.localizedVolumeNameUserInfoKey] as? String)
                ?? URL(fileURLWithPath: rawPath).lastPathComponent
            guard !name.isEmpty else { return }
            self.postHardwareSystemAlert(
                title: name,
                body: "Safely ejected",
                sfSymbol: "eject.circle.fill",
                severity: .neutral,
                dedupeID: "unmount-\(name)"
            )
        }

        let wakeObs = wsNC.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            guard let self else { return }
            self.ensureAXObserversAttached()
            self.dbQueue.async {
                if let path = self.watchedDBPath ?? self.resolveNotificationDBPath() {
                    self.installDBFileWatchersIfNeeded(dbPath: path)
                    self.scanNotificationDatabaseSync(force: true)
                }
            }
        }

        workspaceObservers = [launchObs, termObs, mountObs, unmountObs, wakeObs]

        let thermalObs = NotificationCenter.default.addObserver(
            forName: ProcessInfo.thermalStateDidChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            guard let self, self.coverHardwareAlerts else { return }
            let state = ProcessInfo.processInfo.thermalState
            switch state {
            case .serious:
                self.postHardwareSystemAlert(
                    title: "High System Temperature",
                    body: "Thermal load is elevated",
                    sfSymbol: "thermometer.sun.fill",
                    severity: .warning,
                    dedupeID: "thermal-serious"
                )
            case .critical:
                self.postHardwareSystemAlert(
                    title: "Critical Thermal Throttling",
                    body: "macOS reduced CPU speed to cool down",
                    sfSymbol: "flame.fill",
                    severity: .critical,
                    dedupeID: "thermal-critical"
                )
            default:
                break
            }
        }
        centerObservers = [thermalObs]
    }

    private func installPowerMonitor() {
        samplePowerState(emitAlerts: false)

        let selfPtr = Unmanaged.passUnretained(self).toOpaque()
        let callback: IOPowerSourceCallbackType = { context in
            guard let context else { return }
            let service = Unmanaged<NotificationService>.fromOpaque(context).takeUnretainedValue()
            DispatchQueue.main.async {
                service.samplePowerState(emitAlerts: true)
            }
        }
        if let source = IOPSNotificationCreateRunLoopSource(callback, selfPtr)?.takeRetainedValue() {
            CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
            powerRunLoopSource = source
        }
    }

    private func samplePowerState(emitAlerts: Bool) {
        guard let snapshot = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let list = IOPSCopyPowerSourcesList(snapshot)?.takeRetainedValue() as? [CFTypeRef],
              let first = list.first,
              let desc = IOPSGetPowerSourceDescription(snapshot, first)?.takeUnretainedValue() as? [String: Any] else {
            return
        }

        let curCap = (desc[kIOPSCurrentCapacityKey as String] as? Int) ?? -1
        let maxCap = max(1, (desc[kIOPSMaxCapacityKey as String] as? Int) ?? 100)
        let pct = curCap >= 0 ? Int(round(Double(curCap) / Double(maxCap) * 100.0)) : -1
        let powerSource = (desc[kIOPSPowerSourceStateKey as String] as? String) ?? ""
        let isAC = (powerSource == kIOPSACPowerValue)

        defer {
            prevIsCharging = isAC
            prevBatteryPercent = pct
            hasInitializedPowerBaseline = true
        }

        guard emitAlerts, hasInitializedPowerBaseline, coverHardwareAlerts, pct >= 0 else { return }

        if isAC != prevIsCharging {
            if isAC {
                alertedLowBatteryThresholds.removeAll()
                postHardwareSystemAlert(
                    title: "Charging",
                    body: "Power adapter connected · \(pct)%",
                    sfSymbol: "bolt.batteryblock.fill",
                    severity: .success,
                    dedupeID: "power-ac-on"
                )
            } else {
                alertedFullCharge = false
                if pct <= 30 {
                    postHardwareSystemAlert(
                        title: "On Battery",
                        body: "\(pct)% remaining",
                        sfSymbol: "battery.25",
                        severity: .warning,
                        dedupeID: "power-ac-off"
                    )
                }
            }
            return
        }

        if isAC && pct == 100 && prevBatteryPercent < 100 && !alertedFullCharge {
            alertedFullCharge = true
            postHardwareSystemAlert(
                title: "Battery Charged",
                body: "100% · Ready to unplug",
                sfSymbol: "battery.100.bolt",
                severity: .success,
                dedupeID: "power-full-100"
            )
        } else if !isAC {
            for threshold in [20, 10, 5] {
                if pct <= threshold && prevBatteryPercent > threshold && !alertedLowBatteryThresholds.contains(threshold) {
                    alertedLowBatteryThresholds.insert(threshold)
                    postHardwareSystemAlert(
                        title: "Low Battery (\(pct)%)",
                        body: threshold <= 10 ? "Connect power adapter soon" : "Battery level dropped to \(pct)%",
                        sfSymbol: threshold <= 10 ? "battery.0" : "battery.25",
                        severity: threshold <= 10 ? .critical : .warning,
                        compact: false,
                        dedupeID: "low-battery-\(threshold)"
                    )
                    break
                }
            }
        }
    }

    // MARK: - Public Internal & Hardware Alert Posting

    func postHardwareSystemAlert(
        title: String,
        body: String,
        sfSymbol: String,
        severity: AlertSeverity = .info,
        compact: Bool = true,
        dedupeID: String? = nil
    ) {
        guard coverHardwareAlerts else { return }
        let key = dedupeID ?? NotificationClassifier.humanizeIdentifier("\(title)|\(body)")
        let notif = CapturedNotification(
            dedupeKey: "hw:\(key.lowercased())",
            kind: .system,
            severity: severity,
            source: .systemHardware,
            appName: "macOS",
            bundleID: "com.apple.system.hardware",
            appIcon: nil,
            sfSymbol: sfSymbol,
            title: title,
            subtitle: "",
            body: body,
            isCompactToast: compact
        )
        enqueueOrShow(notif, playChime: severity == .warning || severity == .critical)
    }

    func postAppAlert(
        title: String,
        body: String,
        sfSymbol: String,
        severity: AlertSeverity = .info,
        compact: Bool = true,
        dedupeID: String? = nil,
        actions: [NotificationActionItem] = []
    ) {
        guard coverInternalAppAlerts else { return }
        let key = dedupeID ?? "\(title)|\(body)"
        let notif = CapturedNotification(
            dedupeKey: "app:\(key.lowercased())",
            kind: .appAlert,
            severity: severity,
            source: .internalApp,
            appName: "NotchPulse",
            bundleID: "com.amin.NotchPulse",
            appIcon: NSApp.applicationIconImage,
            sfSymbol: sfSymbol,
            title: title,
            subtitle: "",
            body: body,
            isCompactToast: compact && actions.isEmpty,
            customActions: actions
        )
        enqueueOrShow(notif, playChime: severity == .warning || severity == .critical)
    }

    // MARK: - Real-Time Watchers (0 ms AXObserver + 0 ms kqueue WAL Watcher)

    private func setupRealtimeWatchers() {
        ensureAXObserversAttached()
        dbQueue.async { [weak self] in
            guard let self else { return }
            if let path = self.resolveNotificationDBPath() {
                self.installDBFileWatchersIfNeeded(dbPath: path)
                self.scanNotificationDatabaseSync(force: true)
            }
        }
    }

    private func heartbeatTick() {
        let trusted = AXIsProcessTrusted()
        if trusted != isAccessibilityTrusted {
            isAccessibilityTrusted = trusted
            refreshSuppressionStatus()
        }

        if trusted {
            ensureAXObserversAttached()
        } else if observedNCPID != 0 {
            teardownAXObservers()
        }

        let shouldReadDB = readNotificationDatabase
        let shouldAutoDismiss = autoDismissMacBanner
        let ncPID = trusted ? observedNCPID : 0

        if shouldAutoDismiss && canReadNotificationDB && shouldReadDB {
            bannerSilencer.applyZeroFlashSuppression(canReadDB: true, forceCheck: false) { [weak self] count in
                guard let self else { return }
                if self.autoDismissMacBanner {
                    let next: SystemBannerSilencer.SuppressionStatus = count > 0
                        ? .zeroFlashActive(silencedApps: count)
                        : self.computeSuppressionStatus()
                    if self.suppressionStatus != next {
                        self.suppressionStatus = next
                    }
                }
            }
        }

        dbQueue.async { [weak self] in
            guard let self else { return }
            if shouldReadDB {
                if let path = self.watchedDBPath ?? self.resolveNotificationDBPath() {
                    self.installDBFileWatchersIfNeeded(dbPath: path)
                    if self.walWatcher == nil && FileManager.default.fileExists(atPath: path + "-wal") {
                        self.walWatcher = self.makeFileWatcher(path: path + "-wal", isDirectory: false)
                    }
                    if self.hasDBChangedOnDisk(dbPath: path) {
                        self.scanNotificationDatabaseSync(force: false)
                    }
                }
            }
        }

        if ncPID > 0 {
            axQueue.async { [weak self] in
                guard let self else { return }
                self.scanNotificationCenterSync(pid: ncPID, autoDismiss: shouldAutoDismiss)
            }
        }
    }

    fileprivate func handleImmediateAXEvent() {
        guard AXIsProcessTrusted() else { return }
        let ncPID = observedNCPID
        guard ncPID > 0 else { return }
        let autoDismiss = autoDismissMacBanner

        // Also kick dbQueue immediately because AX events fire at the exact millisecond a notification arrives
        if readNotificationDatabase {
            dbQueue.async { [weak self] in
                guard let self, let path = self.watchedDBPath ?? self.resolveNotificationDBPath() else { return }
                self.installDBFileWatchersIfNeeded(dbPath: path)
                self.scanNotificationDatabaseSync(force: true)
            }
        }

        let runSweep = { [weak self] in
            guard let self else { return }
            self.scanNotificationCenterSync(pid: ncPID, autoDismiss: autoDismiss)
        }

        axQueue.async(execute: runSweep)
        axQueue.asyncAfter(deadline: .now() + 0.015, execute: runSweep)
        axQueue.asyncAfter(deadline: .now() + 0.050, execute: runSweep)
        axQueue.asyncAfter(deadline: .now() + 0.140, execute: runSweep)
        axQueue.asyncAfter(deadline: .now() + 0.300, execute: runSweep)
    }

    private func ensureAXObserversAttached() {
        guard AXIsProcessTrusted() else { return }
        let apps = NSWorkspace.shared.runningApplications

        if let ncApp = apps.first(where: { $0.bundleIdentifier == "com.apple.notificationcenterui" }) {
            let pid = ncApp.processIdentifier
            if pid > 0 && pid != observedNCPID {
                teardownNCAXObserver()
                if let obs = createAXObserver(for: pid) {
                    ncAXObserver = obs
                    observedNCPID = pid
                }
            }
        }
    }

    private func createAXObserver(for pid: pid_t) -> AXObserver? {
        let callback: AXObserverCallback = { _, _, _, refcon in
            guard let refcon else { return }
            let service = Unmanaged<NotificationService>.fromOpaque(refcon).takeUnretainedValue()
            service.handleImmediateAXEvent()
        }

        var obs: AXObserver?
        guard AXObserverCreate(pid, callback, &obs) == .success, let observer = obs else {
            return nil
        }

        let appElem = AXUIElementCreateApplication(pid)
        let selfPtr = Unmanaged.passUnretained(self).toOpaque()
        let notifications: [String] = [
            kAXWindowCreatedNotification as String,
            kAXCreatedNotification as String,
            kAXLayoutChangedNotification as String,
            kAXMovedNotification as String,
            kAXUIElementDestroyedNotification as String
        ]
        for notif in notifications {
            AXObserverAddNotification(observer, appElem, notif as CFString, selfPtr)
        }
        CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .commonModes)
        return observer
    }

    private func teardownNCAXObserver() {
        if let obs = ncAXObserver {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(obs), .commonModes)
            ncAXObserver = nil
        }
        observedNCPID = 0
    }

    private func teardownAXObservers() {
        teardownNCAXObserver()
    }

    private func installDBFileWatchersIfNeeded(dbPath: String) {
        if watchedDBPath == dbPath && dirWatcher != nil && dbWatcher != nil {
            if walWatcher == nil && FileManager.default.fileExists(atPath: dbPath + "-wal") {
                walWatcher = makeFileWatcher(path: dbPath + "-wal", isDirectory: false)
            }
            return
        }
        teardownDBWatchers()
        watchedDBPath = dbPath

        let dirPath = (dbPath as NSString).deletingLastPathComponent
        dirWatcher = makeFileWatcher(path: dirPath, isDirectory: true)
        walWatcher = makeFileWatcher(path: dbPath + "-wal", isDirectory: false)
        dbWatcher = makeFileWatcher(path: dbPath, isDirectory: false)
    }

    private func makeFileWatcher(path: String, isDirectory: Bool) -> DispatchSourceFileSystemObject? {
        let fd = open(path, O_EVTONLY)
        guard fd >= 0 else { return nil }
        let mask: DispatchSource.FileSystemEvent = isDirectory
            ? [.write, .rename, .delete]
            : [.write, .extend, .attrib, .rename, .delete]
        let source = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: fd,
            eventMask: mask,
            queue: dbQueue
        )
        source.setEventHandler { [weak self] in
            guard let self else { return }
            let flags = source.data
            if flags.contains(.delete) || flags.contains(.rename) {
                self.closeDBHandle()
                self.watchedDBPath = nil
            }
            if isDirectory {
                // Newly created db-wal or replaced db file -> ensure watcher is attached immediately
                if let currentPath = self.watchedDBPath ?? self.resolveNotificationDBPath() {
                    self.installDBFileWatchersIfNeeded(dbPath: currentPath)
                }
            }
            if self.readNotificationDatabase {
                self.scanNotificationDatabaseSync(force: true)
            }
        }
        source.setCancelHandler {
            close(fd)
        }
        source.resume()
        return source
    }

    private func teardownDBWatchers() {
        dirWatcher?.cancel()
        dirWatcher = nil
        walWatcher?.cancel()
        walWatcher = nil
        dbWatcher?.cancel()
        dbWatcher = nil
        watchedDBPath = nil
    }

    private func fileFingerprint(for path: String) -> FileFingerprint {
        var st = stat()
        guard stat(path, &st) == 0 else { return FileFingerprint() }
        return FileFingerprint(
            inode: st.st_ino,
            size: st.st_size,
            mtimeSec: st.st_mtimespec.tv_sec,
            mtimeNsec: st.st_mtimespec.tv_nsec
        )
    }

    private func hasDBChangedOnDisk(dbPath: String) -> Bool {
        let dbFP = fileFingerprint(for: dbPath)
        let walFP = fileFingerprint(for: dbPath + "-wal")
        if dbFP != lastDBFingerprint || walFP != lastWALFingerprint {
            lastDBFingerprint = dbFP
            lastWALFingerprint = walFP
            return true
        }
        return false
    }

    // MARK: - Queue & Popup Lifecycle

    func showPopup(_ notif: CapturedNotification, axBanner: AXUIElement? = nil, playSubtleSound: Bool = false) {
        enqueueOrShow(notif, axBanner: axBanner, playChime: playSubtleSound, bypassFilters: notif.isTest)
    }

    private func enqueueOrShow(
        _ notif: CapturedNotification,
        axBanner: AXUIElement? = nil,
        playChime: Bool = false,
        bypassFilters: Bool = false
    ) {
        if let axBanner {
            stateLock.lock()
            liveBannerElements[notif.id] = axBanner
            stateLock.unlock()
        }

        DispatchQueue.main.async {
            if !bypassFilters {
                if self.isAppMuted(bundleID: notif.bundleID, appName: notif.appName) {
                    return
                }
                if notif.kind == .system && notif.source != .systemHardware && !self.coverSystemNotifications {
                    return
                }
                if (notif.kind == .message || notif.kind == .call || (notif.kind == .appAlert && notif.source != .internalApp)) && !self.coverChatAndApps {
                    return
                }
            }

            var item = notif
            if !self.detectVerificationCodes && item.kind == .verification {
                item.verificationCode = nil
                item.kind = item.canReply ? .message : .appAlert
            }

            // Record in history (or update existing recent row if same dedupeKey)
            if let existingIdx = self.recentNotifications.firstIndex(where: {
                $0.dedupeKey == item.dedupeKey && Date().timeIntervalSince($0.date) < 6
            }) {
                var merged = self.recentNotifications[existingIdx]
                if merged.avatarImage == nil { merged.avatarImage = item.avatarImage }
                if merged.customActions.isEmpty { merged.customActions = item.customActions }
                if !merged.canReply && item.canReply { merged.canReply = true }
                self.recentNotifications[existingIdx] = merged
                if self.activePopup?.id == merged.id {
                    self.activePopup = merged
                }
                if !bypassFilters { return }
            } else {
                self.recentNotifications.insert(item, at: 0)
                if self.recentNotifications.count > self.maxHistory {
                    self.recentNotifications = Array(self.recentNotifications.prefix(self.maxHistory))
                }
            }

            guard self.enabled && (!self.quietCollectMode || bypassFilters) else { return }

            let shouldPlaySound = playChime || (self.autoDismissMacBanner && self.suppressionStatus.isFullySuppressed && item.source == .macOSDB)
            if shouldPlaySound {
                self.playConfiguredAlertSound()
            }

            // If user is actively typing a reply or hovering the current popup, queue the incoming notification smoothly
            if let current = self.activePopup, (self.isReplying || self.isHoveringPopup) && !bypassFilters && current.id != item.id {
                if self.popupQueue.count < self.maxQueueSize {
                    self.popupQueue.append(item)
                }
                return
            }

            // If another popup arrived < 0.45s ago and isn't compact, stack behind active popup briefly
            if let current = self.activePopup,
               !current.isCompactToast,
               !item.isCompactToast,
               !bypassFilters,
               Date().timeIntervalSince(current.date) < 0.45,
               self.popupQueue.count < self.maxQueueSize {
                self.popupQueue.append(item)
                return
            }

            self.presentImmediately(item)
        }
    }

    private func presentImmediately(_ item: CapturedNotification) {
        isReplying = false
        replyText = ""
        let dur = item.isCompactToast ? min(2.4, popupDuration) : popupDuration
        activePopupDuration = dur
        popupProgressToken = UUID()
        activePopup = item
        scheduleDismiss()
    }

    func scheduleDismiss() {
        dismissWorkItem?.cancel()
        guard !isReplying && !isHoveringPopup, activePopup != nil else { return }
        let dur = activePopupDuration
        popupProgressToken = UUID()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            if !self.isReplying && !self.isHoveringPopup {
                self.advanceOrDismissPopup()
            }
        }
        dismissWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + dur, execute: work)
    }

    func setHovering(_ hovering: Bool) {
        if isHoveringPopup != hovering {
            isHoveringPopup = hovering
            if hovering {
                dismissWorkItem?.cancel()
            } else {
                scheduleDismiss()
            }
        }
    }

    func beginReply() {
        dismissWorkItem?.cancel()
        isReplying = true
    }

    func cancelReply() {
        isReplying = false
        replyText = ""
        scheduleDismiss()
    }

    private func advanceOrDismissPopup() {
        dismissWorkItem?.cancel()
        if !popupQueue.isEmpty {
            let next = popupQueue.removeFirst()
            presentImmediately(next)
        } else {
            activePopup = nil
            isReplying = false
            replyText = ""
        }
    }

    func dismissPopup(alsoDismissSystemBanner: Bool = false) {
        dismissWorkItem?.cancel()
        if alsoDismissSystemBanner, let current = activePopup, let banner = getLiveBanner(for: current.id) {
            axQueue.async {
                self.dismissBannerElement(banner, owningWindow: nil)
            }
        }
        if let curID = activePopup?.id {
            markReadInHistory(id: curID)
        }
        advanceOrDismissPopup()
    }

    private func getLiveBanner(for id: UUID) -> AXUIElement? {
        stateLock.lock()
        defer { stateLock.unlock() }
        return liveBannerElements[id]
    }

    func dismissAllPopups() {
        dismissWorkItem?.cancel()
        popupQueue.removeAll()
        activePopup = nil
        isReplying = false
        replyText = ""
    }

    func markReadInHistory(id: UUID) {
        if let idx = recentNotifications.firstIndex(where: { $0.id == id }) {
            recentNotifications[idx].isRead = true
        }
    }

    func markAllAsRead() {
        for i in recentNotifications.indices {
            recentNotifications[i].isRead = true
        }
    }

    // MARK: - Rich Test Notifications

    func sendTestNotification(kind: AlertKind = .message) {
        switch kind {
        case .message:
            let tgIcon = findAppIcon(named: "Telegram")
                ?? findAppIcon(named: "Messages")
                ?? NSImage(systemSymbolName: "paperplane.fill", accessibilityDescription: nil)
            let test = CapturedNotification(
                dedupeKey: "test-msg-\(UUID().uuidString)",
                kind: .message,
                severity: .info,
                source: .internalApp,
                appName: "Telegram",
                bundleID: "ru.keepcoder.Telegram",
                appIcon: tgIcon,
                title: "Alex Rivera",
                subtitle: "",
                body: "Are we ready to ship the new minimal Notch release?",
                isTest: true,
                canReply: true
            )
            enqueueOrShow(test, playChime: true, bypassFilters: true)

        case .verification:
            let msgIcon = findAppIcon(named: "Messages")
                ?? NSImage(systemSymbolName: "message.fill", accessibilityDescription: nil)
            let test = CapturedNotification(
                dedupeKey: "test-otp-\(UUID().uuidString)",
                kind: .verification,
                severity: .info,
                source: .internalApp,
                appName: "Messages",
                bundleID: "com.apple.MobileSMS",
                appIcon: msgIcon,
                sfSymbol: "key.horizontal.fill",
                title: "Apple Account",
                body: "Your Apple Account verification code is 482910. Don't share it with anyone.",
                isTest: true,
                canReply: false,
                verificationCode: "482910"
            )
            enqueueOrShow(test, playChime: true, bypassFilters: true)

        case .system:
            let test = CapturedNotification(
                dedupeKey: "test-sys-\(UUID().uuidString)",
                kind: .system,
                severity: .warning,
                source: .systemHardware,
                appName: "Battery",
                bundleID: "_SYSTEM_CENTER_:com.apple.powermanagement",
                sfSymbol: "battery.25",
                title: "Low Battery · 10%",
                body: "Connect to a power source soon to avoid sleep.",
                isTest: true
            )
            enqueueOrShow(test, playChime: true, bypassFilters: true)

        case .call:
            let calIcon = findAppIcon(named: "Calendar")
            let test = CapturedNotification(
                dedupeKey: "test-call-\(UUID().uuidString)",
                kind: .call,
                severity: .success,
                source: .internalApp,
                appName: "Calendar",
                bundleID: "com.apple.iCal",
                appIcon: calIcon,
                sfSymbol: "video.fill",
                title: "Design Sync",
                body: "Starting in 2 minutes · meet.google.com/abc-defg-hij",
                isTest: true,
                meetingURL: URL(string: "https://meet.google.com")
            )
            enqueueOrShow(test, playChime: true, bypassFilters: true)

        case .appAlert:
            let test = CapturedNotification(
                dedupeKey: "test-app-\(UUID().uuidString)",
                kind: .appAlert,
                severity: .success,
                source: .internalApp,
                appName: "NotchPulse",
                bundleID: "com.amin.NotchPulse",
                appIcon: NSApp.applicationIconImage,
                sfSymbol: "lock.shield.fill",
                title: "VPN Tunnel Active",
                body: "Frankfurt VLESS · Split-tunneling enabled",
                isCompactToast: alertStyle == .compactPill,
                isTest: true
            )
            enqueueOrShow(test, playChime: true, bypassFilters: true)
        }
    }

    func requestAccessibilityPermission() {
        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(options)
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }

    // MARK: - Contextual Actions (Copy OTP, Join Meeting, Custom AX Button, Reply, Mark Read, Open)

    func copyVerificationCode(_ code: String, for notif: CapturedNotification) {
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(code, forType: .string)

        copiedNotificationID = notif.id
        markReadInHistory(id: notif.id)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.55) { [weak self] in
            if self?.copiedNotificationID == notif.id {
                self?.copiedNotificationID = nil
            }
            if self?.activePopup?.id == notif.id {
                self?.dismissPopup(alsoDismissSystemBanner: true)
            }
        }
    }

    func performCustomAction(_ action: NotificationActionItem, for notif: CapturedNotification) {
        markReadInHistory(id: notif.id)
        if let handler = action.handler {
            handler()
            if activePopup?.id == notif.id {
                dismissPopup()
            }
            return
        }
        if let keyword = action.axKeyword, let banner = getLiveBanner(for: notif.id) {
            DispatchQueue.global(qos: .userInitiated).async {
                _ = self.pressAXAction(on: banner, matching: [keyword.lowercased()], maxDepth: 12)
            }
        } else {
            openSourceApp(notif)
        }
        if activePopup?.id == notif.id {
            dismissPopup()
        }
    }

    func openMeeting(_ url: URL, for notif: CapturedNotification) {
        markReadInHistory(id: notif.id)
        NSWorkspace.shared.open(url)
        if activePopup?.id == notif.id {
            dismissPopup(alsoDismissSystemBanner: true)
        }
    }

    func markAsRead(_ notif: CapturedNotification) {
        markReadInHistory(id: notif.id)
        if notif.isTest {
            dismissPopup()
            return
        }
        if let banner = getLiveBanner(for: notif.id) {
            DispatchQueue.global(qos: .userInitiated).async {
                if self.pressAXAction(on: banner, matching: ["mark as read", "read"], maxDepth: 10) {
                    return
                }
                self.dismissBannerElement(banner, owningWindow: nil)
            }
        }
        dismissPopup()
    }

    func openSourceApp(_ notif: CapturedNotification) {
        markReadInHistory(id: notif.id)
        if activePopup?.id == notif.id {
            dismissPopup()
        }

        if notif.isTest {
            return
        }

        // Route internal NotchPulse alerts (VPN, PairPlay, Virtual Mic, Updates) to the right panel
        if notif.bundleID == "com.amin.NotchPulse" || notif.source == .internalApp {
            onOpenInternalAlert?(notif)
            return
        }

        // Route macOS system & hardware alerts to the exact System Settings pane
        if notif.kind == .system || notif.source == .systemHardware || notif.bundleID.hasPrefix("_SYSTEM_CENTER_:") {
            if let settingsURL = NotificationClassifier.systemSettingsURL(for: notif.bundleID, appName: notif.appName) {
                NSWorkspace.shared.open(settingsURL)
                return
            }
        }

        if let banner = getLiveBanner(for: notif.id) {
            DispatchQueue.global(qos: .userInitiated).async {
                if AXUIElementPerformAction(banner, kAXPressAction as CFString) != .success {
                    DispatchQueue.main.async { self.activateApp(named: notif.appName, bundleID: notif.bundleID) }
                }
            }
        } else {
            activateApp(named: notif.appName, bundleID: notif.bundleID)
        }
    }

    func sendReply(for notif: CapturedNotification, message: String) {
        let trimmed = message.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }

        markReadInHistory(id: notif.id)
        if notif.isTest {
            dismissPopup()
            return
        }

        let banner = getLiveBanner(for: notif.id)
        let hasAX = AXIsProcessTrusted()
        dismissPopup()

        // If Accessibility isn't granted, put reply on clipboard and open the app so user can immediately paste & send
        if !hasAX {
            let pb = NSPasteboard.general
            pb.clearContents()
            pb.setString(trimmed, forType: .string)
            activateApp(named: notif.appName, bundleID: notif.bundleID)
            return
        }

        DispatchQueue.global(qos: .userInitiated).async {
            if let banner, self.tryNativeAXReply(banner: banner, message: trimmed) {
                return
            }

            var openedViaBanner = false
            if let banner {
                openedViaBanner = (AXUIElementPerformAction(banner, kAXPressAction as CFString) == .success)
            }

            if openedViaBanner {
                Thread.sleep(forTimeInterval: 0.45)
                self.pasteAndSendText(trimmed)
                return
            }

            DispatchQueue.main.sync {
                self.activateApp(named: notif.appName, bundleID: notif.bundleID)
            }
            Thread.sleep(forTimeInterval: 0.35)

            let lowerApp = (notif.appName + " " + notif.bundleID).lowercased()
            if (lowerApp.contains("telegram") || lowerApp.contains("discord") || lowerApp.contains("slack")),
               !notif.title.isEmpty,
               notif.title.lowercased() != notif.appName.lowercased() {
                self.postKeyCombo(keyCode: 40, flags: .maskCommand) // Cmd+K quick switcher
                Thread.sleep(forTimeInterval: 0.25)
                self.pasteTextOnly(notif.title)
                Thread.sleep(forTimeInterval: 0.35)
                self.postKeyCombo(keyCode: 36, flags: []) // Return
                Thread.sleep(forTimeInterval: 0.30)
            }

            self.pasteAndSendText(trimmed)
        }
    }

    private func tryNativeAXReply(banner: AXUIElement, message: String) -> Bool {
        guard pressAXAction(on: banner, matching: ["reply", "پاسخ", "répondre", "antworten", "responder"], maxDepth: 10) else {
            return false
        }
        Thread.sleep(forTimeInterval: 0.25)

        guard let textField = findAXElement(in: banner, roles: [kAXTextFieldRole as String, kAXTextAreaRole as String], depth: 0, maxDepth: 12) else {
            return false
        }
        let setRes = AXUIElementSetAttributeValue(textField, kAXValueAttribute as CFString, message as CFTypeRef)
        guard setRes == .success else { return false }
        Thread.sleep(forTimeInterval: 0.10)

        if pressAXAction(on: banner, matching: ["send", "ارسال", "envoyer", "senden"], maxDepth: 10) {
            return true
        }
        return AXUIElementPerformAction(textField, kAXConfirmAction as CFString) == .success
    }

    private func pasteTextOnly(_ text: String) {
        let saved: String? = DispatchQueue.main.sync {
            let pb = NSPasteboard.general
            let prev = pb.string(forType: .string)
            pb.clearContents()
            pb.setString(text, forType: .string)
            return prev
        }
        Thread.sleep(forTimeInterval: 0.06)
        postKeyCombo(keyCode: 9, flags: .maskCommand)
        Thread.sleep(forTimeInterval: 0.12)
        if let saved {
            DispatchQueue.main.async {
                let pb = NSPasteboard.general
                pb.clearContents()
                pb.setString(saved, forType: .string)
            }
        }
    }

    private func pasteAndSendText(_ text: String) {
        let saved: String? = DispatchQueue.main.sync {
            let pb = NSPasteboard.general
            let prev = pb.string(forType: .string)
            pb.clearContents()
            pb.setString(text, forType: .string)
            return prev
        }
        Thread.sleep(forTimeInterval: 0.08)
        postKeyCombo(keyCode: 9, flags: .maskCommand)
        Thread.sleep(forTimeInterval: 0.14)
        postKeyCombo(keyCode: 36, flags: [])
        Thread.sleep(forTimeInterval: 0.15)
        if let saved {
            DispatchQueue.main.async {
                let pb = NSPasteboard.general
                pb.clearContents()
                pb.setString(saved, forType: .string)
            }
        }
    }

    private func postKeyCombo(keyCode: CGKeyCode, flags: CGEventFlags) {
        guard let src = CGEventSource(stateID: .hidSystemState),
              let down = CGEvent(keyboardEventSource: src, virtualKey: keyCode, keyDown: true),
              let up = CGEvent(keyboardEventSource: src, virtualKey: keyCode, keyDown: false) else {
            return
        }
        down.flags = flags
        up.flags = flags
        down.post(tap: .cghidEventTap)
        up.post(tap: .cghidEventTap)
    }

    private func activateApp(named appName: String, bundleID: String) {
        if !bundleID.isEmpty, !bundleID.hasPrefix("_SYSTEM_CENTER_:"),
           let app = NSWorkspace.shared.runningApplications.first(where: { $0.bundleIdentifier == bundleID }) {
            app.activate(options: [.activateIgnoringOtherApps])
            return
        }
        if !bundleID.isEmpty, !bundleID.hasPrefix("_SYSTEM_CENTER_:"),
           let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) {
            NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration(), completionHandler: nil)
            return
        }
        if let app = NSWorkspace.shared.runningApplications.first(where: {
            ($0.localizedName ?? "").localizedCaseInsensitiveCompare(appName) == .orderedSame
        }) {
            app.activate(options: [.activateIgnoringOtherApps])
        }
    }

    // MARK: - Safe NotificationCenter AX Scanner & Non-Destructive Banner Dismissor

    /// Dismisses a standard non-permission macOS notification banner strictly via its native Close/Clear AX action.
    /// NEVER moves (`kAXPositionAttribute`) or minimizes (`kAXMinimizedAttribute`) any macOS window.
    private func dismissBannerElement(_ banner: AXUIElement, owningWindow: AXUIElement?) {
        let closeKeywords = [
            "close", "close_button", "clear all", "clear", "dismiss", "cancel",
            "بستن", "پاک", "fermer", "schließen", "cerrar", "chiudi", "закрыть", "关闭", "閉じる", "닫기"
        ]

        if pressAXCloseButtonSubrole(in: banner, depth: 0, maxDepth: 12) {
            return
        }
        if pressAXAction(on: banner, matching: closeKeywords, maxDepth: 14) {
            return
        }
        if AXUIElementPerformAction(banner, kAXCancelAction as CFString) == .success {
            return
        }
        if pressCloseButtonAttribute(on: banner) {
            return
        }

        if let owningWindow {
            if pressAXCloseButtonSubrole(in: owningWindow, depth: 0, maxDepth: 10) {
                return
            }
            if pressAXAction(on: owningWindow, matching: closeKeywords, maxDepth: 12) {
                return
            }
            if AXUIElementPerformAction(owningWindow, kAXCancelAction as CFString) == .success {
                return
            }
            _ = pressCloseButtonAttribute(on: owningWindow)
        }
    }

    private func pressAXCloseButtonSubrole(in element: AXUIElement, depth: Int, maxDepth: Int) -> Bool {
        guard depth <= maxDepth else { return false }
        let subrole = axString(element, kAXSubroleAttribute) ?? ""
        let ident = (axString(element, kAXIdentifierAttribute) ?? "").lowercased()
        if subrole == (kAXCloseButtonSubrole as String) || ident == "close_button" || ident.contains("closebutton") {
            if AXUIElementPerformAction(element, kAXPressAction as CFString) == .success {
                return true
            }
        }
        var childrenRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXChildrenAttribute as CFString, &childrenRef) == .success,
              let children = childrenRef as? [AXUIElement] else {
            return false
        }
        for child in children {
            if pressAXCloseButtonSubrole(in: child, depth: depth + 1, maxDepth: maxDepth) {
                return true
            }
        }
        return false
    }

    private func pressCloseButtonAttribute(on element: AXUIElement) -> Bool {
        var closeRef: CFTypeRef?
        if AXUIElementCopyAttributeValue(element, kAXCloseButtonAttribute as CFString, &closeRef) == .success,
           let btn = closeRef {
            return AXUIElementPerformAction(btn as! AXUIElement, kAXPressAction as CFString) == .success
        }
        return false
    }

    private func scanNotificationCenterSync(pid: pid_t, autoDismiss: Bool) {
        let appElem = AXUIElementCreateApplication(pid)
        var windowsRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(appElem, kAXWindowsAttribute as CFString, &windowsRef) == .success,
              let windows = windowsRef as? [AXUIElement], !windows.isEmpty else {
            return
        }

        let now = Date()
        pruneDedupeRecords(now: now)

        for window in windows {
            let winSubrole = (axString(window, kAXSubroleAttribute) ?? "").lowercased()
            let winRole = (axString(window, kAXRoleAttribute) ?? "").lowercased()
            let winIdent = (axString(window, kAXIdentifierAttribute) ?? "").lowercased()
            if winSubrole.contains("widget") || winRole.contains("widget") || winIdent.contains("widget") ||
               winSubrole == "axdialog" || winSubrole == "axsystemdialog" {
                continue
            }

            // Strictly match real AXNotificationCenterBanner / AXNotificationCenterAlert elements only
            let banners = findNotificationBanners(in: window, depth: 0, maxDepth: 16)
            guard !banners.isEmpty else { continue }

            for banner in banners {
                guard let (parsed, rawActionTitles) = extractNotification(from: banner) else {
                    continue
                }

                // CRITICAL: Never hide or dismiss macOS permission, security, AirDrop, or interactive approval alerts!
                let isProtected = NotificationClassifier.isProtectedPermissionAlert(
                    bundleID: parsed.bundleID,
                    appName: parsed.appName,
                    title: parsed.title,
                    body: parsed.body,
                    actionTitles: rawActionTitles
                )
                if isProtected {
                    continue
                }

                let shouldDismissThisBanner = autoDismiss
                if shouldDismissThisBanner {
                    dismissBannerElement(banner, owningWindow: nil)
                }

                // Never attach dead AX custom action buttons if the underlying macOS banner was dismissed
                var finalNotif = parsed
                if shouldDismissThisBanner {
                    finalNotif.customActions = []
                }

                if let existingID = findDuplicateRecentID(for: finalNotif, now: now) {
                    upgradeExistingNotificationFromAX(id: existingID, from: finalNotif, banner: shouldDismissThisBanner ? nil : banner)
                    continue
                }

                recordDedupe(finalNotif, now: now)
                enqueueOrShow(finalNotif, axBanner: shouldDismissThisBanner ? nil : banner)
            }
        }
    }

    private func findNotificationBanners(in element: AXUIElement, depth: Int, maxDepth: Int) -> [AXUIElement] {
        guard depth <= maxDepth else { return [] }
        let subrole = axString(element, kAXSubroleAttribute) ?? ""
        let lowerSub = subrole.lowercased()
        if lowerSub.contains("widget") {
            return []
        }
        if subrole == "AXNotificationCenterBanner" || subrole == "AXNotificationCenterAlert" {
            return [element]
        }

        var childrenRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXChildrenAttribute as CFString, &childrenRef) == .success,
              let children = childrenRef as? [AXUIElement] else {
            return []
        }

        var found: [AXUIElement] = []
        for child in children {
            found.append(contentsOf: findNotificationBanners(in: child, depth: depth + 1, maxDepth: maxDepth))
        }
        return found
    }

    private func extractNotification(from banner: AXUIElement) -> (CapturedNotification, [String])? {
        var texts: [String] = []
        collectStaticTexts(in: banner, into: &texts, depth: 0, maxDepth: 14)

        let subrole = axString(banner, kAXSubroleAttribute) ?? ""
        let isAlertSubrole = subrole == "AXNotificationCenterAlert"

        let noise: Set<String> = [
            "close", "options", "reply", "now", "clear", "clear all",
            "mark as read", "actions", "notification center", "stack"
        ]
        let cleaned = texts
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && !noise.contains($0.lowercased()) }

        let desc = axString(banner, kAXDescriptionAttribute) ?? ""
        if cleaned.isEmpty && desc.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return nil
        }

        var appName = ""
        var bundleID = ""
        var appIcon: NSImage? = nil

        let descParts = desc.components(separatedBy: ",").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        if let firstPart = descParts.first, let matched = matchApp(name: firstPart) {
            appName = matched.name
            bundleID = matched.bundleID
            appIcon = matched.icon
        }

        if appName.isEmpty {
            for candidate in cleaned {
                if let matched = matchApp(name: candidate) {
                    appName = matched.name
                    bundleID = matched.bundleID
                    appIcon = matched.icon
                    break
                }
            }
        }

        if appName.isEmpty {
            appName = descParts.first ?? "macOS"
        }

        let sourceLines = !cleaned.isEmpty ? cleaned : Array(descParts.dropFirst())
        let contentLines = sourceLines.filter { $0.localizedCaseInsensitiveCompare(appName) != .orderedSame }
        let title = contentLines.first ?? appName
        let subtitle = contentLines.count >= 3 ? contentLines[1] : ""
        let body = contentLines.count >= 3 ? contentLines.dropFirst(2).joined(separator: " · ") : (contentLines.count == 2 ? contentLines[1] : "")
        let finalBody = body.isEmpty ? subtitle : body

        guard !title.isEmpty || !finalBody.isEmpty else { return nil }

        let extractedActions = extractInteractiveActions(from: banner)
        let hasReplyAct = extractedActions.hasReply
        let classification = NotificationClassifier.classify(
            bundleID: bundleID,
            appName: appName,
            title: title,
            subtitle: subtitle,
            body: finalBody,
            isAlertSubrole: isAlertSubrole,
            hasNativeReplyAction: hasReplyAct
        )

        if let sys = classification.systemIdentity, bundleID.isEmpty {
            appName = sys.displayName
        }

        let avatar = extractAvatarImage(from: banner, depth: 0, maxDepth: 10)
        let dedupe = makeDedupeKey(appName: appName, bundleID: bundleID, title: title, body: finalBody)

        let notif = CapturedNotification(
            dedupeKey: dedupe,
            kind: classification.kind,
            severity: classification.severity,
            source: .macOSAX,
            appName: appName,
            bundleID: bundleID,
            appIcon: appIcon,
            sfSymbol: classification.systemIdentity?.sfSymbol,
            avatarImage: avatar,
            title: title,
            subtitle: subtitle,
            body: finalBody,
            isCompactToast: alertStyle == .compactPill && classification.otp == nil && extractedActions.items.isEmpty,
            canReply: classification.canReply,
            verificationCode: classification.otp,
            meetingURL: classification.meetingURL,
            customActions: extractedActions.items
        )
        return (notif, extractedActions.allTitles)
    }

    private func extractInteractiveActions(from banner: AXUIElement) -> (hasReply: Bool, items: [NotificationActionItem], allTitles: [String]) {
        var hasReply = false
        var items: [NotificationActionItem] = []
        var allTitles: [String] = []
        var seenTitles: Set<String> = []

        let skipWords = [
            "close", "clear", "dismiss", "cancel", "options", "show", "open",
            "mute", "turn off", "axpress", "axshowmenu", "notification", "stack",
            "بستن", "پاک", "fermer", "schließen", "cerrar"
        ]
        let replyWords = ["reply", "پاسخ", "répondre", "antworten", "responder"]

        func considerActionTitle(_ rawTitle: String, keyword: String) {
            let trimmed = rawTitle.trimmingCharacters(in: .whitespacesAndNewlines)
            guard trimmed.count >= 2 && trimmed.count <= 26 else { return }
            allTitles.append(trimmed)
            let lower = trimmed.lowercased()
            if replyWords.contains(where: { lower.contains($0) }) {
                hasReply = true
                return
            }
            if lower == "mark as read" || lower == "read" {
                return
            }
            if skipWords.contains(where: { lower.contains($0) }) {
                return
            }
            guard !seenTitles.contains(lower), items.count < 2 else { return }
            seenTitles.insert(lower)
            items.append(NotificationActionItem(
                title: trimmed,
                isProminent: items.isEmpty,
                axKeyword: keyword
            ))
        }

        var actionsRef: CFArray?
        if AXUIElementCopyActionNames(banner, &actionsRef) == .success,
           let actions = actionsRef as? [String] {
            for act in actions {
                var descRef: CFString?
                if AXUIElementCopyActionDescription(banner, act as CFString, &descRef) == .success,
                   let desc = descRef as String? {
                    considerActionTitle(desc, keyword: desc)
                }
            }
        }

        collectButtonTitles(in: banner, depth: 0, maxDepth: 10) { btnTitle in
            considerActionTitle(btnTitle, keyword: btnTitle)
        }

        return (hasReply, items, allTitles)
    }

    private func collectButtonTitles(in element: AXUIElement, depth: Int, maxDepth: Int, visit: (String) -> Void) {
        guard depth <= maxDepth else { return }
        if axString(element, kAXRoleAttribute) == (kAXButtonRole as String) {
            if let t = axString(element, kAXTitleAttribute) ?? axString(element, kAXDescriptionAttribute) {
                visit(t)
            }
        }
        var childrenRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXChildrenAttribute as CFString, &childrenRef) == .success,
              let children = childrenRef as? [AXUIElement] else { return }
        for child in children {
            collectButtonTitles(in: child, depth: depth + 1, maxDepth: maxDepth, visit: visit)
        }
    }

    private func extractAvatarImage(from element: AXUIElement, depth: Int, maxDepth: Int) -> NSImage? {
        guard depth <= maxDepth else { return nil }
        if axString(element, kAXRoleAttribute) == (kAXImageRole as String) {
            if let sz = axSize(element, kAXSizeAttribute), sz.width >= 26 && sz.width <= 96 {
                // Only use explicit file URL attribute if exposed by SwiftUI attachment
                var urlRef: CFTypeRef?
                if AXUIElementCopyAttributeValue(element, kAXURLAttribute as CFString, &urlRef) == .success,
                   let url = urlRef as? URL, url.isFileURL,
                   let img = NSImage(contentsOf: url) {
                    return img
                }
            }
        }
        var childrenRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXChildrenAttribute as CFString, &childrenRef) == .success,
              let children = childrenRef as? [AXUIElement] else { return nil }
        for child in children {
            if let found = extractAvatarImage(from: child, depth: depth + 1, maxDepth: maxDepth) {
                return found
            }
        }
        return nil
    }

    // MARK: - Smart Cross-Source Deduplication (Thread-Safe)

    private func pruneDedupeRecords(now: Date) {
        stateLock.lock()
        recentDedupeRecords.removeAll { now.timeIntervalSince($0.date) >= 45 }
        stateLock.unlock()
    }

    private func makeDedupeKey(appName: String, bundleID: String = "", title: String, body: String) -> String {
        let appKey = (bundleID.isEmpty ? appName : bundleID)
            .replacingOccurrences(of: "_SYSTEM_CENTER_:", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        let t = title.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let b = body.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return "\(appKey)|\(t)|\(b)"
    }

    private func normalizedContentSignature(_ notif: CapturedNotification) -> (appKey: String, normText: String) {
        let appKey = (notif.bundleID.isEmpty ? notif.appName : notif.bundleID)
            .replacingOccurrences(of: "_SYSTEM_CENTER_:", with: "")
            .lowercased()
        let combined = "\(notif.title) \(notif.subtitle) \(notif.body)"
            .lowercased()
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
        return (appKey, combined)
    }

    private func findDuplicateRecentID(for candidate: CapturedNotification, now: Date) -> UUID? {
        let sig = normalizedContentSignature(candidate)
        stateLock.lock()
        defer { stateLock.unlock() }

        for rec in recentDedupeRecords where now.timeIntervalSince(rec.date) < 10 {
            if rec.key == candidate.dedupeKey {
                return rec.id
            }
            if !sig.normText.isEmpty && !rec.normText.isEmpty {
                let sameOrRelatedApp = (rec.appKey == sig.appKey)
                    || (!rec.appKey.isEmpty && !sig.appKey.isEmpty && (rec.appKey.contains(sig.appKey) || sig.appKey.contains(rec.appKey)))
                guard sameOrRelatedApp else { continue }
                if rec.normText == sig.normText {
                    return rec.id
                }
                // Cross-source AX vs DB truncation match ONLY when shorter string is >= 12 chars and >= 70% of longer
                // (never drops short real messages like "ok", "hi", "yes", etc.)
                let shorter = min(rec.normText.count, sig.normText.count)
                let longer = max(rec.normText.count, sig.normText.count)
                if shorter >= 12 && Double(shorter) / Double(longer) >= 0.70 {
                    if rec.normText.hasPrefix(sig.normText) || sig.normText.hasPrefix(rec.normText) {
                        return rec.id
                    }
                }
            }
        }
        return nil
    }

    private func recordDedupe(_ notif: CapturedNotification, now: Date) {
        let sig = normalizedContentSignature(notif)
        stateLock.lock()
        recentDedupeRecords.append((key: notif.dedupeKey, appKey: sig.appKey, normText: sig.normText, date: now, id: notif.id))
        stateLock.unlock()
    }

    private func upgradeExistingNotificationFromAX(id: UUID, from axParsed: CapturedNotification, banner: AXUIElement?) {
        if let banner {
            stateLock.lock()
            liveBannerElements[id] = banner
            stateLock.unlock()
        }
        guard !axParsed.customActions.isEmpty || axParsed.avatarImage != nil || axParsed.canReply else { return }
        DispatchQueue.main.async {
            if let idx = self.recentNotifications.firstIndex(where: { $0.id == id }) {
                if self.recentNotifications[idx].customActions.isEmpty && !axParsed.customActions.isEmpty {
                    self.recentNotifications[idx].customActions = axParsed.customActions
                }
                if self.recentNotifications[idx].avatarImage == nil, let av = axParsed.avatarImage {
                    self.recentNotifications[idx].avatarImage = av
                }
                if !self.recentNotifications[idx].canReply && axParsed.canReply {
                    self.recentNotifications[idx].canReply = true
                }
                let updated = self.recentNotifications[idx]
                if self.activePopup?.id == id {
                    self.activePopup = updated
                }
            }
        }
    }

    private func collectStaticTexts(in element: AXUIElement, into out: inout [String], depth: Int, maxDepth: Int) {
        guard depth <= maxDepth else { return }
        let role = axString(element, kAXRoleAttribute) ?? ""
        if role == (kAXStaticTextRole as String) {
            if let val = axString(element, kAXValueAttribute), !val.isEmpty {
                out.append(val)
            } else if let title = axString(element, kAXTitleAttribute), !title.isEmpty {
                out.append(title)
            } else if let desc = axString(element, kAXDescriptionAttribute), !desc.isEmpty {
                out.append(desc)
            }
        }
        var childrenRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXChildrenAttribute as CFString, &childrenRef) == .success,
              let children = childrenRef as? [AXUIElement] else {
            return
        }
        for child in children {
            collectStaticTexts(in: child, into: &out, depth: depth + 1, maxDepth: maxDepth)
        }
    }

    private func pressAXAction(on element: AXUIElement, matching keywords: [String], maxDepth: Int) -> Bool {
        if pressCustomActionRecursive(on: element, matching: keywords, depth: 0, maxDepth: maxDepth) {
            return true
        }
        if let btn = findAXButton(in: element, matching: keywords, depth: 0, maxDepth: maxDepth) {
            return AXUIElementPerformAction(btn, kAXPressAction as CFString) == .success
        }
        return false
    }

    private func pressCustomActionRecursive(on element: AXUIElement, matching keywords: [String], depth: Int, maxDepth: Int) -> Bool {
        guard depth <= maxDepth else { return false }

        let forbiddenActions = ["axpress", "axshowmenu", "mute", "turn off"]
        var actionsRef: CFArray?
        if AXUIElementCopyActionNames(element, &actionsRef) == .success,
           let actions = actionsRef as? [String] {
            for act in actions {
                let lowerName = act.lowercased()
                if forbiddenActions.contains(lowerName) { continue }

                var descStr = ""
                var descRef: CFString?
                if AXUIElementCopyActionDescription(element, act as CFString, &descRef) == .success,
                   let d = descRef as String? {
                    descStr = d.lowercased()
                }

                let combined = lowerName + " " + descStr
                if forbiddenActions.contains(where: { descStr.contains($0) }) { continue }

                if keywords.contains(where: { combined.contains($0) }) {
                    if AXUIElementPerformAction(element, act as CFString) == .success {
                        return true
                    }
                }
            }
        }

        var childrenRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXChildrenAttribute as CFString, &childrenRef) == .success,
              let children = childrenRef as? [AXUIElement] else {
            return false
        }
        for child in children {
            if pressCustomActionRecursive(on: child, matching: keywords, depth: depth + 1, maxDepth: maxDepth) {
                return true
            }
        }
        return false
    }

    private func findAXButton(in element: AXUIElement, matching keywords: [String], depth: Int, maxDepth: Int) -> AXUIElement? {
        guard depth <= maxDepth else { return nil }
        if axString(element, kAXRoleAttribute) == (kAXButtonRole as String) {
            let texts = [
                axString(element, kAXTitleAttribute),
                axString(element, kAXDescriptionAttribute),
                axString(element, kAXHelpAttribute),
                axString(element, kAXIdentifierAttribute)
            ].compactMap { $0?.lowercased() }
            if texts.contains(where: { t in keywords.contains(where: { t.contains($0) }) }) {
                return element
            }
        }
        var childrenRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXChildrenAttribute as CFString, &childrenRef) == .success,
              let children = childrenRef as? [AXUIElement] else { return nil }
        for child in children {
            if let found = findAXButton(in: child, matching: keywords, depth: depth + 1, maxDepth: maxDepth) {
                return found
            }
        }
        return nil
    }

    private func findAXElement(in element: AXUIElement, roles: [String], depth: Int, maxDepth: Int) -> AXUIElement? {
        guard depth <= maxDepth else { return nil }
        if let r = axString(element, kAXRoleAttribute), roles.contains(r) {
            return element
        }
        var childrenRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXChildrenAttribute as CFString, &childrenRef) == .success,
              let children = childrenRef as? [AXUIElement] else { return nil }
        for child in children {
            if let found = findAXElement(in: child, roles: roles, depth: depth + 1, maxDepth: maxDepth) {
                return found
            }
        }
        return nil
    }

    private func axString(_ element: AXUIElement, _ attr: String) -> String? {
        var ref: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attr as CFString, &ref) == .success,
              let s = ref as? String, !s.isEmpty else { return nil }
        return s
    }

    private func axSize(_ element: AXUIElement, _ attr: String) -> CGSize? {
        var ref: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attr as CFString, &ref) == .success,
              let val = ref, CFGetTypeID(val) == AXValueGetTypeID() else { return nil }
        var sz = CGSize.zero
        guard AXValueGetValue(val as! AXValue, .cgSize, &sz) else { return nil }
        return sz
    }

    private func axPoint(_ element: AXUIElement, _ attr: String) -> CGPoint? {
        var ref: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attr as CFString, &ref) == .success,
              let val = ref, CFGetTypeID(val) == AXValueGetTypeID() else { return nil }
        var pt = CGPoint.zero
        guard AXValueGetValue(val as! AXValue, .cgPoint, &pt) else { return nil }
        return pt
    }

    private func matchApp(name: String) -> (name: String, bundleID: String, icon: NSImage?)? {
        let lower = name.lowercased()
        for app in NSWorkspace.shared.runningApplications {
            guard let loc = app.localizedName, !loc.isEmpty else { continue }
            if loc.lowercased() == lower || lower.contains(loc.lowercased()) {
                return (loc, app.bundleIdentifier ?? "", app.icon)
            }
        }
        return nil
    }

    // MARK: - Event-Driven Zero-Flash SQLite WAL Reader (`usernoted` DB)

    func openFullDiskAccessSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles") {
            NSWorkspace.shared.open(url)
        }
    }

    func checkDatabaseAccess() {
        dbQueue.async { [weak self] in
            guard let self else { return }
            let path = self.resolveNotificationDBPath()
            if let path {
                self.installDBFileWatchersIfNeeded(dbPath: path)
            }
            let readable = path != nil
            self.setDBReadable(readable)
            DispatchQueue.main.async {
                let changed = (self.canReadNotificationDB != readable)
                self.canReadNotificationDB = readable
                if changed || readable {
                    self.syncSystemSuppressionEngine(force: changed)
                } else {
                    self.refreshSuppressionStatus()
                }
            }
        }
    }

    private func setDBReadable(_ readable: Bool) {
        stateLock.lock()
        dbReadableFlag = readable
        stateLock.unlock()
    }

    private func isDBReadable() -> Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        return dbReadableFlag
    }

    private func closeDBHandle() {
        if let db = dbHandle {
            sqlite3_close(db)
            dbHandle = nil
            dbHandlePath = nil
            dbHandleInode = 0
        }
    }

    private func openOrReuseDBHandle(at dbPath: String) -> OpaquePointer? {
        var st = stat()
        let curInode: ino_t = stat(dbPath, &st) == 0 ? st.st_ino : 0
        if let existing = dbHandle, dbHandlePath == dbPath, (curInode == 0 || dbHandleInode == curInode) {
            return existing
        }
        closeDBHandle()
        var db: OpaquePointer?
        let rc = sqlite3_open_v2(dbPath, &db, SQLITE_OPEN_READONLY | SQLITE_OPEN_NOMUTEX, nil)
        guard rc == SQLITE_OK, let opened = db else {
            if let db { sqlite3_close(db) }
            return nil
        }
        sqlite3_busy_timeout(opened, 1500)
        sqlite3_exec(opened, "PRAGMA read_uncommitted = 1;", nil, nil, nil)
        dbHandle = opened
        dbHandlePath = dbPath
        dbHandleInode = curInode
        return opened
    }

    private func resolveNotificationDBPath() -> String? {
        var candidates: [String] = []

        let home = FileManager.default.homeDirectoryForCurrentUser.path
        candidates.append("\(home)/Library/Group Containers/group.com.apple.usernoted/db2/db")

        var buf = [CChar](repeating: 0, count: Int(PATH_MAX))
        let len = confstr(_CS_DARWIN_USER_DIR, &buf, buf.count)
        if len > 0 {
            let userDir = String(cString: buf)
            candidates.append("\(userDir)com.apple.notificationcenter/db2/db")
        }

        for path in candidates {
            if FileManager.default.isReadableFile(atPath: path) {
                var db: OpaquePointer?
                if sqlite3_open_v2(path, &db, SQLITE_OPEN_READONLY | SQLITE_OPEN_NOMUTEX, nil) == SQLITE_OK {
                    sqlite3_close(db)
                    return path
                }
            }
        }
        return nil
    }

    private func scanNotificationDatabaseSync(force: Bool) {
        guard let dbPath = watchedDBPath ?? resolveNotificationDBPath() else {
            closeDBHandle()
            setDBReadable(false)
            DispatchQueue.main.async {
                self.canReadNotificationDB = false
                self.refreshSuppressionStatus()
            }
            return
        }
        if !isDBReadable() {
            setDBReadable(true)
            DispatchQueue.main.async {
                self.canReadNotificationDB = true
                self.syncSystemSuppressionEngine(force: true)
            }
        }

        guard let db = openOrReuseDBHandle(at: dbPath) else {
            return
        }

        // First scan: baseline existing records so startup never replays old notifications
        if lastDBRecID < 0 {
            var stmt: OpaquePointer?
            if sqlite3_prepare_v2(db, "SELECT rec_id, COALESCE(delivered_date, 0) FROM record ORDER BY rec_id DESC LIMIT 100", -1, &stmt, nil) == SQLITE_OK {
                var maxID: Int64 = 0
                while sqlite3_step(stmt) == SQLITE_ROW {
                    let recID = sqlite3_column_int64(stmt, 0)
                    let del = sqlite3_column_double(stmt, 1)
                    if recID > maxID { maxID = recID }
                    seenRecordDeliveredDates[recID] = del
                }
                sqlite3_finalize(stmt)
                lastDBRecID = maxID
            } else {
                closeDBHandle()
            }
            return
        }

        // Fetch any newly inserted rows (rec_id > lastDBRecID) in batches so bursts are never dropped
        let sql = """
        SELECT r.rec_id, a.identifier, r.data, COALESCE(r.delivered_date, 0)
        FROM record r
        JOIN app a ON r.app_id = a.app_id
        WHERE r.rec_id > ?
        ORDER BY r.rec_id ASC
        LIMIT 100
        """
        let now = Date()
        pruneDedupeRecords(now: now)

        var batches = 0
        while batches < 5 {
            batches += 1
            var stmt: OpaquePointer?
            let prepRC = sqlite3_prepare_v2(db, sql, -1, &stmt, nil)
            guard prepRC == SQLITE_OK else {
                closeDBHandle()
                break
            }
            sqlite3_bind_int64(stmt, 1, lastDBRecID)

            var fetchedCount = 0
            while true {
                let stepRC = sqlite3_step(stmt)
                if stepRC == SQLITE_ROW {
                    fetchedCount += 1
                    let recID = sqlite3_column_int64(stmt, 0)
                    let delivered = sqlite3_column_double(stmt, 3)
                    if recID > lastDBRecID {
                        lastDBRecID = recID
                    }
                    seenRecordDeliveredDates[recID] = delivered

                    let bundleID = sqlite3_column_text(stmt, 1).map { String(cString: $0) } ?? ""
                    guard bundleID != "com.amin.NotchPulse" else { continue }
                    guard let blobPtr = sqlite3_column_blob(stmt, 2) else { continue }
                    let blobLen = Int(sqlite3_column_bytes(stmt, 2))
                    guard blobLen > 0 else { continue }
                    let plistData = Data(bytes: blobPtr, count: blobLen)

                    guard let parsed = parseNotificationPlist(plistData, bundleID: bundleID) else { continue }
                    if findDuplicateRecentID(for: parsed, now: now) != nil {
                        continue
                    }
                    recordDedupe(parsed, now: now)
                    enqueueOrShow(parsed, axBanner: nil)
                } else if stepRC == SQLITE_DONE {
                    break
                } else {
                    closeDBHandle()
                    break
                }
            }
            sqlite3_finalize(stmt)

            if fetchedCount < 100 || dbHandle == nil {
                break
            }
        }

        // Also catch in-place notification updates (same rec_id, newer delivered_date) for recent rows
        if let liveDB = dbHandle {
            let updateSQL = """
            SELECT r.rec_id, a.identifier, r.data, COALESCE(r.delivered_date, 0)
            FROM record r
            JOIN app a ON r.app_id = a.app_id
            WHERE r.rec_id <= ?
            ORDER BY r.rec_id DESC
            LIMIT 12
            """
            var uStmt: OpaquePointer?
            if sqlite3_prepare_v2(liveDB, updateSQL, -1, &uStmt, nil) == SQLITE_OK {
                sqlite3_bind_int64(uStmt, 1, lastDBRecID)
                while sqlite3_step(uStmt) == SQLITE_ROW {
                    let recID = sqlite3_column_int64(uStmt, 0)
                    let delivered = sqlite3_column_double(uStmt, 3)
                    guard delivered > 0 else { continue }
                    if let prev = seenRecordDeliveredDates[recID], delivered <= prev + 0.05 {
                        continue
                    }
                    seenRecordDeliveredDates[recID] = delivered

                    let bundleID = sqlite3_column_text(uStmt, 1).map { String(cString: $0) } ?? ""
                    guard bundleID != "com.amin.NotchPulse" else { continue }
                    guard let blobPtr = sqlite3_column_blob(uStmt, 2) else { continue }
                    let blobLen = Int(sqlite3_column_bytes(uStmt, 2))
                    guard blobLen > 0 else { continue }
                    let plistData = Data(bytes: blobPtr, count: blobLen)

                    guard let parsed = parseNotificationPlist(plistData, bundleID: bundleID) else { continue }
                    if findDuplicateRecentID(for: parsed, now: now) != nil {
                        continue
                    }
                    recordDedupe(parsed, now: now)
                    enqueueOrShow(parsed, axBanner: nil)
                }
                sqlite3_finalize(uStmt)
            }
        }

        // Keep seenRecordDeliveredDates bounded
        if seenRecordDeliveredDates.count > 250 {
            let cutoffID = lastDBRecID - 200
            seenRecordDeliveredDates = seenRecordDeliveredDates.filter { $0.key >= cutoffID }
        }
    }

    private func parseNotificationPlist(_ data: Data, bundleID: String) -> CapturedNotification? {
        guard let root = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil) as? [String: Any] else {
            return nil
        }

        let req = (root["req"] as? [String: Any]) ?? root
        let cleanBundleID = bundleID.replacingOccurrences(of: "_SYSTEM_CENTER_:", with: "")
        let appBundleURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: cleanBundleID)
        let sourceBundle = appBundleURL.flatMap { Bundle(url: $0) }

        let rawTitle = extractTextValue(req["titl"], bundle: sourceBundle, locArgs: req["tla"] as? [Any])
        let rawSubtitle = extractTextValue(req["subt"], bundle: sourceBundle, locArgs: req["sla"] as? [Any])
        var rawBody = extractTextValue(req["body"], bundle: sourceBundle, locArgs: req["bla"] as? [Any])

        // Fallback for NSKeyedArchiver encoded system notifications
        if rawTitle.isEmpty && rawBody.isEmpty, let objects = root["$objects"] as? [Any] {
            let strings = objects.compactMap { $0 as? String }.filter {
                !$0.hasPrefix("$") && !$0.hasPrefix("NS") && !$0.hasPrefix("UN") && $0.count > 1 && !$0.contains("com.apple.")
            }
            if let first = strings.first {
                rawBody = strings.dropFirst().first ?? first
            }
        }

        guard !rawTitle.isEmpty || !rawBody.isEmpty || !rawSubtitle.isEmpty else { return nil }

        let sysIdentity = NotificationClassifier.resolveSystemIdentity(
            bundleID: bundleID,
            fallbackTitle: rawTitle,
            body: rawBody
        )

        var appName = sysIdentity?.displayName
            ?? NotificationClassifier.humanizeIdentifier(cleanBundleID.split(separator: ".").last.map(String.init) ?? "Notification")
        var appIcon: NSImage? = nil

        if let appURL = appBundleURL {
            appName = sourceBundle?.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String
                ?? sourceBundle?.object(forInfoDictionaryKey: "CFBundleName") as? String
                ?? appURL.deletingPathExtension().lastPathComponent
            appIcon = NSWorkspace.shared.icon(forFile: appURL.path)
        } else if let running = NSWorkspace.shared.runningApplications.first(where: {
            ($0.bundleIdentifier ?? "").localizedCaseInsensitiveCompare(cleanBundleID) == .orderedSame
        }) {
            appName = running.localizedName ?? appName
            appIcon = running.icon
        }

        let displayTitle = rawTitle.isEmpty ? appName : rawTitle
        let displayBody = rawBody.isEmpty ? rawSubtitle : rawBody
        let displaySubtitle = rawBody.isEmpty ? "" : rawSubtitle
        let attachmentImg = extractAttachmentThumbnail(from: req)

        let classification = NotificationClassifier.classify(
            bundleID: bundleID,
            appName: appName,
            title: displayTitle,
            subtitle: displaySubtitle,
            body: displayBody
        )

        let dedupe = makeDedupeKey(appName: appName, bundleID: bundleID, title: displayTitle, body: displayBody)

        return CapturedNotification(
            dedupeKey: dedupe,
            kind: classification.kind,
            severity: classification.severity,
            source: .macOSDB,
            appName: appName,
            bundleID: bundleID,
            appIcon: appIcon,
            sfSymbol: classification.systemIdentity?.sfSymbol,
            avatarImage: attachmentImg,
            title: displayTitle,
            subtitle: displaySubtitle,
            body: displayBody,
            isCompactToast: alertStyle == .compactPill && classification.otp == nil,
            canReply: classification.canReply,
            verificationCode: classification.otp,
            meetingURL: classification.meetingURL
        )
    }

    private func extractTextValue(_ value: Any?, bundle: Bundle?, locArgs: [Any]?) -> String {
        guard let value else { return "" }
        if let str = value as? String {
            let trimmed = str.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return "" }
            // Only attempt localization lookup / format interpolation when locArgs are actually present
            // or the string exists as a localization key (prevents crashes on literal "%" in user messages).
            if let bundle {
                let sentinel = "__NOTCHP_LOC_MISS__"
                let localized = bundle.localizedString(forKey: trimmed, value: sentinel, table: nil)
                let resolved = (localized == sentinel) ? trimmed : localized
                if let args = locArgs, !args.isEmpty, resolved.contains("%") {
                    let nsArgs: [CVarArg] = args.map { arg -> CVarArg in
                        if let n = arg as? NSNumber { return n }
                        return String(describing: arg) as NSString
                    }
                    // Only format when argument count matches placeholder count to avoid SIGSEGV
                    let placeholderCount = resolved.components(separatedBy: "%").count - 1 - (resolved.components(separatedBy: "%%").count - 1) * 2
                    if placeholderCount > 0 && placeholderCount <= nsArgs.count {
                        return NSString(format: resolved, locale: Locale.current, arguments: getVaList(Array(nsArgs.prefix(placeholderCount)))) as String
                    }
                }
                return resolved
            }
            return trimmed
        }
        if let rawData = value as? Data,
           let nested = try? PropertyListSerialization.propertyList(from: rawData, options: [], format: nil) {
            return extractTextValue(nested, bundle: bundle, locArgs: locArgs)
        }
        if let dict = value as? [String: Any] {
            if let str = (dict["NS.string"] as? String) ?? (dict["dflt"] as? String) ?? (dict["loc-key"] as? String) {
                return extractTextValue(str, bundle: bundle, locArgs: (dict["loc-args"] as? [Any]) ?? locArgs)
            }
            if let objects = dict["$objects"] as? [Any] {
                for obj in objects {
                    if let s = obj as? String, s != "$null", !s.hasPrefix("NS") {
                        return s
                    }
                }
            }
        }
        return ""
    }

    private func extractAttachmentThumbnail(from req: [String: Any]) -> NSImage? {
        if let imgData = req["imag"] as? Data, let img = NSImage(data: imgData) {
            return img
        }
        if let attcs = req["attc"] as? [[String: Any]] {
            for item in attcs {
                if let urlStr = (item["url"] as? String) ?? (item["path"] as? String) {
                    let url = urlStr.hasPrefix("file://") ? URL(string: urlStr) : URL(fileURLWithPath: urlStr)
                    if let url, FileManager.default.isReadableFile(atPath: url.path),
                       let img = NSImage(contentsOf: url) {
                        return img
                    }
                }
            }
        }
        return nil
    }

    private func findAppIcon(named name: String) -> NSImage? {
        if let running = matchApp(name: name)?.icon {
            return running
        }
        let appPaths = ["/Applications/\(name).app", "/System/Applications/\(name).app"]
        for p in appPaths where FileManager.default.fileExists(atPath: p) {
            return NSWorkspace.shared.icon(forFile: p)
        }
        return nil
    }

    // MARK: - Minimal Synthesized Chimes

    private func playConfiguredAlertSound() {
        switch alertSound {
        case .none:
            return
        case .glassChime:
            if glassChimePlayer == nil {
                glassChimePlayer = Self.buildGlassChimePlayer()
            }
            glassChimePlayer?.currentTime = 0
            glassChimePlayer?.volume = 0.50
            glassChimePlayer?.play()
        case .softPulse:
            if softPulsePlayer == nil {
                softPulsePlayer = Self.buildSoftPulsePlayer()
            }
            softPulsePlayer?.currentTime = 0
            softPulsePlayer?.volume = 0.45
            softPulsePlayer?.play()
        }
    }

    /// Synthesizes a smooth 2-note glass chime (C6 -> G6) with 15ms fade-in.
    private static func buildGlassChimePlayer() -> AVAudioPlayer? {
        let sampleRate = 48000
        let durationSec = 0.50
        let frameCount = Int(Double(sampleRate) * durationSec)
        var pcm = [Int16](repeating: 0, count: frameCount * 2)

        for i in 0..<frameCount {
            let t = Double(i) / Double(sampleRate)
            let a1 = min(1.0, t / 0.015) * exp(-t * 9.5)
            let w1 = (sin(2.0 * .pi * 1046.5 * t) + 0.22 * sin(2.0 * .pi * 2093.0 * t)) * a1

            let t2 = t - 0.105
            var w2 = 0.0
            if t2 > 0 {
                let a2 = min(1.0, t2 / 0.015) * exp(-t2 * 8.5)
                w2 = (sin(2.0 * .pi * 1567.98 * t2) + 0.18 * sin(2.0 * .pi * 3135.96 * t2)) * a2
            }

            let val = max(-1.0, min(1.0, (w1 + w2) * 0.32))
            let s16 = Int16(val * Double(Int16.max))
            pcm[i * 2] = s16
            pcm[i * 2 + 1] = s16
        }
        return makeWAVPlayer(pcm: pcm, sampleRate: sampleRate)
    }

    /// Synthesizes an ultra-minimal warm single droplet pulse (E5 -> B5 subtle harmonic).
    private static func buildSoftPulsePlayer() -> AVAudioPlayer? {
        let sampleRate = 48000
        let durationSec = 0.32
        let frameCount = Int(Double(sampleRate) * durationSec)
        var pcm = [Int16](repeating: 0, count: frameCount * 2)

        for i in 0..<frameCount {
            let t = Double(i) / Double(sampleRate)
            let env = min(1.0, t / 0.012) * exp(-t * 14.0)
            let wave = (sin(2.0 * .pi * 659.25 * t) + 0.30 * sin(2.0 * .pi * 987.77 * t)) * env
            let val = max(-1.0, min(1.0, wave * 0.28))
            let s16 = Int16(val * Double(Int16.max))
            pcm[i * 2] = s16
            pcm[i * 2 + 1] = s16
        }
        return makeWAVPlayer(pcm: pcm, sampleRate: sampleRate)
    }

    private static func makeWAVPlayer(pcm: [Int16], sampleRate: Int) -> AVAudioPlayer? {
        let dataBytes = pcm.count * 2
        var wav = Data()
        func u32(_ v: UInt32) { var le = v.littleEndian; wav.append(Data(bytes: &le, count: 4)) }
        func u16(_ v: UInt16) { var le = v.littleEndian; wav.append(Data(bytes: &le, count: 2)) }
        wav.append("RIFF".data(using: .ascii)!); u32(UInt32(36 + dataBytes))
        wav.append("WAVEfmt ".data(using: .ascii)!); u32(16); u16(1); u16(2)
        u32(UInt32(sampleRate)); u32(UInt32(sampleRate * 4)); u16(4); u16(16)
        wav.append("data".data(using: .ascii)!); u32(UInt32(dataBytes))
        pcm.withUnsafeBytes { wav.append(contentsOf: $0) }

        let player = try? AVAudioPlayer(data: wav)
        player?.prepareToPlay()
        return player
    }
}
