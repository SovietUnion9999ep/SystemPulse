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
            // 内核把整块缓冲区一次性分配，按「缓冲区里的 int 个数」释放：
            //   size = infoCount * sizeof(integer_t)
            // 这是 Apple 示例代码与 XNU 源码里的约定口径。
            let size = vm_size_t(infoCount) * vm_size_t(MemoryLayout<integer_t>.stride)
            let address = vm_address_t(UInt(bitPattern: UnsafeRawPointer(info)))
            vm_deallocate(task_self_trap(), address, size)
        }

        var ticks: [CPUTicks] = []
        ticks.reserveCapacity(coreTotal)

        // PROCESSOR_CPU_LOAD_INFO 返回的缓冲区有两种布局，Swift 侧都被类型擦除成
        // UnsafeMutablePointer<Int32>，无法从类型上区分，因此按 infoCount 判断：
        //   A) 内联布局：每个核心一段连续结构体，cpu_ticks 是其中最前面的 4 个 int
        //      （infoCount >= 核心数 * 4）
        //   B) 指针布局：数组元素是指向各核心数据的指针
        //      （infoCount 只有核心数或核心数 * 2）
        // 两种布局下「基址 + 0..3」都是 (user, system, idle, nice) 四元组。
        let inlineLayout = Int(infoCount) >= coreTotal * 4
        let flat = UnsafeMutablePointer<Int32>(OpaquePointer(info))
        let pointers = UnsafeMutablePointer<UnsafeMutablePointer<Int32>>(OpaquePointer(info))

        for index in 0..<coreTotal {
            let base = inlineLayout ? (flat + index * 4) : pointers[index]
            ticks.append(CPUTicks(user: UInt32(max(0, Int64(base[0]))),
                                  system: UInt32(max(0, Int64(base[1]))),
                                  idle: UInt32(max(0, Int64(base[2]))),
                                  nice: UInt32(max(0, Int64(base[3])))))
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
