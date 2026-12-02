//  SystemPulse —— 单文件版
//
//  由 iOS-SystemMonitor 的 App/ 与 Sources/SysMetrics/ 自动合并生成，
//  合并脚本见 Distribution/merge_single_file.ps1。
//
//  【在 iPhone 上运行（无需 Mac）】
//    1. App Store 安装「Swift Playgrounds」（需 iOS 17 或更高）
//    2. 新建一个 App 类型的 playground
//    3. 删除模板自带的 App.swift
//    4. 把本文件添加进 playground（侧栏「文件」→ 添加）
//    5. 点「运行」
//
//  【环境要求】
//    - SwiftUI + Swift Charts 需要 iOS 16+
//    - Swift Playgrounds 需要 iOS 17+
//    - GPU 利用率来自 IOKit 私有接口，Playgrounds 沙箱里可能被拦截，
//      届时界面会显示「数据源未开放」并保留 Metal 设备信息；
//      CPU / 内存 / 进程占用走的是公开 Mach API，不受影响。
//
import Foundation
import Darwin
import Metal
import SwiftUI
import Charts
import Combine
import UIKit
import Network

// ===== Sources/SysMetrics/Models.swift =====
/// 一次 CPU 采样结果。所有百分比都是 0...1 的归一化值。
public struct CPUSample: Equatable, Sendable {
    /// 整机 CPU 使用率（所有核心平均）
    public var total: Double
    /// 每个物理核心的使用率
    public var perCore: [Double]
    /// 用户态占比
    public var user: Double
    /// 内核态占比
    public var system: Double

    public init(total: Double, perCore: [Double], user: Double, system: Double) {
        self.total = total
        self.perCore = perCore
        self.user = user
        self.system = system
    }
}

/// 一次内存采样结果（单位：字节）
public struct MemorySample: Equatable, Sendable {
    /// 物理内存总量
    public var total: UInt64
    /// 完全空闲
    public var free: UInt64
    /// 活跃（正在被使用）
    public var active: UInt64
    /// 非活跃（可回收缓存）
    public var inactive: UInt64
    /// 内核联动，不可换出
    public var wired: UInt64
    /// 压缩器占用
    public var compressed: UInt64
    /// 预分配（尚未触碰）
    public var speculative: UInt64
    /// 当前 App 的物理占用（phys_footprint，与 Xcode Memory Gauge 同口径）
    public var appFootprint: UInt64

    public init(total: UInt64 = 0,
                free: UInt64 = 0,
                active: UInt64 = 0,
                inactive: UInt64 = 0,
                wired: UInt64 = 0,
                compressed: UInt64 = 0,
                speculative: UInt64 = 0,
                appFootprint: UInt64 = 0) {
        self.total = total
        self.free = free
        self.active = active
        self.inactive = inactive
        self.wired = wired
        self.compressed = compressed
        self.speculative = speculative
        self.appFootprint = appFootprint
    }

    /// 已被占用的内存：总量减去完全空闲与预分配部分
    ///
    /// 注：XNU 的 `vm_statistics64` 不单独提供 purgeable 计数，
    /// 可清除页已经计入 inactive，因此这里不重复扣除。
    public var used: UInt64 {
        let reclaimable = free + speculative
        return total > reclaimable ? total - reclaimable : 0
    }

    /// 占用率 0...1
    public var usedFraction: Double {
        guard total > 0 else { return 0 }
        return Double(used) / Double(total)
    }
}

/// GPU 指标的数据来源
public enum GPUSource: String, Equatable, Sendable {
    /// IOKit：Apple GPU 驱动的 PerformanceStatistics
    case iokitPerformanceStatistics = "IOKit PerformanceStatistics"
    /// IOReport：系统级采样通道
    case ioReport = "IOReport"
    /// 设备未开放对应数据源
    case unavailable = "数据源未开放"
}

/// 一次 GPU 采样结果
public struct GPUSample: Equatable, Sendable {
    /// GPU 整体忙碌度 0...1
    public var deviceUtilization: Double?
    /// 渲染器利用率 0...1（Intel GPU 才有）
    public var rendererUtilization: Double?
    /// 分块器利用率 0...1（Intel GPU 才有）
    public var tilerUtilization: Double?
    /// GPU 当前占用的统一内存
    public var memoryInUse: UInt64?
    /// 已分配给 GPU 的统一内存
    public var memoryAllocated: UInt64?
    /// Metal 设备名
    public var deviceName: String?
    /// Metal 建议的最大工作集（GPU 可用内存上限）
    public var recommendedMaxWorkingSet: UInt64?
    /// 当前进程通过 Metal 已分配的字节数
    public var metalAllocated: UInt64?
    /// 是否为统一内存架构
    public var hasUnifiedMemory: Bool = false
    /// 命中数据的 IOKit 服务名
    public var serviceName: String?
    /// 数据来源
    public var source: GPUSource
    /// 补充说明（例如回退原因）
    public var note: String

    public init(deviceUtilization: Double? = nil,
                rendererUtilization: Double? = nil,
                tilerUtilization: Double? = nil,
                memoryInUse: UInt64? = nil,
                memoryAllocated: UInt64? = nil,
                deviceName: String? = nil,
                recommendedMaxWorkingSet: UInt64? = nil,
                metalAllocated: UInt64? = nil,
                hasUnifiedMemory: Bool = false,
                serviceName: String? = nil,
                source: GPUSource = .unavailable,
                note: String = "") {
        self.deviceUtilization = deviceUtilization
        self.rendererUtilization = rendererUtilization
        self.tilerUtilization = tilerUtilization
        self.memoryInUse = memoryInUse
        self.memoryAllocated = memoryAllocated
        self.deviceName = deviceName
        self.recommendedMaxWorkingSet = recommendedMaxWorkingSet
        self.metalAllocated = metalAllocated
        self.hasUnifiedMemory = hasUnifiedMemory
        self.serviceName = serviceName
        self.source = source
        self.note = note
    }

    /// 是否拿到了可用的利用率数值
    public var hasUtilization: Bool { deviceUtilization != nil }
}

/// 一轮完整采样
///
/// `ProcessInfo.ThermalState` 的 Sendable 标注随 SDK 版本变化，
/// 这里用 `@unchecked` 保证在任意 Xcode 版本下都能编译。
public struct SystemSnapshot: @unchecked Sendable {
    public var timestamp: Date
    public var cpu: CPUSample?
    public var memory: MemorySample?
    public var gpu: GPUSample?
    public var process: ProcessSample?
    public var thermal: ProcessInfo.ThermalState

    public init(timestamp: Date = Date(),
                cpu: CPUSample? = nil,
                memory: MemorySample? = nil,
                gpu: GPUSample? = nil,
                process: ProcessSample? = nil,
                thermal: ProcessInfo.ThermalState = .nominal) {
        self.timestamp = timestamp
        self.cpu = cpu
        self.memory = memory
        self.gpu = gpu
        self.process = process
        self.thermal = thermal
    }
}

// ===== Sources/SysMetrics/CPUMonitor.swift =====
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

// ===== Sources/SysMetrics/MemoryMonitor.swift =====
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

// ===== Sources/SysMetrics/ProcessMonitor.swift =====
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

// ===== Sources/SysMetrics/GPUMonitor.swift =====
// MARK: - IOKit / CoreFoundation 不透明句柄

