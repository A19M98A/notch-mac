import SwiftUI

// MARK: - Minimal Under-Notch Alert & Notification Overlay

struct NotchAlertPopupView: View {
    let notif: CapturedNotification
    let backgroundOpacity: Double

    @EnvironmentObject var notificationService: NotificationService
    @FocusState private var replyFieldFocused: Bool
    @State private var hairlineProgress: CGFloat = 1.0
    @State private var localHovered: Bool = false

    private var isInteracting: Bool {
        localHovered || notificationService.isHoveringPopup
    }

    private var useCompactLayout: Bool {
        !notificationService.isReplying &&
        (notif.isCompactToast || notificationService.alertStyle == .compactPill) &&
        notif.verificationCode == nil &&
        notif.customActions.isEmpty
    }

    var body: some View {
        Group {
            if useCompactLayout {
                compactPillView
            } else {
                stackedMinimalCardView
            }
        }
        .onHover { hovering in
            withAnimation(.easeOut(duration: 0.14)) {
                localHovered = hovering
            }
            notificationService.setHovering(hovering)
        }
        .onChange(of: notificationService.isReplying) { replying in
            if replying {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) {
                    replyFieldFocused = true
                }
            }
        }
        .onAppear {
            restartHairlineAnimation()
        }
        .onChange(of: notificationService.popupProgressToken) { _ in
            restartHairlineAnimation()
        }
        .onChange(of: isInteracting) { hovering in
            if hovering {
                withAnimation(.easeOut(duration: 0.15)) {
                    hairlineProgress = 1.0
                }
            } else {
                restartHairlineAnimation()
            }
        }
    }

    private func restartHairlineAnimation() {
        guard !isInteracting && !notificationService.isReplying else {
            hairlineProgress = 1.0
            return
        }
        hairlineProgress = 1.0
        withAnimation(.linear(duration: notificationService.activePopupDuration)) {
            hairlineProgress = 0.0
        }
    }

    // MARK: - 1. Ultra-Minimal Single-Line Compact Pill

    private var compactPillView: some View {
        let shape = Capsule(style: .continuous)
        let accent = notif.accentColor

        return HStack(spacing: 8) {
            leadingBadge(size: 22, iconFontSize: 11.5, cornerRadius: 11)

            Button {
                notificationService.openSourceApp(notif)
            } label: {
                HStack(spacing: 5) {
                    Text(notif.title)
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(.white)
                        .lineLimit(1)

                    if !notif.body.isEmpty && notif.body.localizedCaseInsensitiveCompare(notif.title) != .orderedSame {
                        Text("·")
                            .font(.system(size: 11, weight: .bold))
                            .foregroundStyle(.white.opacity(0.32))
                        Text(notif.body)
                            .font(.system(size: 11, weight: .regular))
                            .foregroundStyle(.white.opacity(0.68))
                            .lineLimit(1)
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if let url = notif.meetingURL {
                Button {
                    notificationService.openMeeting(url, for: notif)
                } label: {
                    Text("Join")
                        .font(.system(size: 10, weight: .bold))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3.5)
                        .background(Capsule().fill(Color.green.opacity(0.22)))
                        .foregroundStyle(.green)
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
            } else {
                HStack(spacing: 4) {
                    if !notificationService.popupQueue.isEmpty && !isInteracting {
                        queueCountBadge
                    }
                    if notif.canReply {
                        ghostCircleButton(symbol: "arrowshape.turn.up.left.fill", tint: .cyan, help: "Reply") {
                            notificationService.beginReply()
                        }
                    }
                    ghostCircleButton(symbol: "xmark", tint: .white.opacity(0.75), help: "Dismiss") {
                        notificationService.dismissPopup(alsoDismissSystemBanner: true)
                    }
                }
                .opacity(isInteracting ? 1.0 : 0.45)
            }
        }
        .padding(.leading, 8)
        .padding(.trailing, 12)
        .padding(.vertical, 7)
        .frame(minWidth: 210, maxWidth: 384)
        .background(
            shape
                .fill(.ultraThinMaterial)
                .overlay(shape.fill(Color.black.opacity(min(0.90, backgroundOpacity + 0.06))))
                .overlay(
                    shape.stroke(
                        LinearGradient(
                            colors: [accent.opacity(0.32), Color.white.opacity(0.07)],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        ),
                        lineWidth: 0.85
                    )
                )
                .shadow(color: .black.opacity(0.42), radius: 12, y: 5)
        )
        .animation(.easeOut(duration: 0.14), value: notificationService.isHoveringPopup)
    }

    // MARK: - 2. Minimal Floating Glass Card (With Subtle Stack Depth)

    private var stackedMinimalCardView: some View {
        let queueCount = notificationService.popupQueue.count
        let cardShape = RoundedRectangle(cornerRadius: 20, style: .continuous)
        let accent = notif.accentColor

        return ZStack(alignment: .top) {
            if queueCount > 0 {
                RoundedRectangle(cornerRadius: 19, style: .continuous)
                    .fill(.ultraThinMaterial)
                    .overlay(
                        RoundedRectangle(cornerRadius: 19, style: .continuous)
                            .fill(Color.black.opacity(min(0.92, backgroundOpacity + 0.1)))
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 19, style: .continuous)
                            .stroke(Color.white.opacity(0.10), lineWidth: 0.75)
                    )
                    .frame(width: 362, height: 54)
                    .offset(y: 7)
                    .opacity(0.72)
            }

            VStack(spacing: 8) {
                HStack(alignment: .center, spacing: 11) {
                    leadingBadge(size: 34, iconFontSize: 15, cornerRadius: 9.5)

                    Button {
                        notificationService.openSourceApp(notif)
                    } label: {
                        VStack(alignment: .leading, spacing: 2.5) {
                            HStack(spacing: 5) {
                                Text(notif.title)
                                    .font(.system(size: 12.5, weight: .semibold))
                                    .foregroundStyle(.white)
                                    .lineLimit(1)

                                if notif.appName.localizedCaseInsensitiveCompare(notif.title) != .orderedSame {
                                    Text("· \(notif.appName)")
                                        .font(.system(size: 10.5, weight: .medium))
                                        .foregroundStyle(.white.opacity(0.42))
                                        .lineLimit(1)
                                }

                                if queueCount > 0 {
                                    queueCountBadge
                                }
                            }

                            if !notif.subtitle.isEmpty && notif.subtitle.localizedCaseInsensitiveCompare(notif.body) != .orderedSame {
                                Text(notif.subtitle)
                                    .font(.system(size: 10.5, weight: .medium))
                                    .foregroundStyle(.white.opacity(0.56))
                                    .lineLimit(1)
                            }

                            if !notif.body.isEmpty {
                                Text(notif.body)
                                    .font(.system(size: 11.5, weight: .regular))
                                    .foregroundStyle(.white.opacity(0.78))
                                    .lineLimit(2)
                                    .multilineTextAlignment(.leading)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)

                    trailingActionArea
                }

                if notificationService.isReplying {
                    inlineReplyComposer
                        .transition(.opacity.combined(with: .move(edge: .top)))
                }
            }
            .padding(.horizontal, 13)
            .padding(.top, 11)
            .padding(.bottom, 12)
            .frame(width: 384)
            .background(
                cardShape
                    .fill(.ultraThinMaterial)
                    .overlay(cardShape.fill(Color.black.opacity(min(0.90, backgroundOpacity + 0.04))))
                    .overlay(alignment: .bottomLeading) {
                        if !notificationService.isReplying && !isInteracting {
                            GeometryReader { geo in
                                Capsule()
                                    .fill(
                                        LinearGradient(
                                            colors: [accent.opacity(0.65), accent.opacity(0.18)],
                                            startPoint: .leading,
                                            endPoint: .trailing
                                        )
                                    )
                                    .frame(width: max(0, geo.size.width * hairlineProgress), height: 1.5)
                                    .frame(maxHeight: .infinity, alignment: .bottom)
                            }
                            .padding(.horizontal, 16)
                            .padding(.bottom, 1)
                        }
                    }
                    .overlay(
                        cardShape.stroke(
                            LinearGradient(
                                colors: [
                                    notif.severity == .neutral ? Color.white.opacity(0.20) : accent.opacity(0.42),
                                    Color.white.opacity(0.05)
                                ],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            ),
                            lineWidth: 0.9
                        )
                    )
                    .shadow(color: .black.opacity(0.48), radius: 16, y: 6)
            )
            .clipShape(cardShape)
        }
        .animation(.easeOut(duration: 0.14), value: notificationService.isHoveringPopup)
    }

    // MARK: - Subcomponents

    private var queueCountBadge: some View {
        Text("+\(notificationService.popupQueue.count)")
            .font(.system(size: 9.5, weight: .bold, design: .monospaced))
            .foregroundStyle(.white.opacity(0.75))
            .padding(.horizontal, 5.5)
            .padding(.vertical, 1.5)
            .background(Capsule().fill(Color.white.opacity(0.12)))
    }

    @ViewBuilder
    private func leadingBadge(size: CGFloat, iconFontSize: CGFloat, cornerRadius: CGFloat) -> some View {
        let accent = notif.accentColor
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)

        if let avatar = notif.avatarImage, size >= 30 {
            ZStack(alignment: .bottomTrailing) {
                Image(nsImage: avatar)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
                    .frame(width: size, height: size)
                    .clipShape(Circle())
                    .overlay(Circle().stroke(Color.white.opacity(0.14), lineWidth: 0.75))

                if let appIcon = notif.appIcon {
                    Image(nsImage: appIcon)
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                        .frame(width: 14, height: 14)
                        .clipShape(RoundedRectangle(cornerRadius: 3.5, style: .continuous))
                        .offset(x: 2, y: 2)
                }
            }
            .frame(width: size, height: size)
        } else if let symbol = notif.sfSymbol, (notif.kind == .system || notif.source == .internalApp || notif.appIcon == nil) {
            ZStack {
                shape
                    .fill(accent.opacity(0.14))
                    .overlay(shape.stroke(accent.opacity(0.28), lineWidth: 0.75))
                Image(systemName: symbol)
                    .font(.system(size: iconFontSize, weight: .semibold))
                    .foregroundStyle(accent)
            }
            .frame(width: size, height: size)
        } else if let icon = notif.appIcon {
            Image(nsImage: icon)
                .resizable()
                .aspectRatio(contentMode: .fit)
                .frame(width: size, height: size)
                .clipShape(shape)
        } else {
            ZStack {
                shape
                    .fill(Color.white.opacity(0.08))
                    .overlay(shape.stroke(Color.white.opacity(0.12), lineWidth: 0.75))
                Image(systemName: notif.kind.sfSymbol)
                    .font(.system(size: iconFontSize, weight: .semibold))
                    .foregroundStyle(accent)
            }
            .frame(width: size, height: size)
        }
    }

    @ViewBuilder
    private var trailingActionArea: some View {
        let isCopied = notificationService.copiedNotificationID == notif.id

        if let otp = notif.verificationCode {
            HStack(spacing: 5) {
                Button {
                    notificationService.copyVerificationCode(otp, for: notif)
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: isCopied ? "checkmark" : "doc.on.doc.fill")
                            .font(.system(size: 9.5, weight: .bold))
                        Text(isCopied ? "Copied" : otp)
                            .font(.system(size: 10.5, weight: .bold, design: .monospaced))
                    }
                    .padding(.horizontal, 9)
                    .padding(.vertical, 5.5)
                    .background(Capsule().fill((isCopied ? Color.green : Color.cyan).opacity(0.20)))
                    .overlay(Capsule().stroke((isCopied ? Color.green : Color.cyan).opacity(0.45), lineWidth: 0.8))
                    .foregroundStyle(isCopied ? .green : .cyan)
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .help("Copy verification code \(otp)")

                ghostCircleButton(symbol: "xmark", tint: .white.opacity(0.65), help: "Dismiss") {
                    notificationService.dismissPopup(alsoDismissSystemBanner: true)
                }
                .opacity(isInteracting ? 1.0 : 0.45)
            }
        } else if let url = notif.meetingURL {
            HStack(spacing: 5) {
                Button {
                    notificationService.openMeeting(url, for: notif)
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "video.fill")
                            .font(.system(size: 9.5, weight: .bold))
                        Text("Join")
                            .font(.system(size: 10.5, weight: .bold))
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5.5)
                    .background(Capsule().fill(Color.green.opacity(0.22)))
                    .overlay(Capsule().stroke(Color.green.opacity(0.45), lineWidth: 0.8))
                    .foregroundStyle(.green)
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)

                ghostCircleButton(symbol: "xmark", tint: .white.opacity(0.65), help: "Dismiss") {
                    notificationService.dismissPopup(alsoDismissSystemBanner: true)
                }
                .opacity(isInteracting ? 1.0 : 0.45)
            }
        } else if !notif.customActions.isEmpty {
            HStack(spacing: 5) {
                ForEach(notif.customActions.prefix(2)) { act in
                    Button {
                        notificationService.performCustomAction(act, for: notif)
                    } label: {
                        Text(act.title)
                            .font(.system(size: 10.5, weight: .semibold))
                            .lineLimit(1)
                            .padding(.horizontal, 9)
                            .padding(.vertical, 5)
                            .background(
                                Capsule().fill(act.isProminent ? notif.accentColor.opacity(0.22) : Color.white.opacity(0.09))
                            )
                            .overlay(
                                Capsule().stroke(act.isProminent ? notif.accentColor.opacity(0.42) : Color.white.opacity(0.12), lineWidth: 0.75)
                            )
                            .foregroundStyle(act.isProminent ? notif.accentColor : .white.opacity(0.88))
                            .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                }

                ghostCircleButton(symbol: "xmark", tint: .white.opacity(0.65), help: "Dismiss") {
                    notificationService.dismissPopup(alsoDismissSystemBanner: true)
                }
                .opacity(isInteracting ? 1.0 : 0.45)
            }
        } else {
            HStack(spacing: 5) {
                if notif.canReply && !notificationService.isReplying {
                    ghostCircleButton(symbol: "arrowshape.turn.up.left.fill", tint: .cyan, help: "Reply") {
                        notificationService.beginReply()
                    }
                }
                if isInteracting {
                    ghostCircleButton(symbol: "checkmark", tint: .green, help: "Mark as Read") {
                        notificationService.markAsRead(notif)
                    }
                }
                ghostCircleButton(symbol: "xmark", tint: .white.opacity(0.68), help: "Dismiss") {
                    notificationService.dismissPopup(alsoDismissSystemBanner: true)
                }
            }
            .opacity(isInteracting ? 1.0 : 0.55)
        }
    }

    private func ghostCircleButton(symbol: String, tint: Color, help: String = "", action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 9.5, weight: .bold))
                .foregroundStyle(tint)
                .frame(width: 24, height: 24)
                .background(Circle().fill(Color.white.opacity(0.08)))
                .overlay(Circle().stroke(Color.white.opacity(0.11), lineWidth: 0.75))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .help(help)
    }

    private var inlineReplyComposer: some View {
        let canSend = !notificationService.replyText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty

        return VStack(spacing: 7) {
            Divider().overlay(Color.white.opacity(0.08))

            HStack(spacing: 7) {
                TextField("Reply to \(notif.title)…", text: $notificationService.replyText)
                    .focused($replyFieldFocused)
                    .textFieldStyle(.plain)
                    .font(.system(size: 11.5))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.white.opacity(0.06)))
                    .overlay(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .stroke(Color.white.opacity(0.14), lineWidth: 0.8)
                    )
                    .onSubmit {
                        notificationService.sendReply(for: notif, message: notificationService.replyText)
                    }
                    .onExitCommand {
                        notificationService.cancelReply()
                    }

                Button {
                    notificationService.cancelReply()
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(.white.opacity(0.55))
                        .frame(width: 25, height: 25)
                        .background(Circle().fill(Color.white.opacity(0.07)))
                }
                .buttonStyle(.plain)
                .help("Cancel (Esc)")

                Button {
                    notificationService.sendReply(for: notif, message: notificationService.replyText)
                } label: {
                    Image(systemName: "arrow.up")
                        .font(.system(size: 10.5, weight: .bold))
                        .foregroundStyle(canSend ? .black : .white.opacity(0.35))
                        .frame(width: 26, height: 26)
                        .background(Circle().fill(canSend ? Color.cyan : Color.white.opacity(0.08)))
                }
                .buttonStyle(.plain)
                .disabled(!canSend)
                .help("Send Reply (Return)")
            }
        }
    }
}

