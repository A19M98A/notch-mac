import Foundation
import AppKit
import SwiftUI

// MARK: - Alert & Notification Taxonomy

enum AlertKind: String, CaseIterable, Codable, Identifiable {
    case message = "Chat"
    case verification = "Code"
    case call = "Call"
    case system = "System"
    case appAlert = "Alert"

    var id: String { rawValue }

    var sfSymbol: String {
        switch self {
        case .message: return "bubble.left.fill"
        case .verification: return "key.horizontal.fill"
        case .call: return "phone.fill"
        case .system: return "macwindow"
        case .appAlert: return "app.badge.fill"
        }
    }

    var badgeLabel: String {
        switch self {
        case .message: return "Message"
        case .verification: return "Verification"
        case .call: return "Call & Event"
        case .system: return "System"
        case .appAlert: return "App Alert"
        }
    }
}

enum AlertFilter: String, CaseIterable, Identifiable {
    case all = "All"
    case messages = "Chat"
    case system = "System"
    case appAlerts = "App"

    var id: String { rawValue }

    func matches(_ item: CapturedNotification) -> Bool {
        switch self {
        case .all:
            return true
        case .messages:
            return item.kind == .message || item.kind == .verification || item.kind == .call
        case .system:
            return item.kind == .system
        case .appAlerts:
            return item.kind == .appAlert
        }
    }
}

enum AlertSeverity: String, Codable, Equatable {
    case neutral
    case info
    case success
    case warning
    case critical

    var accentColor: Color {
        switch self {
        case .neutral: return .white
        case .info: return .cyan
        case .success: return .green
        case .warning: return .orange
        case .critical: return .red
        }
    }
}

enum NotchAlertStyle: String, CaseIterable, Codable, Identifiable {
    case minimalCard = "minimal"
    case compactPill = "compact"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .minimalCard: return "Minimal Card"
        case .compactPill: return "Compact Pill"
        }
    }

    var sfSymbol: String {
        switch self {
        case .minimalCard: return "rectangle.topthird.inset.filled"
        case .compactPill: return "capsule.inset.filled"
        }
    }
}

enum NotchAlertSound: String, CaseIterable, Codable, Identifiable {
    case glassChime = "glass"
    case softPulse = "pulse"
    case none = "none"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .glassChime: return "Glass"
        case .softPulse: return "Soft"
        case .none: return "Silent"
        }
    }
}

enum NotificationSource: String, Codable, Equatable {
    case macOSDB
    case macOSAX
    case systemHardware
    case internalApp
}

struct NotificationActionItem: Identifiable, Equatable {
    let id: String
    let title: String
    let sfSymbol: String?
    let isProminent: Bool
    let axKeyword: String?
    let handler: (() -> Void)?

    init(
        id: String = UUID().uuidString,
        title: String,
        sfSymbol: String? = nil,
        isProminent: Bool = false,
        axKeyword: String? = nil,
        handler: (() -> Void)? = nil
    ) {
        self.id = id
        self.title = title
        self.sfSymbol = sfSymbol
        self.isProminent = isProminent
        self.axKeyword = axKeyword
        self.handler = handler
    }

    static func == (lhs: NotificationActionItem, rhs: NotificationActionItem) -> Bool {
        lhs.id == rhs.id && lhs.title == rhs.title && lhs.axKeyword == rhs.axKeyword
    }
}

struct CapturedNotification: Identifiable, Equatable {
    let id: UUID
    let dedupeKey: String
    var kind: AlertKind
    var severity: AlertSeverity
    var source: NotificationSource
    var appName: String
    var bundleID: String
    var appIcon: NSImage?
    var sfSymbol: String?
    var avatarImage: NSImage?
    var title: String
    var subtitle: String
    var body: String
    let date: Date
    var isRead: Bool
    var isCompactToast: Bool
    var isTest: Bool
    var canReply: Bool
    var verificationCode: String?
    var meetingURL: URL?
    var customActions: [NotificationActionItem]