/// IOKit 的句柄类型。
///
/// 真实定义在 `<IOKit/IOKitLib.h>`（私有头，iOS 上也不保证能 import）。
/// 这里按 ABI 自行声明：IOKit 的所有句柄都是 32 位无符号整数（mach_port_t / io_object_t）。
/// 这样做的两个好处：
/// 1. 不需要 `import IOKit`，也就不会触发私有框架的自动链接；
/// 2. 不会因为某些 SDK 缺少 IOKit 头文件而编译失败。
typealias IOObjectHandle = UInt32
typealias IORegistryEntryHandle = UInt32
typealias IOIteratorHandle = UInt32

/// `CFStringEncoding` 就是 `uint32_t`，`kCFStringEncodingUTF8 == 0x08000100`。
///
/// 这里直接写字面量而不是引用 `kCFStringEncodingUTF8` 常量：
/// 该常量在不同 SDK 上的 Swift 名字并不完全一致（有的会被导入成
/// `CFStringBuiltInEncodings.UTF8.rawValue`），用字面量可以彻底避开命名差异。
private let kCFStringEncodingUTF8: UInt32 = 0x0800_0100

/// `PerformanceStatistics` 字典里的键名。
///
/// 键名来自 IOKit 注册表（`rickytan/GPUUtilization` 与 `simonw/gpuer` 读的是同一组键）。
private enum PerformanceKey {
    static let device = "Device Utilization %"
    static let gpu = "GPU Utilization %"
    static let threeD = "3D Utilization %"
    static let renderer = "Renderer Utilization %"
    static let tiler = "Tiler Utilization %"
    static let memoryInUse = "In use system memory"
    static let memoryAllocated = "Alloc system memory"

    static let all = [device, gpu, threeD, renderer, tiler, memoryInUse, memoryAllocated]
}

/// GPU 采集器。
///
/// iOS 平台没有公开的 GPU 利用率 API，业界通用做法是走 IOKit 私有接口。
/// 本实现直接对照 `rickytan/GPUUtilization`（MIT）的真实调用方式：
///
/// 1. `IOServiceGetMatchingServices` + `IOServiceNameMatching` / `IOServiceMatching`
///    找到 GPU 的 IOKit 服务（Apple Silicon 常见名字：`AGXAccelerator`、`sgx`；
///    Intel：`IntelGPU`、`IntelAccelerator`）；
/// 2. `IORegistryEntryGetParentEntry` 取到 GPU 节点的父节点；
/// 3. `IORegistryEntryCreateCFProperty(..., "PerformanceStatistics", ...)` 读出字典；
/// 4. 取 `Device Utilization %` / `Renderer Utilization %` / `Tiler Utilization %`
///    / `3D Utilization %` / `In use system memory` / `Alloc system memory`。
///
/// 所有 IOKit 与 CoreFoundation 符号都通过 `dlopen`/`dlsym` 动态解析，
/// 因此不需要链接私有框架，在拿不到数据时也只是降级，不会崩溃。
public final class GPUMonitor: @unchecked Sendable {
    public init() {}

    /// 当前设备是否存在可用的 Metal 设备。
    ///
    /// 无头虚拟机 / CI runner 上通常没有 Metal 设备，
    /// 这时 GPU 采集只会返回空值并走降级分支（不会崩溃）。
    public static var hasMetalDevice: Bool {
        MTLCreateSystemDefaultDevice() != nil
    }

    /// 采样一次 GPU 状态
    public func sample() -> GPUSample {
        var sample = GPUSample()

        if let device = MTLCreateSystemDefaultDevice() {
            sample.deviceName = device.name
            sample.recommendedMaxWorkingSet = UInt64(device.recommendedMaxWorkingSetSize)
            sample.metalAllocated = UInt64(device.currentAllocatedSize)
            sample.hasUnifiedMemory = device.hasUnifiedMemory
        }

        if let stats = IOKitGPUStatistics.read() {
            sample.source = .iokitPerformanceStatistics
            sample.deviceUtilization = stats.deviceUtilization
            sample.rendererUtilization = stats.rendererUtilization
            sample.tilerUtilization = stats.tilerUtilization
            sample.memoryInUse = stats.memoryInUse
            sample.memoryAllocated = stats.memoryAllocated
            sample.serviceName = stats.serviceName
            sample.note = "数据来源：IOKit \(stats.serviceName ?? "AGXAccelerator") / PerformanceStatistics"
        } else {
            sample.source = .unavailable
            sample.note = "当前系统未开放 GPU 利用率通道（iOS 无公开 GPU 利用率 API），已显示 Metal 设备信息"
        }

        return sample
    }
}

/// IOKit PerformanceStatistics 解析结果
struct IOKitGPUStatistics {
    var serviceName: String? = nil
    var deviceUtilization: Double? = nil
    var rendererUtilization: Double? = nil
    var tilerUtilization: Double? = nil
    var memoryInUse: UInt64? = nil
    var memoryAllocated: UInt64? = nil

    /// 候选 GPU 服务名。`sgx` / `IntelAccelerator` 来自 GPUUtilization 源码，
    /// `AGXAccelerator` / `AppleGPU` / `IOGPU` 是 Apple Silicon 设备上的常见命名。
    private static let candidateServices = [
        "sgx",
        "AGXAccelerator",
        "AppleGPU",
        "IntelGPU",
        "IntelAccelerator",
        "IOGPU"
    ]

    static func read() -> IOKitGPUStatistics? {
        guard let api = IOKitGPUAPI.shared else { return nil }

        for serviceName in candidateServices {
            for matcher in api.matchers {
                guard let matching = matcher(serviceName) else { continue }

                // 所有权要点（依据 IOKitLib.c 第 416-417 行的实现）：
                //   data = IOCFSerialize( matching, kNilOptions );
                //   CFRelease( matching );
                // 即 IOServiceGetMatchingServices 会**消费** IOServiceNameMatching
                // 返回的那份 +1 引用（头文件标注 CF_RELEASES_ARGUMENT）。
                // 因此调用方绝不能再次释放，否则就是过度释放（崩溃）。
                // 即使该调用返回错误码，字典同样已经被消费掉。
                var iterator: IOIteratorHandle = 0
                let status = api.getMatchingServices(IOKitGPUAPI.defaultMasterPort,
                                                    matching,
                                                    &iterator)
                // 迭代器一旦被创建出来就必须释放，失败路径也不能漏。
                defer { if iterator != 0 { api.release(iterator) } }
                guard status == KERN_SUCCESS else { continue }

                while true {
                    let entry = api.iteratorNext(iterator)
                    if entry == 0 { break }
                    defer { api.release(entry) }

                    // 先看自身，再看父节点（上游实现正是从父节点读到 PerformanceStatistics）
                    var payload: [String: Double]?
                    if let direct = api.performanceStatistics(of: entry), !direct.isEmpty {
                        payload = direct
                    } else {
                        let parent = "IOService".withCString { plane -> IORegistryEntryHandle in
                            var ref: IORegistryEntryHandle = 0
                            guard api.getParentEntry(entry, plane, &ref) == KERN_SUCCESS else { return 0 }
                            return ref
                        }
                        if parent != 0 {
                            defer { api.release(parent) }
                            if let inherited = api.performanceStatistics(of: parent), !inherited.isEmpty {
                                payload = inherited
                            }
                        }
                    }

                    if let payload {
                        var result = IOKitGPUStatistics(serviceName: serviceName)
                        result.deviceUtilization = normalized(payload[PerformanceKey.device])
                            ?? normalized(payload[PerformanceKey.gpu])
                            ?? normalized(payload[PerformanceKey.threeD])
                        result.rendererUtilization = normalized(payload[PerformanceKey.renderer])
                        result.tilerUtilization = normalized(payload[PerformanceKey.tiler])
                        result.memoryInUse = payload[PerformanceKey.memoryInUse].flatMap { byteCount($0) }
                        result.memoryAllocated = payload[PerformanceKey.memoryAllocated].flatMap { byteCount($0) }

                        if result.deviceUtilization != nil
                            || result.rendererUtilization != nil
                            || result.memoryInUse != nil {
                            return result
                        }
                    }
                }
            }
        }
        return nil
    }

