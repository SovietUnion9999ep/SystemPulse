# 合并脚本：把 App/ 与 Sources/SysMetrics/ 合并成
#   1) 单文件版 SystemPulse-iPhone.swift（Swift Playgrounds 手动添加用）
#   2) SystemPulse.playground 工程包（Swift Playgrounds 直接打开用）
#
# 用法（在 PowerShell 中）：
#   powershell -ExecutionPolicy Bypass -File Distribution\merge_single_file.ps1
#
# 全部读写都走 .NET 的 File.ReadAllText / WriteAllText 并显式指定 UTF-8，
# 避免 Get-Content / Set-Content 在非 UTF-8 默认编码下把中文注释写坏。

$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
$outDir = Join-Path $root 'Distribution\SwiftPlaygrounds'
$utf8 = New-Object System.Text.UTF8Encoding($false)

# 合并顺序：模型 → 采集器 → 工具 → UI → 入口
$files = @(
    'Sources\SysMetrics\Models.swift',
    'Sources\SysMetrics\CPUMonitor.swift',
    'Sources\SysMetrics\MemoryMonitor.swift',
    'Sources\SysMetrics\ProcessMonitor.swift',
    'Sources\SysMetrics\GPUMonitor.swift',
    'Sources\SysMetrics\DeviceInfo.swift',
    'Sources\SysMetrics\SystemSampler.swift',
    'App\Support\Formatters.swift',
    'App\Components\RingGauge.swift',
    'App\Components\MetricCard.swift',
    'App\Components\HistoryChart.swift',
    'App\Components\CoreGridView.swift',
    'App\Components\MemoryBreakdownView.swift',
    'App\MonitorViewModel.swift',
    'App\DashboardView.swift',
    'App\MetricsServer.swift',
    'App\SystemPulseApp.swift'
)

$imports = New-Object 'System.Collections.Generic.HashSet[string]'
$bodies = New-Object 'System.Collections.Generic.List[string]'

foreach ($rel in $files) {
    $path = Join-Path $root $rel
    if (-not (Test-Path $path)) { throw "缺少源文件：$rel" }

    $text = [System.IO.File]::ReadAllText($path, [System.Text.Encoding]::UTF8)
    $body = New-Object 'System.Collections.Generic.List[string]'

    foreach ($line in ($text -split "`r?`n")) {
        if ($line -match '^(\s*)import\s+([\w.]+)\s*$') {
            [void]$imports.Add("import $($matches[2])")
            continue
        }
        $body.Add($line)
    }

    while ($body.Count -gt 0 -and $body[0].Trim() -eq '') { $body.RemoveAt(0) }
    while ($body.Count -gt 0 -and $body[$body.Count - 1].Trim() -eq '') { $body.RemoveAt($body.Count - 1) }

    $bodies.Add(("// ===== {0} =====" -f ($rel -replace '\\', '/')) + "`r`n" + ($body -join "`r`n"))
}

# import 排序（Swift 对顺序不敏感，这里只为可读性）
$preferred = @('Foundation', 'Darwin', 'Metal', 'SwiftUI', 'Charts', 'Combine', 'UIKit')
$importList = New-Object 'System.Collections.Generic.List[string]'
foreach ($module in $preferred) {
    $candidate = "import $module"
    if ($imports.Contains($candidate)) { $importList.Add($candidate) }
}
foreach ($candidate in ($imports | Sort-Object)) {
    if (-not $importList.Contains($candidate)) { $importList.Add($candidate) }
}

$header = @'
//  SystemPulse —— 单文件版
//
//  由 iOS-SystemMonitor 的 App/ 与 Sources/SysMetrics/ 自动合并生成，
//  合并脚本见 Distribution/merge_single_file.ps1。
//
//  【在 iPhone 上运行（无需 Mac）】
//    1. App Store 安装「Swift Playgrounds」（需 iOS 17 或更高）
//    2. 新建一个 App 类型的 playground
//    3. 删除模板自带的 App.swift
//    4. 把本文件添加进 playground（侧栏「文件」→ 添加）
//    5. 点「运行」
//
//  【环境要求】
//    - SwiftUI + Swift Charts 需要 iOS 16+
//    - Swift Playgrounds 需要 iOS 17+
//    - GPU 利用率来自 IOKit 私有接口，Playgrounds 沙箱里可能被拦截，
//      届时界面会显示「数据源未开放」并保留 Metal 设备信息；
//      CPU / 内存 / 进程占用走的是公开 Mach API，不受影响。
//

'@

$content = $header + ($importList -join "`r`n") + "`r`n`r`n" + ($bodies -join "`r`n`r`n") + "`r`n"

New-Item -ItemType Directory -Force -Path $outDir | Out-Null

$singleFile = Join-Path $outDir 'SystemPulse-iPhone.swift'
[System.IO.File]::WriteAllText($singleFile, $content, $utf8)
Write-Host ("[1] 单文件版: {0} ({1} bytes)" -f $singleFile, (Get-Item $singleFile).Length)

# ---- 生成 .playground 工程包 ----
$bundle = Join-Path $outDir 'SystemPulse.playground'
$sourcesDir = Join-Path $bundle 'Sources'
if (Test-Path $bundle) { Remove-Item $bundle -Recurse -Force }
New-Item -ItemType Directory -Force -Path $sourcesDir | Out-Null

foreach ($rel in $files) {
    $src = Join-Path $root $rel
    # 入口文件在 playground 里改名为 App.swift（与官方 App 模板一致）
    $name = Split-Path $rel -Leaf
    if ($name -eq 'SystemPulseApp.swift') { $name = 'App.swift' }
    Copy-Item $src (Join-Path $sourcesDir $name) -Force
}

$manifest = @'
<?xml version="1.0" encoding="UTF-8" standalone="yes"?>
<playground version='5.0' target-platform='ios' buildActiveScheme='true' importAppTypes='true'>
</playground>
'@
[System.IO.File]::WriteAllText((Join-Path $bundle 'contents.xcplayground'), $manifest, $utf8)
Write-Host ("[2] 工程包  : {0}" -f $bundle)
Get-ChildItem $sourcesDir | ForEach-Object { Write-Host ("      - {0}" -f $_.Name) }
