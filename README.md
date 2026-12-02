# SystemPulse — iOS 实时 CPU / GPU / 内存监控

一个 SwiftUI iOS App，实时展示整机 **CPU 使用率（每核心）**、**GPU 利用率**、**内存占用**，并带历史曲线。

底层采样全部走 Mach 内核接口，不依赖任何第三方 SDK。

> **只有 Windows + iPhone、没有 Mac？**
>
> 编译 iOS App 必须用 macOS 上的 Xcode，但**装到手机并不需要 Mac**，本仓库已经备好三条路：
>
> 📦 **仓库**：<https://github.com/SovietUnion9999ep/SystemPulse>（Public）。
> 打开它 → **Actions** → **Build IPA** → **Run workflow** → 等几分钟 → 底部下载 `SystemPulse-ipa`。
>
> ✅ **CI 已实跑跑通**：run `46973113086`（Build IPA #7）在 GitHub 的 macOS runner 上完成了
> `swift test` + `xcodebuild` 真机架构编译 + `make_ipa.sh` 打包 + artifact 上传，
> 产物 `SystemPulse-ipa`（约 461 KB，含 `Payload/SystemPulse.app` 主程序与 Info.plist）。
> 工作流是**单个 job**（测试是非阻塞步骤），所以「变绿 = 有 IPA 可下载」。
> runner 用的是 `macos-15-intel`：arm64 池常年排队（还会偶发 `job was not acquired by Runner`），
> intel 池独立配额，实际快很多。
>
> 1. **云端 macOS 编译 → Windows 签名安装**（推荐，能装成桌面独立 App）：
>    仓库内置 `.github/workflows/build-ipa.yml`，GitHub 的 macOS runner 会跑 `swift test` 并产出
>    未签名 `SystemPulse.ipa`，下载后用 Windows 上的 Sideloadly 填 Apple ID 即可装进 iPhone；
> 2. **Swift Playgrounds 直接在 iPhone 上运行**（零账号）：`Distribution/SwiftPlaygrounds/` 里有
>    合并好的 `.playground` 工程包与单文件版；
> 3. **TrollStore 永久安装**（仅限 iOS ≤ 17.4.1，免签名免续期）。
>
> 完整图文步骤见 **[Distribution/INSTALL-WITHOUT-MAC.md](Distribution/INSTALL-WITHOUT-MAC.md)**。

---

## 功能一览

| 模块 | 数据来源 | 说明 |
| --- | --- | --- |
| CPU | `host_processor_info(PROCESSOR_CPU_LOAD_INFO)` | 整机口径；每核心 busy 比例，用户态/内核态拆分 |
| 内存 | `host_statistics64(HOST_VM_INFO64)` | 整机口径；free / active / inactive / wired / compressed / speculative |
| 本 App 内存 | `task_info(TASK_VM_INFO)` → `phys_footprint` | 与 Xcode Memory Gauge 同口径 |
| GPU | IOKit `PerformanceStatistics` | `Device Utilization %` / `Renderer %` / `Tiler %` / 显存用量；不可用时降级为 Metal 设备信息 |
| 进程 | `task_info(TASK_BASIC_INFO)` / `task_threads` | 本 App CPU 占用、线程数 |
| 温度 | `ProcessInfo.thermalState` | nominal / fair / serious / critical |
| 设备 | `sysctlbyname` | 机型、CPU 品牌、核数、内存大小、系统版本 |

UI：三个实时环形仪表 + CPU 每核心柱格 + 内存明细条 + Swift Charts 历史曲线 + 刷新间隔切换（0.5s / 1s / 2s / 5s）。

### 采集层踩过的 SDK 坑（已在 CI 实测）

这几处是本项目编译期 / 运行期真实撞出来的，写在这里免得后来人重踩：

