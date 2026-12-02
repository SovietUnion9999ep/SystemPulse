import Foundation
import Darwin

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
