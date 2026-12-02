import SwiftUI

struct NotchRootView: View {
    @EnvironmentObject var appState: AppState
    @EnvironmentObject var systemAudio: SystemAudioManager
    @EnvironmentObject var pairPlay: PairPlayService
    @EnvironmentObject var virtualMic: VirtualMicService
    @EnvironmentObject var mediaService: MediaRemoteService
    @EnvironmentObject var notificationService: NotificationService
    @EnvironmentObject var vpnService: VPNService
    @EnvironmentObject var networkMonitor: NetworkMonitorService
    @EnvironmentObject var timerService: TimerService
    @EnvironmentObject var systemMonitor: SystemMonitorService

    private var activeMediaColor: Color {
        if let hex = mediaService.activeSession?.accentHex {
            let cleaned = hex.trimmingCharacters(in: CharacterSet(charactersIn: "#"))
            if cleaned.count == 6, let rgb = UInt64(cleaned, radix: 16) {
                return Color(
                    red: Double((rgb >> 16) & 0xFF) / 255.0,
                    green: Double((rgb >> 8) & 0xFF) / 255.0,
                    blue: Double(rgb & 0xFF) / 255.0
                )
            }
        }
        return .green
    }

    private var effectiveState: NotchDisplayState {
        if appState.displayState == .idle && appState.showVolumeHUD {
            return .peek
        }
        return appState.displayState
    }

    private var notchWidth: CGFloat {
        switch effectiveState {
        case .idle:
            return NotchWindowController.idleWidth
        case .peek:
            return NotchWindowController.peekWidth
        case .expanded:
            return NotchWindowController.expandedWidth
        }
    }

    private var shouldHideIdleStrip: Bool {
        effectiveState == .idle && (appState.prefs.hideIdleStrip || (appState.prefs.hideInFullscreen && appState.isFullscreenAppActive))
    }

    private var notchHeight: CGFloat {
        switch effectiveState {
        case .idle:
            return shouldHideIdleStrip ? 2 : CGFloat(appState.prefs.idleHeight)
        case .peek:
            return NotchWindowController.peekHeight
        case .expanded:
            return CGFloat(appState.prefs.expandedHeight)
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            let topR: CGFloat = effectiveState == .expanded ? 13 : (effectiveState == .peek ? 9 : 6)
            let botR: CGFloat = effectiveState == .expanded ? 24 : (effectiveState == .peek ? 14 : 8)
            let shape = NotchShape(topCornerRadius: topR, bottomCornerRadius: botR)
            let bgOpacity = effectiveState == .expanded ? appState.prefs.notchOpacity : min(0.92, appState.prefs.notchOpacity + 0.08)

            ZStack(alignment: .top) {
                if !shouldHideIdleStrip {
                    shape
                        .fill(.ultraThinMaterial)
                        .overlay(
                            shape.fill(Color.black.opacity(bgOpacity))
                        )
                        .overlay(
                            shape.stroke(
                                LinearGradient(
                                    colors: [Color.white.opacity(0.18), Color.white.opacity(0.06)],
                                    startPoint: .top,
                                    endPoint: .bottom
                                ),
                                lineWidth: 1
                            )
                        )
                        .shadow(color: .black.opacity(effectiveState == .expanded ? 0.45 : 0.28), radius: effectiveState == .expanded ? 20 : 6, y: 4)
                }

                switch effectiveState {
                case .idle:
                    if !shouldHideIdleStrip {
                        idleContent
                            .padding(.horizontal, 14)
                            .frame(height: CGFloat(appState.prefs.idleHeight))
                            .transition(.opacity)
                    }
                case .peek:
                    collapsedContent
                        .padding(.horizontal, 16)
                        .frame(height: NotchWindowController.peekHeight)
                        .transition(.opacity)
                case .expanded:
                    expandedContent
                        .padding(.horizontal, 20)
                        .padding(.top, 10)
                        .padding(.bottom, 10)
                        .frame(width: NotchWindowController.expandedWidth, height: CGFloat(appState.prefs.expandedHeight), alignment: .top)
                        .clipped()
                        .transition(.opacity.combined(with: .scale(scale: 0.96, anchor: .top)))
                }
            }
            .frame(width: notchWidth, height: notchHeight)
            .animation(.spring(response: 0.28, dampingFraction: 0.82), value: effectiveState)
            .animation(.easeInOut(duration: 0.18), value: shouldHideIdleStrip)
            .onTapGesture {
                if !shouldHideIdleStrip && appState.displayState != .expanded {
                    appState.setDisplayState(.expanded)
                }
            }

            // Persistent Timer Alarm Popup (stays until user reacts with Stop / +5m / Restart)
            if timerService.isAlarmRinging && appState.displayState != .expanded {
                NotchTimerAlarmCardView(backgroundOpacity: appState.prefs.notchOpacity)
                    .padding(.top, 8)
                    .transition(.asymmetric(
                        insertion: .move(edge: .top).combined(with: .opacity).combined(with: .scale(scale: 0.92, anchor: .top)),
                        removal: .move(edge: .top).combined(with: .opacity)
                    ))
            } else if let notif = notificationService.activePopup, appState.displayState != .expanded {
                // Minimal Under-Notch Alert / Notification Card or Compact Pill
                NotchAlertPopupView(notif: notif, backgroundOpacity: appState.prefs.notchOpacity)
                    .padding(.top, 8)
                    .transition(.asymmetric(
                        insertion: .move(edge: .top).combined(with: .opacity).combined(with: .scale(scale: 0.94, anchor: .top)),
                        removal: .move(edge: .top).combined(with: .opacity)
                    ))
            }

            Spacer(minLength: 0)
        }
        .animation(.spring(response: 0.28, dampingFraction: 0.84), value: notificationService.activePopup?.id)
        .animation(.spring(response: 0.28, dampingFraction: 0.84), value: timerService.isAlarmRinging)
        .animation(.spring(response: 0.24, dampingFraction: 0.86), value: notificationService.isReplying)
        .frame(width: NotchWindowController.windowWidth, height: NotchWindowController.windowHeight, alignment: .top)
        .preferredColorScheme(.dark)
    }