    init(
        id: UUID = UUID(),
        dedupeKey: String,
        kind: AlertKind = .message,
        severity: AlertSeverity = .neutral,
        source: NotificationSource = .macOSDB,
        appName: String,
        bundleID: String,
        appIcon: NSImage? = nil,
        sfSymbol: String? = nil,
        avatarImage: NSImage? = nil,
        title: String,
        subtitle: String = "",
        body: String,
        date: Date = Date(),
        isRead: Bool = false,
        isCompactToast: Bool = false,
        isTest: Bool = false,
        canReply: Bool = false,
        verificationCode: String? = nil,
        meetingURL: URL? = nil,
        customActions: [NotificationActionItem] = []
    ) {
        self.id = id
        self.dedupeKey = dedupeKey
        self.kind = kind
        self.severity = severity
        self.source = source
        self.appName = appName
        self.bundleID = bundleID
        self.appIcon = appIcon
        self.sfSymbol = sfSymbol
        self.avatarImage = avatarImage
        self.title = title
        self.subtitle = subtitle
        self.body = body
        self.date = date
        self.isRead = isRead
        self.isCompactToast = isCompactToast
        self.isTest = isTest
        self.canReply = canReply
        self.verificationCode = verificationCode
        self.meetingURL = meetingURL
        self.customActions = customActions
    }

    var accentColor: Color {
        if kind == .verification { return .cyan }
        if severity != .neutral { return severity.accentColor }
        switch kind {
        case .message: return .cyan
        case .verification: return .cyan
        case .call: return .green
        case .system: return .white.opacity(0.85)
        case .appAlert: return .indigo
        }
    }

    static func == (lhs: CapturedNotification, rhs: CapturedNotification) -> Bool {
        lhs.id == rhs.id &&
        lhs.dedupeKey == rhs.dedupeKey &&
        lhs.isRead == rhs.isRead &&
        lhs.verificationCode == rhs.verificationCode &&
        lhs.customActions == rhs.customActions
    }
}

// MARK: - Smart Notification Classifier & System Catalog

enum NotificationClassifier {

    struct SystemIdentity {
        let displayName: String
        let sfSymbol: String
        let severity: AlertSeverity
    }

    private static let replyableKeywords: [String] = [
        "mobilesms", "messages", "telegram", "whatsapp", "discord", "slack",
        "signal", "teams", "messenger", "element", "viber", "wechat", "line",
        "skype", "mattermost", "zulip", "spark", "mimestream", "apple.mail",
        "thunderbird", "outlook", "instagram", "threema", "session"
    ]

    private static let callOrEventKeywords: [String] = [
        "facetime", "ical", "calendar", "zoom.us", "webex", "around", "loom"
    ]

    private static let otpContextKeywords: [String] = [
        "code", "verification", "verify", "otp", "passcode", "2fa", "security code",
        "login code", "auth", "one-time", "confirmation code", "pin", "token",
        "کد", "تایید", "تأیید", "پویا", "رمز", "ورود"
    ]

    private static let otpRegex = try? NSRegularExpression(
        pattern: #"(?:G-|\b)(\d{4,8})\b"#,
        options: [.caseInsensitive]
    )

    private static let meetingURLRegex = try? NSRegularExpression(
        pattern: #"https?://(?:[\w.-]*zoom\.us/j/[^\s<>"]+|meet\.google\.com/[a-z0-9-]+|teams\.microsoft\.com/l/meetup-join/[^\s<>"]+|[\w.-]*webex\.com/meet/[^\s<>"]+)"#,
        options: [.caseInsensitive]
    )

