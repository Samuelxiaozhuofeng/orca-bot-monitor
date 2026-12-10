import Foundation
import AppKit
import UserNotifications
import Testing
import OrcaMonitorCore
@testable import OrcaBotMonitor

private func uiPause(_ s: TimeInterval) async {
    try? await Task.sleep(nanoseconds: UInt64(s * 1_000_000_000))
}

@MainActor
private func uiWaitFor(_ timeout: TimeInterval = 10, _ cond: () -> Bool) async {
    let end = Date().addingTimeInterval(timeout)
    while !cond() && Date() < end { await uiPause(0.03) }
}

/// 刘海动态岛第一期：焦点接管与 Esc 逐级收起、输入法与多行度量、刚忙完 4 秒悬停、拍板再提醒、轻页签。
@MainActor
@Suite("刘海动态岛第一期：焦点、页签、刚忙完与再提醒", .serialized)
struct NotchIslandInteractionTests {
    let protoScreen = IslandGeometry.screen(
        frame: CGRect(x: 0, y: 0, width: 1512, height: 982),
        safeTop: 32, leftAreaWidth: 680, rightAreaWidth: 680
    )

    private func makeStore() -> MonitorStore {
        MonitorStore(autoStart: false, defaults: UserDefaults(suiteName: "test.island.ui.\(UUID())")!)
    }

    private func makeController(
        undo: TimeInterval = 0.05,
        linger: TimeInterval = 0.05,
        // 假发送在主线程跑：测试里记账的数组不会被后台线程同时改
        onSend: (@MainActor (DispatchRequest) async -> Result<DispatchReceipt, DispatchFailure>)? = nil
    ) -> NotchIslandController {
        _ = NSApplication.shared
        let replies = ReplyCenter(sender: MessageSender(runner: DebugSendRunner()), undoDelay: undo, linger: linger)
        let c = NotchIslandController(
            model: NotchIslandModel(),
            replies: replies,
            reader: FullMessageReader(runner: SessionEchoReader()),
            dispatcher: SharedDispatcher()
        )
        if let onSend { c.replyDispatch = { await onSend($0) } } else { c.replyDispatch = { _ in .success(DispatchReceipt(chatId: "ok-1")) } }
        c.replyUndoDelay = undo
        c.replyLinger = linger
        c.hoverInDelay = 0.06
        c.hoverOutDelay = 0.1
        c.screenOverride = protoScreen
        c.start(offscreen: true)
        return c
    }

    private func unreadBot(_ name: String, sid: String, minutesAgo: Double = 1) -> BotStatus {
        let now = Date()
        return BotStatus(
            name: name, host: .local, lastActivity: now.addingTimeInterval(-minutesAgo * 60),
            hasUnread: true, unreadSummary: "来自 \(name) 的未读",
            unreadChats: [UnreadChat(
                sessionId: sid, marker: "\(sid)@1", summary: "来自 \(name) 的未读",
                updatedAt: now.addingTimeInterval(-minutesAgo * 60),
                jump: .botChat(bot: name, chatId: sid, host: .local),
                chatTitle: "开发讨论"
            )]
        )
    }

    private func busyBot(_ name: String, workingSid: String) -> BotStatus {
        var b = BotStatus(
            name: name, host: .local, isWorking: true, workingTitles: ["整理待办"],
            workingSince: Date().addingTimeInterval(-300), lastActivity: Date().addingTimeInterval(-60),
            workingJump: .botChat(bot: name, chatId: workingSid, host: .local)
        )
        b.workingChatIds = [workingSid]
        return b
    }

