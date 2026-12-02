import SwiftUI

/// 每核心 CPU 占用网格
struct CoreGridView: View {
    let perCore: [Double]
    var columns: Int = 4

    private var gridColumns: [GridItem] {
        Array(repeating: GridItem(.flexible(), spacing: 8), count: columns)
    }

    var body: some View {
        if perCore.isEmpty {
            Text("核心数据采集中…")
                .font(.caption)
                .foregroundStyle(.secondary)
        } else {
            LazyVGrid(columns: gridColumns, spacing: 10) {
                ForEach(Array(perCore.enumerated()), id: \.offset) { index, value in
                    VStack(spacing: 4) {
                        GeometryReader { geometry in
                            ZStack(alignment: .bottom) {
                                RoundedRectangle(cornerRadius: 4, style: .continuous)
                                    .fill(Color.secondary.opacity(0.12))
                                RoundedRectangle(cornerRadius: 4, style: .continuous)
                                    .fill(tint(for: value))
                                    .frame(height: max(2, geometry.size.height * min(max(value, 0), 1)))
                            }
                        }
                        .frame(height: 34)
                        Text("核心 \(index)")
                            .font(.system(size: 9, weight: .medium))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .minimumScaleFactor(0.7)
                    }
                }
            }
        }
    }

    private func tint(for value: Double) -> Color {
        switch value {
        case ..<0.5: return .green
        case ..<0.8: return .orange
        default: return .red
        }
    }
}
