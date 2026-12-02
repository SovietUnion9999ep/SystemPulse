import Foundation
import Darwin

/// 进程级 CPU / 内存占用（只统计当前 App 自己）
public struct ProcessSample: Equatable, Sendable {
    /// 当前进程占用的 CPU 百分比（可以超过 100%，多线程时按核累加）
    public var cpuUsage: Double
    /// 当前进程物理内存占用
    public var footprint: UInt64
    /// 线程数
    public var threadCount: Int

    public init(cpuUsage: Double = 0, footprint: UInt64 = 0, threadCount: Int = 0) {
        self.cpuUsage = cpuUsage
        self.footprint = footprint
        self.threadCount = threadCount
    }
}

/// 当前进程采样器
public final class ProcessMonitor: @unchecked Sendable {
    private var previousCPU: Double = 0
    private var previousTimestamp: Date?
    private var hasBaseline = false

    public init() {}

    /// 采样一次
    public func sample() -> ProcessSample {
        let now = Date()
        let cpuTime = ProcessMonitor.cpuTime()
        let footprint = MemoryMonitor.appFootprint()
        let threads = ProcessMonitor.threadCount()

        var usage = 0.0
        if hasBaseline, let previousTimestamp = previousTimestamp {
            let elapsed = now.timeIntervalSince(previousTimestamp)
            if elapsed > 0 {
                usage = (cpuTime - previousCPU) / elapsed
            }
        }
        previousCPU = cpuTime
        previousTimestamp = now
        hasBaseline = true

        return ProcessSample(cpuUsage: usage,
                             footprint: footprint,
                             threadCount: threads)
    }

    /// 进程累计 CPU 时间（秒）
    private static func cpuTime() -> Double {
        var info = task_basic_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_basic_info_data_t>.stride / MemoryLayout<integer_t>.stride)

        let status = withUnsafeMutablePointer(to: &info) { pointer -> kern_return_t in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { integerPointer in
                var localCount = count
                return task_info(task_self_trap(), task_flavor_t(TASK_BASIC_INFO), integerPointer, &localCount)
            }
        }
        guard status == KERN_SUCCESS else { return 0 }

        let user = Double(info.user_time.seconds) + Double(info.user_time.microseconds) / 1_000_000
        let system = Double(info.system_time.seconds) + Double(info.system_time.microseconds) / 1_000_000
        return user + system
    }

    /// 当前线程数
    private static func threadCount() -> Int {
        var threads: thread_act_array_t?
        var count = mach_msg_type_number_t(0)
        guard task_threads(task_self_trap(), &threads, &count) == KERN_SUCCESS else { return 0 }
        return Int(count)
    }
}
