import Foundation
import Darwin

/// 内存采集器。
///
/// - 整机口径：`host_statistics64(HOST_VM_INFO64)` 拿到页级统计（free / active /
///   inactive / wire / compressed / speculative）。
/// - 单 App 口径：`task_info(TASK_VM_INFO)` 的 `phys_footprint`，
///   与 Xcode Memory Gauge 显示的口径一致。
///
/// 注意：XNU 的 `struct vm_statistics64` 里没有 `purgeable_count` 字段，
/// 可清除内存已经包含在 inactive 里，因此这里不单独统计。
public final class MemoryMonitor: @unchecked Sendable {
    public init() {}

    /// 采样一次整机内存 + 当前 App 占用
    public func sample() -> MemorySample? {
        var stats = vm_statistics64_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64_data_t>.stride / MemoryLayout<integer_t>.stride)

        let status = withUnsafeMutablePointer(to: &stats) { pointer -> kern_return_t in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { integerPointer in
                var localCount = count
                return host_statistics64(mach_host_self(), HOST_VM_INFO64, integerPointer, &localCount)
            }
        }
        guard status == KERN_SUCCESS else { return nil }

        let bytesPerPage = UInt64(MemoryMonitor.pageSize())

        var sample = MemorySample()
        sample.total = ProcessInfo.processInfo.physicalMemory
        sample.free = UInt64(max(0, Int64(stats.free_count))) * bytesPerPage
        sample.active = UInt64(max(0, Int64(stats.active_count))) * bytesPerPage
        sample.inactive = UInt64(max(0, Int64(stats.inactive_count))) * bytesPerPage
        sample.wired = UInt64(max(0, Int64(stats.wire_count))) * bytesPerPage
        sample.compressed = UInt64(max(0, Int64(stats.compressor_page_count))) * bytesPerPage
        sample.speculative = UInt64(max(0, Int64(stats.speculative_count))) * bytesPerPage
        sample.appFootprint = MemoryMonitor.appFootprint()

        return sample
    }

    /// 系统页大小
    static func pageSize() -> vm_size_t {
        var size: vm_size_t = 0
        host_page_size(mach_host_self(), &size)
        return size > 0 ? size : 16384
    }

    /// 当前进程的物理内存占用
    static func appFootprint() -> UInt64 {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.stride / MemoryLayout<integer_t>.stride)

        let status = withUnsafeMutablePointer(to: &info) { pointer -> kern_return_t in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { integerPointer in
                var localCount = count
                return task_info(task_self_trap(), task_flavor_t(TASK_VM_INFO), integerPointer, &localCount)
            }
        }
        guard status == KERN_SUCCESS else { return 0 }
        return info.phys_footprint
    }
}
