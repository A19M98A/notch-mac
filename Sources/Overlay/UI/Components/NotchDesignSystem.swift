import SwiftUI

// MARK: - Unified NotchPulse Design System Components

struct NotchIconCircleButton: View {
    let symbol: String
    var activeColor: Color? = nil
    var isActive: Bool = false
    var size: CGFloat = 25
    var iconSize: CGFloat = 10.5
    let action: () -> Void

    @State private var isHovered: Bool = false

    var body: some View {
        let fg: Color = isActive ? (activeColor ?? .cyan) : (isHovered ? .white : .white.opacity(0.65))
        let bg: Color = isActive
            ? (activeColor ?? .cyan).opacity(isHovered ? 0.26 : 0.18)
            : Color.white.opacity(isHovered ? 0.14 : 0.07)
        let stroke: Color = isActive
            ? (activeColor ?? .cyan).opacity(0.45)
            : Color.white.opacity(isHovered ? 0.16 : 0.06)

        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: iconSize, weight: .semibold))
                .foregroundStyle(fg)
                .frame(width: size, height: size)
                .background(Circle().fill(bg))
                .overlay(Circle().stroke(stroke, lineWidth: 1))
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            withAnimation(.easeOut(duration: 0.12)) {
                isHovered = hovering
            }
        }
    }
}

struct NotchTabPillButton: View {
    let title: String
    let symbol: String
    let isSelected: Bool
    var showBadgeDot: Bool = false
    let action: () -> Void

    @State private var isHovered: Bool = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 3.5) {
                Image(systemName: symbol)
                    .font(.system(size: 9.5, weight: .semibold))
                Text(title)
                    .font(.system(size: 10.5, weight: isSelected ? .bold : .semibold))
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
                if showBadgeDot && !isSelected {
                    Circle()
                        .fill(Color.cyan)
                        .frame(width: 4.5, height: 4.5)
                }
            }
            .padding(.horizontal, 7.5)
            .padding(.vertical, 5)
            .background(
                Capsule()
                    .fill(isSelected ? Color.white.opacity(0.18) : (isHovered ? Color.white.opacity(0.08) : Color.clear))
            )
            .overlay(
                Capsule()
                    .stroke(isSelected ? Color.white.opacity(0.16) : Color.clear, lineWidth: 1)
            )
            .foregroundStyle(isSelected ? .white : (isHovered ? .white.opacity(0.85) : .white.opacity(0.58)))
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            withAnimation(.easeOut(duration: 0.12)) {
                isHovered = hovering
            }
        }
    }
}

struct NotchEmptyStateView: View {
    let icon: String
    let title: String
    let subtitle: String
    var actionTitle: String? = nil
    var actionColor: Color = .cyan
    var action: (() -> Void)? = nil

    var body: some View {
        VStack(spacing: 6) {
            ZStack {
                Circle()
                    .fill(Color.white.opacity(0.06))
                    .frame(width: 36, height: 36)
                Image(systemName: icon)
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.48))
            }

            Text(title)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(.white.opacity(0.72))

            Text(subtitle)
                .font(.system(size: 10))
                .foregroundStyle(.white.opacity(0.42))
                .multilineTextAlignment(.center)
                .lineLimit(2)

            if let actionTitle, let action {
                Button(action: action) {
                    Text(actionTitle)
                        .font(.system(size: 10.5, weight: .bold))
                        .padding(.horizontal, 12)
                        .padding(.vertical, 5)
                        .background(Capsule().fill(actionColor.opacity(0.22)))
                        .overlay(Capsule().stroke(actionColor.opacity(0.45), lineWidth: 1))
                        .foregroundStyle(actionColor)
                }
                .buttonStyle(.plain)
                .padding(.top, 2)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(.horizontal, 20)
    }
}

struct NotchCardModifier: ViewModifier {
    var cornerRadius: CGFloat = 10
    var tint: Color = .white
    var fillOpacity: Double = 0.055
    var strokeOpacity: Double = 0.08

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        content
            .background(shape.fill(tint.opacity(fillOpacity)))
            .overlay(shape.stroke(tint.opacity(strokeOpacity), lineWidth: 1))
    }
}

extension View {
    func notchCard(
        cornerRadius: CGFloat = 10,
        tint: Color = .white,
        fillOpacity: Double = 0.055,
        strokeOpacity: Double = 0.08
    ) -> some View {
        modifier(NotchCardModifier(
            cornerRadius: cornerRadius,
            tint: tint,
            fillOpacity: fillOpacity,
            strokeOpacity: strokeOpacity
        ))
    }
}
