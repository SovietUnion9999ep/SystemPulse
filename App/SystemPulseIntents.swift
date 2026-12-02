import AppIntents
import Foundation

// MARK: - 供 agent 使用的即时采样

/// App Intents 的采样与文案工具。
///
/// App Intent 执行时如果 App 没在前台，系统会在后台把 App 唤起执行意图，
/// 所以这里不能依赖界面层已经启动，必须能独立完成一轮采样。
enum SystemPulseAgent {
    /// 采一份可用于回答问题的快照。
    ///
    /// CPU 使用率是两次采样的差分（第一帧只建立基线），因此需要等一小段时间取第二帧。
    static func snapshot(wait: TimeInterval = 0.25) async -> SystemSnapshot {
        let sampler = SystemSampler.shared
        sampler.sample()
        if wait > 0 {
            try? await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000))
        }
        sampler.sample()
        return sampler.current
    }

    /// 把快照转成一段人能读、agent 也能解析的文字。
    static func text(for snapshot: SystemSnapshot, metric: SystemMetric?) -> String {
        var parts: [String] = []

        if metric == nil || metric == .all || metric == .cpu {
            if let cpu = snapshot.cpu {
                let hottest = cpu.perCore.max() ?? cpu.total
                parts.append("CPU 整机 \(Formatters.percent(cpu.total))，最高单核 \(Formatters.percent(hottest))")
            }
        }

        if metric == nil || metric == .all || metric == .gpu {
            if let gpu = snapshot.gpu {
                if gpu.hasUtilization, let utilization = gpu.deviceUtilization {
                    parts.append("GPU \(Formatters.percent(utilization))")
                } else {
                    let name = gpu.deviceName ?? "未知设备"
                    parts.append("GPU 利用率暂不可用（设备 \(name)）")
                }
            }
        }

        if metric == nil || metric == .all || metric == .memory {
            if let memory = snapshot.memory {
                parts.append("内存 \(Formatters.bytes(memory.used)) / \(Formatters.bytes(memory.total))，占用 \(Formatters.percent(memory.usedFraction))")
            }
        }

        if metric == nil || metric == .all || metric == .process {
            if let process = snapshot.process {
                parts.append("本 App 占用 \(Formatters.percent(process.cpuUsage)) CPU、\(Formatters.bytes(process.footprint)) 内存、\(process.threadCount) 个线程")
            }
        }

        if parts.isEmpty {
            return "暂时取不到系统指标，请稍后再试。"
        }

        var result = parts.joined(separator: "；")
        if metric == nil || metric == .all {
            result += "；热状态\(thermalText(snapshot.thermal))"
        }
        return result
    }

    static func thermalText(_ state: ProcessInfo.ThermalState) -> String {
        switch state {
        case .nominal: return "正常"
        case .fair: return "轻度发热"
        case .serious: return "明显发热"
        case .critical: return "严重发热"
        @unknown default: return "未知"
        }
    }
}

// MARK: - 指标枚举

/// agent 可以选择的指标。
enum SystemMetric: String, AppEnum {
    case cpu
    case gpu
    case memory
    case process
    case all

    static var typeDisplayRepresentation: TypeDisplayRepresentation = "指标"

    static var caseDisplayRepresentations: [SystemMetric: DisplayRepresentation] = [
        .cpu: DisplayRepresentation(title: "CPU 使用率"),
        .gpu: DisplayRepresentation(title: "GPU 利用率"),
        .memory: DisplayRepresentation(title: "内存占用"),
        .process: DisplayRepresentation(title: "本 App 占用"),
        .all: DisplayRepresentation(title: "全部指标")
    ]
}

// MARK: - 意图

/// 文本型查询：返回一句人话描述。
struct GetSystemMetricIntent: AppIntent {
    static var title: LocalizedStringResource = "查询系统性能"
    static var description = IntentDescription("读取这台 iPhone 当前的 CPU、GPU、内存占用情况，返回一段文字描述。")
    static var openAppWhenRun = false

    @Parameter(title: "指标")
    var metric: SystemMetric

    static var parameterSummary: some ParameterSummary {
        Summary("查询设备的 \(\.$metric)")
    }

    func perform() async throws -> some IntentResult & ProvidesDialog {
        let snapshot = await SystemPulseAgent.snapshot()
        let text = SystemPulseAgent.text(for: snapshot, metric: metric)
        return .result(dialog: IntentDialog(stringLiteral: text))
    }
}

/// 数值型查询：直接给出百分比，方便自动化做条件判断。
struct GetCPUUsageIntent: AppIntent {
    static var title: LocalizedStringResource = "获取 CPU 使用率"
    static var description = IntentDescription("返回 0~100 的整机 CPU 使用率数值，可直接用于自动化条件。")
    static var openAppWhenRun = false

    func perform() async throws -> some IntentResult & ReturnsValue<Double> {
        let snapshot = await SystemPulseAgent.snapshot()
        let value = (snapshot.cpu?.total ?? 0) * 100
        return .result(value: value)
    }
}

/// 数值型查询：内存已用容量（GB）。
struct GetMemoryUsageIntent: AppIntent {
    static var title: LocalizedStringResource = "获取内存占用"
    static var description = IntentDescription("返回当前已用内存容量，单位 GB，可直接用于自动化条件。")
    static var openAppWhenRun = false

    func perform() async throws -> some IntentResult & ReturnsValue<Double> {
        let snapshot = await SystemPulseAgent.snapshot()
        let bytes = snapshot.memory?.used ?? 0
        return .result(value: Double(bytes) / 1_073_741_824)
    }
}

// MARK: - 快捷指令

/// 让这些意图出现在「快捷指令」App、Siri 与系统级 AI 模型（iOS 18+）里。
struct SystemPulseShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: GetSystemMetricIntent(),
            phrases: [
                "查看 \(.applicationName) 的 \(\.$metric)",
                "用 \(.applicationName) 查 \(\.$metric)"
            ],
            shortTitle: "查询系统性能",
            systemImageName: "gauge.with.dots.needle.67percent"
        )

        AppShortcut(
            intent: GetCPUUsageIntent(),
            phrases: [
                "用 \(.applicationName) 查 CPU 使用率",
                "看看 \(.applicationName) 的 CPU"
            ],
            shortTitle: "CPU 使用率",
            systemImageName: "cpu"
        )

        AppShortcut(
            intent: GetMemoryUsageIntent(),
            phrases: [
                "用 \(.applicationName) 查内存占用",
                "看看 \(.applicationName) 的内存"
            ],
            shortTitle: "内存占用",
            systemImageName: "memorychip"
        )
    }
}
