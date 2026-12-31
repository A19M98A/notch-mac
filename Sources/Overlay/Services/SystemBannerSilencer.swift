import Foundation
import CoreFoundation

/// Manages reversible Zero-Flash macOS banner suppression by switching regular app Alert Styles
/// (`Banners` / `Alerts` -> `None`, keeping `Show in Notification Center` ON) inside macOS's
/// notification preferences store, while strictly preserving all OS security, permission,
/// authentication, AirDrop, Bluetooth pairing, and interactive system alerts untouched.
///
/// Supports BOTH macOS preference layouts automatically:
/// - macOS 26/27+ (Tahoe / newer): `~/Library/Group Containers/group.com.apple.usernoted/Library/Preferences/group.com.apple.usernoted.plist`
/// - macOS 12–15: `com.apple.ncprefs` / `~/Library/Preferences/com.apple.ncprefs.plist`
///
/// Key macOS reliability details:
/// - Never silences protected OS/permission entries (`NotificationClassifier.isProtectedSystemBundleID`).
/// - Self-heals on startup if an earlier build previously silenced any protected system entry.
/// - Never reloads `usernoted` unless flags actually changed, with a cooldown and per-bundle flap
///   protection to prevent restart loops or dropped in-flight notifications.
/// - Never kills `NotificationCenter` (which hosts Desktop Widgets on macOS 14+), preventing desktop blinking.
/// - Notifies `onDaemonsReloaded` so `NotificationService` immediately re-attaches its WAL & dir watchers.
final class SystemBannerSilencer {

    enum SuppressionStatus: Equatable {
        case disabled
        case zeroFlashActive(silencedApps: Int)
        case axInterceptorOnly
        case writeFailed(String)
        case awaitingPermissions

        var shortBadge: String {
            switch self {
            case .disabled:
                return "System Banners On"
            case .zeroFlashActive:
                return "System Hidden · Zero-Flash"
            case .axInterceptorOnly:
                return "System Hidden · Instant AX"
            case .writeFailed:
                return "Hide System · Retry Needed"
            case .awaitingPermissions:
                return "Permission Needed"
            }
        }

        var detailDescription: String {
            switch self {
            case .disabled:
                return "macOS top-right banners are shown alongside Notch alerts."
            case .zeroFlashActive(let count):
                return "Regular banners disabled system-wide (\(count) apps). OS permission prompts stay untouched."
            case .axInterceptorOnly:
                return "Dismissing regular banners via Accessibility. Grant Full Disk Access for zero-flash hiding."
            case .writeFailed(let reason):
                return "Could not update macOS notification prefs (\(reason)). Falling back to Instant AX."
            case .awaitingPermissions:
                return "Grant Full Disk Access or Accessibility so NotchPulse can hide macOS banners."
            }
        }

        var isFullySuppressed: Bool {
            if case .zeroFlashActive = self { return true }
            return false
        }
    }

    private enum PrefsBackend {
        case groupContainerPlist(URL) // macOS 26/27+
        case legacyNCPrefs(URL)       // macOS 12–15 (`com.apple.ncprefs`)

        var fileURL: URL {
            switch self {
            case .groupContainerPlist(let url), .legacyNCPrefs(let url):
                return url
            }
        }
    }

    private static let legacyDomain: CFString = "com.apple.ncprefs" as CFString
    /// Bit 3 (8) = Banners, Bit 4 (16) = Alerts. Clearing both sets Alert Style to "None".
    private static let alertStyleMask: Int64 = (1 << 3) | (1 << 4)
    /// Bit 0 (1) = Hide from Notification Center. Clearing bit 0 ensures `usernoted` still writes to `db2/db`.
    private static let hideFromNCBit: Int64 = (1 << 0)
    /// Periodic background check interval (seconds). Explicit user toggles bypass this via `forceCheck: true`.
    private static let backgroundSyncInterval: TimeInterval = 300
    /// Minimum time between automatic background `usernoted` reloads (seconds).
    private static let backgroundReloadCooldown: TimeInterval = 900
    /// Stop chasing any bundle ID whose flags macOS reverts after this many re-silence attempts.
    private static let maxResilenceAttempts: Int = 2

    var onDaemonsReloaded: (() -> Void)?

    private let queue = DispatchQueue(label: "com.amin.notchpulse.bannersilencer", qos: .utility)
    private let backupURL: URL
    private let groupContainerPlistURL: URL
    private let legacyNCPrefsURL: URL
    private let stateLock = NSLock()
    private var lastSyncCheck: Date = .distantPast
    private var lastDaemonReload: Date = .distantPast
    private var _lastWriteError: String? = nil
    private var cachedBackupCount: Int = 0
    private var hasLoadedBackupCount: Bool = false
    private var silencedOnce: Set<String> = []
    private var resilenceAttempts: [String: Int] = [:]

