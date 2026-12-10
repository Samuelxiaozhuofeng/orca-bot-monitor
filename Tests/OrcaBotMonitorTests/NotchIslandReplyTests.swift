import Foundation
import AppKit
import Testing
import OrcaMonitorCore
@testable import OrcaBotMonitor

private func replyPause(_ s: TimeInterval) async {
    try? await Task.sleep(nanoseconds: UInt64(s * 1_000_000_000))
}

@MainActor
private func replyWaitFor(_ timeout: TimeInterval = 10, _ cond: () -> Bool) async {
    let end = Date().addingTimeInterval(timeout)
    while !cond() && Date() < end { await replyPause(0.03) }
}

/// 刘海动态岛第一期：共享防重发、冻结目标与草稿隔离、在忙对话路由、倒数/发送中防静默丢失。
/// 全部用假发送器，绝不碰真实 Orca。
@MainActor
@Suite("刘海动态岛第一期：直接回复与共享防重发", .serialized)
struct NotchIslandReplyTests {
    let protoScreen = IslandGeometry.screen(
        frame: CGRect(x: 0, y: 0, width: 1512, height: 982),
        safeTop: 32, leftAreaWidth: 680, rightAreaWidth: 680
    )

    @MainActor final class Spy {
        nonisolated init() {}
        var calls: [DispatchRequest] = []
        var results: [Result<DispatchReceipt, DispatchFailure>] = []
        var onSend: ((DispatchRequest) async -> Result<DispatchReceipt, DispatchFailure>)?
        func send(_ r: DispatchRequest) async -> Result<DispatchReceipt, DispatchFailure> {
            calls.append(r)
            if let onSend { return await onSend(r) }
            return results.isEmpty ? .success(DispatchReceipt(chatId: "ok-1")) : results.removeFirst()
        }
    }

    private func makeController(
        dispatcher: SharedDispatcher? = nil,
        spy: Spy = Spy(),
        undo: TimeInterval = 0.25,
        linger: TimeInterval = 0.08
    ) -> (NotchIslandController, Spy) {
        _ = NSApplication.shared
        let replies = ReplyCenter(sender: MessageSender(runner: DebugSendRunner()), undoDelay: undo, linger: linger)
        let c = NotchIslandController(
            model: NotchIslandModel(),
            replies: replies,
            reader: FullMessageReader(runner: SessionEchoReader()),
            dispatcher: dispatcher ?? SharedDispatcher()
        )
        c.replyDispatch = { await spy.send($0) }
        c.replyUndoDelay = undo
        c.replyLinger = linger
        c.hoverInDelay = 0.06
        c.hoverOutDelay = 0.1
        c.screenOverride = protoScreen
        c.start(offscreen: true)
        return (c, spy)
    }

    private func unreadBot(_ name: String, host: HostRef = .local, sid: String?, title: String? = "开发讨论", minutesAgo: Double = 1) -> BotStatus {
        let now = Date()
        let chat = sid.map {
            UnreadChat(
                sessionId: $0, marker: "\($0)@1", summary: "来自 \(name) 的未读",
                updatedAt: now.addingTimeInterval(-minutesAgo * 60),
                jump: .botChat(bot: name, chatId: $0, host: host),
                chatTitle: title
            )
        }
        return BotStatus(
            name: name, host: host, lastActivity: now.addingTimeInterval(-minutesAgo * 60),
            hasUnread: true, unreadSummary: "来自 \(name) 的未读",
            unreadChats: chat.map { [$0] } ?? []
        )
    }

    private func busyBot(_ name: String, host: HostRef = .local, workingSid: String? = nil,
                         workingTitle: String = "整理待办", workers: [WorkerStatus] = []) -> BotStatus {
        let isWorking = workingSid != nil || workers.isEmpty
        var b = BotStatus(
            name: name, host: host, isWorking: isWorking,
            workingTitles: isWorking ? [workingTitle] : [],
            workingSince: isWorking ? Date().addingTimeInterval(-300) : nil,
            lastActivity: Date().addingTimeInterval(-60),
            workers: workers,
            workingJump: workingSid.map { .botChat(bot: name, chatId: $0, host: host) }
        )
        if let workingSid { b.workingChatIds = [workingSid] }
        return b
    }

    private func recentBot(_ name: String, host: HostRef = .local, sid: String?, topic: String? = "旧话题",
                           said: String = "都做完了", minutesAgo: Double = 10) -> BotStatus {
        var b = BotStatus(
            name: name, host: host, isWorking: false,
            lastActivity: Date().addingTimeInterval(-minutesAgo * 60),
            lastSaid: said, lastTopic: topic
        )
        b.lastSaidChatId = sid
        return b
    }

