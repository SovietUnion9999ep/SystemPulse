// swift-tools-version: 5.9
import PackageDescription

// 核心采集库，可在 macOS 上用 `swift test` 直接跑单元测试，
// 同一份源码被 iOS App target 复用。
let package = Package(
    name: "SysMetrics",
    platforms: [
        .iOS(.v16),
        .macOS(.v13)
    ],
    products: [
        .library(name: "SysMetrics", targets: ["SysMetrics"])
    ],
    targets: [
        .target(
            name: "SysMetrics",
            path: "Sources/SysMetrics"
        ),
        .testTarget(
            name: "SysMetricsTests",
            dependencies: ["SysMetrics"],
            path: "Tests/SysMetricsTests"
        )
    ]
)
