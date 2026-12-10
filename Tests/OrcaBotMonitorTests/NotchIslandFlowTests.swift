import Foundation
import AppKit
import Combine
import Testing
import OrcaMonitorCore
@testable import OrcaBotMonitor

/// 只让出主线程等一会儿（不阻塞主线程跑 RunLoop，免得拖慢并行跑的其它界面测试）。
private func spin(_ s: TimeInterval) async {
    try? await Task.sleep(nanoseconds: UInt64(s * 1_000_000_000))
}

/// 等到条件成立（最多 timeout 秒）；整套测试并行跑时定时器会晚一点到。
@MainActor
private func waitUntil(_ timeout: TimeInterval = 10, _ cond: () -> Bool) async {
    let end = Date().addingTimeInterval(timeout)
    while !cond() && Date() < end { await spin(0.05) }
}

/// 刘海动态岛：省电（相等不发布、关掉零开销、不算窗口开着）、发消息不重不错人、悬停与窗口尺寸不闪退。
@MainActor
@Suite("刘海动态岛：省电、拍板与悬停", .serialized)
struct NotchIslandFlowTests {
    let protoScreen = IslandGeometry.screen(frame: CGRect(x: 0, y: 0, width: 1512, height: 982), safeTop: 32,
                                            leftAreaWidth: 680, rightAreaWidth: 680)

    private func makeStore() -> MonitorStore {
        MonitorStore(autoStart: false, defaults: UserDefaults(suiteName: "test.island.\(UUID())")!)
    }

    private func item(_ uid: String, minutesAgo: Double, options: [String] = ["好", "不好"]) -> NeedsYouItem {
        NeedsYouItem(uid: uid, questionKey: "q-\(uid)", botName: "机器人\(uid)", host: .local, title: "事情 \(uid)",
                     summary: "请拍板 \(uid)", updatedAt: Date().addingTimeInterval(-minutesAgo * 60), jump: .appOnly,
                     chatId: "chat-\(uid)",
                     decisions: [Decision(prompt: "问题 \(uid)", options: options.map { .init(label: $0) })])
    }

    private func busy(_ name: String, working: Bool = true, workers: [WorkerStatus] = []) -> BotStatus {
        BotStatus(name: name, host: .local, isWorking: working, workingTitles: working ? ["干活"] : [],
                  workingSince: working ? Date().addingTimeInterval(-300) : nil, lastActivity: Date().addingTimeInterval(-300),
                  lastSaid: working ? nil : "做完了", workers: workers)
    }

    private func worker(_ sid: String, bot: String?) -> WorkerStatus {
        WorkerStatus(sessionId: sid, botName: bot, host: .local, role: "施工工人", title: "施工",
                     isWorking: true, stateSince: Date().addingTimeInterval(-120), lastSaid: nil, jump: .appOnly)
    }

    private func host(_ bots: [BotStatus], _ items: [NeedsYouItem] = []) -> HostSnapshot {
        HostSnapshot(host: .local, reachable: true, bots: bots, needsYou: items, elapsed: 0.3)
    }

    private func makeController(_ fake: FakeSend, undo: TimeInterval = 0.4) -> (NotchIslandController, ReplyCenter) {
        _ = NSApplication.shared
        let replies = ReplyCenter(sender: MessageSender(runner: fake), undoDelay: undo, linger: 0.1)
        let c = NotchIslandController(model: NotchIslandModel(), replies: replies, reader: FullMessageReader(runner: DebugSendRunner()))
        c.screenOverride = protoScreen
        c.start(offscreen: true)
        return (c, replies)
    }

    private func push(_ c: NotchIslandController, _ items: [NeedsYouItem], bots: [BotStatus] = [], answered: Set<String> = []) {
        let old = c.model.state
        let snap = MonitorSnapshot(hosts: [host(bots, items)], takenAt: Date())
        if c.model.update(NotchIsland.build(snap, answered: answered)) { c.stateChanged(from: old) } else { c.render(duration: 0) }
    }

    // MARK: 翻车点 1：省电

