import Foundation
import CoreFoundation

/// Manages 100% Zero-Flash macOS System Notification Suppression by safely and reversibly
/// setting per-app & system-center Alert Styles (`Banners` / `Alerts` -> `None`, while keeping
/// `Show in Notification Center` ON) inside `com.apple.ncprefs`, backed up in `~/.config/overlay/ncprefs_backup.json`.
///
/// Safety invariant:
/// - Never clears `ncprefs` banner bits unless `canReadNotificationDB` (Full Disk Access) is verified,
///   guaranteeing notifications are never lost.
/// - Preserves every app's exact original `flags` bitmask so disabling Notch-Only Mode (or clicking Restore)
///   returns macOS Notification Settings to their exact prior state.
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
                return "macOS top-right popups are 100% disabled (\(count) sources routed exclusively to Notch)."
            case .axInterceptorOnly:
                return "Intercepting banners via Accessibility. Grant Full Disk Access for 100% zero-flash suppression."
            case .awaitingPermissions:
                return "Grant Full Disk Access or Accessibility so NotchPulse can hide macOS system popups."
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

    /// Applies zero-flash banner suppression across all registered apps & `_SYSTEM_CENTER_` entries in `com.apple.ncprefs`.
    /// Only restarts `usernoted` / `NotificationCenter` if at least one entry actually needed updating.
    func applyZeroFlashSuppression(canReadDB: Bool, forceCheck: Bool = false, completion: ((Int) -> Void)? = nil) {
        guard canReadDB else {
            completion?(0)
            return
        }

        let now = Date()
        if !forceCheck && now.timeIntervalSince(lastSyncCheck) < 20 {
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

    private func performSilencePass() -> Int {
        CFPreferencesAppSynchronize(Self.domain)

        guard var apps = readAppsArray() else {
            return backedUpCount
        }

        var backup = loadBackup() ?? [:]
        var modifiedCount = 0

        for i in apps.indices {
            guard let bundleID = apps[i]["bundle-id"] as? String,
                  !bundleID.isEmpty,
                  bundleID != "com.amin.NotchPulse",
                  let flagsNum = apps[i]["flags"] as? NSNumber else {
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
        if let cfVal = CFPreferencesCopyAppValue("apps" as CFString, Self.domain) as? [[String: Any]] {
            return cfVal
        }
        guard let data = try? Data(contentsOf: ncprefsURL),
              let plist = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil) as? [String: Any],
              let apps = plist["apps"] as? [[String: Any]] else {
            return nil
        }
        return apps
    }

    private func writeAppsArray(_ apps: [[String: Any]]) -> Bool {
        CFPreferencesSetAppValue("apps" as CFString, apps as CFPropertyList, Self.domain)
        if CFPreferencesAppSynchronize(Self.domain) {
            return true
        }

        // Fallback: direct plist update if CFPreferences synchronize fails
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
            return true
        } catch {
            return false
        }
    }

    private func reloadNotificationDaemons() {
        for procName in ["usernoted", "NotificationCenter"] {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/killall")
            p.arguments = [procName]
            p.standardOutput = FileHandle.nullDevice
            p.standardError = FileHandle.nullDevice
            try? p.run()
            p.waitUntilExit()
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