    /// PerformanceStatistics 里的百分比是 0...100，统一折算成 0...1
    private static func normalized(_ value: Double?) -> Double? {
        guard let value, value.isFinite else { return nil }
        return min(max(value / 100.0, 0), 1)
    }

    /// 字节数：过滤掉非法值（NaN / 负数），避免 UInt64 转换时崩溃
    private static func byteCount(_ value: Double) -> UInt64? {
        guard value.isFinite, value > 0 else { return nil }
        return UInt64(value)
    }
}

/// IOKit / CoreFoundation 动态符号封装（dlopen + dlsym，不链接私有框架）。
///
/// 所有 `@convention(c)` 函数指针的签名里**只出现裸指针和定长整数**，
/// 不会出现 `CFString` / `CFDictionary` / `CFAllocator` 这类 Swift 的 CF 类型。
/// 原因有三：
/// 1. Swift 的 CF 类型不是 C 可表示类型，写进 `@convention(c)` 会直接编译失败
///    （*"function types cannot have @convention(c) with non-representable parameter"*）；
/// 2. `CFAllocatorRef` 在 Darwin 上其实是 `OpaquePointer`，
///    `Unmanaged.passUnretained(allocator)` 对它不成立；反过来传 `NULL` 才是对的
///    ——CF 的 Create 系列函数允许 NULL 分配器，等价于 `kCFAllocatorDefault`
///    （`IOCFUnserialize` 会把它透传给 `CFDictionaryCreateMutable` 等）；
/// 3. `kCFStringEncodingUTF8` 在不同 SDK 上的 Swift 名字不一致，
///    用字面量 `0x08000100` 最稳。
final class IOKitGPUAPI: @unchecked Sendable {
    // MARK: C 函数签名

    /// `CFMutableDictionaryRef IOServiceNameMatching(const char *)`
    /// `CFMutableDictionaryRef IOServiceMatching(const char *)`
    ///
    /// 返回 +1 的匹配字典（Create Rule），随后会被 `IOServiceGetMatchingServices` 消费。
    typealias ServiceMatchingFn = @convention(c) (UnsafePointer<CChar>) -> UnsafeRawPointer?

    /// `kern_return_t IOServiceGetMatchingServices(mach_port_t, CFDictionaryRef, io_iterator_t *)`
    ///
    /// 第 2 个参数会被函数**消费**（`CF_RELEASES_ARGUMENT`），调用后不可再 CFRelease。
    typealias GetMatchingServicesFn = @convention(c) (mach_port_t, UnsafeRawPointer?, UnsafeMutablePointer<IOIteratorHandle>) -> kern_return_t

    /// `io_registry_entry_t IOIteratorNext(io_iterator_t)`
    typealias IteratorNextFn = @convention(c) (IOIteratorHandle) -> IORegistryEntryHandle

    /// `kern_return_t IORegistryEntryGetParentEntry(io_registry_entry_t, const char *, io_registry_entry_t *)`
    typealias GetParentEntryFn = @convention(c) (IORegistryEntryHandle, UnsafePointer<CChar>, UnsafeMutablePointer<IORegistryEntryHandle>) -> kern_return_t

    /// `CFTypeRef IORegistryEntryCreateCFProperty(io_registry_entry_t, CFStringRef, CFAllocatorRef, IOOptionBits)`
    ///
    /// 两个容易踩的坑：
    /// 1. 第 4 个参数是 `IOOptionBits`（UInt32），**不是指针**（官方实现里它是 `options __unused`）；
    /// 2. 返回值遵循 **Create Rule**（+1），调用方必须 `CFRelease`。
    typealias CreateCFPropertyFn = @convention(c) (IORegistryEntryHandle, UnsafeRawPointer?, UnsafeRawPointer?, UInt32) -> UnsafeRawPointer?

    /// `kern_return_t IOObjectRelease(io_object_t)`
    typealias ReleaseFn = @convention(c) (IOObjectHandle) -> kern_return_t

    /// `CFStringRef CFStringCreateWithCString(CFAllocatorRef, const char *, CFStringEncoding)`
    typealias CFStringCreateFn = @convention(c) (UnsafeRawPointer?, UnsafePointer<CChar>, UInt32) -> UnsafeRawPointer?

    /// `void CFRelease(CFTypeRef)`
    typealias CFReleaseFn = @convention(c) (UnsafeRawPointer?) -> Void

    /// `CFTypeID CFGetTypeID(CFTypeRef)`
    typealias CFGetTypeIDFn = @convention(c) (UnsafeRawPointer?) -> UInt

    /// `CFTypeID CFDictionaryGetTypeID(void)`
    typealias CFDictionaryGetTypeIDFn = @convention(c) () -> UInt

    /// `CFIndex CFDictionaryGetCount(CFDictionaryRef)`
    typealias CFDictionaryGetCountFn = @convention(c) (UnsafeRawPointer?) -> Int

    /// `void CFDictionaryGetKeysAndValues(CFDictionaryRef, const void **keys, const void **values)`
    typealias CFDictionaryGetKeysAndValuesFn = @convention(c) (UnsafeRawPointer?, UnsafeMutablePointer<UnsafeRawPointer?>?, UnsafeMutablePointer<UnsafeRawPointer?>?) -> Void

    /// `const char *CFStringGetCStringPtr(CFStringRef, CFStringEncoding)`
    typealias CFStringGetCStringPtrFn = @convention(c) (UnsafeRawPointer?, UInt32) -> UnsafePointer<CChar>?

    /// `CFNumberType CFNumberGetType(CFNumberRef)`
    typealias CFNumberGetTypeFn = @convention(c) (UnsafeRawPointer?) -> Int

    /// `Boolean CFNumberGetValue(CFNumberRef, CFNumberType, void *)`
    typealias CFNumberGetValueFn = @convention(c) (UnsafeRawPointer?, Int, UnsafeMutableRawPointer?) -> UInt8

    // MARK: 符号

    static let shared = IOKitGPUAPI()

    /// 传给 `IOServiceGetMatchingServices` 的 master port。
    ///
    /// 0（即 `MACH_PORT_NULL`）是正确的：IOKitLib.c 内部会执行
    /// `if (MACH_PORT_NULL == _masterPort) masterPort = __IOGetDefaultMasterPort();`，
    /// 也就是 0 表示「使用默认 master port」。
    /// 不去 dlsym `kIOMainPortDefault` 是因为它在各系统上的存在形式并不一致。
    static let defaultMasterPort: mach_port_t = 0

    /// 两种匹配方式：按名字精确匹配 + 按类名匹配
    let matchers: [(String) -> UnsafeRawPointer?]
    let getMatchingServices: GetMatchingServicesFn
    let iteratorNext: IteratorNextFn
    let getParentEntry: GetParentEntryFn
    let createCFProperty: CreateCFPropertyFn
    let release: ReleaseFn

