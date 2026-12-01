import SwiftUI

struct EqualizerView: View {
    let isPlaying: Bool
    var barCount: Int = 4
    var color: Color = .green
    var maxHeight: CGFloat = 14

    var body: some View {
        if isPlaying {
            TimelineView(.periodic(from: .now, by: 0.18)) { context in
                let phase = context.date.timeIntervalSinceReferenceDate * 5.2
                HStack(alignment: .center, spacing: 2) {
                    ForEach(0..<barCount, id: \.self) { index in
                        let wave = abs(sin(phase + Double(index) * 1.15))
                        RoundedRectangle(cornerRadius: 1.5)
                            .fill(color)
                            .frame(width: 2.5, height: max(3, CGFloat(wave) * maxHeight))
                            .animation(.easeInOut(duration: 0.17), value: phase)
                    }
                }
                .frame(height: maxHeight)
            }
        } else {
            // Static bars with ZERO background timers when paused
            HStack(alignment: .center, spacing: 2) {
                ForEach(0..<barCount, id: \.self) { _ in
                    RoundedRectangle(cornerRadius: 1.5)
                        .fill(color.opacity(0.65))
                        .frame(width: 2.5, height: 3)
                }
            }
            .frame(height: maxHeight)
        }
    }
}
