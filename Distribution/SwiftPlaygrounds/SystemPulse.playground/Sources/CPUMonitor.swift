import Foundation
import Darwin

/// CPU 使用率采集器。
///
/// 原理：内核为每个核心维护 (user, system, idle, nice) 四个累积 tick 计数，
/// 相邻两次采样做差即可得到该时间窗口内的忙碌比例。
/// 数据来自 `host_processor_info(PROCESSOR_CPU_LOAD_INFO)`，是整机级口径，
/// 不受 App 沙盒限制（参考 gws/CPUUsage、lknstanley/ios-device-monitor 的做法）。
public final class CPUMonitor: @unchecked Sendable {
    /// 当前核心总数
    public private(set) var coreCount: Int = 0

    private var previousTicks: [CPUTicks] = []
    private var hasBaseline = false

    public init() {}

    /// 每个核心的 tick 快照
    struct CPUTicks {
        var user: UInt32 = 0
        var system: UInt32 = 0
        var idle: UInt32 = 0
        var nice: UInt32 = 0

        var busy: UInt64 { UInt64(user) + UInt64(system) + UInt64(nice) }
        var total: UInt64 { busy + UInt64(idle) }

        /// 相邻两次采样的差值，处理计数器回绕
        static func delta(from old: CPUTicks, to new: CPUTicks) -> CPUTicks {
            CPUTicks(user: new.user &- old.user,
                     system: new.system &- old.system,
                     idle: new.idle &- old.idle,
                     nice: new.nice &- old.nice)
        }
    }

    /// 采样一次。首次调用只建立基线，返回 nil。
    public func sample() -> CPUSample? {
        var count: mach_msg_type_number_t = 0
        var info: processor_info_array_t? = nil
        var infoCount: mach_msg_type_number_t = 0

        let status = host_processor_info(mach_host_self(),
                                        PROCESSOR_CPU_LOAD_INFO,
                                        &count,
                                        &info,
                                        &infoCount)
        guard status == KERN_SUCCESS, let info else { return nil }

        let coreTotal = Int(count)
        guard coreTotal > 0 else { return nil }

        defer {
            // 内核对 PROCESSOR_CPU_LOAD_INFO 的分配口径是「每个 CPU 一个 processor_info_t」，
            // 因此按 coreTotal * sizeof(processor_info_t) 释放最稳妥：
            //   - 不会像「infoCount * sizeof(processor_info_t)」那样多释放 14 倍；
            //   - 也不会像「infoCount * 4」那样在 infoCount 以结构体为单位时释放不足而泄漏。
            let size = vm_size_t(coreTotal) * vm_size_t(MemoryLayout<processor_info_t>.stride)
            let address = vm_address_t(UInt(bitPattern: UnsafeRawPointer(info)))
            vm_deallocate(mach_task_self(), address, size)
        }

        var ticks: [CPUTicks] = []
        ticks.reserveCapacity(coreTotal)
        for index in 0..<coreTotal {
            // cpu_ticks 是 (user, system, idle, nice) 四元组，元素为 32 位无符号计数
            let raw = info[index].cpu_ticks
            ticks.append(CPUTicks(user: UInt32(max(0, Int64(raw.0))),
                                  system: UInt32(max(0, Int64(raw.1))),
                                  idle: UInt32(max(0, Int64(raw.2))),
                                  nice: UInt32(max(0, Int64(raw.3)))))
        }
        coreCount = coreTotal

        guard hasBaseline, previousTicks.count == coreTotal else {
            previousTicks = ticks
            hasBaseline = true
            return nil
        }

        var perCore: [Double] = []
        perCore.reserveCapacity(coreTotal)

        var sumUser: UInt64 = 0
        var sumSystem: UInt64 = 0
        var sumIdle: UInt64 = 0
        var sumNice: UInt64 = 0

        for index in 0..<coreTotal {
            let diff = CPUTicks.delta(from: previousTicks[index], to: ticks[index])
            let total = diff.total
            if total > 0 {
                perCore.append(Double(diff.busy) / Double(total))
            } else {
                perCore.append(0)
            }
            sumUser += UInt64(diff.user)
            sumSystem += UInt64(diff.system)
            sumIdle += UInt64(diff.idle)
            sumNice += UInt64(diff.nice)
        }
        previousTicks = ticks

        let grandTotal = sumUser + sumSystem + sumIdle + sumNice
        guard grandTotal > 0 else { return nil }

        let totalUsage = Double(sumUser + sumSystem + sumNice) / Double(grandTotal)
        let userUsage = Double(sumUser) / Double(grandTotal)
        let systemUsage = Double(sumSystem) / Double(grandTotal)

        return CPUSample(total: totalUsage,
                         perCore: perCore,
                         user: userUsage,
                         system: systemUsage)
    }

    /// 重置基线，下一次采样重新建立差分基准
    public func reset() {
        previousTicks.removeAll()
        hasBaseline = false
    }
}