| 现象 | 原因 | 本项目的写法 |
| --- | --- | --- |
| `cannot find 'mach_task_self' in scope` | 新版 Swift SDK 不再把 `mach_task_self()` 宏导入到 `Darwin` 模块 | 改用同义的真实函数 `task_self_trap()` |
| `processor_info_t has no member 'cpu_ticks'` | SDK 把 `processor_info_t` 折叠成 `UnsafeMutablePointer<Int32>`，结构体成员不可见 | 用裸指针按内存布局读；并按 `infoCount` 自动判断内联布局 / 指针布局 |
| `cannot convert Int32 to task_flavor_t` | `TASK_VM_INFO` 等宏导入为 `Int32` | 显式写 `task_flavor_t(TASK_VM_INFO)` |
| `sysctlbyname` 报 extra argument | Swift 侧该 C 函数只有 5 个参数 | 去掉尾部多余的 `0` |
| `receive(minimumIncompleteLength:maximumIncompleteLength:)` 标签不存在 | Network.framework 第二个标签是 `maximumLength` | 改用 `maximumLength:` |
| App Intents 里 `\(.$metric)` 报类型错误 | 参数引用要写成 key path | 写成 `\(\.$metric)` |

---

## 目录结构

```
iOS-SystemMonitor/
├── Package.swift                 # SwiftPM：把 Sources/SysMetrics 作为可测试库
├── project.yml                   # XcodeGen 工程描述（生成 .xcodeproj）
├── Support/
│   └── Info.plist                # App 配置文件
├── App/                          # SwiftUI 应用层
│   ├── SystemPulseApp.swift      # @main 入口
│   ├── DashboardView.swift       # 主界面
│   ├── MonitorViewModel.swift    # 主线程状态 + 历史缓冲
│   ├── SystemPulseIntents.swift  # App Intents：Siri / 快捷指令 / 系统 AI agent 查询入口
│   ├── MetricsServer.swift       # 本地 HTTP 指标接口：端侧 Shell Agent 用 curl 直接取数
│   ├── Components/               # RingGauge / MetricCard / HistoryChart / CoreGridView ...
│   ├── Support/Formatters.swift
│   └── Resources/Assets.xcassets
├── Sources/
│   └── SysMetrics/               # 采集核心库（纯 Foundation/Darwin/Metal，无 UIKit）
│       ├── Models.swift          # CPUSample / MemorySample / GPUSample / SystemSnapshot
│       ├── CPUMonitor.swift      # Mach host_processor_info 差分采样
│       ├── MemoryMonitor.swift   # Mach host_statistics64 + task_info
│       ├── GPUMonitor.swift      # IOKit PerformanceStatistics（dlopen/dlsym 动态解析）
│       ├── ProcessMonitor.swift  # 本进程 CPU / 内存 / 线程数
│       ├── DeviceInfo.swift      # sysctl 设备信息
│       └── SystemSampler.swift   # DispatchSourceTimer 调度器
├── Tests/
│   └── SysMetricsTests/          # XCTest（macOS 上 swift test 可跑）
├── .github/workflows/
│   └── build-ipa.yml             # 云端 macOS 构建：跑 swift test + 产出未签名 .ipa
└── Distribution/                 # 「没有 Mac 也能装」的配套产物
    ├── INSTALL-WITHOUT-MAC.md    # Windows + iPhone 的完整安装指南
    ├── make_ipa.sh               # 把 .app 打包成 .ipa（CI 调用）
    ├── merge_single_file.ps1     # 合并源码 → 单文件版 + .playground 工程包
    └── SwiftPlaygrounds/
        ├── SystemPulse.playground/  # Swift Playgrounds 工程包（iPhone 直接打开）
        └── SystemPulse-iPhone.swift # 单文件版（备用导入方式）
```

---

## 构建方式

### 方式一：XcodeGen（推荐）

```bash
brew install xcodegen      # 仅需一次
cd iOS-SystemMonitor
xcodegen generate          # 生成 SystemPulse.xcodeproj
open SystemPulse.xcodeproj
```

在 Xcode 里选真机（模拟器上 GPU/整机内存口径会退化），改一下 Signing Team，直接 Run。

### 方式二：手工建 Xcode 工程

1. Xcode → New Project → App，命名为 `SystemPulse`，Interface 选 SwiftUI，Language 选 Swift。
2. Deployment Target 设为 **iOS 16.0**（Swift Charts 需要 16.0）。
3. 把 `Sources/SysMetrics` 与 `App` 两个目录拖进工程（选 "Create groups"）。
4. 把 `Support/Info.plist` 设为 target 的 Info.plist（或直接用 Xcode 自动生成的）。
5. 删除工程自带的 `ContentView.swift` 等示例文件，避免与 `DashboardView` 冲突。

### 方式三：只跑核心库测试（macOS）

```bash
cd iOS-SystemMonitor
swift test
```

