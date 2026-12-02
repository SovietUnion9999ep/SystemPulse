import SwiftUI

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