    @Test("岛开着、面板关着：数据没变不发布；MonitorStore 本身一次都不发布（守 IdleRedrawTests）")
    func equalStateDoesNotPublish() {
        _ = NSApplication.shared
        let store = makeStore()
        var islandPublishes = 0, storePublishes = 0
        let a = store.island.model.objectWillChange.sink { islandPublishes += 1 }
        let b = store.objectWillChange.sink { storePublishes += 1 }
        defer { a.cancel(); b.cancel() }
        store.receive(host([busy("甲")]))
        #expect(islandPublishes == 1)
        #expect(store.island.model.state.mode == .busy)
        for _ in 0..<5 { store.receive(host([busy("甲")])) }
        #expect(islandPublishes == 1, "内容相同（时长按分钟取整）不再发布")
        #expect(storePublishes == 0)
        store.receive(host([busy("甲")], [item("x", minutesAgo: 1)]))
        #expect(islandPublishes == 2)
        #expect(storePublishes == 0)
    }

    @Test("单虎鲸左翼：组成没变不发布；多了一个工人立即更新但宽度不变，多忙展开收起尺寸准确")
    func busyFlockPublishAndSizes() async {
        _ = NSApplication.shared
        let store = makeStore()
        var publishes = 0
        let sink = store.island.model.objectWillChange.sink { publishes += 1 }
        defer { sink.cancel() }
        store.island.makeController = {
            let c = NotchIslandController(model: store.island.model, replies: store.replies, reader: store.preview.reader)
            c.screenOverride = protoScreen
            return c
        }
        store.island.start(offscreen: true)
        let c = store.island.controller!

        store.receive(host([busy("甲")]))
        #expect(publishes == 1)
        #expect(c.frame.size == CGSize(width: 254, height: 32), "单个忙宽度与原来一致不变")
        for _ in 0..<3 { store.receive(host([busy("甲")])) }
        #expect(publishes == 1, "组成没变不发布")

        // 多了一个工人：状态不等 → 发布更新；左翼只画一只虎鲸，宽度不变。
        let withWorker = busy("甲", workers: [worker("w1", bot: "甲")])
        store.receive(host([withWorker]))
        #expect(publishes == 2, "多了一个工人会更新")
        let widthWithWorker = c.frame.width
        #expect(widthWithWorker == 254, "多了工人也只画一只虎鲸，不加宽")
        store.receive(host([withWorker]))
        #expect(publishes == 2, "带工人组成没变不再发布")

        // 六个在忙：展开 420、收起回到精确多忙宽度。
        let six = (1...6).map { busy("机\($0)") }
        store.receive(host(six))
        let sixCollapsed = c.frame
        let expectedSix = IslandGeometry.collapsedSize(.busy, busy: store.island.model.state.busy, screen: protoScreen)
        #expect(sixCollapsed.size == expectedSix)
        c.setExpanded(true); await spin(0.05)
        #expect(c.frame.width == 420)
        #expect(c.frame.height > 120)
        c.setExpanded(false); await spin(0.05)
        #expect(c.frame == sixCollapsed, "收起后回到原来的位置与宽度")

        // 185pt 刘海 + 4 机器人各带 1 工人：展开窗口必须完整覆盖收起窗口范围。
        let notch185 = IslandGeometry.screen(frame: CGRect(x: 0, y: 0, width: 1728, height: 1117), safeTop: 32,
                                             leftAreaWidth: 771.5, rightAreaWidth: 771.5)
        c.screenOverride = notch185
        c.refreshScreen()
        let fourWithWorkers = (1...4).map { i in busy("队\(i)", workers: [worker("fw\(i)", bot: "队\(i)")]) }
        store.receive(host(fourWithWorkers))
        let fourCollapsed = c.frame
        c.setExpanded(true); await spin(0.05)
        #expect(c.frame.contains(fourCollapsed), "展开窗口范围必须完整覆盖收起态最左侧虎鲸")
        c.setExpanded(false); await spin(0.05)
        #expect(c.frame == fourCollapsed)
    }

    @Test("齿轮里关掉岛：不建窗口、不算岛的状态；再打开立即按最新数据算一次")
    func disabledHasZeroCost() {
        _ = NSApplication.shared
        let store = makeStore()
        store.island.start(offscreen: true)
        #expect(store.island.controller != nil)
        store.showNotchIsland = false
        #expect(store.island.controller == nil)
        let before = store.island.computeCount
        for _ in 0..<3 { store.receive(host([busy("甲")], [item("x", minutesAgo: 1)])) }
        #expect(store.island.computeCount == before, "关着时一次都不算")
        #expect(store.island.model.state.mode == .hidden)
        store.showNotchIsland = true
        #expect(store.island.controller != nil)
        #expect(store.island.model.state.mode == .decision)
        #expect(UserDefaults.standard.object(forKey: "showNotchIsland") == nil, "设置只写进本应用自己的偏好（测试用隔离的 defaults）")
    }