    private func recentBot(_ name: String, sid: String, said: String = "都做完了", minutesAgo: Double = 10) -> BotStatus {
        var b = BotStatus(
            name: name, host: .local, isWorking: false,
            lastActivity: Date().addingTimeInterval(-minutesAgo * 60),
            lastSaid: said, lastTopic: "旧话题"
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

    private func push(_ c: NotchIslandController, bots: [BotStatus] = [], items: [NeedsYouItem] = [], justDone: String? = nil) {
        let old = c.model.state
        let snap = MonitorSnapshot(hosts: [HostSnapshot(host: .local, reachable: true, bots: bots, needsYou: items)], takenAt: Date())
        let next = NotchIsland.build(snap, justDone: justDone)
        if c.model.update(next) { c.stateChanged(from: old) } else { c.render(duration: 0) }
    }

    @Test("高危 3：未读展开默认不抢焦点；点进输入框才拿键盘；有草稿/焦点移开不收；Esc 逐级收起；空框 ←→ 翻页")
    func focusEscAndArrowPaging() async {
        let c = makeController()
        let u1 = unreadBot("甲", sid: "c1", minutesAgo: 3)
        let u2 = unreadBot("乙", sid: "c2", minutesAgo: 1)
        push(c, bots: [u1, u2])

        c.setExpanded(true)
        #expect(c.panel?.canBecomeKey == false, "未读展开默认不抢焦点")
        let k1 = IslandDraftKey.unread(c.ui.unreadResolved.page!.attention)

        c.focusReplyInput(k1)
        #expect(c.panel?.canBecomeKey == true && c.ui.hasKeyboard)
        c.pointerExited()
        await uiPause(0.2)
        #expect(c.ui.expanded, "输入框聚焦时鼠标移开不收")

        #expect(c.handleKey(.right) == .flipped)
        #expect(c.ui.unreadResolved.page?.attention.botName == "乙")

        let k2 = IslandDraftKey.unread(c.ui.unreadResolved.page!.attention)
        c.focusReplyInput(k2)
        c.updateReplyDraft("有字", for: k2)
        #expect(c.handleKey(.left) == .passThrough)
        #expect(c.ui.unreadResolved.page?.attention.botName == "乙")

        #expect(c.handleKey(.escape) == .exitedInput)
        #expect(c.panel?.canBecomeKey == false && !c.ui.hasKeyboard && c.ui.focusedDraftKey == nil)
        #expect(c.ui.expanded, "Esc 第一下只退出输入框、不立即收岛")

        #expect(c.handleKey(.escape) == .collapsedIsland)
        #expect(!c.ui.expanded && c.panel?.canBecomeKey == false)

        c.setExpanded(true)
        push(c, bots: [u2])
        let onlyTarget = IslandReplyTarget.forUnread(c.ui.unreadResolved.page!)
        c.focusReplyInput(onlyTarget.draftKey)
        c.updateReplyDraft("收到", for: onlyTarget.draftKey)
        #expect(c.handleKey(.enter) == .submitted)
        await uiWaitFor { !c.ui.expanded }
        #expect(c.panel?.canBecomeKey == false && !c.ui.hasKeyboard, "发完自动收起绝不残留键盘窗口")
    }

    @Test("高危 3：中文输入法组字（hasMarkedText）、⇧↵ 换行与 1～4 行自动增高上限 88pt")
    func imeMarkedTextAndShiftEnter() {
        let tv = IslandReplyTextView(frame: NSRect(x: 0, y: 0, width: 260, height: 32))
        tv.setMarkedText("zhongwen", selectedRange: NSRange(location: 8, length: 0), replacementRange: NSRange(location: 0, length: 0))
        #expect(tv.hasMarkedText(), "组字态可被 NSTextView.hasMarkedText 识别，keyMonitor 据此放行回车与 Esc")
        tv.unmarkText()
        #expect(!tv.hasMarkedText())

        let plainEnter = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                                          timestamp: 0, windowNumber: 0, context: nil,
                                          characters: "\r", charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36)!
        let shiftEnter = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [.shift],
                                          timestamp: 0, windowNumber: 0, context: nil,
                                          characters: "\r", charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36)!
        #expect(NotchIslandController.islandKey(plainEnter) == .enter)
        #expect(NotchIslandController.islandKey(shiftEnter) == nil)

        let m1 = IslandInputMetrics.measure(text: "第一行", width: 280)
        let m3 = IslandInputMetrics.measure(text: "一\n二\n三", width: 280)
        let m8 = IslandInputMetrics.measure(text: (1...8).map { "第 \($0) 行" }.joined(separator: "\n"), width: 280)
        #expect(m1.height < m3.height && m3.height <= 88 && !m3.isScrollable)
        #expect(m8.height <= 88 && m8.isScrollable)
    }

