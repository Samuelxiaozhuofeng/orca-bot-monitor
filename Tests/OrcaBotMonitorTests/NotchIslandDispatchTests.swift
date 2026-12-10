import Foundation
import AppKit
import SwiftUI
import Testing
import OrcaMonitorCore
@testable import OrcaBotMonitor

private func pause(_ s: TimeInterval) async { try? await Task.sleep(nanoseconds: UInt64(s * 1_000_000_000)) }

@MainActor
private func waitFor(_ timeout: TimeInterval = 10, _ cond: () -> Bool) async {
    let end = Date().addingTimeInterval(timeout)
    while !cond() && Date() < end { await pause(0.02) }
}

/// 刘海动态岛第二期：派活 3 秒撤销与定死发送对象、与小窗共用防重发、入口改道、数字键拍板、Esc 逐级、空闲热区。
/// 全部离屏、假发送器、独立的设置存储：不碰真实 Orca、不真发。
@MainActor
@Suite("刘海动态岛第二期：派活、入口改道与热区", .serialized)
struct NotchIslandDispatchTests {
    typealias Spy = QuickDispatchTests.Spy
    static let notch = IslandGeometry.screen(frame: CGRect(x: 0, y: 0, width: 1512, height: 982),
                                             safeTop: 32, leftAreaWidth: 680, rightAreaWidth: 680)
    static let external = IslandGeometry.Screen.external(CGRect(x: 0, y: 0, width: 1920, height: 1080))

    let lostLaunch = DispatchReplay.launch(spec: LaunchSpec(agent: "claude", model: nil, worktree: "folder:甲", prompt: "开一段"),
                                           operationId: "op-1")

    @MainActor final class Rig {
        let store: MonitorStore
        let spy = Spy()
        var lookups: [String] = []
        var notices: [String] = []
        var chatDelay: TimeInterval = 0
        init(store: MonitorStore) { self.store = store }
        var c: NotchIslandController { store.island.controller! }
        var m: QuickDispatchModel { store.quick.model }
    }

    static func chats(_ bot: BotStatus) -> ChatList {
        ChatList(home: ChatSummary(id: "\(bot.name)-home", title: "主对话", lastActivity: Date(), lastAsked: "问", lastSaid: "答"),
                 recent: [ChatSummary(id: "\(bot.name)-1", title: "老话题", lastActivity: Date(), lastAsked: "问", lastSaid: "答")])
    }

    private func rig(screen: IslandGeometry.Screen = notch, undo: TimeInterval = 0.2, enabled: Bool = true) -> Rig {
        _ = NSApplication.shared
        let d = UserDefaults(suiteName: "test.island.dispatch.\(UUID())")!
        d.set(enabled, forKey: NotchIslandHub.enabledKey)
        let r = Rig(store: MonitorStore(autoStart: false, defaults: d))
        r.m.chatLoader = { [r] bot in
            if r.chatDelay > 0 { try? await Task.sleep(nanoseconds: UInt64(r.chatDelay * 1e9)) }
            return Self.chats(bot)
        }
        let make = r.store.island.makeController
        r.store.island.makeController = { [r] in
            let c = make!()
            c.screenOverride = screen
            c.replyDispatch = r.spy.send
            c.replyUndoDelay = undo
            c.replyLinger = 0.05
            c.hoverInDelay = 0.06
            c.hoverOutDelay = 0.1
            c.actions.homeChatLookup = { [r] bot in r.lookups.append(bot.name); return "\(bot.name)-looked-up" }
            c.actions.lateNotice = { [r] title, _ in r.notices.append(title) }
            return c
        }
        r.store.island.start(offscreen: true)
        return r
    }

    private func feed(_ r: Rig, bots: [BotStatus], items: [NeedsYouItem] = []) {
        r.store.receive(HostSnapshot(host: .local, reachable: true, bots: bots, needsYou: items, elapsed: 0.1))
    }

    private var idleBots: [BotStatus] { [QuickDispatchTests.localBot("甲"), QuickDispatchTests.localBot("乙", ago: 10)] }

