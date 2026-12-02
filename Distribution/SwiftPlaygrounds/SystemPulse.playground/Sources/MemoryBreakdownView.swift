import SwiftUI

/// 内存占用明细
struct MemoryBreakdownView: View {
    let memory: MemorySample

    var body: some View {
        VStack(spacing: 10) {
            MetricRow(label: "已用", value: Formatters.bytes(memory.used),
                      fraction: memory.usedFraction, tint: .blue)
            MetricRow(label: "活跃", value: Formatters.bytes(memory.active),
                      fraction: ratio(memory.active), tint: .blue)
            MetricRow(label: "非活跃（可回收）", value: Formatters.bytes(memory.inactive),
                      fraction: ratio(memory.inactive), tint: .teal)
            MetricRow(label: "联动（内核）", value: Formatters.bytes(memory.wired),
                      fraction: ratio(memory.wired), tint: .purple)
            MetricRow(label: "压缩", value: Formatters.bytes(memory.compressed),
                      fraction: ratio(memory.compressed), tint: .orange)
            MetricRow(label: "空闲", value: Formatters.bytes(memory.free),
                      fraction: ratio(memory.free), tint: .green)
            MetricRow(label: "本 App 占用", value: Formatters.bytes(memory.appFootprint),
                      fraction: ratio(memory.appFootprint), tint: .pink)
        }
    }

    private func ratio(_ value: UInt64) -> Double? {
        guard memory.total > 0 else { return nil }
        return Double(value) / Double(memory.total)
    }
}