    @Test("刚忙完 4 秒内悬停停计时并展开接话；看了没打字移开 280ms 直接收回；只有刚忙完时平时仍完全隐藏")
    func justDoneHoverPauseAndIdleHidden() async {
        let store = makeStore()
        store.island.justDoneDuration = 0.25
        store.island.makeController = {
            let c = NotchIslandController(model: store.island.model, replies: store.replies,
                                          reader: store.preview.reader, dispatcher: store.dispatcher)
            c.screenOverride = protoScreen
            c.hoverInDelay = 0.06
            c.hoverOutDelay = 0.1
            c.actions.pauseJustDone = { [weak store] in store?.island.pauseJustDoneTimer() }
            c.actions.clearJustDone = { [weak store] in store?.island.clearJustDone() }
            return c
        }
        store.island.start(offscreen: true)
        let c = store.island.controller!

        let doneBot = recentBot("笔记整理", sid: "chat-note", said: "今天的 6 篇摘录已归类完成。")
        store.receive(HostSnapshot(host: .local, reachable: true, bots: [doneBot], elapsed: 0.2))
        #expect(store.island.model.state.mode == .hidden && !c.isShown)

        store.receive(HostSnapshot(host: .local, reachable: true, bots: [busyBot("笔记整理", workingSid: "chat-note")], elapsed: 0.2))
        store.receive(HostSnapshot(host: .local, reachable: true, bots: [doneBot], elapsed: 0.2))
        #expect(store.island.model.state.mode == .justDone)
        #expect(store.island.model.state.justDoneDetail?.lastSaid.contains("6 篇摘录") == true)

        c.pointerEntered()
        await uiWaitFor { c.ui.expanded }
        #expect(c.ui.expanded && c.ui.activeTab == .recent && c.ui.mode == .justDone)

        c.pointerExited()
        await uiWaitFor { !c.ui.expanded && store.island.model.state.mode == .hidden }
        #expect(store.island.justDone == nil && !c.isShown)
    }

    @Test("拍板卡「30 分钟后再提醒」：从岛暂隐切下一件、面板不受影响、排系统通知、到点自动回到岛上")
    func decisionSnoozeHidesOnIslandKeepsPanelAndWakes() async {
        let store = makeStore()
        store.island.snoozeDuration = 0.25
        var snoozedNotifs: [(id: String, title: String, delay: TimeInterval)] = []
        store.notifier.onScheduleSnooze = { id, content, delay in
            snoozedNotifs.append((id, content.title, delay))
        }
        store.island.start(offscreen: true)
        store.setPanelVisible(true)

        let a = decisionItem("a", bot: "文档助手", minutesAgo: 5)
        let b = decisionItem("b", bot: "代码助手", minutesAgo: 2)
        store.receive(HostSnapshot(host: .local, reachable: true, bots: [], needsYou: [a, b], elapsed: 0.2))
        let c = store.island.controller!
        c.setExpanded(true)
        #expect(c.ui.decisionResolved.page?.item?.uid == "a")

        c.snoozeCurrentDecision()
        #expect(c.ui.decisionResolved.page?.item?.uid == "b")
        #expect(store.island.model.state.decisionPages.map { $0.item?.uid } == ["b"])
        #expect(store.panel.attention.count == 2, "面板里那张卡不受影响")
        #expect(snoozedNotifs.count == 1 && snoozedNotifs[0].title.contains("文档助手"))

        await uiWaitFor { store.island.model.state.decisionPages.count == 2 }
        #expect(store.island.model.state.decisionPages.map { $0.item?.uid } == ["a", "b"])
    }

