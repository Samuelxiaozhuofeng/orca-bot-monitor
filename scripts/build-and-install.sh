#!/bin/zsh
# 一键：编译（release）→ 打包成 .app → 装到 ~/Applications → 重新启动。不需要 sudo。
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
