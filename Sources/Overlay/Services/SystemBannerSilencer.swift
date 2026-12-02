import Foundation
import CoreFoundation

/// Manages reversible Zero-Flash macOS banner suppression by switching regular app Alert Styles
/// (`Banners` / `Alerts` -> `None`, keeping `Show in Notification Center` ON) inside `com.apple.ncprefs`,
/// while strictly preserving all OS security, permission, authentication, AirDrop, Bluetooth pairing,
/// and interactive system alerts untouched.
///
/// Key macOS reliability details:
/// - Never silences protected OS/permission entries (`NotificationClassifier.isProtectedSystemBundleID`).
/// - Self-heals on startup if an earlier build previously silenced any protected system entry.
/// - Uses `killall -9 usernoted` after `CFPreferencesAppSynchronize` so `usernoted` cannot flush
///   stale in-memory preferences back over `cfprefsd` on `SIGTERM`.
/// - Notifies `onDaemonsReloaded` so `NotificationService` immediately re-attaches its WAL watcher.
final class SystemBannerSilencer {

    enum SuppressionStatus: Equatable {
        case disabled
        case zeroFlashActive(silencedApps: Int)
        case axInterceptorOnly
        case awaitingPermissions

        var shortBadge: String {
            switch self {
            case .disabled:
                return "System Banners On"
            case .zeroFlashActive:
                return "System Hidden · Zero-Flash"
            case .axInterceptorOnly:
                return "System Hidden · Instant AX"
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
            case .awaitingPermissions:
                return "Grant Full Disk Access or Accessibility so NotchPulse can hide macOS banners."
            }
        }

        var isFullySuppressed: Bool {
            if case .zeroFlashActive = self { return true }
            return false
        }
    }

    private static let domain: CFString = "com.apple.ncprefs" as CFString
    /// Bit 3 (8) = Banners, Bit 4 (16) = Alerts. Clearing both sets Alert Style to "None".
    private static let alertStyleMask: Int64 = (1 << 3) | (1 << 4)
    /// Bit 0 (1) = Hide from Notification Center. Clearing bit 0 ensures `usernoted` still writes to `db2/db`.
    private static let hideFromNCBit: Int64 = (1 << 0)

    var onDaemonsReloaded: (() -> Void)?

    private let queue = DispatchQueue(label: "com.amin.notchpulse.bannersilencer", qos: .utility)
    private let backupURL: URL
    private let ncprefsURL: URL
    private var lastSyncCheck: Date = .distantPast

    init() {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let configDir = "\(home)/.config/overlay"
        try? FileManager.default.createDirectory(atPath: configDir, withIntermediateDirectories: true)
        self.backupURL = URL(fileURLWithPath: "\(configDir)/ncprefs_backup.json")
        self.ncprefsURL = URL(fileURLWithPath: "\(home)/Library/Preferences/com.apple.ncprefs.plist")
    }

    var hasActiveBackup: Bool {
        guard let map = loadBackup(), !map.isEmpty else { return false }
        return true
    }

    var backedUpCount: Int {
        loadBackup()?.count ?? 0
    }

    /// Ensures any protected macOS permission/security system centers that might have been silenced
    /// by an earlier build are immediately restored to their original flags.
    func restoreProtectedSystemEntriesIfNeeded() {
        queue.async { [weak self] in
            self?.performProtectedRestorePass()
        }
    }