    @Test("顶部轻页签：只显示有内容的类别、优先级 拍板>未读>在忙>刚忙完、刚忙完最多 3 条且排除已归档与超过 24 小时")
    func topTabsAndRecentFiltering() {
        let now = Date()
        let bots: [BotStatus] = [
            busyBot("忙一", workingSid: "w1"),
            recentBot("近1", sid: "r1", minutesAgo: 5),
            recentBot("近2", sid: "r2", minutesAgo: 15),
            recentBot("近3", sid: "r3", minutesAgo: 30),
            recentBot("近4", sid: "r4", minutesAgo: 45),
            recentBot("归档机", sid: "r5", minutesAgo: 2),
            recentBot("旧机", sid: "r6", minutesAgo: 60 * 30),
        ]
        var archive = ArchiveBook()
        archive.archive(bots[5], now: now)
        let snap = MonitorSnapshot(
            hosts: [HostSnapshot(host: .local, reachable: true, bots: bots, needsYou: [decisionItem("x")])],
            takenAt: now
        )
        let st = NotchIsland.build(snap, now: now, archive: archive)
        #expect(st.availableTabs == [.decision, .busy, .recent], "没有未读时只显示 拍板/在忙/刚忙完")
        #expect(st.defaultTab == .decision)
        #expect(st.recent.map(\.name) == ["近1", "近2", "近3"], "最多 3 条、按时间倒序、排除已归档和超 24 小时")
    }

    @Test("返修 3（P1）：倒数与发送中点「标为已读」被拦截置灰、不会把话悄悄丢掉；拍板再提醒与刚忙完收起同理")
    func markReadAndSnoozeBlockedDuringCountdownAndSending() async {
        var sent1: [DispatchRequest] = []
        let c = makeController(undo: 0.2, linger: 0.05) { req in
            sent1.append(req); return .success(DispatchReceipt(chatId: "chat-keep"))
        }
        var marked: [String] = []
        c.actions.markRead = { marked.append($0.id) }

        // A. 未读倒数中点「标为已读」：被拦截，消息照常发出，绝不静默丢失。
        push(c, bots: [unreadBot("代码助手", sid: "chat-keep")])
        c.setExpanded(true)
        let page = c.ui.unreadResolved.page!
        let target = IslandReplyTarget.forUnread(page)
        c.updateReplyDraft("千万别丢", for: target.draftKey)
        #expect(c.submitReply(target))
        #expect(!c.canMarkRead(page), "倒数中「标为已读」应置灰不可点")
        c.markRead(page)
        #expect(marked.isEmpty, "倒数中点标为已读不能触发标已读")
        await uiWaitFor { sent1.count == 1 }
        #expect(sent1.first?.message == "千万别丢", "倒数中点标为已读不能悄悄丢掉这句话")
        await uiWaitFor { marked == ["unread|local|代码助手"] }

        // B. 未读发送中（网络在途）点「标为已读」：同样被拦截。
        var releaseSend: CheckedContinuation<Result<DispatchReceipt, DispatchFailure>, Never>?
        let c2 = makeController(undo: 0.01, linger: 0.05) { _ in
            await withCheckedContinuation { cont in releaseSend = cont }
        }
        var marked2: [String] = []
        c2.actions.markRead = { marked2.append($0.id) }
        push(c2, bots: [unreadBot("代码助手", sid: "chat-inflight")])
        c2.setExpanded(true)
        let page2 = c2.ui.unreadResolved.page!
        let target2 = IslandReplyTarget.forUnread(page2)
        c2.updateReplyDraft("发送中别丢", for: target2.draftKey)
        #expect(c2.submitReply(target2))
        await uiWaitFor { if case .sending? = c2.ui.replySends[target2.draftKey]?.phase { return true }; return false }
        #expect(!c2.canMarkRead(page2), "发送中「标为已读」应置灰不可点")
        c2.markRead(page2)
        #expect(marked2.isEmpty)
        releaseSend?.resume(returning: .success(DispatchReceipt(chatId: "chat-inflight")))
        await uiWaitFor { marked2 == ["unread|local|代码助手"] }

        // C. 拍板倒数中点「30 分钟后再提醒」：被拦截，避免正在发回答时把事项藏走并排通知。
        let c3 = makeController(undo: 0.4, linger: 0.05)
        var snoozed = 0
        c3.actions.snoozeDecision = { _ in snoozed += 1 }
        push(c3, items: [decisionItem("d-hold")])
        c3.setExpanded(true)
        let dp = c3.ui.decisionResolved.page!
        #expect(c3.choose("好"))
        #expect(!c3.canSnoozeDecision(dp), "拍板倒数中「30 分钟后再提醒」应置灰不可点")
        c3.snoozeCurrentDecision()
        #expect(snoozed == 0 && c3.ui.expanded)
        c3.undo()

        // D. 刚忙完单卡倒数中点「收起」：被拦截，防止藏掉撤销按钮。
        var sent4: [DispatchRequest] = []
        let c4 = makeController(undo: 0.15, linger: 0.05) { req in
            sent4.append(req); return .success(DispatchReceipt(chatId: "chat-jd"))
        }
        var cleared = 0
        c4.actions.clearJustDone = { cleared += 1 }
        push(c4, bots: [recentBot("笔记整理", sid: "chat-jd", said: "做完了")], justDone: "笔记整理")
        c4.setExpanded(true)
        let jdTarget = IslandReplyTarget.forRecent(c4.model.state.justDoneDetail!, isJustDoneBanner: true)
        c4.updateReplyDraft("顺手接一句", for: jdTarget.draftKey)
        #expect(c4.submitReply(jdTarget))
        #expect(!c4.canDismissJustDone, "刚忙完单卡倒数中「收起」应置灰不可点")
        c4.dismissJustDone()
        #expect(cleared == 0 && c4.ui.expanded)
        await uiWaitFor { sent4.count == 1 }
        #expect(sent4.first?.message == "顺手接一句")
    }