    // MARK: - Stage 1: Very Slim Idle Strip (Minimal Dots Only)

    private var idleContent: some View {
        HStack(spacing: 6) {
            if appState.prefs.showVPNDotInIdle && vpnService.liveStatus.connected {
                Circle()
                    .fill(Color.green)
                    .frame(width: 5, height: 5)
            }

            if mediaService.track.isPlaying {
                Circle()
                    .fill(activeMediaColor)
                    .frame(width: 5, height: 5)
            }

            if pairPlay.isActive {
                Circle()
                    .fill(Color.cyan)
                    .frame(width: 5, height: 5)
            }

            if virtualMic.isActive {
                Circle()
                    .fill(Color.mint)
                    .frame(width: 5, height: 5)
            }

            if timerService.isActiveInNotch {
                Circle()
                    .fill(Color.orange)
                    .frame(width: 5, height: 5)
            }

            if notificationService.unreadCount > 0 {
                Circle()
                    .fill(Color.cyan.opacity(0.85))
                    .frame(width: 4.5, height: 4.5)
            }

            if !(appState.prefs.showVPNDotInIdle && vpnService.liveStatus.connected) && !mediaService.track.isPlaying && !timerService.isActiveInNotch && !pairPlay.isActive && !virtualMic.isActive && notificationService.unreadCount == 0 {
                Capsule()
                    .fill(Color.white.opacity(0.28))
                    .frame(width: 24, height: 3)
            }
        }
    }

    // MARK: - Collapsed Live Activity Pill