    static func resolveSystemIdentity(bundleID: String, fallbackTitle: String = "", body: String = "") -> SystemIdentity? {
        let lower = bundleID.lowercased()
        let combinedText = (fallbackTitle + " " + body).lowercased()

        let isSystemCenter = lower.hasPrefix("_system_center_:")
        let stripped = lower
            .replacingOccurrences(of: "_system_center_:", with: "")
            .replacingOccurrences(of: "com.apple.", with: "")

        if stripped.contains("power") || stripped.contains("batter") {
            let isLow = combinedText.contains("low") || combinedText.contains("10%") || combinedText.contains("20%")
            return SystemIdentity(
                displayName: "Battery",
                sfSymbol: isLow ? "battery.25" : "bolt.fill",
                severity: isLow ? .warning : .info
            )
        }
        if stripped.contains("bluetooth") || stripped.contains("airpods") || stripped.contains("audioaccessory") {
            return SystemIdentity(displayName: "Bluetooth", sfSymbol: "dot.radiowaves.left.and.right", severity: .info)
        }
        if stripped.contains("diskarbitration") || stripped.contains("diskutility") || stripped.contains("storage") {
            let notEjected = combinedText.contains("not ejected") || combinedText.contains("full") || combinedText.contains("error")
            return SystemIdentity(
                displayName: "Storage",
                sfSymbol: notEjected ? "externaldrive.trianglebadge.exclamationmark" : "externaldrive.fill",
                severity: notEjected ? .warning : .neutral
            )
        }
        if stripped.contains("timemachine") || stripped.contains("backupd") {
            return SystemIdentity(displayName: "Time Machine", sfSymbol: "clock.arrow.circlepath", severity: .neutral)
        }
        if stripped.contains("softwareupdate") || stripped.contains("commerce") || stripped.contains("appstore") && isSystemCenter {
            return SystemIdentity(displayName: "Software Update", sfSymbol: "arrow.down.circle.fill", severity: .info)
        }
        if stripped.contains("airdrop") || stripped.contains("sharingd") {
            return SystemIdentity(displayName: "AirDrop", sfSymbol: "airdrop", severity: .info)
        }
        if stripped.contains("btm") || stripped.contains("backgroundtask") || stripped.contains("managedclient") {
            return SystemIdentity(displayName: "Login Items", sfSymbol: "gearshape.2.fill", severity: .neutral)
        }
        if stripped.contains("screentime") || stripped.contains("usagetracking") {
            return SystemIdentity(displayName: "Screen Time", sfSymbol: "hourglass", severity: .neutral)
        }
        if stripped.contains("wifi") || stripped.contains("network") || stripped.contains("airport") {
            return SystemIdentity(displayName: "Wi-Fi & Network", sfSymbol: "wifi", severity: .neutral)
        }
        if stripped.contains("keychain") || stripped.contains("security") || stripped.contains("akd") || stripped.contains("passkey") || stripped.contains("askpermission") {
            return SystemIdentity(displayName: "Security", sfSymbol: "lock.shield.fill", severity: .warning)
        }
        if stripped.contains("donotdisturb") || stripped.contains("focus") {
            return SystemIdentity(displayName: "Focus", sfSymbol: "moon.fill", severity: .neutral)
        }
        if stripped.contains("screencapture") || stripped.contains("screenshot") {
            return SystemIdentity(displayName: "Screenshot", sfSymbol: "camera.viewfinder", severity: .neutral)
        }
        if stripped.contains("print") {
            return SystemIdentity(displayName: "Printer", sfSymbol: "printer.fill", severity: .neutral)
        }
        if stripped.contains("findmy") {
            return SystemIdentity(displayName: "Find My", sfSymbol: "location.fill", severity: .info)
        }
        if stripped.contains("usernotificationcenter") || stripped.contains("controlcenter") {
            let isWarn = combinedText.contains("error") || combinedText.contains("fail") || combinedText.contains("warning") || combinedText.contains("not ejected")
            return SystemIdentity(
                displayName: "macOS System",
                sfSymbol: isWarn ? "exclamationmark.triangle.fill" : "macwindow",
                severity: isWarn ? .warning : .neutral
            )
        }

        if isSystemCenter {
            let rawLast = stripped.split(separator: ".").last.map(String.init) ?? "System"
            let cleanName = humanizeIdentifier(rawLast)
            return SystemIdentity(displayName: cleanName, sfSymbol: "gearshape.fill", severity: .neutral)
        }

        return nil
    }

    static func isProtectedSystemBundleID(_ bundleID: String) -> Bool {
        let lower = bundleID.lowercased()
        if lower.isEmpty { return false }

        // Never silence or auto-dismiss interactive OS security, privacy, permission,
        // authentication, AirDrop, or hardware authorization dialogs.
        let protectedSubstrings = [
            "usernotificationcenter",
            "askpermission",
            "security",
            "keychain",
            "localauthentication",
            "passkey",
            "tcc",
            "privacy",
            "auth",
            "airdrop",
            "sharingd",
            "bluetooth",
            "corebluetooth",
            "diskarbitration",
            "usb",
            "managedclient",
            "mdm",
            "firewall",
            "socketfilter",
            "endpointsecurity",
            "findmy",
            "corelocation",
            "followupd",
            "akd",
            "appleid",
            "accountsd",
            "facetime",
            "callservicesd"
        ]
        return protectedSubstrings.contains(where: { lower.contains($0) })
    }

