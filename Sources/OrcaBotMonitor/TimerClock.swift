import Foundation

/// 倒数发送 / 自动收起用的时钟：默认是真实墙钟 + `Task.sleep`；测试注入可手动推进的假钟，不再靠真实时间踩点。
/// `sleep` 被取消时立刻返回（调用方自己查 `Task.isCancelled`）。
struct TimerClock: Sendable {
    var now: @Sendable () -> Date
    var sleep: @Sendable (TimeInterval) async -> Void

    static let live = TimerClock(
        now: { Date() },
        sleep: { s in
            guard s > 0 else { return }
            try? await Task.sleep(nanoseconds: UInt64(s * 1_000_000_000))
        })
}