    var lastWriteError: String? {
        stateLock.lock()
        defer { stateLock.unlock() }
        return _lastWriteError
    }

    init() {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let configDir = "\(home)/.config/overlay"
        try? FileManager.default.createDirectory(atPath: configDir, withIntermediateDirectories: true)
        self.backupURL = URL(fileURLWithPath: "\(configDir)/ncprefs_backup.json")
        self.groupContainerPlistURL = URL(fileURLWithPath: "\(home)/Library/Group Containers/group.com.apple.usernoted/Library/Preferences/group.com.apple.usernoted.plist")
        self.legacyNCPrefsURL = URL(fileURLWithPath: "\(home)/Library/Preferences/com.apple.ncprefs.plist")
        if let map = loadBackup() {
            self.cachedBackupCount = map.count
        }
        self.hasLoadedBackupCount = true
    }

    var hasActiveBackup: Bool {
        backedUpCount > 0
    }

    var backedUpCount: Int {
        stateLock.lock()
        if hasLoadedBackupCount {
            let count = cachedBackupCount
            stateLock.unlock()
            return count
        }
        stateLock.unlock()
        let count = loadBackup()?.count ?? 0
        stateLock.lock()
        cachedBackupCount = count
        hasLoadedBackupCount = true
        stateLock.unlock()
        return count
    }

    private func updateCachedBackupCount(_ count: Int) {
        stateLock.lock()
        cachedBackupCount = count
        hasLoadedBackupCount = true
        stateLock.unlock()
    }

    private func setLastWriteError(_ msg: String?) {
        stateLock.lock()
        _lastWriteError = msg
        stateLock.unlock()
    }

    /// Detects whether this macOS version stores notification preferences inside the
    /// `group.com.apple.usernoted` Group Container (macOS 26/27+) or legacy `com.apple.ncprefs` (macOS 12–15).
    private func resolveBackend() -> PrefsBackend? {
        let fm = FileManager.default
        if fm.fileExists(atPath: groupContainerPlistURL.path) {
            return .groupContainerPlist(groupContainerPlistURL)
        }
        if fm.fileExists(atPath: legacyNCPrefsURL.path) {
            return .legacyNCPrefs(legacyNCPrefsURL)
        }
        if let cfVal = CFPreferencesCopyAppValue("apps" as CFString, Self.legacyDomain) as? [[String: Any]], !cfVal.isEmpty {
            return .legacyNCPrefs(legacyNCPrefsURL)
        }
        return nil
    }

    /// Ensures any protected macOS permission/security system centers that might have been silenced
    /// by an earlier build are immediately restored to their original flags.
    func restoreProtectedSystemEntriesIfNeeded() {
        queue.async { [weak self] in
            self?.performProtectedRestorePass()
        }
    }

    /// Applies zero-flash banner suppression to regular notification apps in macOS notification prefs
    /// while skipping all protected OS permission / security / interactive system centers.
    func applyZeroFlashSuppression(canReadDB: Bool, forceCheck: Bool = false, completion: ((Int) -> Void)? = nil) {
        guard canReadDB else {
            completion?(0)
            return
        }

        let now = Date()
        stateLock.lock()
        let sinceLastCheck = now.timeIntervalSince(lastSyncCheck)
        let sinceLastReload = now.timeIntervalSince(lastDaemonReload)
        if !forceCheck && sinceLastCheck < Self.backgroundSyncInterval {
            let count = cachedBackupCount
            stateLock.unlock()
            completion?(count)
            return
        }
        let requiredReloadGap: TimeInterval = forceCheck ? 5 : Self.backgroundReloadCooldown
        if sinceLastReload < requiredReloadGap {
            let count = cachedBackupCount
            stateLock.unlock()
            completion?(count)
            return
        }
        lastSyncCheck = now
        stateLock.unlock()

        queue.async { [weak self] in
            guard let self else { return }
            let count = self.performSilencePass(forceCheck: forceCheck)
            DispatchQueue.main.async {
                completion?(count)
            }
        }
    }

    /// Restores every app's original Banner / Alert style from `~/.config/overlay/ncprefs_backup.json`.
    func restoreMacOSBanners(synchronously: Bool = false, completion: ((Bool) -> Void)? = nil) {
        let block = {
            let restored = self.performRestorePass()
            if !synchronously {
                DispatchQueue.main.async {
                    completion?(restored)
                }
            }
        }
        if synchronously {
            queue.sync(execute: block)
        } else {
            queue.async(execute: block)
        }
    }

    // MARK: - Core Plist & CFPreferences Manipulation

