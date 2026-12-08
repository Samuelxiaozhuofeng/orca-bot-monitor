#!/bin/zsh
# 打发版 dmg 安装包：Release 构建 → 组装 .app（复用 scripts/bundle-app.sh）→ 生成带「应用程序」快捷方式的 dmg 到 dist/。
# 用法：scripts/make-dmg.sh [版本号，默认 0.1.1]
set -euo pipefail
cd "$(dirname "$0")/.."

APP_NAME="Orca Bot 监控"
SHORT_VERSION="${1:-${APP_VERSION:-0.1.1}}"
SHORT_VERSION="${SHORT_VERSION#v}"
DIST_DIR="dist"
DMG_NAME="Orca-Bot-Monitor-${SHORT_VERSION}.dmg"
DMG_PATH="$DIST_DIR/$DMG_NAME"

STAGE_DIR="$(mktemp -d)"
trap 'rm -rf "$STAGE_DIR"' EXIT

scripts/bundle-app.sh "$STAGE_DIR/$APP_NAME.app" "$SHORT_VERSION"
ln -s /Applications "$STAGE_DIR/Applications"

mkdir -p "$DIST_DIR"
rm -f "$DMG_PATH"
echo "▶ 生成 dmg：$DMG_PATH"
hdiutil create \
  -volname "$APP_NAME $SHORT_VERSION" \
  -srcfolder "$STAGE_DIR" \
  -ov \
  -format UDZO \
  "$DMG_PATH" >/dev/null

SIZE="$(du -h "$DMG_PATH" | awk '{print $1}')"
echo "✅ 已生成：$DMG_PATH（$SIZE）"