    private func decisionItem(_ uid: String, bot: String = "文档助手", minutesAgo: Double = 3) -> NeedsYouItem {
        NeedsYouItem(
            uid: uid, questionKey: "q-\(uid)", botName: bot, host: .local,
            title: "拍板事项 \(uid)", summary: "请确认 \(uid)",
            updatedAt: Date().addingTimeInterval(-minutesAgo * 60),
            jump: .appOnly, chatId: "chat-\(uid)",
            decisions: [Decision(prompt: "问题 \(uid)", options: [.init(label: "好", recommended: true), .init(label: "不好")])]
        )
    }

    private func push(_ c: NotchIslandController, bots: [BotStatus] = [], items: [NeedsYouItem] = [],
                      loose: [WorkerStatus] = [], justDone: String? = nil) {
        let old = c.model.state
        let snap = MonitorSnapshot(
            hosts: [HostSnapshot(host: .local, reachable: true, bots: bots, looseWorkers: loose, needsYou: items)],
            takenAt: Date()
        )
        let next = NotchIsland.build(snap, answered: [], hiddenUnread: [], justDone: justDone)
        if c.model.update(next) { c.stateChanged(from: old) } else { c.render(duration: 0) }
    }

    // MARK: 高危 1：重复发送 / 结果不明后再发 / 跨入口共享防重发

    @Test("高危 1：连按回车只发一次；撤销后再发正常发一次且撤销不记 unconfirmed；倒数中关岛仍完成且只发一次")
    func doubleEnterUndoAndCollapseDuringCountdown() async throws {
        let dispatcher = SharedDispatcher()
        let (c, spy) = makeController(dispatcher: dispatcher, undo: 0.25, linger: 0.08)
        var marked: [String] = []
        c.actions.markRead = { marked.append($0.id) }

        push(c, bots: [unreadBot("代码助手", sid: "chat-u1")])
        c.setExpanded(true)
        let target = IslandReplyTarget.forUnread(c.ui.unreadResolved.page!)
        c.updateReplyDraft("好的我看看", for: target.draftKey)

        #expect(c.submitReply(target))
        #expect(!c.submitReply(target), "倒数中连按回车不能重复提交")
        c.undoReply(target.draftKey)
        #expect(c.ui.drafts[target.draftKey] == "好的我看看")
        #expect(dispatcher.unconfirmed == nil)
        await replyPause(0.35)
        #expect(spy.calls.isEmpty, "撤销后绝不发出")

        #expect(c.submitReply(target))
        c.setExpanded(false)
        // 等标已读回调到了、这一发也离开发送中，再核对（不靠固定时长）
        await replyWaitFor { !marked.isEmpty && c.ui.replySends[target.draftKey]?.isInFlight != true }
        #expect(spy.calls.count == 1)
        try #require(spy.calls.count > 0)
        #expect(spy.calls[0].message == "好的我看看")
        #expect(spy.calls[0].destination == .chat(id: "chat-u1", title: "开发讨论"))
        #expect(marked == ["unread|local|代码助手"], "发完后走本机标已读逻辑")
    }