`Sources/SysMetrics` 只依赖 Foundation / Darwin / Metal，macOS 上可以直接编译和跑测试。

### 方式四：没有 Mac —— 云端编译 + Windows 侧载

本仓库自带 `.github/workflows/build-ipa.yml`，推到 GitHub 后手动触发即可：

```text
Windows 推送代码 → GitHub 的 macOS runner 跑 swift test + xcodebuild
                → 下载 artifacts/SystemPulse.ipa
                → Windows 上用 Sideloadly（Apple ID 签名）装进 iPhone
                → iPhone：设置 → 通用 → VPN与设备管理 → 信任
```

免费 Apple ID 签名有效期 7 天，到期重跑一次 Sideloadly 即可续期。
不想用云端构建的话，也可以用 iPhone 上的 **Swift Playgrounds** 直接运行
（`Distribution/SwiftPlaygrounds/` 里有现成的工程包与单文件版）。

逐步图文见 **[Distribution/INSTALL-WITHOUT-MAC.md](Distribution/INSTALL-WITHOUT-MAC.md)**。

---

## 让 iOS 上的 agent 读取这些数据

`App/SystemPulseIntents.swift` 用 **App Intents** 把采集能力暴露给系统与 agent：

| 意图 | 类型 | 返回 |
| --- | --- | --- |
| `GetSystemMetricIntent` | 文本 | 「CPU 整机 23.4%，最高单核 61.0%；GPU 12.0%；内存 4.2 GB / 8.0 GB，占用 54.1%；…」 |
| `GetCPUUsageIntent` | 数值 | 0~100 的 CPU 百分比，可直接做自动化条件 |
| `GetMemoryUsageIntent` | 数值 | 已用内存（GB） |

调用方式：

- **Siri**：对手机说「用 SystemPulse 查 CPU 使用率」「看看 SystemPulse 的内存」；
- **快捷指令 App**：搜索 `SystemPulse` → 拖进自动化（例如「CPU > 80% 时发个通知」）；
- **iOS 18+ 系统级模型（Apple Intelligence）**：这些意图带完整标题、描述与参数摘要，
  系统模型可以直接调用并把结果讲出来；
- **任何能触发快捷指令 / App Intents 的第三方 agent**（手机上的 AI 助手、自动化脚本等）
  同样能取到数据。

实现要点：

- 意图执行时 App 未必在前台，系统会在后台唤起进程执行，因此采样逻辑
  `SystemPulseAgent.snapshot()` **不依赖界面层**，自己就能跑完两帧采样
  （CPU 是差分统计，第一帧只建基线，第二帧才有数值）；
- 全部意图都设了 `openAppWhenRun = false`，不会把 App 拉到前台；
- 意图跑在 App 进程内，用的是与界面**完全相同**的采集代码，没有第二套口径；
- 侧载安装的 App 同样支持 App Intents，不需要额外 entitlement。

### 端侧 Shell Agent（Open Minis 这类）

Open Minis 这类「在手机里跑 Alpine/Shell 沙盒、用命令行驱动整机」的端侧 Agent，
通用接口就是命令行。SystemPulse 在本机回环地址上开了一个只读 HTTP 接口：

```sh
curl -s http://127.0.0.1:8787/metrics     # 完整 JSON（cpu / gpu / memory / process / thermal / device）
curl -s http://127.0.0.1:8787/summary    # 一行中文摘要，省 token
curl -s http://127.0.0.1:8787/health     # 存活探测
```

- 实现见 `App/MetricsServer.swift`：`Network.framework` 的 `NWListener`，**只绑 `127.0.0.1`**，
  不对外暴露，也不会触发「本地网络」权限弹窗；
- 新增 `systempulse://` URL scheme，Agent 可以先 `open "systempulse://"` 把 App 拉起来再取数；
- 接口只读、只监听回环地址，谁在手机上都能调，适合 Open Minis / SideStore 沙盒 /
  任意带 shell 的端侧 Agent；
- **前提是 App 正在运行**：iOS 会挂起后台 App，App 一旦挂起接口就停止响应，
  这时改用上面的 App Intents 兜底；
- 配套的 Agent 技能说明在 `Distribution/agent/SKILL.md`（Claude Code / Open Minis 的 SKILL.md 格式）。

