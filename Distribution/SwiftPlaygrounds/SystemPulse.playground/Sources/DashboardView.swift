import SwiftUI
import UIKit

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