    @Test("高危 1：发送结果不明（无 requestId 超时）再发被拦住；带 requestId 原样再发只重放；改字当新请求")
    func uncertainTimeoutBlocksAndRequestIdReplays() async throws {
        let dispatcher = SharedDispatcher()
        let (c, spy) = makeController(dispatcher: dispatcher, undo: 0.05, linger: 0.05)
        push(c, bots: [unreadBot("代码助手", sid: "chat-u1")])
        c.setExpanded(true)
        let target = IslandReplyTarget.forUnread(c.ui.unreadResolved.page!)

        spy.results = [.failure(DispatchFailure(why: "结果不明，可能已发出，先去 Orca 看一眼", uncertain: true, replay: nil))]
        c.updateReplyDraft("第一句", for: target.draftKey)
        #expect(c.submitReply(target))
        await replyWaitFor { if case .failed? = c.ui.replySends[target.draftKey]?.phase { return true }; return false }
        if case .failed(let why, let canRetry, let uncertain)? = c.ui.replySends[target.draftKey]?.phase {
            #expect(!canRetry && uncertain && why.contains("先去 Orca 看一眼"))
        } else { Issue.record("应进入结果不明失败态") }
        #expect(c.ui.drafts[target.draftKey] == "第一句", "草稿保留")

        #expect(c.submitReply(target))
        await replyWaitFor { if case .failed(let w, false, _)? = c.ui.replySends[target.draftKey]?.phase { return w == SharedDispatcher.unconfirmedBlocked }; return false }
        #expect(spy.calls.count == 1, "无回执编号的原样再发绝不能再调写命令")

        let replay = DispatchReplay.send(sessionId: "chat-u1", host: .local, text: "第二句", requestId: "req-9")
        spy.results = [
            .failure(DispatchFailure(why: "结果不明，可原样重放", uncertain: true, replay: replay)),
            .success(DispatchReceipt(chatId: "chat-u1"))
        ]
        c.updateReplyDraft("第二句", for: target.draftKey)
        #expect(c.submitReply(target))
        await replyWaitFor { spy.calls.count == 2 }
        await replyWaitFor { if case .failed(_, false, true)? = c.ui.replySends[target.draftKey]?.phase { return true }; return false }

        #expect(c.submitReply(target))
        await replyWaitFor { spy.calls.count == 3 }
        try #require(spy.calls.count > 2)
        #expect(spy.calls[2].replay == replay, "带 requestId 的原样再发必须走 --retry-request 重放")
        await replyWaitFor { dispatcher.unconfirmed == nil }
    }

    @Test("高危 1（跨入口共享）：同一句话先在岛里结果不明，再去快速派活小窗发同一句→共享防重发拦住/重放")
    func sharedAntiDuplicateBetweenIslandAndQuickDispatch() async {
        let dispatcher = SharedDispatcher()
        let islandSpy = Spy()
        let (c, _) = makeController(dispatcher: dispatcher, spy: islandSpy, undo: 0.05, linger: 0.05)
        let bot = unreadBot("代码助手", sid: "chat-shared")
        push(c, bots: [bot])
        c.setExpanded(true)
        let target = IslandReplyTarget.forUnread(c.ui.unreadResolved.page!)

        islandSpy.results = [.failure(DispatchFailure(why: "结果不明，可能已发出", uncertain: true, replay: nil))]
        c.updateReplyDraft("重启构建", for: target.draftKey)
        #expect(c.submitReply(target))
        await replyWaitFor { dispatcher.unconfirmed != nil }

        let qm = QuickDispatchModel(defaults: UserDefaults(suiteName: "test.qd.shared.\(UUID())")!, dispatcher: dispatcher)
        qm.chatLoader = { _ in ChatList(home: nil, recent: [ChatSummary(id: "chat-shared", title: "开发讨论", lastActivity: nil)]) }
        qm.load([bot])
        await replyPause(0.05)
        _ = qm.handle(.down); _ = qm.handle(.enter)
        #expect(qm.destination == .chat(id: "chat-shared", title: "开发讨论"))
        qm.text = "重启构建"

        let qSpy = Spy()
        let sent = await qm.send(using: qSpy.send)
        #expect(!sent, "跨入口原样再发必须被共享防重发拦住")
        #expect(qSpy.calls.isEmpty, "绝不能在快速派活里重复调用写命令")
        #expect(qm.phase == .failed(bot: "代码助手", why: SharedDispatcher.unconfirmedBlocked, canRetry: false))

        qm.text = "重启构建（确认）"
        #expect(await qm.send(using: qSpy.send))
        #expect(qSpy.calls.count == 1 && qSpy.calls[0].replay == nil)

        let replay = DispatchReplay.send(sessionId: "chat-shared", host: .local, text: "重放验证", requestId: "req-shared-7")
        islandSpy.results = [.failure(DispatchFailure(why: "结果不明，可重放", uncertain: true, replay: replay))]
        c.updateReplyDraft("重放验证", for: target.draftKey)
        #expect(c.submitReply(target))
        await replyWaitFor { dispatcher.unconfirmed?.replay == replay }

        qm.load([bot])
        await replyPause(0.05)
        _ = qm.handle(.down); _ = qm.handle(.enter)
        qm.text = "重放验证"
        #expect(await qm.send(using: qSpy.send))
        #expect(qSpy.calls.count == 2 && qSpy.calls[1].replay == replay)
        #expect(dispatcher.unconfirmed == nil)
    }

