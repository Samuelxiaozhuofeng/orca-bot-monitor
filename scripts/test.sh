#!/bin/zsh
# 跑单元测试。只装了「命令行工具」没装完整 Xcode 时，Swift Testing 框架不在默认搜索路径里，这里补上。
set -euo pipefail
cd "$(dirname "$0")/.."
DEV=$(xcode-select -p)
F="$DEV/Library/Developer/Frameworks"
L="$DEV/Library/Developer/usr/lib"
if [[ -d "$F/Testing.framework" ]]; then
  exec swift test -Xswiftc -F -Xswiftc "$F" -Xlinker -F -Xlinker "$F" \
    -Xlinker -rpath -Xlinker "$F" -Xlinker -rpath -Xlinker "$L" "$@"
else
  exec swift test "$@"
fi