    let cfStringCreateWithCString: CFStringCreateFn?
    let cfRelease: CFReleaseFn?
    let cfGetTypeID: CFGetTypeIDFn?
    let cfDictionaryGetTypeID: CFDictionaryGetTypeIDFn?
    let cfDictionaryGetCount: CFDictionaryGetCountFn?
    let cfDictionaryGetKeysAndValues: CFDictionaryGetKeysAndValuesFn?
    let cfStringGetCStringPtr: CFStringGetCStringPtrFn?
    let cfNumberGetType: CFNumberGetTypeFn?
    let cfNumberGetValue: CFNumberGetValueFn?

    private init?() {
        // IOKit 在 iOS / macOS 上都存在，只是符号不在公开头文件里；
        // 这里用 dlopen 打开，不产生链接期依赖。
        // 注意：路径是 String 变量，必须显式 withCString，Swift 不会自动转换。
        guard let iokit = Self.openFirst([
            "/System/Library/Frameworks/IOKit.framework/IOKit",
            "/System/Library/PrivateFrameworks/IOKit.framework/IOKit"
        ]) else { return nil }

        // CoreFoundation 是公开框架，同样用 dlsym 动态解析，
        // 这样整个文件不需要 import 任何 CF 模块，也就不会碰到
        // CFAllocator / CFString / CFNumber 在不同 SDK 上的 Swift 命名差异。
        let coreFoundation = Self.openFirst([
            "/System/Library/Frameworks/CoreFoundation.framework/CoreFoundation"
        ])

        func symbol<T>(_ name: String, in handle: UnsafeMutableRawPointer, as type: T.Type) -> T? {
            // 同样需要 withCString：dlsym 接收 const char *
            guard let pointer = name.withCString({ dlsym(handle, $0) }) else { return nil }
            return unsafeBitCast(pointer, to: type)
        }

        guard
            let nameMatching = symbol("IOServiceNameMatching", in: iokit, as: ServiceMatchingFn.self),
            let classMatching = symbol("IOServiceMatching", in: iokit, as: ServiceMatchingFn.self),
            let getMatching = symbol("IOServiceGetMatchingServices", in: iokit, as: GetMatchingServicesFn.self),
            let next = symbol("IOIteratorNext", in: iokit, as: IteratorNextFn.self),
            let parent = symbol("IORegistryEntryGetParentEntry", in: iokit, as: GetParentEntryFn.self),
            let createProperty = symbol("IORegistryEntryCreateCFProperty", in: iokit, as: CreateCFPropertyFn.self),
            let releaseFn = symbol("IOObjectRelease", in: iokit, as: ReleaseFn.self)
        else {
            return nil
        }

        matchers = [
            { name in name.withCString { nameMatching($0) } },
            { name in name.withCString { classMatching($0) } }
        ]
        getMatchingServices = getMatching
        iteratorNext = next
        getParentEntry = parent
        createCFProperty = createProperty
        release = releaseFn

        if let coreFoundation {
            cfStringCreateWithCString = symbol("CFStringCreateWithCString", in: coreFoundation, as: CFStringCreateFn.self)
            cfRelease = symbol("CFRelease", in: coreFoundation, as: CFReleaseFn.self)
            cfGetTypeID = symbol("CFGetTypeID", in: coreFoundation, as: CFGetTypeIDFn.self)
            cfDictionaryGetTypeID = symbol("CFDictionaryGetTypeID", in: coreFoundation, as: CFDictionaryGetTypeIDFn.self)
            cfDictionaryGetCount = symbol("CFDictionaryGetCount", in: coreFoundation, as: CFDictionaryGetCountFn.self)
            cfDictionaryGetKeysAndValues = symbol("CFDictionaryGetKeysAndValues", in: coreFoundation, as: CFDictionaryGetKeysAndValuesFn.self)
            cfStringGetCStringPtr = symbol("CFStringGetCStringPtr", in: coreFoundation, as: CFStringGetCStringPtrFn.self)
            cfNumberGetType = symbol("CFNumberGetType", in: coreFoundation, as: CFNumberGetTypeFn.self)
            cfNumberGetValue = symbol("CFNumberGetValue", in: coreFoundation, as: CFNumberGetValueFn.self)
        } else {
            cfStringCreateWithCString = nil
            cfRelease = nil
            cfGetTypeID = nil
            cfDictionaryGetTypeID = nil
            cfDictionaryGetCount = nil
            cfDictionaryGetKeysAndValues = nil
            cfStringGetCStringPtr = nil
            cfNumberGetType = nil
            cfNumberGetValue = nil
        }
    }

    /// 依次尝试若干条路径，返回第一个能 dlopen 成功的句柄
    private static func openFirst(_ paths: [String]) -> UnsafeMutableRawPointer? {
        for path in paths {
            let handle = path.withCString { dlopen($0, RTLD_LAZY) }
            if let handle { return handle }
        }
        return nil
    }

    /// 读取某个 IOKit 节点的 PerformanceStatistics 字典（只取数值部分）
    ///
    /// 实现细节（都来自 IOKit/CF 一手源码）：
    /// - `IORegistryEntryCreateCFProperty` 内部走 `IOCFUnserialize`，
    ///   解析出的字典由 `CFDictionaryCreateMutable(allocator, 0, 0, ...)` 创建，
    ///   **key 回调为 NULL**，所以按「新建 CFString 去查键」并不能保证命中；
    ///   这里改为枚举全部键值对、逐个按字符串比对，行为与 key 相等性无关。
    /// - `IOCFUnserialize` 的 `buildNumber` 只会产出 `kCFNumberSInt32Type`
    ///   与 `kCFNumberSInt64Type` 两种 CFNumber，这里仍按 `CFNumberGetType`
    ///   做了完整分派，兼容其它类型。
    /// - 键是 `CFStringCreateWithCString(..., kCFStringEncodingUTF8)` 建的，
    ///   内部编码即 UTF-8，所以 `CFStringGetCStringPtr(..., UTF8)` 可直接拿到 C 串。
    func performanceStatistics(of entry: IORegistryEntryHandle) -> [String: Double]? {
        guard let createString = cfStringCreateWithCString,
              let releaseObject = cfRelease,
              let getTypeID = cfGetTypeID,
              let dictionaryTypeID = cfDictionaryGetTypeID,
              let getCount = cfDictionaryGetCount,
              let getKeysAndValues = cfDictionaryGetKeysAndValues,
              let getCStringPtr = cfStringGetCStringPtr else { return nil }

        // 属性名要作为 CFString 传入：IORegistryEntryCreateCFProperty 内部会把它
        // 转成 C 串去注册表里查同名属性（"PerformanceStatistics"）。
        guard let key = "PerformanceStatistics".withCString({ createString(nil, $0, kCFStringEncodingUTF8) }) else {
            return nil
        }
        // CFStringCreateWithCString 遵循 Create Rule：+1 由我们负责释放。
        defer { releaseObject(key) }

        // Create Rule：IORegistryEntryCreateCFProperty 返回 +1 的 CF 对象，调用方负责释放。
        // 第 4 个参数是 IOOptionBits（UInt32），官方实现里标注为 __unused，传 0 即可。
        // 分配器传 NULL：CF 的 Create 系列允许 NULL，等价于 kCFAllocatorDefault。
        guard let dictionary = createCFProperty(entry, key, nil, 0) else { return nil }
        defer { releaseObject(dictionary) }

        // 确认拿到的确实是字典，避免对别的 CF 类型调用字典 API。
        guard getTypeID(dictionary) == dictionaryTypeID() else { return nil }

        let count = getCount(dictionary)
        guard count > 0 else { return nil }

        let keys = UnsafeMutablePointer<UnsafeRawPointer?>.allocate(capacity: count)
        let values = UnsafeMutablePointer<UnsafeRawPointer?>.allocate(capacity: count)
        defer {
            keys.deallocate()
            values.deallocate()
        }
        keys.initialize(repeating: nil, count: count)
        values.initialize(repeating: nil, count: count)
        // Get Rule：这里的键值对是借用的，不做释放。
        getKeysAndValues(dictionary, keys, values)

        var result: [String: Double] = [:]
        for index in 0..<count {
            guard let keyRef = keys[index],
                  let valueRef = values[index],
                  let keyCString = getCStringPtr(keyRef, kCFStringEncodingUTF8) else { continue }

            // 键名比对：C 串直接 strcmp，避免再构造一个 CFString 去查字典。
            var matched: String?
            for candidate in PerformanceKey.all {
                if candidate.withCString({ strcmp(keyCString, $0) == 0 }) {
                    matched = candidate
                    break
                }
            }
            guard let name = matched,
                  let value = numberValue(valueRef) else { continue }
            result[name] = value
        }
        return result.isEmpty ? nil : result
    }