    @Test("返修 1（P0）：岛按已有对话发主对话 ↔ 快速派活选主对话，同一对话编号视为同一身份（正反方向均拦住/重放）")
    func homeAndChatSameSessionIdShareAntiDuplicateBothDirections() async {
        let dispatcher = SharedDispatcher()
        let islandSpy = Spy()
        let qSpy = Spy()
        let (c, _) = makeController(dispatcher: dispatcher, spy: islandSpy, undo: 0.05, linger: 0.05)
        let bot = unreadBot("代码助手", sid: "home-1", title: "Home")
        push(c, bots: [bot])
        c.setExpanded(true)
        let target = IslandReplyTarget.forUnread(c.ui.unreadResolved.page!)

        let qm = QuickDispatchModel(defaults: UserDefaults(suiteName: "test.qd.homechat.\(UUID())")!, dispatcher: dispatcher)
        qm.chatLoader = { _ in ChatList(home: ChatSummary(id: "home-1", title: "主对话", lastActivity: nil), recent: []) }
        qm.load([bot])
        await replyPause(0.05)
        #expect(qm.destination == .home && qm.chats?.homeId == "home-1")

        // 方向 A1：岛按 .chat("home-1") 发结果不明（无 id）→ 快速派活选 .home("home-1") 原样发 → 必须拦住。
        islandSpy.results = [.failure(DispatchFailure(why: "结果不明", uncertain: true, replay: nil))]
        c.updateReplyDraft("同对话拦住", for: target.draftKey)
        #expect(c.submitReply(target))
        await replyWaitFor { dispatcher.unconfirmed != nil }

        qm.text = "同对话拦住"
        #expect(!(await qm.send(using: qSpy.send)), "快速派活选主对话（同编号 home-1）不能当新请求重发")
        #expect(qSpy.calls.isEmpty)
        #expect(qm.phase == .failed(bot: "代码助手", why: SharedDispatcher.unconfirmedBlocked, canRetry: false))

        // 方向 A2：岛按 .chat("home-1") 发结果不明（带 requestId）→ 快速派活选 .home("home-1") 原样发 → 必须重放。
        let replayA = DispatchReplay.send(sessionId: "home-1", host: .local, text: "同对话重放A", requestId: "req-hA")
        islandSpy.results = [.failure(DispatchFailure(why: "结果不明，可重放", uncertain: true, replay: replayA))]
        c.updateReplyDraft("同对话重放A", for: target.draftKey)
        #expect(c.submitReply(target))
        await replyWaitFor { dispatcher.unconfirmed?.replay == replayA }

        qm.text = "同对话重放A"
        #expect(await qm.send(using: qSpy.send))
        #expect(qSpy.calls.count == 1 && qSpy.calls[0].replay == replayA)
        #expect(dispatcher.unconfirmed == nil)

        // 方向 B1：先快速派活选 .home("home-1") 结果不明（无 id）→ 后岛按 .chat("home-1") 原样发 → 必须拦住。
        qSpy.results = [.failure(DispatchFailure(why: "结果不明", uncertain: true, replay: nil))]
        qm.text = "反向同对话拦住"
        #expect(!(await qm.send(using: qSpy.send)))
        let callsBeforeB1 = islandSpy.calls.count
        c.updateReplyDraft("反向同对话拦住", for: target.draftKey)
        #expect(c.submitReply(target))
        await replyWaitFor { if case .failed(let w, false, _)? = c.ui.replySends[target.draftKey]?.phase { return w == SharedDispatcher.unconfirmedBlocked }; return false }
        #expect(islandSpy.calls.count == callsBeforeB1, "反方向无 id 必须拦住，绝不第二次调用写命令")

        // 方向 B2：先快速派活选 .home("home-1") 结果不明（带 requestId）→ 后岛按 .chat("home-1") 原样发 → 必须重放。
        let replayB = DispatchReplay.send(sessionId: "home-1", host: .local, text: "反向同对话重放B", requestId: "req-hB")
        qSpy.results = [.failure(DispatchFailure(why: "结果不明，可重放", uncertain: true, replay: replayB))]
        qm.text = "反向同对话重放B"
        #expect(!(await qm.send(using: qSpy.send)))
        let callsBeforeB2 = islandSpy.calls.count
        c.updateReplyDraft("反向同对话重放B", for: target.draftKey)
        #expect(c.submitReply(target))
        await replyWaitFor { islandSpy.calls.count == callsBeforeB2 + 1 }
        #expect(islandSpy.calls.last?.replay == replayB)
        await replyWaitFor { dispatcher.unconfirmed == nil }
    }

    // MARK: 高危 2（必查条 1）：发错对象 / 草稿跑偏 / 确定不了目标对话 / 多在忙对话名与编号一致

