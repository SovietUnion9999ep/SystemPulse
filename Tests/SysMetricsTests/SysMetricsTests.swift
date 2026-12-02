import XCTest
@testable import SysMetrics

final class SysMetricsTests: XCTestCase {
    // MARK: - CPU

    func testCPUSampleEstablishesBaselineThenReports() {
        let monitor = CPUMonitor()

        // 第一次采样只建立基线
        let first = monitor.sample()
        XCTAssertNil(first, "首次采样应返回 nil（仅建立基线）")

        // 间隔一小段时间后第二次采样才有数值
        Thread.sleep(forTimeInterval: 0.3)
        guard let second = monitor.sample() else {
            return XCTFail("第二次采样应返回有效值")
        }

        XCTAssertEqual(second.perCore.count, monitor.coreCount)
        XCTAssertGreaterThanOrEqual(second.total, 0)
        XCTAssertLessThanOrEqual(second.total, 1)
        XCTAssertGreaterThanOrEqual(second.user, 0)
        XCTAssertLessThanOrEqual(second.user + second.system, 1.0001)
    }

    func testCPUResetClearsBaseline() {
        let monitor = CPUMonitor()
        _ = monitor.sample()
        monitor.reset()
        XCTAssertNil(monitor.sample(), "reset 后应重新建立基线")
    }

    func testCPUPerCoreFractionsAreNormalized() {
        let monitor = CPUMonitor()
        _ = monitor.sample()
        Thread.sleep(forTimeInterval: 0.2)
        guard let sample = monitor.sample() else { return XCTFail("采样失败") }

        for value in sample.perCore {
            XCTAssertGreaterThanOrEqual(value, 0)
            XCTAssertLessThanOrEqual(value, 1)
        }
    }

    // MARK: - 内存

    func testMemorySampleHasConsistentTotals() {
        let monitor = MemoryMonitor()
        guard let sample = monitor.sample() else { return XCTFail("内存采样失败") }

        XCTAssertGreaterThan(sample.total, 0, "物理内存总量应大于 0")
        XCTAssertLessThanOrEqual(sample.free, sample.total)
        XCTAssertLessThanOrEqual(sample.used, sample.total)
        XCTAssertGreaterThanOrEqual(sample.usedFraction, 0)
        XCTAssertLessThanOrEqual(sample.usedFraction, 1)
    }

    func testPageSizeIsPositive() {
        XCTAssertGreaterThan(MemoryMonitor.pageSize(), 0)
    }

    func testAppFootprintIsReported() {
        XCTAssertGreaterThan(MemoryMonitor.appFootprint(), 0)
    }

    // MARK: - GPU

    func testGPUSampleAlwaysHasMetalDeviceInfo() {
        let monitor = GPUMonitor()
        let sample = monitor.sample()

        // 无头 CI 虚拟机上可能没有 Metal 设备，此时只需保证不崩并给出说明。
        if GPUMonitor.hasMetalDevice {
            XCTAssertNotNil(sample.deviceName, "存在 Metal 设备时设备名必然可用")
        }
        XCTAssertFalse(sample.note.isEmpty, "应给出数据源说明")
        if !sample.hasUtilization {
            // CI 机器上可能能匹配到 IOKit 服务、却读不到具体利用率字段，
            // 此时数据源仍会标记为 IOKit / IOReport，因此只校验枚举取值合法。
            XCTAssertTrue([
                GPUSource.unavailable,
                .iokitPerformanceStatistics,
                .ioReport
            ].contains(sample.source))
        }
    }

    func testGPUFallbackDoesNotCrash() {
        let monitor = GPUMonitor()
        for _ in 0..<5 {
            _ = monitor.sample()
        }
    }

    // MARK: - 进程

    func testProcessSampleReportsFootprint() {
        let monitor = ProcessMonitor()
        let first = monitor.sample()
        XCTAssertGreaterThan(first.footprint, 0)
        XCTAssertGreaterThan(first.threadCount, 0)

        Thread.sleep(forTimeInterval: 0.2)
        let second = monitor.sample()
        XCTAssertGreaterThanOrEqual(second.cpuUsage, 0)
        XCTAssertGreaterThan(second.footprint, 0)
    }

    // MARK: - 设备信息

    func testDeviceInfoIsPopulated() {
        let info = DeviceInfo.read()
        XCTAssertFalse(info.model.isEmpty)
        XCTAssertGreaterThan(info.logicalCores, 0)
        XCTAssertGreaterThan(info.physicalMemory, 0)
    }

    // MARK: - 采样器

    func testSamplerProducesSnapshots() {
        let sampler = SystemSampler()
        let expectation = expectation(description: "收到采样回调")
        var received: SystemSnapshot?

        sampler.onSample = { snapshot in
            received = snapshot
            expectation.fulfill()
        }

        sampler.interval = 0.2
        sampler.start()
        wait(for: [expectation], timeout: 3)
        sampler.stop()

        XCTAssertNotNil(received)
        XCTAssertNotNil(received?.memory)
    }
}