    private func shouldSilenceBundleID(_ bundleID: String) -> Bool {
        guard !bundleID.isEmpty, bundleID != "com.amin.NotchPulse" else { return false }
        // Avoid fighting macOS internal system-center agents that can reset their own flags.
        if bundleID.hasPrefix("_SYSTEM_CENTER_:") {
            return false
        }
        if NotificationClassifier.isProtectedSystemBundleID(bundleID) {
            return false
        }
        return true
    }

    private func performProtectedRestorePass() {
        guard var backup = loadBackup(), !backup.isEmpty else { return }
        let protectedKeys = backup.keys.filter { !shouldSilenceBundleID($0) }
        guard !protectedKeys.isEmpty else { return }
        guard let backend = resolveBackend() else { return }

        guard var apps = readAppsArray(backend: backend) else { return }

        var changed = false
        for i in apps.indices {
            guard let bundleID = apps[i]["bundle-id"] as? String,
                  !shouldSilenceBundleID(bundleID),
                  let orig = backup[bundleID] else {
                continue
            }
            apps[i]["flags"] = NSNumber(value: orig)
            backup.removeValue(forKey: bundleID)
            changed = true
        }

        for k in protectedKeys {
            backup.removeValue(forKey: k)
        }

        if backup.isEmpty {
            try? FileManager.default.removeItem(at: backupURL)
            updateCachedBackupCount(0)
        } else {
            saveBackup(backup)
        }

        if changed && writeAppsArray(apps, backend: backend) {
            reloadNotificationDaemons()
        }
    }

    private func performSilencePass(forceCheck: Bool) -> Int {
        guard let backend = resolveBackend() else {
            setLastWriteError("Notification prefs file not found")
            return 0
        }

        guard var apps = readAppsArray(backend: backend) else {
            setLastWriteError("Full Disk Access required")
            return 0
        }

        var backup = loadBackup() ?? [:]
        var modifiedCount = 0
        var newlySilenced: [String] = []
        var restoredProtected = false

        stateLock.lock()
        let knownSilenced = silencedOnce
        let attemptsSnapshot = resilenceAttempts
        stateLock.unlock()

        for i in apps.indices {
            guard let bundleID = apps[i]["bundle-id"] as? String,
                  let flagsNum = apps[i]["flags"] as? NSNumber else {
                continue
            }

            // Self-heal: if a protected system/permission entry was backed up earlier, restore it now
            if !shouldSilenceBundleID(bundleID) {
                if let orig = backup[bundleID] {
                    apps[i]["flags"] = NSNumber(value: orig)
                    backup.removeValue(forKey: bundleID)
                    modifiedCount += 1
                    restoredProtected = true
                }
                continue
            }

            let currentFlags = flagsNum.int64Value
            if (currentFlags & Self.alertStyleMask) != 0 {
                // Flap protection: if macOS repeatedly resets this entry's flags, stop chasing it
                // in background passes so we never bounce usernoted in a loop.
                if !forceCheck && (attemptsSnapshot[bundleID] ?? 0) >= Self.maxResilenceAttempts {
                    continue
                }
                if backup[bundleID] == nil {
                    backup[bundleID] = currentFlags
                }
                let silenced = (currentFlags & ~Self.alertStyleMask) & ~Self.hideFromNCBit
                if silenced != currentFlags {
                    apps[i]["flags"] = NSNumber(value: silenced)
                    modifiedCount += 1
                    newlySilenced.append(bundleID)
                }
            }
        }

        if modifiedCount > 0 {
            if backup.isEmpty {
                try? FileManager.default.removeItem(at: backupURL)
                updateCachedBackupCount(0)
            } else {
                saveBackup(backup)
            }
            if writeAppsArray(apps, backend: backend) {
                setLastWriteError(nil)
                if !newlySilenced.isEmpty {
                    stateLock.lock()
                    for bid in newlySilenced {
                        if knownSilenced.contains(bid) {
                            resilenceAttempts[bid, default: 0] += 1
                        } else {
                            silencedOnce.insert(bid)
                        }
                    }
                    stateLock.unlock()
                }
                reloadNotificationDaemons()
            } else {
                return 0
            }
        } else if !backup.isEmpty || restoredProtected {
            updateCachedBackupCount(backup.count)
            setLastWriteError(nil)
        } else {
            updateCachedBackupCount(0)
        }

        return backup.count
    }

