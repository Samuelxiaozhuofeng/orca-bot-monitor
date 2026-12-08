#!/bin/zsh
# 一键：编译（release）→ 打包成 .app → 装到 ~/Applications → 重新启动。不需要 sudo。
set -euo pipefail
cd "$(dirname "$0")/.."

APP_NAME="Orca Bot 监控"
DEST_DIR="${INSTALL_DIR:-$HOME/Applications}"
APP="$DEST_DIR/$APP_NAME.app"
SHORT_VERSION="${APP_VERSION:-0.1.2}"

mkdir -p "$DEST_DIR"
pkill -x OrcaBotMonitor 2>/dev/null && sleep 1 || true
scripts/bundle-app.sh "$APP" "$SHORT_VERSION"

echo "▶ 启动"
open "$APP"
sleep 2
if pgrep -x OrcaBotMonitor >/dev/null; then
  echo "✅ 已安装并启动：$APP（看屏幕右上角菜单栏的虎鲸图标）"
else
  echo "❌ 启动失败" >&2; exit 1
fi