// MARK: - Minimal Persistent Timer Alarm Card

struct NotchTimerAlarmCardView: View {
    let backgroundOpacity: Double
    @EnvironmentObject var timerService: TimerService
    @State private var pulse: Bool = false

    var body: some View {
        let cardShape = RoundedRectangle(cornerRadius: 20, style: .continuous)

        HStack(spacing: 11) {
            ZStack {
                RoundedRectangle(cornerRadius: 9.5, style: .continuous)
                    .fill(Color.orange.opacity(pulse ? 0.26 : 0.14))
                    .overlay(
                        RoundedRectangle(cornerRadius: 9.5, style: .continuous)
                            .stroke(Color.orange.opacity(pulse ? 0.55 : 0.28), lineWidth: 0.85)
                    )
                Image(systemName: "bell.and.waves.left.and.right.fill")
                    .font(.system(size: 14.5, weight: .semibold))
                    .foregroundStyle(.orange)
                    .scaleEffect(pulse ? 1.08 : 0.96)
            }
            .frame(width: 34, height: 34)
            .animation(.easeInOut(duration: 0.75).repeatForever(autoreverses: true), value: pulse)
            .onAppear { pulse = true }
            .onDisappear { pulse = false }

            VStack(alignment: .leading, spacing: 2) {
                Text(timerService.label)
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                Text("Timer completed")
                    .font(.system(size: 11, weight: .regular))
                    .foregroundStyle(.orange.opacity(0.88))
            }

            Spacer(minLength: 4)

            HStack(spacing: 5) {
                Button {
                    timerService.snooze(minutes: 5)
                } label: {
                    Text("+5m")
                        .font(.system(size: 10.5, weight: .semibold))
                        .padding(.horizontal, 9)
                        .padding(.vertical, 5.5)
                        .background(Capsule().fill(Color.white.opacity(0.09)))
                        .overlay(Capsule().stroke(Color.white.opacity(0.12), lineWidth: 0.75))
                        .foregroundStyle(.white.opacity(0.9))
                }
                .buttonStyle(.plain)

                Button {
                    timerService.restartTimer()
                } label: {
                    Image(systemName: "arrow.counterclockwise")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(.white.opacity(0.8))
                        .frame(width: 26, height: 26)
                        .background(Circle().fill(Color.white.opacity(0.09)))
                }
                .buttonStyle(.plain)
                .help("Restart Timer")

                Button {
                    timerService.dismissAlarm()
                } label: {
                    Text("Stop")
                        .font(.system(size: 10.5, weight: .bold))
                        .padding(.horizontal, 12)
                        .padding(.vertical, 5.5)
                        .background(Capsule().fill(Color.orange))
                        .foregroundStyle(.black)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 13)
        .padding(.vertical, 10)
        .frame(width: 384)
        .background(
            cardShape
                .fill(.ultraThinMaterial)
                .overlay(cardShape.fill(Color.black.opacity(min(0.90, backgroundOpacity + 0.04))))
                .overlay(
                    cardShape.stroke(
                        LinearGradient(
                            colors: [Color.orange.opacity(pulse ? 0.65 : 0.30), Color.white.opacity(0.06)],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        ),
                        lineWidth: 1
                    )
                )
                .shadow(color: Color.orange.opacity(pulse ? 0.25 : 0.10), radius: 16, y: 5)
        )
    }
}
