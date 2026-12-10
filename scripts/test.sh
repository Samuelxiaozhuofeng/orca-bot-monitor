#!/bin/zsh
# 跑单元测试。只装了「命令行工具」没装完整 Xcode 时，Swift Testing 框架不在默认搜索路径里，这里补上。
# 防卡死：整次测试限时（默认 300 秒，TEST_TIMEOUT 可改），超时先 SIGTERM 整组、宽限 TIMEOUT_GRACE 秒（默认 10）再强杀，
# 整组退净后才退出（退出码 124），见 scripts/run-with-timeout.py。
# 防顶爆 CPU：不带 --filter 跑全量时排队拿 Mac 全机锁 /tmp/orca-mac-heavy.lock（最多等 HEAVY_LOCK_WAIT 秒，
# 默认 1800，等不到退出码 75）；带 --filter 只跑相关测试时不排队。
set -euo pipefail
cd "$(dirname "$0")/.."
DEV=$(xcode-select -p)
F="$DEV/Library/Developer/Frameworks"
L="$DEV/Library/Developer/usr/lib"
cmd=(swift test)
if [[ -d "$F/Testing.framework" ]]; then
  cmd+=(-Xswiftc -F -Xswiftc "$F" -Xlinker -F -Xlinker "$F"
        -Xlinker -rpath -Xlinker "$F" -Xlinker -rpath -Xlinker "$L")
fi
cmd=(/usr/bin/python3 scripts/run-with-timeout.py "${TEST_TIMEOUT:-300}" "${cmd[@]}" "$@")
if (( ${@[(I)--filter*]} )) || [[ -n "${ORCA_HEAVY_LOCK_HELD:-}" ]]; then
  exec "${cmd[@]}"
fi
echo "▶ 全量测试：排队等 Mac 全机锁（其他重任务跑完才开始）…" >&2
export ORCA_HEAVY_LOCK_HELD=1
exec /usr/bin/lockf -k -t "${HEAVY_LOCK_WAIT:-1800}" /tmp/orca-mac-heavy.lock "${cmd[@]}"
