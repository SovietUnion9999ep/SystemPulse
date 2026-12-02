import SwiftUI
import Charts

/// 历史曲线（Swift Charts，iOS 16+）
struct HistoryChart: View {
    let points: [HistoryPoint]
    let color: Color
    var height: CGFloat = 92

    var body: some View {
        if points.count >= 2 {
            Chart(points) { point in
                AreaMark(x: .value("采样序号", point.id),
                         y: .value("占用率", point.value * 100))
                    .foregroundStyle(
                        LinearGradient(colors: [color.opacity(0.35), color.opacity(0.02)],
                                       startPoint: .top,
                                       endPoint: .bottom)
                    )
                    .interpolationMethod(.catmullRom)

                LineMark(x: .value("采样序号", point.id),
                         y: .value("占用率", point.value * 100))
                    .foregroundStyle(color)
                    .lineStyle(StrokeStyle(lineWidth: 2, lineCap: .round))
                    .interpolationMethod(.catmullRom)
            }
            .chartYScale(domain: 0...100)
            .chartYAxis {
                AxisMarks(position: .leading, values: [0, 50, 100]) { value in
                    AxisGridLine()
                    AxisValueLabel {
                        if let number = value.as(Int.self) {
                            Text("\(number)%")
                                .font(.caption2)
                        }
                    }
                }
            }
            .chartXAxis(.hidden)
            .frame(height: height)
        } else {
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(Color.secondary.opacity(0.08))
                .overlay(
                    Text("正在采样…")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                )
                .frame(height: height)
        }
    }
}
