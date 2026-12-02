#!/usr/bin/env bash
#
# 把 xcodebuild 产出的 .app 打包成 .ipa。
#
# 产出的 ipa 是**未签名**的，需要用 Sideloadly / AltStore / SideStore
# 在 Windows 上用你的 Apple ID 重新签名后安装到 iPhone。
#
# 用法：./Distribution/make_ipa.sh [配置] [app 路径]
#   配置默认 Release
#
set -euo pipefail

CONFIG="${1:-Release}"
APP_DIR="${2:-build/Build/Products/${CONFIG}-iphoneos/SystemPulse.app}"
OUT_DIR="artifacts"
IPA_NAME="SystemPulse.ipa"

if [ ! -d "$APP_DIR" ]; then
    echo "✗ 找不到 .app 目录：$APP_DIR" >&2
    echo "  请先确认 xcodebuild 的 -configuration 与 -derivedDataPath 是否一致。" >&2
    exit 1
fi

echo "→ 打包来源：$APP_DIR"

rm -rf "$OUT_DIR"
mkdir -p "$OUT_DIR/Payload"

# -R 保留目录结构与符号链接
cp -R "$APP_DIR" "$OUT_DIR/Payload/"

# 清掉 macOS 的扩展属性（否则 zip 里会多出 __MACOSX 目录）
xattr -cr "$OUT_DIR/Payload" 2>/dev/null || true

cd "$OUT_DIR"
# -y 以符号链接方式存储，-r 递归，-q 安静
zip -qry "$IPA_NAME" Payload
rm -rf Payload
cd ..

echo "✓ 已生成 $OUT_DIR/$IPA_NAME"
ls -la "$OUT_DIR/$IPA_NAME"

# 提醒：未签名产物必须重新签名才能装到真机
echo
echo "提示：这是未签名 ipa。请在 Windows 上用 Sideloadly（sideloadly.io）"
echo "     选择该 ipa + 你的 Apple ID 完成签名与安装。"
