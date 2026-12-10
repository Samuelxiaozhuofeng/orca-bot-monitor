#!/bin/zsh
# 打发版 dmg 安装包：Release 构建 → 组装 .app（复用 scripts/bundle-app.sh）→ 生成带「应用程序」快捷方式的 dmg 到 dist/。
# 用法：scripts/make-dmg.sh [版本号，默认 0.1.2]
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
SHORT_VERSION="${1:-${APP_VERSION:-0.1.2}}"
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