    static func isProtectedPermissionAlert(
        bundleID: String,
        appName: String,
        title: String,
        body: String,
        actionTitles: [String]
    ) -> Bool {
        if isProtectedSystemBundleID(bundleID) {
            return true
        }

        let actionsLower = actionTitles.map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
        let interactiveDecisionWords = [
            "allow", "don't allow", "dont allow", "always allow", "allow once",
            "approve", "deny", "accept", "decline", "trust", "don't trust",
            "authorize", "permit", "unlock", "open system settings", "continue",
            "pair", "connect", "restart now", "install now"
        ]
        if actionsLower.contains(where: { act in
            interactiveDecisionWords.contains(where: { act == $0 || act.contains($0) })
        }) {
            return true
        }

        let text = "\(appName) \(title) \(body)".lowercased()
        let permissionTextKeywords = [
            "would like to access",
            "would like to control",
            "would like to record",
            "would like to receive keystrokes",
            "wants to access",
            "permission",
            "full disk access",
            "accessibility",
            "screen recording",
            "input monitoring",
            "allow accessory",
            "airdrop",
            "keychain",
            "touch id",
            "two-factor",
            "apple id sign in requested",
            "apple account sign in requested"
        ]
        return permissionTextKeywords.contains(where: { text.contains($0) })
    }

    static func systemSettingsURL(for bundleID: String, appName: String) -> URL? {
        let hay = (bundleID + " " + appName).lowercased()
        let urlStr: String?
        if hay.contains("power") || hay.contains("batter") {
            urlStr = "x-apple.systempreferences:com.apple.Battery-Settings.extension"
        } else if hay.contains("bluetooth") || hay.contains("airpods") {
            urlStr = "x-apple.systempreferences:com.apple.BluetoothSettings"
        } else if hay.contains("softwareupdate") || hay.contains("update") {
            urlStr = "x-apple.systempreferences:com.apple.Software-Update-Settings.extension"
        } else if hay.contains("btm") || hay.contains("background") || hay.contains("login items") {
            urlStr = "x-apple.systempreferences:com.apple.LoginItems-Settings.extension"
        } else if hay.contains("storage") || hay.contains("disk") {
            urlStr = "x-apple.systempreferences:com.apple.settings.Storage"
        } else if hay.contains("wifi") || hay.contains("wi-fi") || hay.contains("network") {
            urlStr = "x-apple.systempreferences:com.apple.wifi-settings-extension"
        } else if hay.contains("timemachine") || hay.contains("backup") {
            urlStr = "x-apple.systempreferences:com.apple.Time-Machine-Settings.extension"
        } else if hay.contains("screentime") {
            urlStr = "x-apple.systempreferences:com.apple.Screen-Time-Settings.extension"
        } else if hay.contains("focus") || hay.contains("donotdisturb") {
            urlStr = "x-apple.systempreferences:com.apple.Focus-Settings.extension"
        } else if hay.contains("security") || hay.contains("keychain") || hay.contains("privacy") {
            urlStr = "x-apple.systempreferences:com.apple.preference.security"
        } else if hay.contains("audio") || hay.contains("sound") || hay.contains("speaker") || hay.contains("headphone") {
            urlStr = "x-apple.systempreferences:com.apple.Sound-Settings.extension"
        } else if hay.contains("_system_center_:") || hay.contains("system") {
            urlStr = "x-apple.systempreferences:com.apple.Notifications-Settings.extension"
        } else {
            urlStr = nil
        }
        return urlStr.flatMap(URL.init(string:))
    }

    static func humanizeIdentifier(_ raw: String) -> String {
        let cleaned = raw
            .replacingOccurrences(of: "notification", with: "", options: .caseInsensitive)
            .replacingOccurrences(of: "agent", with: "", options: .caseInsensitive)
            .replacingOccurrences(of: "daemon", with: "", options: .caseInsensitive)
            .replacingOccurrences(of: "_", with: " ")
            .replacingOccurrences(of: "-", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return "macOS System" }
        return cleaned.prefix(1).uppercased() + cleaned.dropFirst()
    }