    @ViewBuilder
    private var collapsedContent: some View {
        HStack(spacing: 10) {
            if appState.showVolumeHUD {
                Image(systemName: volumeSymbol)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(systemAudio.isMuted ? .red : .white)

                GeometryReader { geo in
                    ZStack(alignment: .leading) {
                        Capsule()
                            .fill(Color.white.opacity(0.2))
                            .frame(height: 4)
                        Capsule()
                            .fill(systemAudio.isMuted ? Color.red : Color.white)
                            .frame(width: max(0, geo.size.width * CGFloat(systemAudio.isMuted ? 0 : systemAudio.volume)), height: 4)
                    }
                    .frame(maxHeight: .infinity)
                }
                .frame(height: 16)

                Text(systemAudio.isMuted ? "Muted" : "\(Int(round(systemAudio.volume * 100)))%")
                    .font(.system(size: 11, weight: .semibold, design: .monospaced))
                    .foregroundStyle(.white.opacity(0.85))
                    .frame(width: 36, alignment: .trailing)
            } else {
                // Live Network Speed & Session Totals (when enabled in Settings)
                if appState.prefs.showNetworkSpeedOnHover {
                    HStack(spacing: 10) {
                    let down = networkMonitor.downSpeedParts
                    let totDown = networkMonitor.totalDownParts
                    VStack(alignment: .leading, spacing: 1) {
                        HStack(spacing: 3) {
                            Image(systemName: "arrow.down")
                                .font(.system(size: 9, weight: .bold))
                                .foregroundStyle(.green)
                                .frame(width: 9)
                            Text(down.value)
                                .font(.system(size: 11, weight: .bold, design: .monospaced))
                                .monospacedDigit()
                                .foregroundStyle(.white)
                                .lineLimit(1)
                                .frame(width: 36, alignment: .trailing)
                            Text(down.unit)
                                .font(.system(size: 9, weight: .semibold, design: .monospaced))
                                .foregroundStyle(.white.opacity(0.65))
                                .lineLimit(1)
                                .frame(width: 28, alignment: .leading)
                        }
                        HStack(spacing: 3) {
                            Text("Σ")
                                .font(.system(size: 9, weight: .medium, design: .monospaced))
                                .foregroundStyle(.white.opacity(0.45))
                                .frame(width: 9)
                            Text(totDown.value)
                                .font(.system(size: 9, weight: .medium, design: .monospaced))
                                .monospacedDigit()
                                .foregroundStyle(.white.opacity(0.55))
                                .lineLimit(1)
                                .frame(width: 36, alignment: .trailing)
                            Text(totDown.unit)
                                .font(.system(size: 9, weight: .medium, design: .monospaced))
                                .foregroundStyle(.white.opacity(0.45))
                                .lineLimit(1)
                                .frame(width: 28, alignment: .leading)
                        }
                    }

                    let up = networkMonitor.upSpeedParts
                    let totUp = networkMonitor.totalUpParts
                    VStack(alignment: .leading, spacing: 1) {
                        HStack(spacing: 3) {
                            Image(systemName: "arrow.up")
                                .font(.system(size: 9, weight: .bold))
                                .foregroundStyle(.cyan)
                                .frame(width: 9)
                            Text(up.value)
                                .font(.system(size: 11, weight: .bold, design: .monospaced))
                                .monospacedDigit()
                                .foregroundStyle(.white)
                                .lineLimit(1)
                                .frame(width: 36, alignment: .trailing)
                            Text(up.unit)
                                .font(.system(size: 9, weight: .semibold, design: .monospaced))
                                .foregroundStyle(.white.opacity(0.65))
                                .lineLimit(1)
                                .frame(width: 28, alignment: .leading)
                        }
                        HStack(spacing: 3) {
                            Text("Σ")
                                .font(.system(size: 9, weight: .medium, design: .monospaced))
                                .foregroundStyle(.white.opacity(0.45))
                                .frame(width: 9)
                            Text(totUp.value)
                                .font(.system(size: 9, weight: .medium, design: .monospaced))
                                .monospacedDigit()
                                .foregroundStyle(.white.opacity(0.55))
                                .lineLimit(1)
                                .frame(width: 36, alignment: .trailing)
                            Text(totUp.unit)
                                .font(.system(size: 9, weight: .medium, design: .monospaced))
                                .foregroundStyle(.white.opacity(0.45))
                                .lineLimit(1)
                                .frame(width: 28, alignment: .leading)
                        }
                    }
                }
                } else {
                    HStack(spacing: 6) {
                        Image(systemName: "waveform")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(.white.opacity(0.65))
                        Text("NotchPulse")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(.white.opacity(0.75))
                    }
                }

                Spacer(minLength: 6)

                // Right ear: VPN shield + PairPlay + Timer badge + Media artwork/equalizer
                HStack(spacing: 6) {
                    if vpnService.liveStatus.connected {
                        Image(systemName: "lock.shield.fill")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(.green)
                    }

                    if pairPlay.isActive {
                        Image(systemName: "person.2.wave.2.fill")
                            .font(.system(size: 10.5, weight: .semibold))
                            .foregroundStyle(.cyan)
                    }

                    if virtualMic.isActive {
                        Image(systemName: "mic.and.signal.meter.fill")
                            .font(.system(size: 10.5, weight: .semibold))
                            .foregroundStyle(.mint)
                    }

                    if timerService.isActiveInNotch {
                        HStack(spacing: 4) {
                            Circle()
                                .fill(timerService.isRunning ? Color.orange : Color.yellow)
                                .frame(width: 6, height: 6)
                            Text(timerService.formattedRemaining)
                                .font(.system(size: 11, weight: .semibold, design: .monospaced))
                                .foregroundStyle(.orange)
                        }
                    } else if mediaService.track.hasActiveTrack {
                        if let artwork = mediaService.track.artwork {
                            Image(nsImage: artwork)
                                .resizable()
                                .aspectRatio(contentMode: .fill)
                                .frame(width: 20, height: 20)
                                .clipShape(RoundedRectangle(cornerRadius: 4))
                        }
                        EqualizerView(isPlaying: mediaService.track.isPlaying, barCount: 3, color: activeMediaColor, maxHeight: 13)
                    } else if !vpnService.liveStatus.connected {
                        Image(systemName: volumeSymbol)
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(.white.opacity(0.55))
                    }
                }
            }
        }
    }

