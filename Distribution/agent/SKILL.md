---
name: systempulse
description: 读取这台 iPhone 的实时 CPU / GPU / 内存占用。当需要了解设备当前性能负载、判断某个应用是否在吃 CPU、内存是否紧张、温度是否过高时使用。
---

# SystemPulse 本地指标接口

SystemPulse 在本机回环地址（`127.0.0.1`）上开了一个只读 HTTP 接口，
供手机上的 Agent 用一行命令读取这台设备的实时性能指标。

## 前置条件

- **SystemPulse App 必须正在运行**。iOS 会挂起后台 App，App 一旦被挂起，接口立即停止响应。
  - 如果 `curl` 连不上（Connection refused），先用 `systempulse://` 拉起 App 再重试：
    ```sh
    open "systempulse://" || am start -a android.intent.action.VIEW -d "systempulse://"
    ```
  - 拉起后等 1 秒左右再请求，App 启动瞬间还没完成第一帧采样。
- 默认端口 `8787`；被占用时 App 会自动改用随机端口，
  **以 App 界面「设备与本 App → 本地指标接口」显示的端口为准**。

## 用法

```sh
curl -s http://127.0.0.1:8787/metrics     # 完整 JSON（推荐）
curl -s http://127.0.0.1:8787/summary    # 一行中文摘要，省 token
curl -s http://127.0.0.1:8787/health     # 存活探测
```

沙盒里没有 `curl` 时用 `wget -qO- http://127.0.0.1:8787/metrics`（接口同样支持）。

## 字段说明

```jsonc
{
  "timestamp": "2026-12-03T00:12:34Z",
  "thermal": "nominal",              // nominal | fair | serious | critical
  "device": {
    "model": "iPhone16,1",
    "cpu_brand": "Apple M3 Pro",
    "logical_cores": 6,
    "physical_memory_bytes": 8589934592,
    "os_version": "iOS 18.0"
  },
  "cpu": {
    "total_percent": 23.4,           // 整机口径，0~100
    "user_percent": 18.1,
    "system_percent": 5.3,
    "per_core_percent": [12.0, 30.5, 7.8, 61.0, 22.4, 6.5],
    "logical_cores": 6
  },
  "gpu": {
    "available": true,               // false 表示系统未开放 GPU 利用率通道
    "device_utilization_percent": 12.0,   // 为 null 时同上
    "renderer_utilization_percent": 8.0,
    "tiler_utilization_percent": 0.0,
    "memory_in_use_bytes": 12345678,
    "memory_allocated_bytes": 23456789,
    "recommended_max_working_set_bytes": 1073741824,
    "metal_allocated_bytes": 4194304,
    "has_unified_memory": true,
    "device_name": "Apple M3 Pro",
    "service_name": "AGXAccelerator",
    "source": "iokit",               // iokit | io_report | unavailable
    "note": "数据来源：IOKit AGXAccelerator / PerformanceStatistics"
  },
  "memory": {
    "total_bytes": 8589934592,
    "used_bytes": 4640889344,
    "used_percent": 54.0,
    "free_bytes": 1207951360,
    "active_bytes": 2415919104,
    "inactive_bytes": 1073741824,
    "wired_bytes": 536870912,
    "compressed_bytes": 268435456,
    "speculative_bytes": 134217728,
    "app_footprint_bytes": 39845888
  },
  "process": {                       // SystemPulse 自身
    "cpu_percent": 1.2,
    "footprint_bytes": 39845888,
    "thread_count": 42
  }
}
```

字段为 `null` 表示这一轮没取到（例如刚启动时 CPU 还没建立差分基线、或 GPU 通道不可用）。

## 判读建议

- **CPU**：`total_percent` 是整机所有核心的平均；`per_core_percent` 找出吃满的那颗核。
  持续 > 80% 视为过载；单核长期 100% 通常是某个后台任务卡死。
- **内存**：`used_percent` > 85% 时 iOS 开始杀后台 App；
  `compressed_bytes` 明显增长说明内存吃紧、系统在做压缩换空间。
- **GPU**：`available == false` 时不要下「GPU 没在跑」的结论——
  iOS 没有公开 GPU 利用率 API，本项目走 IOKit 私有接口，部分系统版本拿不到，
  此时 `device_name` / `memory_*` 仍然有效。
- **温度**：`thermal` 到 `serious` 说明已经在降频，此时 CPU 使用率升高多半是降频补偿。

## 兜底方案

App 没在运行时，用 `App Intents`（Siri / 快捷指令）同样能问：

- 快捷指令 App 里搜 `SystemPulse` → 「查询系统性能」→ 返回文字描述；
- 数值型：`GetCPUUsageIntent`（0~100）、`GetMemoryUsageIntent`（GB）。
