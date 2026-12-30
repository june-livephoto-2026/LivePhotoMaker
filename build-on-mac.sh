#!/bin/bash
# 在 Mac 上执行：bash build-on-mac.sh
# 自动编译并把 App 安装到已连接的 iPhone（需 Xcode + 已信任此电脑）
set -e
cd "$(dirname "$0")"

echo "==> 查找已连接的 iPhone"
UDID=$(xcrun xctrace list devices 2>/dev/null | grep -E 'iPhone.*\([0-9A-F-]{36}\)' | head -1 | sed -n 's/.*(\([0-9A-F-]\{36\}\)).*/\1/p')
if [ -z "$UDID" ]; then
  echo "未检测到 iPhone，请用数据线连接并点「信任此电脑」后重试。"
  exit 1
fi
echo "设备 UDID: $UDID"

echo "==> 编译"
xcodebuild -project LivePhotoMaker.xcodeproj \
  -scheme LivePhotoMaker \
  -configuration Debug \
  -destination "platform=iOS,id=$UDID" \
  -derivedDataPath build \
  CODE_SIGN_STYLE=Automatic \
  -allowProvisioningUpdates \
  build

APP="build/Build/Products/Debug-iphoneos/LivePhotoMaker.app"

echo "==> 安装到 iPhone"
xcrun devicectl device install app --device "$UDID" "$APP" 2>/dev/null \
  || xcrun simctl install booted "$APP" 2>/dev/null \
  || { echo "自动安装失败，请在 Xcode 中打开 LivePhotoMaker.xcodeproj 选 Team 后点运行。"; exit 1; }

echo "==> 完成，去 iPhone 桌面打开「静图转动图」"