    /// Applies zero-flash banner suppression to regular notification apps in `com.apple.ncprefs`
    /// while skipping all protected OS permission / security / interactive system centers.
    func applyZeroFlashSuppression(canReadDB: Bool, forceCheck: Bool = false, completion: ((Int) -> Void)? = nil) {
        guard canReadDB else {
            completion?(0)
            return
        }

        let now = Date()
        if !forceCheck && now.timeIntervalSince(lastSyncCheck) < 25 {
            completion?(backedUpCount)
            return
        }
        lastSyncCheck = now

        queue.async { [weak self] in
            guard let self else { return }
            let count = self.performSilencePass()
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
        if NotificationClassifier.isProtectedSystemBundleID(bundleID) {
            return false
        }
        return true
    }

    private func performProtectedRestorePass() {
        guard var backup = loadBackup(), !backup.isEmpty else { return }
        let protectedKeys = backup.keys.filter { !shouldSilenceBundleID($0) }
        guard !protectedKeys.isEmpty else { return }

        CFPreferencesAppSynchronize(Self.domain)
        guard var apps = readAppsArray() else { return }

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
        } else {
            saveBackup(backup)
        }

        if changed && writeAppsArray(apps) {
            reloadNotificationDaemons()
        }
    }

    private func performSilencePass() -> Int {
        CFPreferencesAppSynchronize(Self.domain)

        guard var apps = readAppsArray() else {
            return 0
        }

        var backup = loadBackup() ?? [:]
        var modifiedCount = 0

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
                }
                continue
            }

            let currentFlags = flagsNum.int64Value
            if (currentFlags & Self.alertStyleMask) != 0 {
                if backup[bundleID] == nil {
                    backup[bundleID] = currentFlags
                }
                let silenced = (currentFlags & ~Self.alertStyleMask) & ~Self.hideFromNCBit
                if silenced != currentFlags {
                    apps[i]["flags"] = NSNumber(value: silenced)
                    modifiedCount += 1
                }
            }
        }

        if modifiedCount > 0 {
            saveBackup(backup)
            if writeAppsArray(apps) {
                reloadNotificationDaemons()
            } else {
                return 0
            }
        }

        return backup.count
    }

    private func performRestorePass() -> Bool {
        guard let backup = loadBackup(), !backup.isEmpty else {
            return false
        }

        CFPreferencesAppSynchronize(Self.domain)
        guard var apps = readAppsArray() else {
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
            ok = writeAppsArray(apps)
            if ok {
                reloadNotificationDaemons()
            }
        }

        if ok {
            try? FileManager.default.removeItem(at: backupURL)
        }
        return ok
    }

    private func readAppsArray() -> [[String: Any]]? {
        if let cfVal = CFPreferencesCopyAppValue("apps" as CFString, Self.domain) as? [[String: Any]], !cfVal.isEmpty {
            return cfVal
        }
        guard let data = try? Data(contentsOf: ncprefsURL),
              let plist = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil) as? [String: Any],
              let apps = plist["apps"] as? [[String: Any]], !apps.isEmpty else {
            return nil
        }
        return apps
    }

    private func writeAppsArray(_ apps: [[String: Any]]) -> Bool {
        CFPreferencesSetAppValue("apps" as CFString, apps as CFPropertyList, Self.domain)
        let synced = CFPreferencesAppSynchronize(Self.domain)

        // Also persist directly if CFPreferences sync did not succeed
        if !synced {
            guard let existingData = try? Data(contentsOf: ncprefsURL),
                  var root = try? PropertyListSerialization.propertyList(from: existingData, options: [.mutableContainers], format: nil) as? [String: Any] else {
                return false
            }
            root["apps"] = apps
            guard let outData = try? PropertyListSerialization.data(fromPropertyList: root, format: .binary, options: 0) else {
                return false
            }
            do {
                try outData.write(to: ncprefsURL, options: .atomic)
            } catch {
                return false
            }
        }
        return true
    }

    /// Force-reloads `usernoted` (`-9`) so it cannot flush stale in-memory preferences over `cfprefsd` on exit,
    /// then reloads `NotificationCenter` and notifies `NotificationService` to re-attach its WAL watcher.
    private func reloadNotificationDaemons() {
        for procName in ["usernoted", "NotificationCenter"] {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/killall")
            p.arguments = ["-9", procName]
            p.standardOutput = FileHandle.nullDevice
            p.standardError = FileHandle.nullDevice
            try? p.run()
            p.waitUntilExit()
        }

        // Let launchd respawn usernoted + NotificationCenter, then re-attach watchers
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
        }
    }
}
