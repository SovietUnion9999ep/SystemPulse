import Foundation
import Darwin
import Metal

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
