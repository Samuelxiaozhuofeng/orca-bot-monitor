import Foundation
@testable import OrcaBotMonitor

/// 测试用假钟：时间只在 `advance` 时前进，到点的等待者才被叫醒；被取消的等待者立刻放走。
/// `earlyBy` > 0 时模拟「单调钟早醒」：等待者会在离到点还差这么多秒时就被叫醒。
final class ManualClock: @unchecked Sendable {
    private let lock = NSLock()
    private var _now = Date(timeIntervalSinceReferenceDate: 800_000_000)
    private var waiters: [(id: UUID, deadline: Date, c: CheckedContinuation<Void, Never>)] = []
    var earlyBy: TimeInterval = 0

    var now: Date { lock.lock(); defer { lock.unlock() }; return _now }
    /// 还在睡、没被叫醒的等待者个数。
    var sleepers: Int { lock.lock(); defer { lock.unlock() }; return waiters.count }

    var clock: TimerClock {
        TimerClock(now: { [self] in now }, sleep: { [self] s in await sleep(s) })
    }

    func advance(by s: TimeInterval) {
        lock.lock()
        _now = _now.addingTimeInterval(s)
        let wakeAt = _now.addingTimeInterval(earlyBy)
        let due = waiters.filter { $0.deadline <= wakeAt }
        waiters.removeAll { $0.deadline <= wakeAt }
        lock.unlock()
        due.forEach { $0.c.resume() }
    }

    private func sleep(_ s: TimeInterval) async {
        let id = UUID()
        await withTaskCancellationHandler {
            await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
                lock.lock()
                let deadline = _now.addingTimeInterval(max(s, 0))
                if Task.isCancelled || deadline <= _now.addingTimeInterval(earlyBy) {
                    lock.unlock(); c.resume(); return
                }
                waiters.append((id, deadline, c))
                lock.unlock()
            }
        } onCancel: {
            lock.lock()
            let hit = waiters.first { $0.id == id }
            waiters.removeAll { $0.id == id }
            lock.unlock()
            hit?.c.resume()
        }
    }
}

/// 等某个条件成立（最多 `timeout` 秒，真实时间只是兜底上限，不是踩点）；没等到返回 false。
@MainActor
func eventually(timeout: TimeInterval = 10, _ cond: () -> Bool) async -> Bool {
    let end = Date().addingTimeInterval(timeout)
    while Date() < end {
        if cond() { return true }
        try? await Task.sleep(nanoseconds: 5_000_000)
    }
    return cond()
}

/// 让已被叫醒的主线程任务跑完一轮（只用于「不该发生」的否定断言，给错误行为留出暴露机会）。
@MainActor
func settle() async {
    for _ in 0..<20 { await Task.yield() }
    try? await Task.sleep(nanoseconds: 30_000_000)
    for _ in 0..<20 { await Task.yield() }
}