    // MARK: - Expanded Panel

    private var expandedContent: some View {
        VStack(spacing: 10) {
            // Header with Visible Tabs & Quick Utility Actions
            HStack(spacing: 4) {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 3) {
                        ForEach(appState.visibleTabs) { tab in
                            NotchTabPillButton(
                                title: tab.rawValue,
                                symbol: tab.sfSymbol,
                                isSelected: appState.selectedTab == tab,
                                showBadgeDot: tab == .notifications && notificationService.unreadCount > 0
                            ) {
                                withAnimation(.spring(response: 0.22, dampingFraction: 0.86)) {
                                    appState.selectedTab = tab
                                }
                            }
                        }
                    }
                }

                Spacer(minLength: 4)

                HStack(spacing: 5) {
                    NotchIconCircleButton(
                        symbol: "pip.fill",
                        activeColor: .green,
                        isActive: systemMonitor.prefs.hudEnabled,
                        iconSize: 10
                    ) {
                        SystemHUDWindowController.toggle(appState: appState)
                    }
                    .help(systemMonitor.prefs.hudEnabled ? "Hide Top-Right System HUD" : "Show Top-Right System HUD (FPS / CPU / GPU)")

                    NotchIconCircleButton(
                        symbol: "gearshape.fill",
                        iconSize: 10.5
                    ) {
                        appState.isPinned = false
                        appState.setDisplayState(.idle)
                        SettingsWindowController.show(appState: appState)
                    }
                    .help("NotchPulse Settings")

                    NotchIconCircleButton(
                        symbol: appState.isPinned ? "pin.fill" : "pin",
                        activeColor: .orange,
                        isActive: appState.isPinned,
                        iconSize: 10.5
                    ) {
                        appState.togglePin()
                    }
                    .help(appState.isPinned ? "Unpin notch" : "Pin notch open (⌥Space)")

                    NotchIconCircleButton(
                        symbol: "eye.slash",
                        iconSize: 10
                    ) {
                        appState.setManuallyHidden(true)
                    }
                    .help("Hide Notch completely (including idle strip) — press ⌥Space or click Menu Bar icon to restore")
                }
            }

            Divider()
                .overlay(Color.white.opacity(0.09))

            // Active Tab Body
            Group {
                switch appState.selectedTab {
                case .media:
                    MediaTabView()
                case .mixer:
                    MixerTabView()
                case .output:
                    OutputTabView()
                case .mic:
                    MicTabView()
                case .vpn:
                    VPNTabView()
                case .timer:
                    TimerTabView()
                case .clipboard:
                    ClipboardTabView()
                case .notifications:
                    NotificationsTabView()
                case .monitor:
                    SystemMonitorTabView()
                }
            }
            .id(appState.selectedTab)
            .transition(.opacity)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        }
    }

    private var volumeSymbol: String {
        if systemAudio.isMuted || systemAudio.volume <= 0.001 {
            return "speaker.slash.fill"
        } else if systemAudio.volume < 0.35 {
            return "speaker.wave.1.fill"
        } else if systemAudio.volume < 0.7 {
            return "speaker.wave.2.fill"
        } else {
            return "speaker.wave.3.fill"
        }
    }
}