    private func performRestorePass() -> Bool {
        guard let backup = loadBackup(), !backup.isEmpty else {
            setLastWriteError(nil)
            return false
        }
        guard let backend = resolveBackend(),
              var apps = readAppsArray(backend: backend) else {
            setLastWriteError("Could not read notification prefs to restore")
            return false
        }

        var changed = false
        for i in apps.indices {
            guard let bundleID = apps[i]["bundle-id"] as? String,
                  let originalFlags = backup[bundleID] else {
                continue
            }
            let currentFlags = (apps[i]["flags"] as? NSNumber)?.int64Value ?? 0
            if currentFlags != originalFlags {
                apps[i]["flags"] = NSNumber(value: originalFlags)
                changed = true
            }
        }

        var ok = true
        if changed {
            ok = writeAppsArray(apps, backend: backend)
            if ok {
                setLastWriteError(nil)
                reloadNotificationDaemons()
            }
        }

        if ok {
            try? FileManager.default.removeItem(at: backupURL)
            updateCachedBackupCount(0)
            stateLock.lock()
            silencedOnce.removeAll()
            resilenceAttempts.removeAll()
            stateLock.unlock()
        }
        return ok
    }

    private func readAppsArray(backend: PrefsBackend) -> [[String: Any]]? {
        switch backend {
        case .groupContainerPlist(let url):
            // Prefer reading the file directly so we always see the real on-disk state
            if let data = try? Data(contentsOf: url),
               let plist = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil) as? [String: Any],
               let apps = plist["apps"] as? [[String: Any]], !apps.isEmpty {
                return apps
            }
            return nil

        case .legacyNCPrefs(let url):
            CFPreferencesAppSynchronize(Self.legacyDomain)
            if let cfVal = CFPreferencesCopyAppValue("apps" as CFString, Self.legacyDomain) as? [[String: Any]], !cfVal.isEmpty {
                return cfVal
            }
            guard let data = try? Data(contentsOf: url),
                  let plist = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil) as? [String: Any],
                  let apps = plist["apps"] as? [[String: Any]], !apps.isEmpty else {
                return nil
            }
            return apps
        }
    }

    private func writeAppsArray(_ apps: [[String: Any]], backend: PrefsBackend) -> Bool {
        switch backend {
        case .groupContainerPlist(let url):
            do {
                let existingData = try Data(contentsOf: url)
                guard var root = try PropertyListSerialization.propertyList(from: existingData, options: [.mutableContainers], format: nil) as? [String: Any] else {
                    setLastWriteError("Invalid plist format")
                    return false
                }
                root["apps"] = apps
                let outData = try PropertyListSerialization.data(fromPropertyList: root, format: .binary, options: 0)
                // Write atomically to the exact group container plist; avoid calling CFPreferencesSetAppValue
                // with a `.plist` file path (which does not map to a valid preferences domain).
                try outData.write(to: url, options: .atomic)
                return true
            } catch {
                setLastWriteError(error.localizedDescription)
                return false
            }

        case .legacyNCPrefs(let url):
            CFPreferencesSetAppValue("apps" as CFString, apps as CFPropertyList, Self.legacyDomain)
            let synced = CFPreferencesAppSynchronize(Self.legacyDomain)
            if !synced {
                do {
                    let existingData = try Data(contentsOf: url)
                    guard var root = try PropertyListSerialization.propertyList(from: existingData, options: [.mutableContainers], format: nil) as? [String: Any] else {
                        setLastWriteError("Invalid plist format")
                        return false
                    }
                    root["apps"] = apps
                    let outData = try PropertyListSerialization.data(fromPropertyList: root, format: .binary, options: 0)
                    try outData.write(to: url, options: .atomic)
                } catch {
                    setLastWriteError(error.localizedDescription)
                    return false
                }
            }
            return true
        }
    }

    /// Reloads ONLY `usernoted` (`-9` so it cannot flush stale in-memory preferences over disk),
    /// then notifies `NotificationService` to re-attach watchers.
    /// Deliberately does NOT kill `NotificationCenter`, which hosts Desktop Widgets on macOS 14+
    /// and causes visible desktop item blinking whenever terminated.
    private func reloadNotificationDaemons() {
        stateLock.lock()
        lastDaemonReload = Date()
        stateLock.unlock()

        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/killall")
        p.arguments = ["-9", "usernoted"]
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        try? p.run()
        p.waitUntilExit()

        // Let launchd respawn usernoted, then re-attach watchers
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.55) { [weak self] in
            self?.onDaemonsReloaded?()
        }
    }

    private func loadBackup() -> [String: Int64]? {
        guard let data = try? Data(contentsOf: backupURL),
              let decoded = try? JSONDecoder().decode([String: Int64].self, from: data) else {
            return nil
        }
        return decoded
    }

    private func saveBackup(_ map: [String: Int64]) {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? encoder.encode(map) {
            try? data.write(to: backupURL, options: .atomic)
            updateCachedBackupCount(map.count)
        }
    }
}
