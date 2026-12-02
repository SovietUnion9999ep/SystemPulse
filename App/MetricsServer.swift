import Combine
import Foundation
import Network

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
        connection.receive(minimumIncompleteLength: 1, maximumIncompleteLength: 16384) { [weak self] data, _, _, error in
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
