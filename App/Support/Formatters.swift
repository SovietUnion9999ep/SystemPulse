import Foundation

/// 格式化工具
enum Formatters {
    static func bytes(_ value: UInt64) -> String {
        let formatter = ByteCountFormatter()
        formatter.countStyle = .memory
        formatter.allowedUnits = [.useKB, .useMB, .useGB, .useTB]
        return formatter.string(fromByteCount: Int64(value))
    }

    static func percent(_ value: Double) -> String {
        String(format: "%.1f%%", value * 100)
    }

    static func percentInteger(_ value: Double) -> String {
        "\(Int((value * 100).rounded()))%"
    }
}

/// 历史曲线上的一个点
struct HistoryPoint: Identifiable, Equatable {
    let id: Int
    let value: Double
}
