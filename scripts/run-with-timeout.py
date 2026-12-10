#!/usr/bin/python3
"""限时运行一条命令（只用 macOS 自带 /usr/bin/python3 标准库，不依赖 macOS 14 上没有的 /usr/bin/timeout）。

用法：scripts/run-with-timeout.py <秒数> <命令> [参数…]

- 命令放进独立进程组运行；正常结束时原样透传退出码（被信号杀掉的按 128+信号号）。
- 超时：向整个进程组发 SIGTERM → 宽限 TIMEOUT_GRACE 秒（默认 10）→ SIGKILL 整组，
  确认整组都退净后才以 124 退出。外层 lockf 的锁因此一直持有到目标进程全部结束，不会提前放锁。
- 本包装器自己收到 Ctrl-C / SIGTERM / SIGHUP：同样先清理整组再退出（130 / 143 / 129）。
- 命令正常结束后进程组里若还剩后台子进程，也一并按上面的方式清掉（退出码仍以命令为准）。
"""
import os
import signal
import subprocess
import sys
import time


def group_alive(pgid):
    try:
        os.killpg(pgid, 0)
        return True
    except ProcessLookupError:
        return False
    except PermissionError:  # 组里只剩已变僵尸、等系统收尸的进程
        return True


def reap(proc):
    try:
        proc.wait(timeout=0)
    except subprocess.TimeoutExpired:
        pass


def wait_gone(proc, pgid, seconds):
    end = time.monotonic() + seconds
    while True:
        reap(proc)
        if not group_alive(pgid):
            return True
        if time.monotonic() >= end:
            return False
        time.sleep(0.05)


def kill_group(proc, pgid, grace):
    """SIGTERM → 宽限 → SIGKILL，直到整组退净才返回。"""
    for sig, wait in ((signal.SIGTERM, grace), (signal.SIGKILL, None)):
        try:
            os.killpg(pgid, sig)
        except ProcessLookupError:
            return
        if wait is None:
            while not wait_gone(proc, pgid, 1):
                try:
                    os.killpg(pgid, signal.SIGKILL)
                except ProcessLookupError:
                    return
            return
        if wait_gone(proc, pgid, wait):
            return


def exit_code(rc):
    return 128 - rc if rc < 0 else rc


def main():
    if len(sys.argv) < 3:
        sys.stderr.write("用法: run-with-timeout.py <秒数> <命令> [参数…]\n")
        return 64
    try:
        limit = float(sys.argv[1])
        grace = float(os.environ.get("TIMEOUT_GRACE", "10"))
    except ValueError:
        sys.stderr.write("run-with-timeout.py: 秒数必须是数字\n")
        return 64

    received = []

    def on_signal(signum, _frame):
        received.append(signum)

    for s in (signal.SIGINT, signal.SIGTERM, signal.SIGHUP):
        signal.signal(s, on_signal)

    try:
        proc = subprocess.Popen(sys.argv[2:], preexec_fn=os.setpgrp)
    except OSError as e:
        sys.stderr.write("run-with-timeout.py: 启动失败：%s\n" % e)
        return 127 if isinstance(e, FileNotFoundError) else 126
    pgid = proc.pid

    deadline = time.monotonic() + limit
    while proc.poll() is None:
        if received:
            sys.stderr.write("run-with-timeout.py: 收到中断，结束整组进程…\n")
            kill_group(proc, pgid, grace)
            return 128 + received[0]
        if time.monotonic() >= deadline:
            sys.stderr.write("run-with-timeout.py: 超过 %g 秒，结束整组进程…\n" % limit)
            kill_group(proc, pgid, grace)
            return 124
        time.sleep(0.1)

    if group_alive(pgid):  # 命令自己结束了，但留下了后台子进程
        kill_group(proc, pgid, grace)
    return exit_code(proc.returncode)


if __name__ == "__main__":
    sys.exit(main())
