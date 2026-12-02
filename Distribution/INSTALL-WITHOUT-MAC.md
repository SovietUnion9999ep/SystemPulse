# 没有 Mac，怎么把 SystemPulse 装到 iPhone 15 Pro

> 你的组合：**Windows 电脑 + iPhone 15 Pro**。
>
> 事实前提：编译 iOS App 必须用 Apple 的 **Xcode**，而 Xcode 只在 macOS 上运行，
> 所以在 Windows 上**没法本地编译**。但这不影响你把 App 装到手机上——
> 下面三条路径都不需要你拥有 Mac。

| 路径 | 需要什么 | 得到什么 | 难度 |
| --- | --- | --- | --- |
| **A. 云端 macOS 编译 → Windows 签名安装** | GitHub 账号（免费）+ Apple ID | 真正独立的 App，图标在桌面，后台可运行 | 中（推荐） |
| **B. Swift Playgrounds 直接在手机跑** | 无需任何账号 | 在 Swift Playgrounds 里运行的完整 App | 低 |
| **C. TrollStore 永久安装** | iOS ≤ 17.4.1 | 永久安装、免签名、免续期 | 低（但挑系统版本） |

---

## 路径 A：云端编译 → Windows 上装到手机（推荐）

流程：**Windows 上传代码 → GitHub 的 macOS 机器编译出 `.ipa` → 下载 → Windows 上用 Sideloadly 签名并安装到 iPhone**。

### A1. 把项目传到 GitHub

> ✅ **这一步已经替你做完了**：代码已在 **<https://github.com/SovietUnion9999ep/SystemPulse>**
> （Public，含 `.github/workflows/build-ipa.yml`；每个文件的 blob SHA 都与本地逐个校验一致）。
> 下面的步骤是「想自己再传一份 / 换仓库」时用的备用方案。