> Swift Playgrounds（路径 B）里运行的是简化版，不含 App Intents；
> 想让 agent 调用请走路径 A 装成独立 App。

---

## 实现要点

### CPU：相邻两次 tick 差分

内核为每个核心维护 `(user, system, idle, nice)` 四个累积计数器，取两次快照做差：

```
busy  = Δuser + Δsystem + Δnice
total = busy + Δidle
usage = busy / total
```

差分用 `&-` 做无符号回绕安全减法。首次采样只建立基线（返回 `nil`），第二次开始才有数值。缓冲区用 `vm_deallocate` 释放，避免每次采样泄漏。

> 注意：`host_processor_info` 的 `infoCount` 单位在不同口径下容易误用。
> 本实现按内核的实际分配口径释放缓冲区：**`核心数 × sizeof(processor_info_t)`**。
> 若误用 `infoCount * sizeof(processor_info_t)` 会多释放约 14 倍；
> 若误用 `infoCount * 4` 又可能在 `infoCount` 以结构体为单位时释放不足而泄漏。

### 内存：页级统计 × 页大小

`host_statistics64` 返回的是页计数，统一乘以 `host_page_size`（iOS 上通常是 16 KB）转成字节。
`used = total - (free + speculative)`，其中 speculative 是预分配但未触碰的页。

> XNU 的 `struct vm_statistics64` **没有** `purgeable_count` 字段（可清除页已经计入 inactive），
> 所以本实现不再单独统计 / 扣除 purgeable。

### GPU：IOKit `PerformanceStatistics`

iOS 没有公开的 GPU 利用率 API，业界通用做法是走 IOKit 私有接口：

1. 同时准备两种匹配方式：`IOServiceNameMatching`（按服务名精确匹配）和
   `IOServiceMatching`（按类名匹配），依次尝试
   `sgx` / `AGXAccelerator` / `AppleGPU` / `IntelGPU` / `IntelAccelerator` / `IOGPU`；
2. `IOServiceGetMatchingServices` 拿到服务集合并逐个遍历；
3. 先读服务自身的 `PerformanceStatistics`；读不到再通过 `IORegistryEntryGetParentEntry`
   读父节点（上游实现正是从父节点读到利用率字段）；
4. 取 `"Device Utilization %"` / `"GPU Utilization %"` / `"3D Utilization %"` /
   `"Renderer Utilization %"` / `"Tiler Utilization %"` /
   `"In use system memory"` / `"Alloc system memory"`。

> **所有权规则（依据 `IOKitLib.h` / `IOKitLib.c` 一手源码）**
>
> - `IOServiceNameMatching` / `IOServiceMatching` 返回的匹配字典是 **+1 引用**
>   （`CF_RETURNS_RETAINED`；header 原文：*"The dictionary is commonly passed to
>   IOServiceGetMatchingServices … which will consume a reference, otherwise it should
>   be released with CFRelease by the caller."*）；
> - `IOServiceGetMatchingServices` 会**消费**其中一份引用
>   （header 原文：*"of which one reference is always consumed by this function"*；
>   `IOKitLib.c` 实现里就是 `data = IOCFSerialize(matching); CFRelease(matching);`）。
>   因此把它交给该函数之后**不能再 `CFRelease`**，否则就是过度释放；
>   注意**失败路径同样会释放**（只有传入 `NULL` 才不释放），所以出错时也不必补 `CFRelease`；
> - `IORegistryEntryCreateCFProperty` 遵循 **Create Rule**，返回值必须由调用方 `CFRelease`；
>   第 4 个参数是 `IOOptionBits`（**UInt32，不是指针**），官方实现里标注为 `options __unused`；
> - `IOIteratorNext` 返回的条目、迭代器本身都必须 `IOObjectRelease`；
> - `IORegistryEntryGetParentEntry` 返回的父节点同样需要 `IOObjectRelease`。
>
> 本实现严格按这套规则处理，既不泄漏也不过度释放。