    private func unreadBot(_ name: String, sid: String) -> BotStatus {
        BotStatus(name: name, host: .local, lastActivity: Date(), hasUnread: true, unreadSummary: "来自 \(name) 的未读",
                  unreadChats: [UnreadChat(sessionId: sid, marker: "\(sid)@1", summary: "来自 \(name) 的未读", updatedAt: Date(),
                                           jump: .botChat(bot: name, chatId: sid, host: .local), chatTitle: "开发讨论")])
    }

    private func decision(_ uid: String) -> NeedsYouItem {
        NeedsYouItem(uid: uid, questionKey: "q-\(uid)", botName: "文档助手", host: .local, title: "拍板 \(uid)", summary: "请确认",
                     updatedAt: Date(), jump: .appOnly, chatId: "chat-\(uid)",
                     decisions: [Decision(prompt: "选哪个", options: [.init(label: "好", recommended: true), .init(label: "不好")])])
    }

    private func key(_ chars: String, code: UInt16) -> NSEvent {
        NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil,
                         characters: chars, charactersIgnoringModifiers: chars, isARepeat: false, keyCode: code)!
    }

    /// 快捷键呼出派活并等对话一览到齐，再切到指定目的地。
    private func summonAndType(_ r: Rig, _ text: String, destination: DispatchDestination = .home) async {
        r.store.toggleQuickDispatch()
        await waitFor { r.m.chats != nil }
        if let i = r.m.destinations.firstIndex(of: destination) { r.m.setDestination(i) }
        r.m.text = text
    }

    // MARK: - 风险 1：重复发送 / 发错对象

    @Test("倒数期间连按回车只算一次；到点只经共享发送器发一次，发完清空输入")
    func repeatedEnterSendsOnce() async throws {
        let r = rig()
        feed(r, bots: idleBots)
        await summonAndType(r, "整理桌面")
        #expect(r.c.submitDispatch(forceNew: false))
        #expect(!r.c.submitDispatch(forceNew: false))
        #expect(r.c.handleDispatchKey(.enter) || true)
        #expect(r.spy.calls.isEmpty, "倒数中一条都没发")
        await waitFor { r.spy.calls.count >= 1 && r.m.text.isEmpty }
        await pause(0.3)
        #expect(r.spy.calls.count == 1)
        try #require(r.spy.calls.count > 0)
        #expect(r.spy.calls[0].bot.name == "甲" && r.spy.calls[0].destination == .home && r.spy.calls[0].message == "整理桌面")
        #expect(r.spy.calls[0].homeChatId == "甲-home")
        #expect(r.m.text.isEmpty)
    }

    @Test("撤销后不发、字原样留着；换成乙再发 → 发给乙")
    func undoThenChangeBot() async {
        let r = rig()
        feed(r, bots: idleBots)
        await summonAndType(r, "整理桌面")
        r.c.submitDispatch(forceNew: false)
        r.c.undoDispatch()
        await pause(0.35)
        #expect(r.spy.calls.isEmpty && r.m.text == "整理桌面" && r.c.dispatchState.send == nil)
        r.m.text = ""
        _ = r.m.handle(.tab(back: false))
        await waitFor { r.m.chats != nil && r.m.current?.name == "乙" }
        r.m.text = "整理桌面"
        r.c.submitDispatch(forceNew: false)
        await waitFor { r.spy.calls.count == 1 }
        #expect(r.spy.calls.first?.bot.name == "乙")
    }

    @Test("按下回车即定死对象：倒数中换机器人 / 换对话 / 改字 / 后台刷新让甲消失，到点仍原样发给甲的主对话")
    func targetFrozenDuringCountdown() async {
        let r = rig(undo: 0.3)
        feed(r, bots: idleBots)
        await summonAndType(r, "整理桌面")
        r.c.submitDispatch(forceNew: false)
        _ = r.m.handle(.tab(back: false))
        await waitFor { r.m.chats != nil }
        r.m.setDestination(r.m.destinations.count - 1)
        r.m.text = "另一句"
        feed(r, bots: [QuickDispatchTests.localBot("乙")])       // 甲从列表里没了
        await waitFor { r.spy.calls.count == 1 }
        await pause(0.1)
        let call = r.spy.calls.first
        #expect(call?.bot.name == "甲" && call?.destination == .home && call?.message == "整理桌面" && call?.homeChatId == "甲-home")
        #expect(r.m.text == "另一句", "主人改过的字不被发完清空")
    }

    @Test("对话一览还没到就按回车发主对话：到点现查主对话编号再发，查的是定死的那个机器人")
    func lateChatsLookUpHome() async {
        let r = rig()
        r.chatDelay = 1.0
        feed(r, bots: idleBots)
        r.store.toggleQuickDispatch()
        r.m.setDestination(r.m.destinations.firstIndex(of: .home)!)
        r.m.text = "整理桌面"
        #expect(r.m.chats == nil)
        r.c.submitDispatch(forceNew: false)
        await waitFor { r.spy.calls.count == 1 }
        #expect(r.lookups == ["甲"] && r.spy.calls.first?.homeChatId == "甲-looked-up")
    }

    @Test("岛上结果不明后，小窗原样再发被拦（共用一份防重发记录）；换句话照常发")
    func uncertainInIslandBlocksQuickWindow() async {
        let r = rig()
        feed(r, bots: idleBots)
        await summonAndType(r, "整理桌面")
        r.spy.results = [.failure(DispatchFailure(why: "可能已经发出", uncertain: true))]
        r.c.submitDispatch(forceNew: false)
        await waitFor { if case .failed? = r.c.dispatchState.send?.phase { return true }; return false }
        guard case .failed(_, _, _, let uncertain)? = r.c.dispatchState.send?.phase else { Issue.record("应是结果不明"); return }
        #expect(uncertain)
        // 同一个 QuickDispatchModel / SharedDispatcher：小窗用的就是它。
        #expect(r.m === r.c.quickModel && r.c.dispatcher === r.m.dispatcher)
        r.m.text = "整理桌面"
        if let i = r.m.destinations.firstIndex(of: .home) { r.m.setDestination(i) }
        #expect(!(await r.m.send(using: r.spy.send)))
        #expect(r.spy.calls.count == 1 && r.m.phase == .failed(bot: "甲", why: QuickDispatchModel.unconfirmedBlocked, canRetry: false))
        // 岛上原样再发也拦。
        r.m.text = "整理桌面"
        r.c.dispatchEdited()
        r.c.submitDispatch(forceNew: false)
        await waitFor { if case .failed? = r.c.dispatchState.send?.phase { return true }; return false }
        #expect(r.spy.calls.count == 1)
    }

    @Test("小窗开新对话回执丢了：岛上原样 ⌘↵ 只重放那一次，不另开一段")
    func lostNewChatReceiptReplaysOnly() async throws {
        let r = rig()
        feed(r, bots: idleBots)
        r.m.load(r.store.allBots)
        await waitFor { r.m.chats != nil }
        r.m.text = "开一段"
        r.spy.results = [.failure(DispatchFailure(why: "可能已经开出来了", uncertain: true, replay: lostLaunch))]
        _ = await r.m.send(forceNew: true, using: r.spy.send)
        r.store.toggleQuickDispatch()
        await waitFor { r.m.chats != nil }
        r.m.text = "开一段"
        r.c.submitDispatch(forceNew: true)
        await waitFor { r.spy.calls.count == 2 }
        try #require(r.spy.calls.count > 1)
        #expect(r.spy.calls[1].bot.name == "甲" && r.spy.calls[1].destination == .newChat && r.spy.calls[1].replay == lostLaunch)
    }

    @Test("VPS 机器人按 ⌘↵：直接说明没有新对话，一条不发")
    func vpsHasNoNewChat() async {
        let r = rig()
        let cloud = BotStatus(name: "云端", host: .remote("vps"), lastActivity: Date())
        r.store.receive(HostSnapshot(host: .remote("vps"), reachable: true, bots: [cloud], elapsed: 0.1))
        r.store.toggleQuickDispatch()
        r.m.text = "整理"
        #expect(!r.c.submitDispatch(forceNew: true))
        #expect(r.spy.calls.isEmpty)
        guard case .failed(_, let why, _, _)? = r.c.dispatchState.send?.phase else { Issue.record("应有说明"); return }
        #expect(why.contains("VPS"))
    }

    // MARK: - 风险 2：入口冲突

    @Test("开关开：快捷键进岛（空闲 = 主页卡）并聚焦派活输入框，小窗不出；岛拿着键盘再按 = 收起并还键盘、撤键盘监听")
    func hotKeyRoutesToIsland() async {
        let r = rig()
        feed(r, bots: idleBots)
        #expect(r.store.islandEntry != nil)
        r.store.toggleQuickDispatch()
        #expect(r.c.ui.expanded && r.c.ui.home && r.c.ui.hasKeyboard && r.c.panel?.allowsKey == true)
        #expect(r.c.ui.focusedDraftKey == IslandDispatchState.draftKey)
        #expect(r.store.quick.panelFrame == .zero && !r.store.quick.isShown, "小窗一次都没建")
        r.m.text = "打了一半"
        r.store.toggleQuickDispatch()
        #expect(!r.c.ui.expanded && !r.c.ui.hasKeyboard && r.c.keyMonitor == nil && r.c.panel?.allowsKey == false)
        r.store.toggleQuickDispatch()
        #expect(r.m.text == "打了一半", "收起再呼出草稿还在")
    }

    @Test("岛有内容时快捷键落在「派活」页签（即使有拍板）；面板「派活」按钮同样进岛")
    func hotKeyLandsOnDispatchTab() async {
        let r = rig()
        feed(r, bots: idleBots, items: [decision("a")])
        r.store.openQuickDispatch()
        #expect(r.c.ui.expanded && !r.c.ui.home && r.c.ui.activeTab == .dispatch && r.c.ui.hasKeyboard)
        #expect(r.store.quick.panelFrame == .zero)
    }

    @Test("开关关：入口一律是原来的小窗，岛整个拆掉、热区停")
    func switchOffUsesQuickWindow() async {
        let r = rig()
        feed(r, bots: idleBots)
        let hz = r.c.dispatchState
        #expect(hz.hotZoneWanted)
        r.store.showNotchIsland = false
        #expect(r.store.islandEntry == nil && r.store.island.controller == nil)
        #expect(!hz.hotZoneWanted && !hz.hotZone.isRunning)
    }

    @Test("面板「回复」未读：进岛落在那段对话的未读页，带上原文，回复框聚焦")
    func panelReplyLandsOnUnread() async {
        let r = rig()
        r.store.setPanelVisible(true)
        feed(r, bots: [unreadBot("甲", sid: "s-a"), unreadBot("乙", sid: "s-b")])
        guard let a = r.store.panel.attention.first(where: { $0.kind == .unread && $0.botName == "乙" }) else {
            Issue.record("面板应有乙的未读"); return
        }
        r.store.openQuickDispatchForReply(a, replyText: "乙的完整回复")
        #expect(r.c.ui.expanded && r.c.ui.activeTab == .unread && r.c.ui.hasKeyboard)
        #expect(r.c.ui.unreadResolved.page?.attention.id == a.id)
        #expect(r.c.ui.focusedDraftKey == IslandDraftKey.unread(a))
        if let p = r.c.ui.unreadResolved.page { #expect(r.c.ui.unreadContent[IslandUIState.unreadKey(p)] == .loaded("乙的完整回复")) }
        #expect(r.store.quick.panelFrame == .zero)
    }

    @Test("面板「回复」拍板：进岛落在那件的「自己写回复」")
    func panelReplyLandsOnDecisionInput() async {
        let r = rig()
        r.store.setPanelVisible(true)
        feed(r, bots: [], items: [decision("a"), decision("b")])
        guard let a = r.store.panel.attention.first(where: { $0.kind == .needsYou && $0.item?.uid == "b" }) else {
            Issue.record("面板应有拍板 b"); return
        }
        r.store.openQuickDispatchForReply(a)
        #expect(r.c.ui.activeTab == .decision && r.c.ui.decisionResolved.page?.item?.uid == "b")
        #expect(r.c.ui.inputOpen && r.c.ui.hasKeyboard)
    }

    @Test("数字键：只在拍板页、没在输入时选项；派活页 / 输入中不算")
    func digitsChooseOnlyOnDecision() async {
        let r = rig()
        feed(r, bots: [], items: [decision("a")])
        r.store.toggleQuickDispatch()
        _ = r.c.handleDispatchKey(.escape)           // 退出派活输入框，键盘仍在岛上
        #expect(r.c.ui.focusedDraftKey == nil && r.c.ui.hasKeyboard)
        #expect(!r.c.handleKeyEvent(key("1", code: 18)), "派活页数字不选")
        #expect(r.c.handleKeyEvent(key("", code: 123)))   // ← 换到拍板
        #expect(r.c.ui.activeTab == .decision)
        r.c.openInput()
        #expect(!r.c.chooseOption(1), "输入中数字照常打字")
        r.c.closeInput()
        r.c.ui.keyboardSummoned = true
        #expect(r.c.handleKeyEvent(key("2", code: 19)))
        let entry = r.store.replies.outbox.entries.values.first
        #expect(entry?.answer == "不好")
        if case .counting? = entry?.phase {} else { Issue.record("应走原拍板通道倒数") }
        r.c.undo()
    }

    @Test("Esc 逐级：收下拉 → 退出输入框（键盘仍在）→ 收起整个岛并还键盘")
    func escLadder() async {
        let r = rig()
        feed(r, bots: idleBots)
        r.store.toggleQuickDispatch()
        r.m.toggleMenu(.bot)
        #expect(r.c.handleDispatchKey(.escape) && r.m.menu == nil && r.c.ui.focusedDraftKey == IslandDispatchState.draftKey)
        #expect(r.c.handleDispatchKey(.escape) && r.c.ui.focusedDraftKey == nil && r.c.ui.hasKeyboard && r.c.ui.expanded)
        #expect(r.c.handleKeyEvent(key("\u{1b}", code: 53)))
        #expect(!r.c.ui.expanded && !r.c.ui.hasKeyboard && r.c.keyMonitor == nil)
    }

    // MARK: - 风险 3：热区

    @Test("热区：空闲刘海屏才要；岛一有内容立刻停、回空闲再开；锁屏 / 外接屏不要")
    func hotZoneLifecycle() async {
        let r = rig()
        feed(r, bots: idleBots)
        let s = r.c.dispatchState
        #expect(s.hotZoneWanted)
        feed(r, bots: [unreadBot("甲", sid: "s-a")])
        #expect(!s.hotZoneWanted)
        feed(r, bots: idleBots)
        await waitFor { !r.c.isShown }
        #expect(s.hotZoneWanted)
        r.c.setPaused(true)
        #expect(!s.hotZoneWanted)
        r.c.setPaused(false)
        #expect(s.hotZoneWanted)
        let ext = rig(screen: Self.external)
        feed(ext, bots: idleBots)
        #expect(!ext.c.dispatchState.hotZoneWanted)
        #expect(!s.hotZone.isRunning && !ext.c.dispatchState.hotZone.isRunning, "离屏时不建真窗口")
    }

    @Test("悬停呼出主页卡不拿键盘；移开就收、不留键盘窗口；有草稿时不收")
    func hoverHomeCollapses() async {
        let r = rig()
        feed(r, bots: idleBots)
        r.c.summonFromHotZone()
        #expect(r.c.ui.home && r.c.ui.expanded && !r.c.ui.hasKeyboard && r.c.panel?.allowsKey == false && r.c.keyMonitor == nil)
        #expect(!r.c.dispatchState.hotZoneWanted)
        r.c.pointerExited()
        await waitFor { !r.c.ui.expanded }
        #expect(!r.c.ui.home && !r.c.isShown && r.c.panel?.isKeyWindow != true && r.c.dispatchState.hotZoneWanted)
        r.c.summonFromHotZone()
        await waitFor { r.m.current != nil }
        r.m.text = "草稿"
        r.c.pointerExited()
        await pause(0.35)
        #expect(r.c.ui.expanded, "有草稿不收")
    }

    @Test("岛和热区都不算「窗口开着」：呼出主页卡后排程条件不变")
    func islandIsNotAnOpenWindow() async {
        let r = rig()
        feed(r, bots: idleBots)
        r.store.toggleQuickDispatch()
        r.store.schedule()
        #expect(!r.store.planner.conditions.windowsOpen)
    }
    // MARK: - 双审补修（修前红、修后绿）

    /// 派活卡此刻有没有可输入的输入框（在画出来的视图树里找岛的输入框）。
    private func hasComposer(_ card: IslandDispatchCard) -> Bool {
        let host = NSHostingView(rootView: card.frame(width: 396))
        host.frame = NSRect(x: 0, y: 0, width: 396, height: 400)
        host.layoutSubtreeIfNeeded()
        func find(_ v: NSView) -> Bool { v is IslandReplyTextView || v.subviews.contains(where: find) }
        return find(host)
    }

    @Test("小窗刚发出还没回执时进岛：岛上不接受再发同一段话，卡上显示发送中、没有可点的发送")
    func quickWindowInFlightBlocksIsland() async {
        let r = rig(undo: 0.05)
        feed(r, bots: idleBots)
        r.m.load(r.store.allBots)
        await waitFor { r.m.chats != nil }
        r.m.text = "整理桌面"
        var calls = 0
        let slow: (DispatchRequest) async -> Result<DispatchReceipt, DispatchFailure> = { _ in
            calls += 1
            try? await Task.sleep(nanoseconds: 600_000_000)
            return .success(DispatchReceipt(chatId: "c-1"))
        }
        let windowSend = Task { _ = await r.m.send(using: slow) }
        await waitFor { r.m.isSending }
        r.store.toggleQuickDispatch()
        r.m.text = "整理桌面"
        #expect(!r.c.submitDispatch(forceNew: false), "共享模型在途时不接")
        #expect(!hasComposer(IslandDispatchCard(model: r.m, status: r.c.dispatchState.send?.phase)), "发送中不给输入框和发送")
        await windowSend.value
        await pause(0.2)
        #expect(calls == 1)
    }

    @Test("悬停展开有内容的岛后点「派活」页签：立刻装上机器人列表，不等后台同步")
    func dispatchTabLoadsBotsImmediately() async {
        let r = rig()
        feed(r, bots: idleBots, items: [decision("a")])
        r.c.setExpanded(true)
        #expect(r.m.current == nil)
        r.c.selectTab(.dispatch)
        #expect(r.m.current?.name == "甲" && r.m.bots.count == 2)
    }

    @Test("开新对话回执带警告：警告条留着，下面照常能输入下一件；开始输入警告让位")
    func warningSentKeepsComposer() async {
        let r = rig(undo: 0.05)
        feed(r, bots: idleBots)
        await summonAndType(r, "开一段", destination: .newChat)
        r.spy.results = [.success(DispatchReceipt(chatId: "new-1", warning: .promptNotDelivered))]
        r.c.submitDispatch(forceNew: false)
        await waitFor { if case .sent? = r.c.dispatchState.send?.phase { return !r.c.dispatchState.lingering }; return false }
        guard case .sent(let s)? = r.c.dispatchState.send?.phase else { Issue.record("应已发出"); return }
        #expect(s.warning == .promptNotDelivered)
        #expect(hasComposer(IslandDispatchCard(model: r.m, status: r.c.dispatchState.send?.phase)))
        r.m.text = "下一件"
        r.c.dispatchEdited()
        #expect(r.c.dispatchState.send == nil)
    }
}