    @Test("复审残留 2：多问题拍板事项第一问倒数中，翻到同事项第二问时「30 分钟后再提醒」同样不可点且拦住")
    func multiQuestionDecisionSnoozeBlockedWhenOtherQuestionInFlight() async {
        let c = makeController(undo: 0.4, linger: 0.05)
        var snoozed = 0
        c.actions.snoozeDecision = { _ in snoozed += 1 }
        let multi = NeedsYouItem(
            uid: "multi-1", questionKey: "q-multi", botName: "文档助手", host: .local,
            title: "两问拍板", summary: "有两个问题", updatedAt: Date(), jump: .appOnly, chatId: "chat-m1",
            decisions: [
                Decision(prompt: "第一问", options: [.init(label: "选A", recommended: true)]),
                Decision(prompt: "第二问", options: [.init(label: "选B", recommended: true)]),
            ]
        )
        push(c, items: [multi])
        c.setExpanded(true)
        #expect(c.ui.decisionResolved.page?.question == 0)
        #expect(c.choose("选A"))

        // 翻到同事项第二问：第一问仍在倒数中，第二问上也绝不能点「30 分钟后再提醒」把整件藏走。
        c.next()
        let p2 = c.ui.decisionResolved.page!
        #expect(p2.question == 1)
        #expect(!c.canSnoozeDecision(p2), "同事项第一问在倒数中，第二问的「30 分钟后再提醒」必须置灰不可点")
        c.snoozeCurrentDecision()
        #expect(snoozed == 0 && c.ui.expanded)

        // 翻回第一问仍可撤销；撤销后第二问恢复可再提醒。
        c.previous()
        c.undo()
        c.next()
        #expect(c.canSnoozeDecision(c.ui.decisionResolved.page!))
    }
}