    /// 把 CFNumber 读成 Double。
    ///
    /// `CFNumberGetType` 的取值来自 `CFNumberType` 枚举：
    /// 1=SInt8 2=SInt16 3=SInt32 4=SInt64 5=Float32 6=Float64
    /// 7=Char 8=Short 9=Int 10=Long 11=LongLong 12=Float 13=Double
    /// 14=CFIndex 15=NSInteger 16=CGFloat
    ///
    /// `CFNumberGetValue` 会按请求的类型写入对应宽度的原始字节，
    /// 所以这里按类型选择等宽的 Swift 变量来接，避免读到脏字节。
    private func numberValue(_ number: UnsafeRawPointer) -> Double? {
        guard let getType = cfNumberGetType, let getValue = cfNumberGetValue else { return nil }

        let type = getType(number)
        switch type {
        case 1, 7:                                  // SInt8, Char
            var value: Int8 = 0
            let ok = withUnsafeMutablePointer(to: &value) { getValue(number, type, UnsafeMutableRawPointer($0)) }
            return ok != 0 ? Double(value) : nil
        case 2, 8:                                  // SInt16, Short
            var value: Int16 = 0
            let ok = withUnsafeMutablePointer(to: &value) { getValue(number, type, UnsafeMutableRawPointer($0)) }
            return ok != 0 ? Double(value) : nil
        case 3, 9:                                  // SInt32, Int
            var value: Int32 = 0
            let ok = withUnsafeMutablePointer(to: &value) { getValue(number, type, UnsafeMutableRawPointer($0)) }
            return ok != 0 ? Double(value) : nil
        case 4, 10, 11, 14, 15:                     // SInt64, Long, LongLong, CFIndex, NSInteger
            var value: Int64 = 0
            let ok = withUnsafeMutablePointer(to: &value) { getValue(number, type, UnsafeMutableRawPointer($0)) }
            return ok != 0 ? Double(value) : nil
        case 5, 12:                                 // Float32, Float
            var value: Float = 0
            let ok = withUnsafeMutablePointer(to: &value) { getValue(number, type, UnsafeMutableRawPointer($0)) }
            return ok != 0 ? Double(value) : nil
        case 6, 13, 16:                             // Float64, Double, CGFloat
            var value: Double = 0
            let ok = withUnsafeMutablePointer(to: &value) { getValue(number, type, UnsafeMutableRawPointer($0)) }
            return ok != 0 ? value : nil
        default:
            return nil
        }
    }
}

// ===== Sources/SysMetrics/DeviceInfo.swift =====
/// 设备静态信息（sysctl 读取）
public struct DeviceInfo: Equatable, Sendable {
    /// 机型标识，例如 iPhone16,2
    public var model: String = ""
    /// CPU 品牌
    public var cpuBrand: String = ""
    /// 逻辑核心数
    public var logicalCores: Int = 0
    /// 物理内存字节数
    public var physicalMemory: UInt64 = 0
    /// 系统版本
    public var osVersion: String = ""

    public init() {}

    /// 一次性读取全部设备信息
    public static func read() -> DeviceInfo {
        var info = DeviceInfo()
        info.model = sysctlString("hw.machine") ?? ProcessInfo.processInfo.utsnameMachine
        info.cpuBrand = sysctlString("machdep.cpu.brand_string") ?? "Apple Silicon"
        info.logicalCores = Int(sysctlInt("hw.ncpu") ?? 0)
        info.physicalMemory = UInt64(sysctlInt("hw.memsize") ?? 0)
        info.osVersion = ProcessInfo.processInfo.operatingSystemVersionString
        return info
    }

    private static func sysctlString(_ name: String) -> String? {
        var size = 0
        guard sysctlbyname(name, nil, &size, nil, 0) == 0, size > 0 else { return nil }
        var buffer = [CChar](repeating: 0, count: size)
        guard sysctlbyname(name, &buffer, &size, nil, 0) == 0 else { return nil }
        return String(cString: buffer)
    }

    private static func sysctlInt(_ name: String) -> Int64? {
        var value: Int64 = 0
        var size = MemoryLayout<Int64>.size
        guard sysctlbyname(name, &value, &size, nil, 0) == 0 else { return nil }
        return value
    }
}

extension ProcessInfo {
    /// utsname 的 machine 字段
    var utsnameMachine: String {
        var systemInfo = utsname()
        uname(&systemInfo)
        return withUnsafeBytes(of: &systemInfo.machine) { raw in
            let bytes = raw.prefix { $0 != 0 }
            return String(decoding: bytes, as: UTF8.self)
        }
    }
}

// ===== Sources/SysMetrics/SystemSampler.swift =====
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
    /// 采样锁：定时器、HTTP 接口、URL scheme 都可能同时触发采样，
    /// 采集器内部有差分基线等可变状态，必须串行化，否则会读到错乱的增量。
    private let sampleLock = NSLock()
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
        // 采样本体加锁串行；回调放到锁外，避免回调里再次触发采样造成自锁。
        let snapshot = sampleLock.withLock { () -> SystemSnapshot in
            var snapshot = SystemSnapshot()
            snapshot.timestamp = Date()
            snapshot.cpu = cpuMonitor.sample()
            snapshot.memory = memoryMonitor.sample()
            snapshot.gpu = gpuMonitor.sample()
            snapshot.process = processMonitor.sample()
            snapshot.thermal = ProcessInfo.processInfo.thermalState

            lock.withLock { latest = snapshot }
            return snapshot
        }
        onSample?(snapshot)
    }
}

// ===== App/Support/Formatters.swift =====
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

// ===== App/Components/RingGauge.swift =====
/// 环形仪表。value 为 0...1，nil 表示数据不可用。
struct RingGauge: View {
    let value: Double?
    let title: String
    let color: Color
    var lineWidth: CGFloat = 12

    private var displayText: String {
        guard let value else { return "--" }
        return Formatters.percentInteger(value)
    }