    static func isReplyableApp(bundleID: String, appName: String, hasNativeReplyAction: Bool = false) -> Bool {
        if hasNativeReplyAction { return true }
        let hay = (bundleID + " " + appName).lowercased()
        return replyableKeywords.contains(where: { hay.contains($0) })
    }

    static func extractVerificationCode(title: String, subtitle: String, body: String) -> String? {
        let full = "\(title) \(subtitle) \(body)"
        let normalized = normalizeDigits(in: full)
        let lower = normalized.lowercased()

        guard otpContextKeywords.contains(where: { lower.contains($0) }) else {
            return nil
        }

        guard let regex = otpRegex else { return nil }
        let nsRange = NSRange(normalized.startIndex..<normalized.endIndex, in: normalized)
        let matches = regex.matches(in: normalized, options: [], range: nsRange)

        for match in matches {
            guard match.numberOfRanges >= 2,
                  let r = Range(match.range(at: 1), in: normalized) else { continue }
            let candidate = String(normalized[r])
            // Skip common calendar years like 2024..2035 unless 6+ digits
            if candidate.count == 4, let yr = Int(candidate), (2020...2035).contains(yr) {
                continue
            }
            return candidate
        }
        return nil
    }

    static func extractMeetingURL(subtitle: String, body: String) -> URL? {
        let full = "\(subtitle) \(body)"
        guard let regex = meetingURLRegex else { return nil }
        let nsRange = NSRange(full.startIndex..<full.endIndex, in: full)
        guard let match = regex.firstMatch(in: full, options: [], range: nsRange),
              let r = Range(match.range, in: full) else {
            return nil
        }
        return URL(string: String(full[r]))
    }

    static func classify(
        bundleID: String,
        appName: String,
        title: String,
        subtitle: String,
        body: String,
        isAlertSubrole: Bool = false,
        hasNativeReplyAction: Bool = false
    ) -> (kind: AlertKind, severity: AlertSeverity, canReply: Bool, otp: String?, meetingURL: URL?, systemIdentity: SystemIdentity?) {
        let otp = extractVerificationCode(title: title, subtitle: subtitle, body: body)
        let meeting = extractMeetingURL(subtitle: subtitle, body: body)
        let sys = resolveSystemIdentity(bundleID: bundleID, fallbackTitle: title, body: body)
        let canReply = isReplyableApp(bundleID: bundleID, appName: appName, hasNativeReplyAction: hasNativeReplyAction)

        if let otp {
            return (.verification, .info, canReply, otp, meeting, sys)
        }

        if let sys {
            return (.system, sys.severity, false, nil, meeting, sys)
        }

        let hay = (bundleID + " " + appName + " " + title + " " + body).lowercased()
        if meeting != nil || callOrEventKeywords.contains(where: { hay.contains($0) }) || hay.contains("incoming call") || hay.contains("missed call") {
            return (.call, .info, canReply, nil, meeting, nil)
        }

        if canReply {
            return (.message, .neutral, true, nil, nil, nil)
        }

        if isAlertSubrole {
            let isErr = hay.contains("error") || hay.contains("fail") || hay.contains("critical")
            let isWarn = hay.contains("warning") || hay.contains("low") || hay.contains("full")
            let sev: AlertSeverity = isErr ? .critical : (isWarn ? .warning : .neutral)
            return (.appAlert, sev, false, nil, nil, nil)
        }

        return (.appAlert, .neutral, false, nil, nil, nil)
    }

    /// Converts Persian/Arabic-Indic numerals to ASCII digits so 2FA codes in any locale are detected & copied cleanly.
    private static func normalizeDigits(in text: String) -> String {
        var out = String.UnicodeScalarView()
        out.reserveCapacity(text.unicodeScalars.count)
        for scalar in text.unicodeScalars {
            let v = scalar.value
            if v >= 0x06F0 && v <= 0x06F9 {
                out.append(UnicodeScalar(0x30 + (v - 0x06F0))!)
            } else if v >= 0x0660 && v <= 0x0669 {
                out.append(UnicodeScalar(0x30 + (v - 0x0660))!)
            } else {
                out.append(scalar)
            }
        }
        return String(out)
    }
}
