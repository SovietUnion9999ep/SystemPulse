import SwiftUI

/// 环形仪表。value 为 0...1，nil 表示数据不可用。
struct RingGauge: View {
    let value: Double?
    let title: String
    let color: Color
    var lineWidth: CGFloat = 12

    private var displayText: String {
        guard let value else { return "--" }
        return Formatters.percentInteger(value)
    }

    var body: some View {
        VStack(spacing: 6) {
            ZStack {
                Circle()
                    .stroke(color.opacity(0.15), lineWidth: lineWidth)
                if let value {
                    Circle()
                        .trim(from: 0, to: max(0.002, min(value, 1)))
                        .stroke(color,
                                style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                        .animation(.easeOut(duration: 0.25), value: value)
                }
                VStack(spacing: 1) {
                    Text(displayText)
                        .font(.system(size: 20, weight: .semibold, design: .rounded))
                        .monospacedDigit()
                    Text(title)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }
            .aspectRatio(1, contentMode: .fit)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(title)
        .accessibilityValue(displayText)
    }
}