1. Windows 上装 [Git for Windows](https://git-scm.com/download/win)（装完重启终端）。
2. 在 [github.com](https://github.com) 新建一个仓库（例如 `SystemPulse`）。
   - 建议选 **Public**：GitHub 对公开仓库的 macOS runner **免费且不限量**；
     私有仓库的免费额度是 2000 分钟/月，而 macOS runner 按 10 倍计费（约合 200 分钟）。
3. 在本机项目目录 `iOS-SystemMonitor\` 里依次执行：

```powershell
cd C:\Users\USSR\Documents\deepseek-harness\default-workspace\iOS-SystemMonitor
git init
git add .
git commit -m "SystemPulse: iOS CPU/GPU/memory monitor"
git branch -M main
git remote add origin https://github.com/<你的用户名>/<仓库名>.git
git push -u origin main
```

> `git add .` 会把隐藏目录 `.github/workflows/build-ipa.yml` 一起带上——那正是构建脚本所在位置。

### A2. 让 GitHub 的 macOS 机器编译

1. 打开仓库页面 → 顶部 **Actions** 标签 → 左侧选 **Build IPA**。
2. 右上角 **Run workflow** → 确认分支是 `main` → 点绿色 **Run workflow**。
3. 等 3～15 分钟（macOS runner 是共享资源，高峰期排队会久一些）：
   - 唯一那个 job **Build unsigned IPA** 会先跑 `swift test`（在真实 macOS 上验证采集库，
     这一步失败只会把该步骤标红，不会影响打包），再执行 `xcodegen generate` + `xcodebuild`，
     最后打出未签名的 ipa 并上传成 artifact。
4. 这一步变绿后，在这次运行页面底部的 **Artifacts** 区域下载 `SystemPulse-ipa`。
   下载到的是 zip，解压后得到 **`SystemPulse.ipa`**。

> ✅ **已经替你实跑过一次**：run **46966300367** 的 `Build unsigned IPA` job 全绿，
> 产出的 `SystemPulse-ipa`（约 461 KB）解压后结构为
> `Payload/SystemPulse.app/{SystemPulse, Info.plist, Assets.car, AppIcon*.png, PkgInfo}`，
> 是标准未签名 IPA（无 `_CodeSignature` / 无 `embedded.mobileprovision`），
> 正好是 Sideloadly 需要的输入格式。
>
> ⚠️ **runner 选哪个**：工作流用 `macos-15-intel`。GitHub 的 macOS **arm64** 池常年排队，
> 还会偶发 `The job was not acquired by Runner of type hosted even after multiple attempts`
> 直接把 job 判失败（与你的代码无关）；intel 池是独立配额，实际快很多。
> 另外 `macos-14` 现在会被解析成 `macos-14-arm64-us-default`，部分账号直接报
> `The configuration 'macos-14-arm64-us-default' is not supported` 并秒取消 job——
> 所以只认 `macos-15` / `macos-15-intel` 这两个标签。

### A3. 在 Windows 上签名并安装到 iPhone

1. 下载 [Sideloadly](https://sideloadly.io/)（Windows 免安装 zip，解压即用）。
2. **用数据线连接 iPhone 15 Pro**，手机弹窗点「信任此电脑」。
3. iPhone 开启开发者模式：
   **设置 → 隐私与安全性 → 开发者模式 → 开启 → 按提示重启手机**。
   （iOS 16 以后所有侧载 App 都必须先开这个开关。）
4. 打开 Sideloadly：
   - 把 `SystemPulse.ipa` 拖进左边的对话框；
   - 右上角输入你的 **Apple ID**（建议用一个小号 Apple ID，别用主账号）；
   - 点右下角 **Sideload**。
5. 第一次用会要求 **App 专用密码**：
   浏览器打开 <https://appleid.apple.com> → 登录 → 「登录与安全」→「生成 App 专用密码」，
   把生成的一串密码填进 Sideloadly 的密码框。
6. 等它走完「准备设备 → 签名 → 安装」，过程中手机会要求输入**锁屏密码**，照输即可。
7. 装完后手机桌面会出现 **SystemPulse** 图标。

### A4. 首次打开要先信任证书

新装的 App 第一次点开会提示开发者不受信任，**这是正常流程**：

> **iPhone：设置 → 通用 → VPN与设备管理 → 找到你的 Apple ID（Apple Development）→ 信任**

信任之后就能正常打开了。

### A5. 一周后怎么续期

- 免费 Apple ID 签发的证书**有效期 7 天**，到期后 App 会打不开，重新跑一次 Sideloadly 即可续期（会自动重新签名并覆盖安装）。
- 想省事：在 Sideloadly 里勾选 **Refresh**（自动后台续期），让 Sideloadly 保持运行即可。
- 如果你有 **Apple Developer Program** 付费账号（688 元/年），用付费账号签名后有效期是 **1 年**，不用每周折腾。
- 另一种思路：把 app 做成 **PWA/小组件** 之外的东西并不现实，桌面 App 这条路在 iOS 上只能靠侧载。

---

## 路径 B：Swift Playgrounds 直接在 iPhone 上跑（零账号）

Swift Playgrounds 是 Apple 官方的 iOS App（**iOS 17+**，iPhone 15 Pro 满足），
它自带 Swift 编译器，可以在手机上**直接编译并运行** SwiftUI 代码——完全不需要 Mac，也不需要签名。

仓库里已经准备好了两个产物（`Distribution/SwiftPlaygrounds/`）：

```
Distribution/SwiftPlaygrounds/
├── SystemPulse.playground/        # 完整工程包（多文件，推荐先试这个）
│   ├── contents.xcplayground
│   └── Sources/                   # 16 个 Swift 源文件
└── SystemPulse-iPhone.swift       # 单文件版（上面打不开时的备用方案）
```

### B1. 把文件传到 iPhone

任选一种：

- **iCloud Drive**：Windows 上把 `Distribution\SwiftPlaygrounds\` 整个目录上传到 iCloud Drive，
  iPhone 上装好 iCloud Drive 后即可看到；
- **微信 / QQ 文件传输助手**：把 `SystemPulse.playground` 压缩成 zip 发给自己，在 iPhone 上下载并解压到「文件 → 我的 iPhone」；
- **隔空投送**：不适用（Windows 没有），可以用数据线 + 访达替代。

### B2. 在 Swift Playgrounds 里打开

1. iPhone App Store 安装 **Swift Playgrounds**（免费）。
2. 打开 App → 侧栏 → **Open / 打开** → 选 `SystemPulse.playground`（在 iCloud Drive 或「我的 iPhone」里）。
3. 首次打开会编译一次，几十秒后直接运行，界面上就是完整的 SystemPulse 仪表盘。

### B3. 备用：工程包打不开时，用单文件版

1. Swift Playgrounds → 新建 → 选 **App** 类型（不是 Page）。
2. 删除模板自带的 `App.swift`（否则会和新文件的 `@main` 冲突）。
3. 点侧栏「文件」→ 添加 → 选 `SystemPulse-iPhone.swift`。
4. 点「运行」。

### B4. 这条路的两点限制（实话实说）

- **GPU 利用率可能拿不到**：它来自 IOKit 私有接口，Playgrounds 的沙箱可能拦截 `dlopen`。
  拿不到时界面会显示「数据源未开放」并保留 Metal 设备信息，**不会崩**。
  CPU / 内存 / 进程占用走的是公开 Mach API，正常可用。
- App 跑在 Swift Playgrounds 里，不能独立留在桌面、不能后台常驻；
  想装成桌面独立 App，走路径 A。

---

## 路径 C：TrollStore 永久安装（挑系统版本）

如果你的 iPhone 15 Pro 还停留在 **iOS 17.0 ~ 17.4.1**，可以用 TrollStore 安装**永久有效、免签名、免续期**的 App：

1. 手机浏览器打开 <https://trollstore.com>，按提示用 TrollHelper / TrollInstaller 侧载安装。
2. 打开 TrollStore → 把 `SystemPulse.ipa` 导入 → 勾选「安装」。
3. 装完直接用，**没有 7 天限制**。

> iOS 17.5 及以上没有公开的 TrollStore 安装途径，这台设备就只能走路径 A 或 B。
> 另外 iOS 18 / 26 上侧载 App 需要设备开启开发者模式（路径 A 已包含这一步）。

---

## 常见问题

**Q：CI 里 `Build unsigned IPA` 失败了怎么办？**
展开失败的那个 job，看最后几行日志。常见原因：
- `xcodebuild: error: The workspace named "SystemPulse" could not be found` → 说明 `xcodegen` 没生成工程，
  检查 `project.yml` 里的 `name: SystemPulse`；
- `xcodebuild: error: scheme "SystemPulse" not found` → `project.yml` 里已显式声明 scheme，
  若改过名字记得同步 workflow 里的 `-scheme`；
- 其它错误直接看日志原文，把报错贴给我即可定位。

**Q：装上了但一点开就闪退？**
多半是证书没信任：设置 → 通用 → VPN与设备管理 → 信任。
再一个可能是没开开发者模式（设置 → 隐私与安全性 → 开发者模式）。

**Q：界面显示「GPU 利用率暂不可用」？**
这是**正常的降级行为**，不是 bug。iOS 没有公开 GPU 利用率 API，本项目走 IOKit 私有接口，
在部分系统版本 / 沙箱环境下拿不到 `Device Utilization %`。
此时 GPU 卡片仍会显示 Metal 设备名、建议工作集上限、当前分配量。

**Q：能不能顺便跑一下单元测试？**
仓库里已经配好：`swift test`（在 macOS 上跑核心库 `SysMetrics` 的 10 个用例）。
路径 A 的 CI 每次构建前都会自动跑一遍，结果就在 Actions 日志里。

**Q：不想用 GitHub？**
可以用 [Codemagic](https://codemagic.io/)（每月 500 分钟免费）、Bitrise 等云端 macOS 构建服务，
它们都支持 GitHub / GitLab 仓库触发；命令和本仓库 workflow 里的完全一致。

---

## 一句话总结

> **Windows 上传代码 → GitHub 的 macOS 机器编译 → 下载 ipa → Windows 上 Sideloadly 签名安装 → iPhone 上信任证书。**
> 全程不需要 Mac；CPU / GPU / 内存三块数据都会实时刷新。
