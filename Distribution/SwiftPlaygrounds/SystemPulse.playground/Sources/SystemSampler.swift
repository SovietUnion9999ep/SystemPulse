import Foundation

/// 采样调度器：在一个后台队列上按固定间隔驱动三个采集器，
/// 通过 `onSample` 把整轮结果回调出去（回调线程不是主线程，UI 层需自行派发）。
public final class SystemSampler: @unchecked Sendable {
    public static let shared = SystemSampler()

    public let cpuMonitor = CPUMonitor()
    public let memoryMonitor = MemoryMonitor()
    public let gpuMonitor = GPUMonitor()
    public let processMonitor = ProcessMonitor()

    /// 采样间隔（秒）
    public var interval: TimeInterval = 1.0
    /// 每轮采样完成后的回调
    public var onSample: ((SystemSnapshot) -> Void)?

    private let queue = DispatchQueue(label: "com.systempulse.sampler", qos: .utility)
    private let lock = NSLock()
    private var timer: DispatchSourceTimer?
    private var latest = SystemSnapshot()

    public init() {}

    /// 最近一次采样结果
    public var current: SystemSnapshot {
        lock.withLock { latest }
    }

    /// 开始采样（幂等）
    public func start() {
        stop()
        let source = DispatchSource.makeTimerSource(queue: queue)
        source.schedule(deadline: .now(), repeating: interval, leeway: .milliseconds(50))
        source.setEventHandler { [weak self] in
            self?.sample()
        }
        timer = source
        source.resume()
    }

    /// 停止采样（幂等）
    public func stop() {
        timer?.cancel()
        timer = nil
    }

    /// 立即执行一次采样
    public func sample() {
        var snapshot = SystemSnapshot()
        snapshot.timestamp = Date()
        snapshot.cpu = cpuMonitor.sample()
        snapshot.memory = memoryMonitor.sample()
        snapshot.gpu = gpuMonitor.sample()
        snapshot.process = processMonitor.sample()
        snapshot.thermal = ProcessInfo.processInfo.thermalState

        lock.withLock { latest = snapshot }
        onSample?(snapshot)
    }
}