    @Test("高危 2：倒数期间后台刷新让未读消失、在忙变空闲、切页签翻页：仍发给按下回车时的对话，草稿隔离不串行")
    func frozenTargetAndDraftIsolationAcrossRefreshes() async {
        let (c, spy) = makeController(undo: 0.2, linger: 0.05)
        let u1 = unreadBot("甲", sid: "chat-u1", title: "甲对话", minutesAgo: 3)
        let u2 = unreadBot("乙", sid: "chat-u2", title: "乙对话", minutesAgo: 1)
        let b1 = busyBot("丙", workingSid: "chat-b1", workingTitle: "丙任务")
        push(c, bots: [u1, u2, b1])
        c.setExpanded(true)
        #expect(c.ui.activeTab == .unread)

        let t1 = IslandReplyTarget.forUnread(c.ui.unreadResolved.page!)
        c.updateReplyDraft("给甲的话", for: t1.draftKey)
        c.next()
        let t2 = IslandReplyTarget.forUnread(c.ui.unreadResolved.page!)
        #expect(t2.botName == "乙" && (c.ui.drafts[t2.draftKey] ?? "").isEmpty, "草稿不能串到乙的输入框")
        c.updateReplyDraft("给乙的话", for: t2.draftKey)
        c.selectTab(.busy)
        c.selectTab(.unread)
        #expect(c.ui.drafts[t1.draftKey] == "给甲的话" && c.ui.drafts[t2.draftKey] == "给乙的话")

        #expect(c.submitReply(t2))
        push(c, bots: [u1, b1])
        #expect(c.ui.unreadResolved.page?.attention.botName == "乙" && c.ui.unreadResolved.orphaned, "倒数中扣住乙不换人")

        c.selectTab(.busy)
        let tb = IslandReplyTarget.forBusy(c.model.state.busy[0])
        c.updateReplyDraft("给丙追加一句", for: tb.draftKey)
        #expect(c.submitReply(tb))
        push(c, bots: [u1, recentBot("丙", sid: "chat-b1", said: "做完了")])

        await replyWaitFor { spy.calls.count == 2 }
        let byBot = Dictionary(uniqueKeysWithValues: spy.calls.map { ($0.bot.name, $0) })
        #expect(byBot["乙"]?.destination == .chat(id: "chat-u2", title: "乙对话"))
        #expect(byBot["乙"]?.message == "给乙的话")
        #expect(byBot["丙"]?.destination == .chat(id: "chat-b1", title: "丙任务"))
        #expect(byBot["丙"]?.message == "给丙追加一句")
        #expect(c.ui.drafts[t1.draftKey] == "给甲的话")
        #expect(c.ui.drafts[t2.draftKey] == nil)
        #expect(c.ui.drafts[tb.draftKey] == nil)
    }

    @Test("高危 2：目标对话确定不了（未读/刚忙完无 sessionId）拦住不发并明说；在忙追加按规则判工作对话或现查主对话")
    func unresolvedChatBlockedAndBusyRouting() async throws {
        let (c, spy) = makeController(undo: 0.05, linger: 0.05)

        let noSidUnread = unreadBot("无会话甲", sid: nil)
        let noSidRecent = recentBot("无会话乙", sid: nil, said: "做完了")
        push(c, bots: [noSidUnread, noSidRecent])
        c.setExpanded(true)
        let tu = IslandReplyTarget.forUnread(c.ui.unreadResolved.page!)
        c.updateReplyDraft("试试发", for: tu.draftKey)
        #expect(!c.submitReply(tu))
        #expect(spy.calls.isEmpty)
        if case .failed(let why, false, false)? = c.ui.replySends[tu.draftKey]?.phase {
            #expect(why.contains("确定不了"))
        } else { Issue.record("未读缺少对话标识应明说失败") }

        let tr = IslandReplyTarget.forRecent(c.model.state.recent[0], isJustDoneBanner: false)
        c.updateReplyDraft("接一句", for: tr.draftKey)
        #expect(!c.submitReply(tr))
        #expect(spy.calls.isEmpty)

        let workerOnly = busyBot("代码助手", workingSid: nil, workers: [
            WorkerStatus(sessionId: "w1", botName: "代码助手", host: .local, role: "施工工人",
                         title: "写测试", isWorking: true, stateSince: Date(), lastSaid: nil, jump: .appOnly)
        ])
        let loose = WorkerStatus(sessionId: "lw1", botName: nil, host: .local, role: "施工工人",
                                 title: "无主任务", isWorking: true, stateSince: Date(), lastSaid: nil, jump: .appOnly)
        push(c, bots: [workerOnly], loose: [loose])
        c.selectTab(.busy)
        c.toggleBusyRow(loose.id)
        #expect(c.ui.expandedBusyId == nil, "不对工人发消息，无主工人行不能展开输入框")

        var homeLookups = 0
        var failHomeLookup = true
        c.actions.homeChatLookup = { _ in
            homeLookups += 1
            if failHomeLookup { throw CLIError.timedOut(8) }
            return "home-fresh-\(homeLookups)"
        }

        let tb = IslandReplyTarget.forBusy(c.model.state.busy[0])
        #expect(tb.useHomeFallback && tb.sessionId == nil)
        c.updateReplyDraft("顺便测深色", for: tb.draftKey)
        #expect(c.submitReply(tb))
        await replyWaitFor { if case .failed? = c.ui.replySends[tb.draftKey]?.phase { return true }; return false }
        if case .failed(let why, let canRetry, let uncertain)? = c.ui.replySends[tb.draftKey]?.phase {
            #expect(canRetry && !uncertain && why.hasPrefix("没发"), "查主对话超时算发送前普通失败，可直接重试")
        } else { Issue.record("应为可重试普通失败") }
        #expect(c.dispatcher.unconfirmed == nil && spy.calls.isEmpty)

        failHomeLookup = false
        c.retryReply(tb.draftKey)
        await replyWaitFor { spy.calls.count == 1 }
        #expect(homeLookups == 2, "每次都现查主对话编号，不缓存")
        try #require(spy.calls.count > 0)
        #expect(spy.calls[0].destination == .home && spy.calls[0].homeChatId == "home-fresh-2")
    }