> **CF 对象与字典读取（依据 `IOCFUnserialize.tab.c` / `IOKitLib.c` 实现）**
>
> - `IORegistryEntryCreateCFProperty` 的实现是：把 `key`（CFString）用
>   `kCFStringEncodingMacRoman` 转成 C 串去注册表查同名属性，拿到原始缓冲区后交给
>   `IOCFUnserialize` 反序列化。所以属性名必须是 ASCII（`"PerformanceStatistics"` 正是）；
> - `IOCFUnserialize` 把 `allocator` 原样透传给 `CFDictionaryCreateMutable` /
>   `CFStringCreateWithCString` / `CFNumberCreate`，而 CF 的 Create 系列允许传 `NULL`
>   （等价于 `kCFAllocatorDefault`）—— 因此本实现**统一传 `nil` 分配器**，
>   既避免去操作 `CFAllocatorRef`（Darwin 上它实为 `OpaquePointer`，并不是 `AnyObject`，
>   `Unmanaged.passUnretained` 对它不成立），语义又完全正确；
> - 解析出来的字典由 `CFDictionaryCreateMutable(allocator, 0, 0, ...)` 创建，
>   **key 回调为 NULL**。这意味着「自己新建一个 CFString 去 `CFDictionaryGetValue`」
>   并不保证命中。因此本实现改为 `CFDictionaryGetKeysAndValues` 枚举全部键值对，
>   用 `CFStringGetCStringPtr(..., UTF8)` 取键的 C 串后 `strcmp` 比对，
>   行为与字典的 key 相等性完全无关；
> - `IOCFUnserialize` 的 `buildNumber` 只会产出 `kCFNumberSInt32Type` 与
>   `kCFNumberSInt64Type` 两种 CFNumber；本实现仍按 `CFNumberGetType` 做了全类型分派，
>   并按类型选择等宽的 Swift 变量接收 `CFNumberGetValue` 写出的原始字节。

> **默认 master port**：旧版 IOKit 的 `kIOMasterPortDefault` 就是 `MACH_PORT_NULL`（0），
> 而 `IOServiceGetMatchingServices` 在收到 0 时会自行调用 `__IOGetDefaultMasterPort()`
> 取默认 master port（`IOKitLib.c` 中有 37 处这样的 `if (MACH_PORT_NULL == _masterPort)` 兜底）。
> 因此端口固定传 0 即表示「使用默认 master port」，语义安全且正确；
> 也不必去 `dlsym` `kIOMainPortDefault`（它在各系统上的存在形式并不一致）。

> **句柄与 CF 类型**：所有 IOKit 句柄（`io_registry_entry_t` / `io_iterator_t` / `io_object_t`）
> 都是 32 位无符号整数；`CFStringRef` / `CFAllocatorRef` / `CFTypeRef` 在 ABI 上都是裸指针。
> 本实现统一用 `UInt32` / `UnsafeRawPointer` 表达，
> 这样 `@convention(c)` 函数指针的签名里不出现 Swift 的 CF 类类型（那类类型不是 C 可表示类型）。
> 连带好处是 **CoreFoundation 的函数也走 `dlsym`**（`CFStringCreateWithCString` /
> `CFRelease` / `CFGetTypeID` / `CFDictionaryGetTypeID` / `CFDictionaryGetCount` /
> `CFDictionaryGetKeysAndValues` / `CFStringGetCStringPtr` / `CFNumberGetType` /
> `CFNumberGetValue`），整个文件不需要 `import CoreFoundation`，
> 也就彻底避开了 `CFAllocator` / `CFStringEncoding` 在不同 SDK 上 Swift 命名不一致的问题
> （例如 `kCFStringEncodingUTF8` 在部分 SDK 会被导入成 `CFStringBuiltInEncodings.UTF8.rawValue`，
> 本实现直接用字面量 `0x08000100`）。

本实现通过 `dlopen`/`dlsym` 动态解析 IOKit 与 CoreFoundation 符号，**不链接任何私有框架**，因此：

- 不需要额外 entitlement 就能编译通过；
- 符号缺失 / 拿不到数据时只是降级，不会崩溃；
- 上架审核层面风险显著低于直接 `#include <IOKit/IOReport.h>` 链接私有 framework。

> IOKit 的不透明句柄（`io_registry_entry_t` / `io_iterator_t` / `io_object_t`）定义在私有头
> `<IOKit/IOKitLib.h>` 里，`import Darwin` 并不提供它们，而 `import IOKit` 会引入私有框架链接。
> 因此本实现按 ABI 在 `GPUMonitor.swift` 内自行声明这组句柄（都是 32 位无符号整数），
> 既不 import IOKit，也不产生链接期依赖。

