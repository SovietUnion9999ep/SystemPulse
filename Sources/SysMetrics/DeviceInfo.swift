import Foundation
import Darwin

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
        guard sysctlbyname(name, nil, &size, nil, 0, 0) == 0, size > 0 else { return nil }
        var buffer = [CChar](repeating: 0, count: size)
        guard sysctlbyname(name, &buffer, &size, nil, 0, 0) == 0 else { return nil }
        return String(cString: buffer)
    }

    private static func sysctlInt(_ name: String) -> Int64? {
        var value: Int64 = 0
        var size = MemoryLayout<Int64>.size
        guard sysctlbyname(name, &value, &size, nil, 0, 0) == 0 else { return nil }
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