    @Test("返修 2（P1）：同一机器人两段对话同时在忙，两种遍历顺序下展示对话名与实际发送对话编号严格一致")
    func busyChatTitleMatchesTargetSessionIdInBothTraversalOrders() throws {
        func psJSON(first: (id: String, title: String, started: Int64),
                    second: (id: String, title: String, started: Int64)) -> Data {
            let s = """
            {
              "ok": true,
              "result": {
                "worktrees": [
                  {
                    "bot": "代码助手",
                    "botHome": true,
                    "worktreeId": "folder:code",
                    "agents": [
                      {"orcaSessionId": "\(first.id)", "state": "working", "stateStartedAt": \(first.started), "updatedAt": \(first.started), "activity": {"title": "\(first.title)"}},
                      {"orcaSessionId": "\(second.id)", "state": "working", "stateStartedAt": \(second.started), "updatedAt": \(second.started), "activity": {"title": "\(second.title)"}}
                    ]
                  }
                ]
              }
            }
            """
            return Data(s.utf8)
        }

        // 顺序 1：主对话在前（较早开工），「修登录」在后（较晚开工）→ 发送给 s-login，行标题与输入框对话名均必须标「修登录」。
        let ps1 = try OrcaParser.parsePS(psJSON(first: ("s-home", "Home", 1_700_000_100_000),
                                                second: ("s-login", "修登录", 1_700_000_200_000)), host: .local)
        let isl1 = NotchIsland.build(MonitorSnapshot(hosts: [HostSnapshot(host: .local, reachable: true, bots: ps1.bots)], takenAt: Date()))
        #expect(isl1.busy.first?.workingSessionId == "s-login")
        #expect(isl1.busy.first?.title == "修登录", "目标发 s-login 时在忙列表行标题必须标「修登录」")
        #expect(isl1.busy.first?.chatTitle == "修登录", "目标发 s-login 时输入框上方必须标「修登录」")

        // 顺序 2：「修登录」在前（较早开工），主对话在后（较晚开工）→ 发送给 s-home，行标题与输入框对话名均必须标「主对话」。
        let ps2 = try OrcaParser.parsePS(psJSON(first: ("s-login", "修登录", 1_700_000_100_000),
                                                second: ("s-home", "Home", 1_700_000_200_000)), host: .local)
        let isl2 = NotchIsland.build(MonitorSnapshot(hosts: [HostSnapshot(host: .local, reachable: true, bots: ps2.bots)], takenAt: Date()))
        #expect(isl2.busy.first?.workingSessionId == "s-home")
        #expect(isl2.busy.first?.title == "主对话", "目标发 s-home 时在忙列表行标题必须标「主对话」")
        #expect(isl2.busy.first?.chatTitle == "主对话", "目标发 s-home 时输入框上方必须标「主对话」")
    }
}