    var body: some View {
        VStack(spacing: 6) {
            ZStack {
                Circle()
                    .stroke(color.opacity(0.15), lineWidth: lineWidth)
                if let value {
                    Circle()
                        .trim(from: 0, to: max(0.002, min(value, 1)))
                        .stroke(color,
                                style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                        .animation(.easeOut(duration: 0.25), value: value)
                }
                VStack(spacing: 1) {
                    Text(displayText)
                        .font(.system(size: 20, weight: .semibold, design: .rounded))
                        .monospacedDigit()
                    Text(title)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }
            .aspectRatio(1, contentMode: .fit)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(title)
        .accessibilityValue(displayText)
    }
}

// ===== App/Components/MetricCard.swift =====
/// 通用卡片容器
struct MetricCard<Content: View>: View {
    let title: String
    var subtitle: String?
    private let content: Content

    init(title: String, subtitle: String? = nil, @ViewBuilder content: () -> Content) {
        self.title = title
        self.subtitle = subtitle
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline) {
                Text(title)
                    .font(.headline)
                if let subtitle {
                    Text(subtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
            }
            content
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(uiColor: .secondarySystemGroupedBackground),
                    in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }
}

/// 带进度条的键值行
struct MetricRow: View {
    let label: String
    let value: String
    var fraction: Double?
    var tint: Color = .accentColor

    var body: some View {
        VStack(spacing: 5) {
            HStack {
                Text(label)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                Spacer()
                Text(value)
                    .font(.subheadline.monospacedDigit())
            }
            if let fraction {
                GeometryReader { geometry in
                    ZStack(alignment: .leading) {
                        Capsule()
                            .fill(Color.secondary.opacity(0.15))
                        Capsule()
                            .fill(tint)
                            .frame(width: max(0, min(fraction, 1)) * geometry.size.width)
                    }
                }
                .frame(height: 5)
            }
        }
    }
}

// ===== App/Components/HistoryChart.swift =====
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

// ===== App/Components/CoreGridView.swift =====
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

// ===== App/Components/MemoryBreakdownView.swift =====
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

// ===== App/MonitorViewModel.swift =====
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

// ===== App/DashboardView.swift =====
/// 主界面：三个核心指标卡片 + 历史曲线 + 明细。
struct DashboardView: View {
    @StateObject private var viewModel = MonitorViewModel()
    @State private var deviceInfo = DeviceInfo.read()
    @ObservedObject private var server = MetricsServer.shared

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 16) {
                    summaryCard
                    cpuCard
                    gpuCard
                    memoryCard
                    deviceCard
                    footer
                }
                .padding(16)
            }
            .background(Color(uiColor: .systemGroupedBackground))
            .navigationTitle("SystemPulse")
            .navigationBarTitleDisplayMode(.inline)
            .onAppear {
                UIApplication.shared.isIdleTimerDisabled = true
                viewModel.start()
            }
            .onDisappear {
                viewModel.stop()
            }
        }
    }

    // MARK: - 概览

    private var summaryCard: some View {
        MetricCard(title: "实时概览", subtitle: viewModel.timestampText) {
            HStack(spacing: 8) {
                RingGauge(value: viewModel.snapshot.cpu?.total,
                          title: "CPU",
                          color: .orange)
                RingGauge(value: viewModel.snapshot.gpu?.deviceUtilization,
                          title: "GPU",
                          color: .purple)
                RingGauge(value: viewModel.snapshot.memory?.usedFraction,
                          title: "内存",
                          color: .blue)
            }

            Picker("刷新间隔", selection: Binding(
                get: { viewModel.interval },
                set: { viewModel.setInterval($0) }
            )) {
                Text("0.5 秒").tag(0.5)
                Text("1 秒").tag(1.0)
                Text("2 秒").tag(2.0)
                Text("5 秒").tag(5.0)
            }
            .pickerStyle(.segmented)
        }
    }

    // MARK: - CPU

