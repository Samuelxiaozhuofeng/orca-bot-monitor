#!/bin/zsh
# 公共打包逻辑：Release 构建 → 组装 .app（图标 + Info.plist）→ ad-hoc 签名。
# 用法：scripts/bundle-app.sh <目标 .app 路径> [版本号，默认 0.1.0]
set -euo pipefail
cd "$(dirname "$0")/.."

APP_NAME="Orca Bot 监控"
BUNDLE_ID="local.orca-bot-monitor"
DEFAULT_VERSION="0.1.0"
BUILD_JOBS="${BUILD_JOBS:-4}"

APP="${1:?用法: scripts/bundle-app.sh <目标 .app 路径> [版本号]}"
SHORT_VERSION="${2:-${APP_VERSION:-$DEFAULT_VERSION}}"
SHORT_VERSION="${SHORT_VERSION#v}"

echo "▶ Release 编译中（并发 $BUILD_JOBS）…"
swift build -c release -j "$BUILD_JOBS" --product OrcaBotMonitor
BIN="$(swift build -c release --show-bin-path)/OrcaBotMonitor"

echo "▶ 组装 $APP（版本 $SHORT_VERSION）"
mkdir -p "$(dirname "$APP")"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/OrcaBotMonitor"

# 应用图标（通知里、登录项里看到的那个）：由程序自己画出来，再转成系统要的格式
ICON_TMP="$(mktemp -d)"
trap 'rm -rf "$ICON_TMP"' EXIT
"$BIN" --export-icon="$ICON_TMP/icon.png"
mkdir "$ICON_TMP/AppIcon.iconset"
for s in 16 32 128 256 512; do
  sips -z $s $s "$ICON_TMP/icon.png" --out "$ICON_TMP/AppIcon.iconset/icon_${s}x${s}.png" >/dev/null
  sips -z $((s*2)) $((s*2)) "$ICON_TMP/icon.png" --out "$ICON_TMP/AppIcon.iconset/icon_${s}x${s}@2x.png" >/dev/null
done
iconutil -c icns "$ICON_TMP/AppIcon.iconset" -o "$APP/Contents/Resources/AppIcon.icns"

BUILD_NUMBER="$(git rev-list --count HEAD 2>/dev/null || echo 1)"
cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleName</key><string>$APP_NAME</string>
  <key>CFBundleDisplayName</key><string>$APP_NAME</string>
  <key>CFBundleIdentifier</key><string>$BUNDLE_ID</string>
  <key>CFBundleExecutable</key><string>OrcaBotMonitor</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>$SHORT_VERSION</string>
  <key>CFBundleVersion</key><string>$BUILD_NUMBER</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>LSUIElement</key><true/>
  <key>NSHighResolutionCapable</key><true/>
  <key>CFBundleDevelopmentRegion</key><string>zh_CN</string>
</dict>
</plist>
PLIST

# 本机 ad-hoc 自签名（固定 designated requirement，确保通知授权与开机自启稳定）
codesign --force --deep -s - -r="designated => identifier \"$BUNDLE_ID\"" "$APP"