某个节点只暴露部分字段时（例如只有显存用量），会继续匹配下一个候选服务名；
所有候选都取不到时，界面降级为 Metal 设备信息（设备名、建议工作集上限、当前 Metal 分配量）。

**真机表现**：iOS 15 之后的多数机型可以拿到 `Device Utilization %`；个别系统版本（如部分 iPadOS / 模拟器）不开放该属性，此时界面会显示「GPU 利用率暂不可用」，并保留 Metal 设备名、建议工作集上限等可用信息。

---

## 参考来源

本项目在实现过程中实际查阅并对照了以下开源实现：

- [rickytan/GPUUtilization](https://github.com/rickytan/GPUUtilization) — MIT。IOKit `PerformanceStatistics` 读取 GPU 利用率，键名 `Device Utilization %` / `Renderer Utilization %` / `Tiler Utilization %` / `3D Utilization %`。
- [simonw/gpuer](https://github.com/simonw/gpuer) — Simon Willison 的 macOS 命令行工具，Apple Silicon 上使用 `AGXAccelerator` 服务名与同一套 `PerformanceStatistics` 键。
- [lknstanley/ios-device-monitor](https://github.com/lknstanley/ios-device-monitor) — Swift 实现的 iOS 设备监控插件，`host_cpu_load_info` / `host_statistics64` / `task_vm_info` 的用法与本项目一致。
- [freedomtan/test-ioreport](https://github.com/freedomtan/test-ioreport) — IOReport API 的 C 用法参考（`IOReportCopyChannelsInGroup` / `IOReportSubscribe` / `IOReportCreateSamples` / 格式化常量）。
- [ironmonitor](https://docs.rs/ironmonitor/latest/ironmonitor/silicon/apple/struct.AppleGpuCounters.html) — Rust 实现，`AppleGpuCounters` 字段名印证了 `device_utilization` / `renderer_utilization` / `tiler_utilization` / `in_use_system_memory` / `alloc_system_memory` 这一组命名。
- [gws/CPUUsage](https://github.com/gws/CPUUsage) — CPU 使用率采集的经典实现。
- [What is the meaning of the keys in the GPUPerformanceStatistics?](https://stackoverflow.com/questions/56361500/what-is-the-meaning-of-the-keys-in-the-gpuperformancestatistics) — `PerformanceStatistics` 各键含义的讨论。

另外，Mach API 的字段与语义以 Apple SDK / XNU 头文件为准：

- `mach/mach_init.h` — `mach_task_self(void)` / `mach_host_self(void)` 为真实 C 函数；
  `mach_task_self_()` 是历史兼容宏（Swift 不导入 C 宏，因此 Swift 侧一律调用 `mach_task_self()`）；
- `mach/processor_info.h` — `processor_info_t.cpu_ticks[CPU_STATE_MAX]`（user / system / idle / nice）；
- `osfmk/mach/vm_statistics.h`（XNU）— `struct vm_statistics64` 的完整字段列表。

IOKit / CoreFoundation 的所有权与 ABI 规则以 Apple 开源实现为准：

- [opensource-apple/IOKitUser](https://github.com/opensource-apple/IOKitUser) —
  `IOKitLib.h`（`CF_RETURNS_RETAINED` / `CF_RELEASES_ARGUMENT` 标注、
  `IORegistryEntryCreateCFProperty` 原型与 `IOOptionBits` 参数）、
  `IOKitLib.c`（匹配字典的消费时机、`MACH_PORT_NULL` 兜底逻辑、属性读取实现）、
  `IOCFUnserialize.tab.c`（分配器透传、字典 / 字符串 / 数字的构造方式）。

---

## 已知限制

1. **GPU 利用率依赖私有接口**：iOS 没有公开 API，不同 iOS 版本 / 机型开放程度不同；不可用时自动降级，不影响其它指标。
2. **上架审核**：使用 IOKit 私有接口有被拒审风险，仅建议用于个人调试 / 企业内部分发。
3. **整机内存口径**：`host_statistics64` 拿到的是全系统页统计，不区分单个 App；单个 App 的占用请看「本 App 内存占用」。
4. **模拟器**：模拟器上 CPU/内存口径与真机不同（宿主进程），GPU 基本拿不到数据，请用真机验证。
5. **首帧为空**：CPU 采样需要两次快照才有数值，界面首秒显示「首次采样建立基线中…」属正常。
