#!/bin/zsh
# 公共打包逻辑：Release 构建 → 组装 .app（图标 + Info.plist）→ ad-hoc 签名。
# 用法：scripts/bundle-app.sh <目标 .app 路径> [版本号，默认 0.1.2]
set -euo pipefail
# 防卡死 + 防顶爆 CPU：整个脚本排队拿 Mac 全机锁 /tmp/orca-mac-heavy.lock（最多等 HEAVY_LOCK_WAIT 秒，默认 1800，
# 等不到退出码 75），并限时 BUILD_TIMEOUT 秒（默认 1200，超时整组进程退净后才退出并放锁，退出码 124，见 run-with-timeout.py）。被其它已持锁脚本调用时不重复排队。
if [[ -z "${ORCA_HEAVY_LOCK_HELD:-}" ]]; then
  export ORCA_HEAVY_LOCK_HELD=1
  echo "▶ 排队等 Mac 全机锁（其他重任务跑完才开始）…" >&2
  exec /usr/bin/lockf -k -t "${HEAVY_LOCK_WAIT:-1800}" /tmp/orca-mac-heavy.lock \
    /usr/bin/python3 "${0:A:h}/run-with-timeout.py" "${BUILD_TIMEOUT:-1200}" "${0:A}" "$@"
fi
cd "$(dirname "$0")/.."

APP_NAME="Orca Bot 监控"
BUNDLE_ID="local.orca-bot-monitor"
DEFAULT_VERSION="0.1.2"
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

# 签名：显式给了 SIGN_IDENTITY 就用它；否则本机钥匙串里有固定自签名证书「Orca Bot Monitor Local」时自动用它
# （签名身份跨重装不变，免得每次重装都弹钥匙串框）；都没有就照旧 ad-hoc 自签名（固定 designated requirement，
# 确保通知授权与开机自启稳定），开源用户零影响。
LOCAL_CERT="Orca Bot Monitor Local"
IDENTITY="${SIGN_IDENTITY:-}"
if [[ -z "$IDENTITY" ]]; then
  IDENTITY="$(security find-identity -v -p codesigning 2>/dev/null \
    | awk -v n="\"$LOCAL_CERT\"" 'index($0, n) { print $2; exit }')"
  [[ -n "$IDENTITY" ]] && echo "▶ 用本机固定证书「$LOCAL_CERT」签名"
fi
if [[ -z "$IDENTITY" || "$IDENTITY" == "-" ]]; then
  codesign --force --deep -s - -r="designated => identifier \"$BUNDLE_ID\"" "$APP"
else
  codesign --force --deep -s "$IDENTITY" "$APP"
  codesign --verify --strict --deep "$APP"
  echo "▶ 签名校验通过：$(codesign -dr - "$APP" 2>&1 | grep designated)"
fi
