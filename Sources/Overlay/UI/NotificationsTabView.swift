import SwiftUI

struct NotificationsTabView: View {
    @EnvironmentObject var notificationService: NotificationService
    @EnvironmentObject var appState: AppState

    @State private var selectedFilter: AlertFilter = .all
    @State private var nextTestIndex: Int = 0

    private let testCycle: [AlertKind] = [.message, .verification, .system, .appAlert]

    private var filteredNotifications: [CapturedNotification] {
        notificationService.recentNotifications.filter { selectedFilter.matches($0) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            headerToolbar

            if appState.prefs.autoDismissMacBanner && !notificationService.canReadNotificationDB {
                zeroFlashPermissionStrip
            }

            if filteredNotifications.isEmpty {
                emptyPlaceholder
            } else {
                ScrollView(.vertical, showsIndicators: false) {
                    LazyVStack(spacing: 5) {
                        ForEach(filteredNotifications) { notif in
                            MinimalNotificationRowView(notif: notif) {
                                triggerInlineReplyFromTab(for: notif)
                            }
                        }
                    }
                    .padding(.bottom, 2)
                }
            }
        }
        .onAppear {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
                notificationService.markAllAsRead()
            }
        }
    }

    // MARK: - Minimal Header Toolbar

    private var headerToolbar: some View {
        HStack(spacing: 6) {
            // Segmented Category Filter Pills
            HStack(spacing: 2) {
                ForEach(AlertFilter.allCases) { filter in
                    let count = countFor(filter)
                    let active = selectedFilter == filter
                    Button {
                        withAnimation(.easeOut(duration: 0.14)) {
                            selectedFilter = filter
                        }
                    } label: {
                        HStack(spacing: 3.5) {
                            Text(filter.rawValue)
                                .font(.system(size: 10.5, weight: active ? .semibold : .medium))
                            if count > 0 && filter == .all {
                                Text("\(count)")
                                    .font(.system(size: 9, weight: .bold, design: .monospaced))
                                    .foregroundStyle(active ? .white.opacity(0.85) : .white.opacity(0.4))
                            }
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3.5)
                        .background(Capsule().fill(active ? Color.white.opacity(0.15) : Color.clear))
                        .foregroundStyle(active ? .white : .white.opacity(0.52))
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(2)
            .background(Capsule().fill(Color.white.opacity(0.05)))

            Spacer(minLength: 4)

            // 1-Click macOS System Notification Suppressor Toggle
            systemSuppressionButton

            // Quiet / DND Collect Toggle
            Button {
                let next = !appState.prefs.quietCollectNotifications
                appState.updatePreferences { $0.quietCollectNotifications = next }
            } label: {
                Image(systemName: appState.prefs.quietCollectNotifications ? "moon.fill" : "moon")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(appState.prefs.quietCollectNotifications ? .indigo : .white.opacity(0.58))
                    .frame(width: 24, height: 24)
                    .background(
                        Circle().fill(
                            appState.prefs.quietCollectNotifications
                                ? Color.indigo.opacity(0.22)
                                : Color.white.opacity(0.06)
                        )
                    )
                    .overlay(
                        Circle().stroke(
                            appState.prefs.quietCollectNotifications
                                ? Color.indigo.opacity(0.45)
                                : Color.white.opacity(0.08),
                            lineWidth: 0.75
                        )
                    )
            }
            .buttonStyle(.plain)
            .help(appState.prefs.quietCollectNotifications ? "Quiet Mode ON (silently collecting alerts)" : "Enable Quiet Mode (pause popups)")

            // Direct 1-Click Test Button (avoids popup Menu escaping borderless notch hit area)
            Button {
                let kind = testCycle[nextTestIndex % testCycle.count]
                nextTestIndex += 1
                previewAlert(kind)
            } label: {
                Text("Test")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.82))
                    .padding(.horizontal, 9)
                    .padding(.vertical, 4)
                    .background(Capsule().fill(Color.white.opacity(0.08)))
                    .overlay(Capsule().stroke(Color.white.opacity(0.11), lineWidth: 0.75))
                    .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .help("Preview alert under notch (cycles Chat, 2FA Code, System, App Alert)")

            if !notificationService.recentNotifications.isEmpty {
                Button {
                    withAnimation(.easeOut(duration: 0.15)) {
                        notificationService.recentNotifications.removeAll()
                    }
                } label: {
                    Image(systemName: "trash")
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.48))
                        .frame(width: 22, height: 22)
                }
                .buttonStyle(.plain)
                .help("Clear All Alerts")
            }
        }
    }

    private var systemSuppressionButton: some View {
        let on = appState.prefs.autoDismissMacBanner
        let status = notificationService.suppressionStatus
        let accent: Color = {
            if !on { return .white }
            switch status {
            case .zeroFlashActive: return .green
            case .axInterceptorOnly: return .cyan
            case .writeFailed: return .orange
            case .awaitingPermissions: return .orange
            case .disabled: return .white
            }
        }()
        let title: String = {
            if !on { return "System On" }
            if status == .awaitingPermissions { return "Hide: Setup" }
            if case .writeFailed = status { return "Hide: Retry" }
            return "Hide System"
        }()

        return Button {
            let next = !appState.prefs.autoDismissMacBanner
            appState.updatePreferences { $0.autoDismissMacBanner = next }
        } label: {
            HStack(spacing: 4.5) {
                Image(systemName: on ? "bell.slash.fill" : "bell")
                    .font(.system(size: 9.5, weight: .semibold))
                Text(title)
                    .font(.system(size: 10, weight: .semibold))
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 4)
            .background(Capsule().fill(on ? accent.opacity(0.16) : Color.white.opacity(0.06)))
            .overlay(Capsule().stroke(on ? accent.opacity(0.40) : Color.white.opacity(0.09), lineWidth: 0.75))
            .foregroundStyle(on ? accent : .white.opacity(0.58))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .help(status.detailDescription)
    }

    private var zeroFlashPermissionStrip: some View {
        HStack(spacing: 7) {
            Image(systemName: "shield.lefthalf.filled")
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundStyle(.cyan)

            Text("Grant Full Disk Access for 100% zero-flash hiding of macOS system notifications.")
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(.white.opacity(0.78))
                .lineLimit(1)

            Spacer(minLength: 4)

            if !notificationService.isAccessibilityTrusted {
                Button("Accessibility") {
                    notificationService.requestAccessibilityPermission()
                }
                .font(.system(size: 9.5, weight: .semibold))
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(Capsule().fill(Color.white.opacity(0.10)))
                .foregroundStyle(.white.opacity(0.85))
                .buttonStyle(.plain)
            }

            Button("Enable") {
                notificationService.openFullDiskAccessSettings()
            }
            .font(.system(size: 9.5, weight: .bold))
            .padding(.horizontal, 9)
            .padding(.vertical, 3)
            .background(Capsule().fill(Color.cyan))
            .foregroundStyle(.black)
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Color.cyan.opacity(0.09)))
        .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).stroke(Color.cyan.opacity(0.22), lineWidth: 0.75))
    }

    private var emptyPlaceholder: some View {
        NotchEmptyStateView(
            icon: selectedFilter == .all ? "bell.slash" : "line.3.horizontal.decrease.circle",
            title: selectedFilter == .all ? "All Clear" : "No \(selectedFilter.rawValue) Alerts",
            subtitle: selectedFilter == .all
                ? "Messages, 2FA codes, system events, and app alerts appear cleanly under the Notch."
                : "Incoming \(selectedFilter.rawValue.lowercased()) notifications will collect here."
        )
    }

    private func countFor(_ filter: AlertFilter) -> Int {
        notificationService.recentNotifications.filter { filter.matches($0) }.count
    }

    private func previewAlert(_ kind: AlertKind) {
        appState.isPinned = false
        appState.setDisplayState(.idle)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) {
            notificationService.sendTestNotification(kind: kind)
        }
    }

    private func triggerInlineReplyFromTab(for notif: CapturedNotification) {
        appState.isPinned = false
        appState.setDisplayState(.idle)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.10) {
            notificationService.showPopup(notif)
            notificationService.beginReply()
        }
    }
}

