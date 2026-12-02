import Foundation
import SwiftUI
import Combine

/// 视图模型：把采样器的数据搬到主线程，并维护三条历史曲线。
///
/// 所有状态写入都发生在主线程（采样回调通过 `DispatchQueue.main.async` 派发），
/// 因此这里不需要 `@MainActor`，在任意 Xcode 版本下都能直接编译。
final class MonitorViewModel: ObservableObject, @unchecked Sendable {
    @Published var snapshot = SystemSnapshot()
    @Published var cpuHistory: [HistoryPoint] = []
    @Published var gpuHistory: [HistoryPoint] = []
    @Published var memoryHistory: [HistoryPoint] = []
    @Published var interval: Double = 1.0
    @Published var isRunning = false

    private let sampler = SystemSampler.shared
    private let maxPoints = 120
    private var pointIndex = 0

    init() {
        sampler.onSample = { [weak self] sample in
            DispatchQueue.main.async { [weak self] in
                self?.ingest(sample)
            }
        }
    }

    func start() {
        sampler.interval = interval
        sampler.start()
        isRunning = true
    }

    func stop() {
        sampler.stop()
        isRunning = false
    }

    /// 切换采样间隔，重启定时器让新间隔立即生效
    func setInterval(_ value: Double) {
        interval = value
        sampler.interval = value
        if isRunning {
            sampler.start()
        }
    }

    /// 最近一次采样时间
    var timestampText: String {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm:ss"
        return formatter.string(from: snapshot.timestamp)
    }

    private func ingest(_ sample: SystemSnapshot) {
        snapshot = sample
        let id = pointIndex
        pointIndex += 1

        if let cpu = sample.cpu {
            append(&cpuHistory, HistoryPoint(id: id, value: cpu.total))
        }
        if let memory = sample.memory {
            append(&memoryHistory, HistoryPoint(id: id, value: memory.usedFraction))
        }
        if let gpu = sample.gpu, let utilization = gpu.deviceUtilization {
            append(&gpuHistory, HistoryPoint(id: id, value: utilization))
        }
    }

    private func append(_ series: inout [HistoryPoint], _ point: HistoryPoint) {
        series.append(point)
        if series.count > maxPoints {
            series.removeFirst(series.count - maxPoints)
        }
    }
}