    private var cpuCard: some View {
        MetricCard(title: "CPU", subtitle: "整机口径 · \(deviceInfo.logicalCores) 核") {
            if let cpu = viewModel.snapshot.cpu {
                VStack(spacing: 10) {
                    MetricRow(label: "总占用", value: Formatters.percent(cpu.total),
                              fraction: cpu.total, tint: .orange)
                    MetricRow(label: "用户态", value: Formatters.percent(cpu.user),
                              fraction: cpu.user, tint: .green)
                    MetricRow(label: "内核态", value: Formatters.percent(cpu.system),
                              fraction: cpu.system, tint: .red)

                    Divider()

                    Text("每核心占用")
                        .font(.subheadline)
                        .frame(maxWidth: .infinity, alignment: .leading)

                    CoreGridView(perCore: cpu.perCore,
                                 columns: deviceInfo.logicalCores > 6 ? 4 : 2)

                    Divider()

                    HistoryChart(points: viewModel.cpuHistory, color: .orange)
                }
            } else {
                Text("首次采样建立基线中…")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    // MARK: - GPU

    private var gpuCard: some View {
        MetricCard(title: "GPU", subtitle: viewModel.snapshot.gpu?.source.rawValue ?? "—") {
            VStack(spacing: 10) {
                if let gpu = viewModel.snapshot.gpu {
                    if gpu.hasUtilization {
                        RingGauge(value: gpu.deviceUtilization,
                                  title: "GPU 利用率",
                                  color: .purple)
                            .frame(maxWidth: 140)
                            .frame(maxWidth: .infinity)

                        if let renderer = gpu.rendererUtilization {
                            MetricRow(label: "渲染器", value: Formatters.percent(renderer),
                                      fraction: renderer, tint: .purple)
                        }
                        if let tiler = gpu.tilerUtilization {
                            MetricRow(label: "分块器", value: Formatters.percent(tiler),
                                      fraction: tiler, tint: .teal)
                        }
                    } else {
                        Text("GPU 利用率暂不可用")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }

                    if let inUse = gpu.memoryInUse {
                        MetricRow(label: "GPU 占用显存",
                                  value: Formatters.bytes(inUse),
                                  fraction: fraction(of: inUse, in: gpu.memoryAllocated ?? gpu.recommendedMaxWorkingSet),
                                  tint: .purple)
                    }
                    if let allocated = gpu.memoryAllocated {
                        MetricRow(label: "GPU 已分配显存", value: Formatters.bytes(allocated),
                                  fraction: fraction(of: allocated, in: gpu.recommendedMaxWorkingSet),
                                  tint: .indigo)
                    }
                    if let maxSet = gpu.recommendedMaxWorkingSet {
                        MetricRow(label: "Metal 建议工作集上限", value: Formatters.bytes(maxSet),
                                  tint: .gray)
                    }
                    if let metal = gpu.metalAllocated, metal > 0 {
                        MetricRow(label: "本 App Metal 已分配", value: Formatters.bytes(metal),
                                  tint: .gray)
                    }
                    if let name = gpu.deviceName {
                        MetricRow(label: "Metal 设备", value: name, tint: .gray)
                    }
                    if gpu.hasUnifiedMemory {
                        MetricRow(label: "内存架构", value: "统一内存 (Unified)", tint: .gray)
                    }

                    if !gpu.note.isEmpty {
                        Text(gpu.note)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }

                    HistoryChart(points: viewModel.gpuHistory, color: .purple)
                }
            }
        }
    }

    // MARK: - 内存

    private var memoryCard: some View {
        MetricCard(title: "内存", subtitle: "整机口径") {
            if let memory = viewModel.snapshot.memory {
                VStack(spacing: 10) {
                    MetricRow(label: "已用 / 总量",
                              value: "\(Formatters.bytes(memory.used)) / \(Formatters.bytes(memory.total))",
                              fraction: memory.usedFraction,
                              tint: .blue)

                    Divider()

                    MemoryBreakdownView(memory: memory)

                    Divider()

                    HistoryChart(points: viewModel.memoryHistory, color: .blue)
                }
            }
        }
    }

    // MARK: - 设备 / 本 App

    private var deviceCard: some View {
        MetricCard(title: "设备与本 App", subtitle: thermalText) {
            VStack(spacing: 10) {
                MetricRow(label: "机型", value: deviceInfo.model, tint: .gray)
                MetricRow(label: "处理器", value: deviceInfo.cpuBrand, tint: .gray)
                MetricRow(label: "物理内存", value: Formatters.bytes(deviceInfo.physicalMemory), tint: .gray)
                MetricRow(label: "系统版本", value: deviceInfo.osVersion, tint: .gray)

                if let process = viewModel.snapshot.process {
                    Divider()
                    MetricRow(label: "本 App CPU",
                              value: Formatters.percent(process.cpuUsage),
                              fraction: min(process.cpuUsage, 1),
                              tint: .green)
                    MetricRow(label: "本 App 内存占用",
                              value: Formatters.bytes(process.footprint),
                              tint: .pink)
                    MetricRow(label: "线程数", value: "\(process.threadCount)", tint: .gray)
                }

                Divider()
                MetricRow(label: "本地指标接口",
                          value: server.isRunning ? "\(server.metricsURL)" : "未启动",
                          tint: server.isRunning ? .blue : .gray)
                MetricRow(label: "Agent 用法",
                          value: "curl -s \(server.metricsURL)",
                          tint: .gray)
            }
        }
    }

    private var footer: some View {
        VStack(spacing: 6) {
            Text("CPU / 内存来自 Mach 内核接口（整机口径）；GPU 利用率来自 IOKit 私有接口，部分系统版本可能不开放，界面会自动降级为 Metal 设备信息。")
                .font(.caption2)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            Text("开源参考：rickytan/GPUUtilization · simonw/gpuer · lknstanley/ios-device-monitor")
                .font(.caption2)
                .foregroundStyle(.tertiary)
                .multilineTextAlignment(.center)
        }
        .padding(.horizontal, 8)
    }

    // MARK: - 辅助

    private var thermalText: String {
        switch viewModel.snapshot.thermal {
        case .nominal: return "温度状态：正常"
        case .fair: return "温度状态：轻微发热"
        case .serious: return "温度状态：过热"
        case .critical: return "温度状态：严重过热"
        @unknown default: return "温度状态：未知"
        }
    }

    private func fraction(of value: UInt64, in total: UInt64?) -> Double? {
        guard let total, total > 0 else { return nil }
        return min(Double(value) / Double(total), 1)
    }
}

// ===== App/MetricsServer.swift =====
/// 本地指标接口。
///
/// 面向手机上的端侧 Agent——Open Minis 这类「在手机里跑 Alpine/Shell 沙盒、
/// 用命令行驱动整机」的 Agent，快捷指令、自动化脚本同理：
/// 只要一行 `curl` 就能读到这台设备的实时性能。
///
/// 只监听 `127.0.0.1`，不对局域网暴露，因此也不会触发「本地网络」权限弹窗。
///
/// ```sh
/// curl -s http://127.0.0.1:8787/metrics     # JSON
/// curl -s http://127.0.0.1:8787/summary    # 一行中文摘要
/// curl -s http://127.0.0.1:8787/health     # 存活探测
/// ```
final class MetricsServer: ObservableObject {
    static let shared = MetricsServer()

    /// 默认端口；被占用时自动退到随机端口，实际端口看 `port`。
    static let defaultPort: UInt16 = 8787

    @Published private(set) var port: UInt16 = 0
    @Published private(set) var isRunning: Bool = false

    private let queue = DispatchQueue(label: "com.systempulse.metrics", qos: .utility)
    private var listener: NWListener?

    var baseURL: String { "http://127.0.0.1:\(port)" }
    var metricsURL: String { "\(baseURL)/metrics" }

    private init() {}

    // MARK: - 生命周期

    func start() {
        if Thread.isMainThread {
            startOnMain()
        } else {
            DispatchQueue.main.async { [weak self] in self?.startOnMain() }
        }
    }

    func stop() {
        let work = { [weak self] in
            guard let self else { return }
            self.listener?.cancel()
            self.listener = nil
            self.port = 0
            self.isRunning = false
        }
        if Thread.isMainThread {
            work()
        } else {
            DispatchQueue.main.async(execute: work)
        }
    }

    private func startOnMain() {
        guard listener == nil else { return }
        guard let newListener = makeListener(port: MetricsServer.defaultPort) else { return }
        install(newListener, preferredPort: MetricsServer.defaultPort)
    }

    /// 装上监听器。
    ///
    /// `preferredPort` 非空表示这是「指定端口」那一轮：`NWListener` 端口被占用时
    /// 是**异步失败**（不会抛异常），所以要在失败回调里退到随机端口重来一次。
    private func install(_ newListener: NWListener, preferredPort: UInt16?) {
        listener = newListener
        newListener.stateUpdateHandler = { [weak self] state in
            guard let self else { return }
            switch state {
            case .ready:
                let actual = newListener.port?.rawValue ?? 0
                DispatchQueue.main.async {
                    self.port = actual
                    self.isRunning = true
                }
            case .failed:
                DispatchQueue.main.async { self.handleFailure(preferredPort: preferredPort) }
            case .cancelled:
                DispatchQueue.main.async { self.isRunning = false }
            default:
                break
            }
        }
        newListener.newConnectionHandler = { [weak self] connection in
            self?.handle(connection)
        }
        newListener.start(queue: queue)
    }

    private func handleFailure(preferredPort: UInt16?) {
        isRunning = false
        listener = nil
        guard preferredPort != nil, let fallback = makeListener(port: nil) else { return }
        install(fallback, preferredPort: nil)
    }

    /// 绑定到回环地址。指定端口失败时（被占用）返回 nil，由调用方退到随机端口。
    private func makeListener(port desired: UInt16?) -> NWListener? {
        let parameters = NWParameters.tcp
        parameters.allowLocalEndpointReuse = true
        let endpointPort = desired.flatMap { NWEndpoint.Port(rawValue: $0) } ?? .any
        parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: endpointPort)
        return try? NWListener(using: parameters)
    }

    // MARK: - 连接处理

    private func handle(_ connection: NWConnection) {
        connection.start(queue: queue)
        connection.receive(minimumIncompleteLength: 1, maximumLength: 16384) { [weak self] data, _, _, error in
            guard let self, let data, error == nil else {
                connection.cancel()
                return
            }
            let request = String(decoding: data, as: UTF8.self)
            let path = Self.path(of: request)
            let response = self.makeResponse(for: path)
            connection.send(content: response, completion: .contentProcessed { _ in
                connection.cancel()
            })
        }
    }

    private static func path(of request: String) -> String {
        guard let firstLine = request.split(separator: "\r\n", maxSplits: 1, omittingEmptySubsequences: false).first else {
            return "/"
        }
        let parts = firstLine.split(separator: " ")
        guard parts.count >= 2 else { return "/" }
        var path = String(parts[1])
        if let mark = path.firstIndex(of: "?") {
            path = String(path[path.startIndex..<mark])
        }
        return path
    }

    private func makeResponse(for path: String) -> Data {
        let status: String
        let contentType: String
        let body: String

        switch path {
        case "/metrics":
            status = "200 OK"
            contentType = "application/json; charset=utf-8"
            body = metricsJSON()
        case "/summary":
            status = "200 OK"
            contentType = "text/plain; charset=utf-8"
            body = summaryText()
        case "/health":
            status = "200 OK"
            contentType = "application/json; charset=utf-8"
            body = "{\"ok\":true,\"service\":\"SystemPulse\"}"
        case "/":
            status = "200 OK"
            contentType = "text/plain; charset=utf-8"
            body = usageText
        default:
            status = "404 Not Found"
            contentType = "application/json; charset=utf-8"
            body = "{\"error\":\"not_found\",\"hint\":\"try /metrics, /summary or /health\"}"
        }

        let header = "HTTP/1.1 \(status)\r\n"
            + "Content-Type: \(contentType)\r\n"
            + "Content-Length: \(body.utf8.count)\r\n"
            + "Connection: close\r\n"
            + "Cache-Control: no-store\r\n\r\n"
        return Data(header.utf8) + Data(body.utf8)
    }

    private var usageText: String {
        """
        SystemPulse 本地指标接口
          GET /metrics   完整 JSON（cpu / gpu / memory / process / thermal / device）
          GET /summary   一行中文摘要
          GET /health    存活探测
        当前端口：\(port)
        """
    }

    // MARK: - 数据

    /// 取一份尽量新的快照。
    ///
    /// App 刚被拉起时采样器还没跑起来，此时立刻采两帧
    /// （CPU 是差分统计，第一帧只建基线，第二帧才有数值）。
    private func freshSnapshot() -> SystemSnapshot {
        let sampler = SystemSampler.shared
        let current = sampler.current
        if current.cpu == nil && current.memory == nil {
            sampler.sample()
            Thread.sleep(forTimeInterval: 0.2)
            sampler.sample()
        }
        return sampler.current
    }

    private func summaryText() -> String {
        let snapshot = freshSnapshot()
        var parts: [String] = []
        if let cpu = snapshot.cpu {
            parts.append("CPU \(percentText(cpu.total))")
        }
        if let gpu = snapshot.gpu, gpu.hasUtilization, let utilization = gpu.deviceUtilization {
            parts.append("GPU \(percentText(utilization))")
        } else {
            parts.append("GPU 不可用")
        }
        if let memory = snapshot.memory {
            parts.append("内存 \(Formatters.bytes(memory.used))/\(Formatters.bytes(memory.total))")
        }
        if let process = snapshot.process {
            parts.append("本App \(percentText(process.cpuUsage)) CPU")
        }
        return parts.joined(separator: " · ")
    }

    private func metricsJSON() -> String {
        let snapshot = freshSnapshot()
        let device = DeviceInfo.read()

        var root: [String: Any] = [:]
        root["timestamp"] = ISO8601DateFormatter().string(from: snapshot.timestamp)
        root["thermal"] = thermalName(snapshot.thermal)
        root["device"] = [
            "model": device.model,
            "cpu_brand": device.cpuBrand,
            "logical_cores": device.logicalCores,
            "physical_memory_bytes": device.physicalMemory,
            "os_version": device.osVersion
        ]

        if let cpu = snapshot.cpu {
            root["cpu"] = [
                "total_percent": rounded(cpu.total),
                "user_percent": rounded(cpu.user),
                "system_percent": rounded(cpu.system),
                "per_core_percent": cpu.perCore.map { rounded($0) },
                "logical_cores": cpu.perCore.count
            ]
        } else {
            root["cpu"] = NSNull()
        }

        if let gpu = snapshot.gpu {
            var gpuDict: [String: Any] = [
                "available": gpu.hasUtilization,
                "device_name": gpu.deviceName ?? "",
                "source": gpuSourceCode(gpu.source),
                "note": gpu.note
            ]
            gpuDict["device_utilization_percent"] = gpu.deviceUtilization.map { rounded($0) } ?? NSNull()
            gpuDict["renderer_utilization_percent"] = gpu.rendererUtilization.map { rounded($0) } ?? NSNull()
            gpuDict["tiler_utilization_percent"] = gpu.tilerUtilization.map { rounded($0) } ?? NSNull()
            gpuDict["memory_in_use_bytes"] = gpu.memoryInUse ?? NSNull()
            gpuDict["memory_allocated_bytes"] = gpu.memoryAllocated ?? NSNull()
            gpuDict["recommended_max_working_set_bytes"] = gpu.recommendedMaxWorkingSet ?? NSNull()
            gpuDict["metal_allocated_bytes"] = gpu.metalAllocated ?? NSNull()
            gpuDict["has_unified_memory"] = gpu.hasUnifiedMemory
            gpuDict["service_name"] = gpu.serviceName ?? ""
            root["gpu"] = gpuDict
        } else {
            root["gpu"] = NSNull()
        }

        if let memory = snapshot.memory {
            root["memory"] = [
                "total_bytes": memory.total,
                "used_bytes": memory.used,
                "used_percent": rounded(memory.usedFraction),
                "free_bytes": memory.free,
                "active_bytes": memory.active,
                "inactive_bytes": memory.inactive,
                "wired_bytes": memory.wired,
                "compressed_bytes": memory.compressed,
                "speculative_bytes": memory.speculative,
                "app_footprint_bytes": memory.appFootprint
            ]
        } else {
            root["memory"] = NSNull()
        }

        if let process = snapshot.process {
            root["process"] = [
                "cpu_percent": rounded(process.cpuUsage),
                "footprint_bytes": process.footprint,
                "thread_count": process.threadCount
            ]
        } else {
            root["process"] = NSNull()
        }

        guard JSONSerialization.isValidJSONObject(root),
              let data = try? JSONSerialization.data(withJSONObject: root, options: [.prettyPrinted, .sortedKeys]),
              let text = String(data: data, encoding: .utf8) else {
            return "{\"error\":\"encoding_failed\"}"
        }
        return text
    }

    // MARK: - 小工具

    private func rounded(_ fraction: Double) -> Double {
        (fraction * 100).rounded() / 10
    }

    private func percentText(_ fraction: Double) -> String {
        Formatters.percent(fraction)
    }

    private func gpuSourceCode(_ source: GPUSource) -> String {
        switch source {
        case .iokitPerformanceStatistics: return "iokit"
        case .ioReport: return "io_report"
        case .unavailable: return "unavailable"
        }
    }

    private func thermalName(_ state: ProcessInfo.ThermalState) -> String {
        switch state {
        case .nominal: return "nominal"
        case .fair: return "fair"
        case .serious: return "serious"
        case .critical: return "critical"
        @unknown default: return "unknown"
        }
    }
}

// ===== App/SystemPulseApp.swift =====
@main
struct SystemPulseApp: App {
    init() {
        // 本地指标接口：让手机上的端侧 Agent 用 curl 直接读实时性能。
        MetricsServer.shared.start()
    }

    var body: some Scene {
        WindowGroup {
            DashboardView()
                .onOpenURL { url in
                    // Agent 通过 systempulse:// 拉起 App 时，顺手刷新一帧采样。
                    MetricsServer.shared.start()
                    SystemSampler.shared.sample()
                    _ = url
                }
        }
    }
}