// MARK: - Minimal Hover-Aware Notification Row

private struct MinimalNotificationRowView: View {
    let notif: CapturedNotification
    let onReply: () -> Void

    @EnvironmentObject var notificationService: NotificationService
    @State private var isHovered: Bool = false

    var body: some View {
        let isCopied = notificationService.copiedNotificationID == notif.id

        HStack(spacing: 9) {
            rowIconBadge

            Button {
                notificationService.openSourceApp(notif)
            } label: {
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 5) {
                        if !notif.isRead {
                            Circle()
                                .fill(notif.accentColor)
                                .frame(width: 5, height: 5)
                        }

                        Text(notif.title)
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundStyle(.white)
                            .lineLimit(1)

                        if notif.appName.localizedCaseInsensitiveCompare(notif.title) != .orderedSame {
                            Text("· \(notif.appName)")
                                .font(.system(size: 10, weight: .regular))
                                .foregroundStyle(.white.opacity(0.42))
                                .lineLimit(1)
                        }

                        Spacer(minLength: 4)

                        if !isHovered {
                            Text(relativeTime(notif.date))
                                .font(.system(size: 9.5, weight: .medium, design: .monospaced))
                                .foregroundStyle(.white.opacity(0.34))
                        }
                    }

                    if !notif.body.isEmpty {
                        Text(notif.body)
                            .font(.system(size: 10.5, weight: .regular))
                            .foregroundStyle(.white.opacity(0.68))
                            .lineLimit(1)
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            // Contextual 1-Click Pill or Hover Ghost Actions
            if let otp = notif.verificationCode {
                Button {
                    notificationService.copyVerificationCode(otp, for: notif)
                } label: {
                    HStack(spacing: 3.5) {
                        Image(systemName: isCopied ? "checkmark" : "doc.on.doc")
                            .font(.system(size: 8.5, weight: .bold))
                        Text(isCopied ? "Copied" : otp)
                            .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                    }
                    .padding(.horizontal, 7.5)
                    .padding(.vertical, 3.5)
                    .background(Capsule().fill((isCopied ? Color.green : Color.cyan).opacity(0.18)))
                    .foregroundStyle(isCopied ? .green : .cyan)
                }
                .buttonStyle(.plain)
            } else if let url = notif.meetingURL {
                Button {
                    notificationService.openMeeting(url, for: notif)
                } label: {
                    Text("Join")
                        .font(.system(size: 9.5, weight: .bold))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3.5)
                        .background(Capsule().fill(Color.green.opacity(0.20)))
                        .foregroundStyle(.green)
                }
                .buttonStyle(.plain)
            }

            if isHovered {
                HStack(spacing: 4) {
                    if notif.canReply {
                        Button(action: onReply) {
                            Image(systemName: "arrowshape.turn.up.left.fill")
                                .font(.system(size: 9, weight: .bold))
                                .foregroundStyle(.cyan)
                                .frame(width: 21, height: 21)
                                .background(Circle().fill(Color.cyan.opacity(0.16)))
                        }
                        .buttonStyle(.plain)
                        .help("Quick Reply")
                    }

                    Button {
                        withAnimation(.easeOut(duration: 0.14)) {
                            notificationService.recentNotifications.removeAll { $0.id == notif.id }
                        }
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 8.5, weight: .bold))
                            .foregroundStyle(.white.opacity(0.55))
                            .frame(width: 21, height: 21)
                            .background(Circle().fill(Color.white.opacity(0.08)))
                    }
                    .buttonStyle(.plain)
                    .help("Remove")
                }
                .transition(.opacity)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Color.white.opacity(isHovered ? 0.075 : 0.04))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .stroke(Color.white.opacity(isHovered ? 0.10 : 0.04), lineWidth: 0.75)
        )
        .onHover { hovering in
            withAnimation(.easeOut(duration: 0.12)) {
                isHovered = hovering
            }
        }
        .contextMenu {
            if notif.source != .systemHardware && notif.bundleID != "com.amin.NotchPulse" {
                Button("Open \(notif.appName)") {
                    notificationService.openSourceApp(notif)
                }
            }
            if notif.canReply {
                Button("Quick Reply…") {
                    onReply()
                }
            }
            if let otp = notif.verificationCode {
                Button("Copy Code (\(otp))") {
                    notificationService.copyVerificationCode(otp, for: notif)
                }
            }
            Button("Copy Alert Text") {
                let text = [notif.title, notif.body].filter { !$0.isEmpty }.joined(separator: " — ")
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(text, forType: .string)
            }
            if notif.bundleID != "com.amin.NotchPulse" && notif.source != .systemHardware {
                Divider()
                let muted = notificationService.isAppMuted(bundleID: notif.bundleID, appName: notif.appName)
                Button(muted ? "Unmute \(notif.appName)" : "Mute \(notif.appName) in Notch") {
                    notificationService.toggleMuteApp(bundleID: notif.bundleID, appName: notif.appName)
                }
            }
            Divider()
            Button("Remove", role: .destructive) {
                notificationService.recentNotifications.removeAll { $0.id == notif.id }
            }
        }
    }

    @ViewBuilder
    private var rowIconBadge: some View {
        let accent = notif.accentColor
        let shape = RoundedRectangle(cornerRadius: 6.5, style: .continuous)

        if let symbol = notif.sfSymbol, (notif.kind == .system || notif.source == .internalApp || notif.appIcon == nil) {
            ZStack {
                shape
                    .fill(accent.opacity(0.14))
                    .overlay(shape.stroke(accent.opacity(0.26), lineWidth: 0.7))
                Image(systemName: symbol)
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(accent)
            }
            .frame(width: 25, height: 25)
        } else if let icon = notif.appIcon {
            Image(nsImage: icon)
                .resizable()
                .aspectRatio(contentMode: .fit)
                .frame(width: 25, height: 25)
                .clipShape(shape)
        } else {
            ZStack {
                shape.fill(Color.white.opacity(0.07))
                Image(systemName: notif.kind.sfSymbol)
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(accent)
            }
            .frame(width: 25, height: 25)
        }
    }

    private func relativeTime(_ date: Date) -> String {
        let sec = max(0, Int(Date().timeIntervalSince(date)))
        if sec < 15 { return "now" }
        if sec < 60 { return "\(sec)s" }
        let min = sec / 60
        if min < 60 { return "\(min)m" }
        let hr = min / 60
        if hr < 24 { return "\(hr)h" }
        return "\(hr / 24)d"
    }
}
