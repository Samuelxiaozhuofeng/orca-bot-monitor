import Foundation
import SwiftUI
import OrcaMonitorCore

/// 代主人给 bot 发消息的总管：面板里的回答先倒数几秒可撤销，到点才发；通知上的直接发。
/// 发送由这里负责，关掉面板也会照常发完；同一个问题只会发一次。
@MainActor
final class ReplyCenter: ObservableObject {
    @Published private(set) var outbox = Outbox()

    let sender: MessageSender
    /// 面板里点了之后等几秒才发（期间可撤销）。
    let undoDelay: TimeInterval
    /// 发出后「✓ 已发给…」停留多久，再把问题收起。
    let linger: TimeInterval
    /// 有问题回答完、要重排面板时调用。
    var onAnsweredChange: (() -> Void)?
    /// 从通知上发的，结果（nil = 成功，否则为出错说明）用通知告诉主人。
    /// 通知上发的回答的结果：条目、出错原因（nil = 发出了）、是否「结果不明」。
    var onNotificationResult: ((Outbox.Entry, String?, Bool) -> Void)?
    /// 一条回答发出去了（用来撤掉这个问题的「稍后提醒」）。
    var onSent: ((Outbox.Entry) -> Void)?

    /// 倒数、发出时间与收起判断共用的同一个时钟（测试里换成可手动推进的假钟）。
    let clock: TimerClock

    init(sender: MessageSender = MessageSender(), undoDelay: TimeInterval = 3, linger: TimeInterval = 1.3,
         clock: TimerClock = .live) {
        self.sender = sender; self.undoDelay = undoDelay; self.linger = linger; self.clock = clock
    }

    func entry(_ key: String) -> Outbox.Entry? { outbox.entry(key) }

    /// 已经回答并发出的问题（面板据此收起卡片）。
    var answeredKeys: Set<String> { outbox.answered(now: clock.now(), linger: linger) }

    /// 至今发出过的全部问题（含一并答掉的），不论发出多久。
    var sentKeys: Set<String> { outbox.answered(now: .distantFuture, linger: 0) }

    /// 回答一个问题。面板里用：倒数 undoDelay 秒后才发。返回 false 表示这个问题已经在发或发过了。
    @discardableResult
    func answer(key: String, answer: String, message: String, target: SendTarget,
                immediately: Bool = false, fromNotification: Bool = false,
                alsoAnswers: [String] = [], panelRetry: Bool = true) -> Bool {
        let delay = immediately ? 0 : undoDelay
        guard outbox.schedule(key: key, answer: answer, message: message, target: target, now: clock.now(),
                              delay: delay, fromNotification: fromNotification,
                              alsoAnswers: alsoAnswers, panelRetry: panelRetry) else {
            AppLog.info("这个问题已在发送或已发出，不重复发：\(key)")
            return false
        }
        if delay <= 0 { pump() } else { startCountdown(key) }
        return true
    }

    func undo(_ key: String) {
        guard outbox.undo(key) else { return }
        countdowns[key]?.task.cancel()
        countdowns[key] = nil
        AppLog.info("撤销了待发回复：\(key)")
    }

    /// 每个问题当前那一轮倒数（带编号，旧一轮收尾时不会把撤销后重选的新一轮删掉）。
    private var countdowns: [String: (id: Int, task: Task<Void, Never>)] = [:]
    private var countdownSerial = 0

    /// 按条目自己的到点时刻等：醒早了（单调钟 / 墙钟微小偏差）就补等剩下的，绝不卡在倒数；
    /// 撤销即取消；到点后条目若已不在倒数（已发、已撤销）就收手。
    private func startCountdown(_ key: String) {
        countdownSerial += 1
        let id = countdownSerial
        countdowns[key]?.task.cancel()
        let task = Task { [weak self, clock] in
            while !Task.isCancelled {
                guard let left = self?.remaining(key) else { break }
                if left > 0 { await clock.sleep(left); continue }
                self?.pump()
            }
            if self?.countdowns[key]?.id == id { self?.countdowns[key] = nil }
        }
        countdowns[key] = (id, task)
    }

    /// 这条还在倒数时离到点还有几秒（不在倒数返回 nil）。
    private func remaining(_ key: String) -> TimeInterval? {
        guard case .counting(let until)? = outbox.entries[key]?.phase else { return nil }
        return until.timeIntervalSince(clock.now())
    }

    func retry(_ key: String) {
        guard let e = outbox.retry(key) else { return }
        deliver(e)
    }

    private func pump() {
        for e in outbox.takeDue(now: clock.now()) { deliver(e) }
    }

    private func deliver(_ e: Outbox.Entry) {
        AppLog.info("给「\(e.target.botName)」发回复")
        Task { [weak self, sender] in
            var err: String?, uncertain = false
            do { try await sender.send(e.message, to: e.target) } catch {
                err = SendErrorText.describe(error)
                uncertain = SendErrorText.isUncertain(error)
                AppLog.info("发给「\(e.target.botName)」失败：\(error)")
            }
            guard let self else { return }
            self.outbox.finish(e.key, error: err, now: self.clock.now())
            if e.fromNotification { self.onNotificationResult?(e, err, uncertain) }
            if err == nil {
                self.onSent?(e)
                self.onAnsweredChange?()
                await self.clock.sleep(self.linger + 0.1)
                self.objectWillChange.send()
                self.onAnsweredChange?()
            }
        }
    }

    /// 快速派活：按选好的目的地直接发（不倒数；面板自己防连按）。两类写操作：已有对话 `agent send`，新对话 `agent launch`。
    func dispatch(_ r: DispatchRequest) async -> Result<DispatchReceipt, DispatchFailure> {
        let t = r.message.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return .failure(DispatchFailure(why: "先写一句要它做的事")) }
        AppLog.info("快速派活给「\(r.bot.name)」→ \(r.destination.shortLabel)" + (r.replay != nil ? "（原样重放上次没确认的那次）" : ""))
        do {
            let receipt = try await sender.dispatch(t, bot: r.bot, to: r.destination, helper: r.helper, homeChatId: r.homeChatId, replay: r.replay)
            AppLog.info("派活已送达「\(r.bot.name)」，对话 \(receipt.chatId ?? "（回执里没有对话 id）")" + (receipt.raw.map { "，回执：\($0)" } ?? ""))
            return .success(receipt)
        } catch let u as DispatchUncertain {
            // 写命令已经调用过、结果不确定：交给面板记下这次请求的完整身份，原样再发时只重放、不新发。
            AppLog.info("派活给「\(r.bot.name)」没拿到确认（\(u.expired ? "重放被拒，已过期" : u.replay == nil ? "没有可重放的 id" : "可重放")）")
            return .failure(DispatchFailure(why: SendErrorText.describe(u), uncertain: true, replay: u.replay, expired: u.expired))
        } catch {
            // 写命令之前的查询出错、或 Orca 明确拒绝：还没发出去，可以直接重试。
            AppLog.info("派活给「\(r.bot.name)」失败：\(error)")
            return .failure(DispatchFailure(why: SendErrorText.describe(error)))
        }
    }

    /// 快速派活要的对话一览；读不到就当没有（面板只是没有「接着聊」，不报错）。
    func chatList(for bot: BotStatus) async -> ChatList? {
        try? await sender.chatList(bot: bot.name, host: bot.host)
    }
}