    @Test("岛显示、展开都不算「窗口开着」：非在忙页调度条件完全不变；切到在忙页只开 watchingBusy，不动 windowsOpen 与定时频率")
    func islandIsNotAnOpenWindow() async {
        _ = NSApplication.shared
        let store = makeStore()
        store.receive(host([busy("甲")], [item("x", minutesAgo: 1)]))
        let conditions = store.planner.conditions
        let localEvery = store.planner.localEvery
        let remoteEvery = store.planner.remoteEvery
        store.island.start(offscreen: true)
        store.island.controller?.setExpanded(true)
        // 真窗口也验一次（全透明、不接鼠标、马上收掉）：调度只认菜单栏面板和快速派活小窗。
        let p = NotchIslandPanel(contentRect: NSRect(x: 0, y: 0, width: 10, height: 10),
                                 styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        p.alphaValue = 0.001; p.ignoresMouseEvents = true
        p.orderFrontRegardless()
        await spin(0.05)
        #expect(!PowerWatch.menuPanelOpen)
        #expect(!store.quick.isShown)
        #expect(store.planner.conditions == conditions, "停在非在忙页签时调度条件一点不变")

        // 切到在忙页：只允许 watchingBusy 变 true，windowsOpen 与定时频率均不变。
        store.island.controller?.selectTab(.busy)
        var expectedBusy = conditions
        expectedBusy.watchingBusy = true
        #expect(store.planner.conditions == expectedBusy)
        #expect(!store.planner.conditions.windowsOpen, "在忙页也不算窗口开着")
        #expect(store.planner.localEvery == localEvery && store.planner.remoteEvery == remoteEvery)
        #expect(store.planner.effectiveSessionsGap == store.planner.timing.watchingBusySessionsGap)

        // 收起后完全恢复原条件与原间隔。
        store.island.controller?.setExpanded(false)
        #expect(store.planner.conditions == conditions)
        #expect(store.planner.effectiveSessionsGap == store.planner.timing.sessionsGap)
        p.orderOut(nil)
    }

    // MARK: 翻车点 2：发消息不重、不错人

    @Test("岛上点了选项：面板、通知再答同一问题都不会多发；发出的话和面板同一写法")
    func sameKeySendsOnce() async {
        let fake = FakeSend()
        let (c, replies) = makeController(fake)
        let it = item("a", minutesAgo: 3)
        push(c, [it])
        c.setExpanded(true)
        #expect(c.choose("好"))
        #expect(!c.choose("不好"), "连点不重排")
        #expect(!replies.answer(key: it.answerKey(0), answer: "不好", message: "面板", target: it.replyTarget), "面板同一问题被挡")
        #expect(!replies.answer(key: it.answerKey(0), answer: "不好", message: "通知", target: it.replyTarget,
                                immediately: true, fromNotification: true), "通知同一问题被挡")
        await waitUntil { !fake.sent.isEmpty }
        await spin(0.3)
        #expect(fake.sent == [ReplyText.answer(title: it.title, prompt: "问题 a", answer: "好")])
    }

    @Test("倒数中后台刷新：重排或那一件消失，眼前仍是原来那一件，到点发给原对象，不换成下一件")
    func countdownKeepsTarget() async {
        let fake = FakeSend()
        let (c, replies) = makeController(fake, undo: 0.5)
        let a = item("a", minutesAgo: 5), b = item("b", minutesAgo: 4), z = item("z", minutesAgo: 30)
        push(c, [a, b])
        c.setExpanded(true)
        c.next()
        #expect(c.ui.page?.id == b.answerKey(0), "翻页后眼前是第二件")
        #expect(c.choose("不好"))
        #expect(replies.entry(a.answerKey(0)) == nil, "点的是眼前这一件，不是第一件")
        push(c, [z, a, b])
        #expect(c.ui.page?.id == b.answerKey(0))
        push(c, [z, a])
        #expect(c.ui.page?.id == b.answerKey(0), "那一件没了也扣住不换人")
        c.pointerExited()
        await waitUntil { !fake.sent.isEmpty }
        await spin(0.3)
        #expect(fake.sent == [ReplyText.answer(title: b.title, prompt: "问题 b", answer: "不好")])
        #expect(replies.entry(b.answerKey(0))?.target.sessionId == "chat-b")
        #expect(replies.entry(z.answerKey(0)) == nil && replies.entry(a.answerKey(0)) == nil)
    }

    @Test("自己写回复：草稿属于原来那一件；那一件没了就保留草稿并明说，不发给别人；输入时才允许成为键盘窗口")
    func draftStaysWithItsItem() async {
        let fake = FakeSend()
        let (c, replies) = makeController(fake)
        let a = item("a", minutesAgo: 5), b = item("b", minutesAgo: 4)
        push(c, [a, b])
        c.setExpanded(true)
        #expect(c.panel?.canBecomeKey == false)
        c.openInput()
        #expect(c.panel?.canBecomeKey == true)
        c.ui.drafts[a.answerKey(0)] = "我自己的话"
        push(c, [b])
        #expect(c.ui.page?.id == a.answerKey(0))
        #expect(c.ui.resolved.orphaned)
        #expect(!c.submitDraft(), "那一件没了：不发")
        #expect(c.ui.drafts[a.answerKey(0)] == "我自己的话", "草稿留着")
        #expect(replies.entry(b.answerKey(0)) == nil, "绝不发给别人")
        c.closeInput()
        #expect(c.panel?.canBecomeKey == false)
        #expect(c.ui.page?.id == b.answerKey(0))
        // 正常情况：回车发出，同样先倒数，输入框收起。
        c.openInput()
        c.ui.drafts[b.answerKey(0)] = "就这么办"
        #expect(c.submitDraft())
        #expect(!c.ui.inputOpen && c.panel?.canBecomeKey == false)
        if case .counting = replies.entry(b.answerKey(0))?.phase {} else { Issue.record("应先倒数可撤销") }
        c.undo()
        #expect(replies.entry(b.answerKey(0)) == nil)
        await spin(0.6)
        #expect(fake.sent.isEmpty)
    }

    // MARK: 翻车点 3：悬停与窗口尺寸

    @Test("悬停 150ms 才展开、移开 280ms 才收起；边缘抖动不开合；倒数中、输入框开着时不收")
    func hoverTiming() async {
        let (c, _) = makeController(FakeSend(), undo: 5)
        let clk = ManualClock()
        c.clock = clk.clock
        /// 等悬停 / 收起倒数真正睡下再推进假钟（推进早了等于没推进）。
        func elapse(_ s: TimeInterval) async {
            #expect(await eventually { clk.sleepers >= 1 }, "应有一个悬停 / 收起倒数在等")
            clk.advance(by: s)
        }
        /// 让时间远远走过任何延时，给「不该发生」的收起 / 展开留足暴露机会。
        func elapseLong() async { await settle(); clk.advance(by: 5); await settle() }
        push(c, [item("a", minutesAgo: 2)])
        c.pointerEntered(); await elapse(0.05); c.pointerExited()
        #expect(await eventually { clk.sleepers == 0 }, "移走后展开倒数必须取消")
        await elapseLong()
        #expect(!c.ui.expanded, "一掠而过不展开")
        c.pointerEntered(); await elapse(0.14); await settle()
        #expect(!c.ui.expanded, "不满 150ms 不展开")
        clk.advance(by: 0.01)
        await waitUntil { c.ui.expanded }
        #expect(c.ui.expanded)
        c.pointerExited(); await elapse(0.27); await settle()
        #expect(c.ui.expanded, "280ms 内不收")
        c.pointerEntered()
        #expect(await eventually { clk.sleepers == 0 }, "回来了收起倒数必须取消")
        await elapseLong()
        #expect(c.ui.expanded, "回来了就不收")
        c.pointerExited(); await elapse(0.28)
        await waitUntil { !c.ui.expanded }
        #expect(!c.ui.expanded)
        // 倒数中移开不收。
        c.pointerEntered(); await elapse(0.15)
        await waitUntil { c.ui.expanded }
        c.choose("好")
        c.pointerExited(); await elapseLong()
        #expect(c.ui.expanded)
        c.undo(); await elapse(0.28)
        await waitUntil { !c.ui.expanded }
        #expect(!c.ui.expanded, "撤销后不再扣住，鼠标在外就收")
        // 输入框开着移开不收。
        c.pointerEntered(); await elapse(0.15)
        await waitUntil { c.ui.expanded }
        c.openInput(); c.pointerExited(); await elapseLong()
        #expect(c.ui.expanded)
        c.closeInput(); await elapse(0.28)
        await waitUntil { !c.ui.expanded }
        #expect(!c.ui.expanded)
    }

    @Test("反复展开收起：NSHostingView 不自动改窗口，尺寸由手动 frame 决定，宽度按定稿")
    func expandCollapseSizes() async {
        let (c, _) = makeController(FakeSend())
        push(c, [item("a", minutesAgo: 2), item("b", minutesAgo: 1)], bots: [busy("甲")])
        #expect(c.hostingSizingOptions == [])
        #expect(c.isHostingDetachedFromWindowRoot)
        await spin(0.05)
        #expect(c.frame.size == CGSize(width: 408, height: 60))
        for i in 0..<8 {
            c.setExpanded(true); await spin(0.05)
            #expect(c.frame.width == 420)
            #expect(c.frame.height > 120)
            #expect(c.frame.maxY == 982, "顶边齐平")
            if i % 2 == 0 { c.next(); await spin(0.03) }
            c.setExpanded(false); await spin(0.03)
            #expect(c.frame.size == CGSize(width: 408, height: 60))
        }
        push(c, [], bots: [busy("甲")])
        await spin(0.03)
        #expect(c.frame.size == CGSize(width: 254, height: 32), "单个忙：未悬停绝不放大")
        push(c, [], bots: [])
        #expect(!c.isShown, "空闲：收起不画")
    }

    @Test("刚忙完：和通知同一个变化判定露面一会儿再收回；启动第一轮只建基线；有拍板时不露")
    func justDone() async {
        _ = NSApplication.shared
        let store = makeStore()
        store.island.justDoneDuration = 0.2
        store.receive(host([busy("甲", working: false)]))
        #expect(store.island.model.state.mode == .hidden, "第一轮只建基线")
        store.receive(host([busy("甲")]))
        #expect(store.island.model.state.mode == .busy)
        store.receive(host([busy("甲", working: false)]))
        #expect(store.island.model.state.mode == .justDone)
        #expect(store.island.model.state.justDone == "甲")
        await waitUntil { store.island.model.state.mode == .hidden }
        #expect(store.island.model.state.mode == .hidden)
        store.receive(host([busy("甲")], [item("x", minutesAgo: 1)]))
        store.receive(host([busy("甲", working: false)], [item("x", minutesAgo: 1)]))
        #expect(store.island.model.state.mode == .decision)
        #expect(store.island.justDone == nil)
    }

    // MARK: 双审返修

    private func unread(_ name: String, sid: String) -> BotStatus {
        BotStatus(name: name, host: .local, lastActivity: Date(), hasUnread: true, unreadSummary: "摘要 \(sid)",
                  unreadChats: [UnreadChat(sessionId: sid, marker: "\(sid)@1", summary: "摘要 \(sid)",
                                           updatedAt: Date(), jump: .appOnly)])
    }

    @Test("返修 1：同一机器人换了一段未读对话，展开显示和「回复」引用都是新那段的全文，不沿用旧的")
    func unreadContentFollowsMarker() async {
        _ = NSApplication.shared
        let replies = ReplyCenter(sender: MessageSender(runner: FakeSend()), undoDelay: 0.4, linger: 0.1)
        let c = NotchIslandController(model: NotchIslandModel(), replies: replies,
                                      reader: FullMessageReader(runner: SessionEchoReader()))
        c.screenOverride = protoScreen
        c.start(offscreen: true)
        var quoted: [String?] = []
        c.actions.reply = { _, text in quoted.append(text) }
        push(c, [], bots: [unread("甲", sid: "chat-A")])
        c.setExpanded(true)
        await waitUntil { if case .loaded(let t)? = c.unreadContent(for: c.ui.page!) { return t == "全文 chat-A" }; return false }
        push(c, [], bots: [unread("甲", sid: "chat-B")])
        await waitUntil { if case .loaded(let t)? = c.unreadContent(for: c.ui.page!) { return t == "全文 chat-B" }; return false }
        if case .loaded(let t)? = c.unreadContent(for: c.ui.page!) { #expect(t == "全文 chat-B") } else { Issue.record("没读到新那段") }
        c.reply(c.ui.page!)
        #expect(quoted == ["全文 chat-B"], "回复引用不能带上旧对话的话")
    }

    @Test("返修 2：只剩一件拍板正在倒数时它从队列里消失，岛仍展开着那一件可撤销；撤销后才按新状态隐藏")
    func lastItemVanishesDuringCountdown() async {
        let (c, replies) = makeController(FakeSend(), undo: 5)
        let a = item("a", minutesAgo: 2)
        push(c, [a])
        c.setExpanded(true)
        #expect(c.choose("好"))
        push(c, [])
        #expect(c.isShown, "倒数中不能被收走")
        #expect(c.ui.expanded)
        #expect(c.ui.page?.id == a.answerKey(0))
        c.undo()
        #expect(replies.entry(a.answerKey(0)) == nil)
        await waitUntil { !c.isShown }
        #expect(!c.isShown, "交互结束后按新状态（空闲）隐藏")
    }

    @Test("返修 2：只剩一件拍板、输入框开着有草稿时它消失，变成只有人在忙也仍显示那一件的草稿；收起输入框后才换成干活")
    func lastItemVanishesWhileTyping() async {
        let (c, _) = makeController(FakeSend())
        let a = item("a", minutesAgo: 2)
        push(c, [a], bots: [busy("甲")])
        c.setExpanded(true)
        c.openInput()
        c.ui.drafts[a.answerKey(0)] = "草稿还在"
        push(c, [], bots: [busy("甲")])
        #expect(c.isShown && c.ui.expanded)
        #expect(c.ui.page?.id == a.answerKey(0), "不能换成干活卡")
        #expect(c.ui.mode == .decision)
        #expect(c.ui.drafts[a.answerKey(0)] == "草稿还在")
        c.closeInput()
        await waitUntil { c.ui.mode == .busy && !c.ui.expanded }
        #expect(c.ui.mode == .busy)
        #expect(!c.ui.expanded, "鼠标不在岛上：交互结束后收起")
    }

    @Test("返修 2：只剩一件拍板的正常路径：倒数与「已发给…」期间岛一直在，答完同步后才隐藏")
    func lastItemNormalPath() async {
        let fake = FakeSend()
        let (c, replies) = makeController(fake, undo: 0.3)
        let a = item("a", minutesAgo: 2)
        push(c, [a])
        c.setExpanded(true)
        c.choose("好")
        c.pointerExited()
        await waitUntil { if case .sent? = replies.entry(a.answerKey(0))?.phase { return true }; return false }
        #expect(c.isShown && c.ui.expanded, "「已发给…」期间不收")
        // 停留结束后监控主体按「已答」同步一次（和 ReplyCenter.onAnsweredChange 一样）。
        await waitUntil { !c.isHeldOpen }
        push(c, [a], answered: replies.answeredKeys)
        await waitUntil { !c.isShown }
        #expect(!c.isShown)
    }

    @Test("返修 3：点选项后鼠标移开，「已发给…」消失后还有别的事，岛也会自动收起")
    func collapsesAfterSentLinger() async {
        let fake = FakeSend()
        let (c, replies) = makeController(fake, undo: 0.3)
        let a = item("a", minutesAgo: 3), b = item("b", minutesAgo: 1)
        push(c, [a, b])
        c.setExpanded(true)
        c.choose("好")
        c.pointerExited()
        await waitUntil { if case .sent? = replies.entry(a.answerKey(0))?.phase { return true }; return false }
        #expect(c.ui.expanded)
        await waitUntil { !c.isHeldOpen }
        push(c, [a, b], answered: replies.answeredKeys)
        await waitUntil { !c.ui.expanded }
        #expect(c.isShown, "还有一件等你拍板")
        #expect(!c.ui.expanded, "鼠标不在岛上：提示消失后自动收起")
    }
}

/// 读全文的假执行器：按对话编号回「全文 <编号>」。不碰真实 Orca。
struct SessionEchoReader: CommandRunning {
    func run(_ args: [String], timeout: TimeInterval) async throws -> Data {
        let id = args.first { $0.hasPrefix("--id=orca_session_id:") }.map { String($0.dropFirst("--id=orca_session_id:".count)) } ?? "?"
        return Data(#"{"ok":true,"result":{"entries":[{"kind":"message","role":"assistant","text":"全文 \#(id)"}]}}"#.utf8)
    }
}
