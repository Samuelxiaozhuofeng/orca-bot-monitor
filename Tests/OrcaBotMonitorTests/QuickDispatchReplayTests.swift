import Foundation
import AppKit
import Testing
@testable import OrcaBotMonitor
import OrcaMonitorCore

/// 防重发（面板层）：只有身份完全相同（机器、机器人、目的地、模型、正文）才算原样再发；其余是新请求。
/// 另含第 7～11 条和旧对话预览的面板行为。发送一律用假的。
@MainActor
@Suite("快速派活防重发与预览", .serialized)
struct QuickDispatchReplayTests {
    typealias Spy = QuickDispatchTests.Spy
    let bots = [QuickDispatchTests.localBot("甲"), QuickDispatchTests.localBot("乙", ago: 10)]
    let lostLaunch = DispatchReplay.launch(spec: LaunchSpec(agent: "claude", model: nil, worktree: "folder:甲", prompt: "开一段"),
                                           operationId: "op-1")

    private func model(chats: [String: ChatList] = [:]) -> QuickDispatchModel {
        let m = QuickDispatchModel(defaults: UserDefaults(suiteName: "test.qdr.\(UUID())")!)
        m.chatLoader = { chats[$0.name] }
        return m
    }

    private func wait(_ s: TimeInterval) async { try? await Task.sleep(nanoseconds: UInt64(s * 1e9)) }
    private func uncertain(_ r: DispatchReplay? = nil, expired: Bool = false) -> Result<DispatchReceipt, DispatchFailure> {
        .failure(DispatchFailure(why: "可能已经发出", uncertain: true, replay: r, expired: expired))
    }

    @Test("规则 2：甲的新对话回执丢了，切到乙原文 ⌘↵：是给乙的新请求，不重放甲那次，提示和跳转都是乙")
    func otherBotIsNewRequest() async throws {
        let m = model()
        m.load(bots)
        m.text = "开一段"
        let spy = Spy()
        spy.results = [uncertain(lostLaunch)]
        _ = await m.send(forceNew: true, using: spy.send)
        _ = m.handle(.tab(back: false))
        #expect(m.current?.name == "乙")
        #expect(await m.send(forceNew: true, using: spy.send))
        try #require(spy.calls.count > 1)
        #expect(spy.calls[1].bot.name == "乙" && spy.calls[1].replay == nil)
        guard case .sent(let s) = m.phase else { Issue.record("应已发出"); return }
        #expect(s.bot == "乙" && s.open == m.current!.dispatchedChatTarget(chatId: "new-1"))
        // 回到甲、原样 ⌘↵：仍只重放甲那一次（记录没被乙那条冲掉）。
        _ = m.handle(.tab(back: true)); m.text = "开一段"
        #expect(await m.send(forceNew: true, using: spy.send))
        try #require(spy.calls.count > 2)
        #expect(spy.calls[2].bot.name == "甲" && spy.calls[2].replay == lostLaunch)
    }

    @Test("规则 2：给甲超时（没有 id）后，同一句发给乙 / 换目的地 / 换模型都照常发，不被误拦；原样发给甲才拦")
    func timeoutDoesNotBlockOthers() async {
        let m = model()
        m.load(bots)
        m.text = "整理桌面"
        let spy = Spy()
        spy.results = [uncertain()]
        _ = await m.send(using: spy.send)                       // 甲 › 主对话，超时
        _ = m.handle(.tab(back: false)); m.text = "整理桌面"
        #expect(await m.send(using: spy.send))                  // 乙 › 主对话
        _ = m.handle(.tab(back: true)); m.text = "整理桌面"
        #expect(await m.send(forceNew: true, using: spy.send))  // 甲 › 新对话
        m.text = "整理桌面"; _ = m.handle(.down); _ = m.handle(.right)   // 甲 › 新对话 + Opus（模型不同）
        #expect(await m.send(using: spy.send))
        m.text = "整理桌面"
        #expect(!(await m.send(using: spy.send)))               // 甲 › 主对话 原样：拦住
        #expect(spy.calls.count == 4)
        #expect(m.phase == .failed(bot: "甲", why: QuickDispatchModel.unconfirmedBlocked, canRetry: false))
    }

    @Test("规则 3：往已有对话发、回执丢了带 requestId：不压成普通失败；原样再发只重放那一次")
    func sendLostReplays() async {
        let m = model()
        m.load(bots)
        m.text = "整理桌面"
        let replay = DispatchReplay.send(sessionId: "home", host: .local, text: "整理桌面", requestId: "req-1")
        let spy = Spy()
        spy.results = [uncertain(replay)]
        #expect(!(await m.send(using: spy.send)))
        guard case .failed(_, _, false, _) = m.phase else { Issue.record("应是不可直接重试的「可能已发出」"); return }
        #expect(await m.send(using: spy.send))
        #expect(spy.calls.count == 2 && spy.calls[1].replay == replay && spy.calls[1].destination == .home)
    }

    @Test("规则 4：重放返回已过期：记录保留原请求身份，之后原样再发一律拦住；重放超时没给 id 也保留原来的重放")
    func replayExpiredKeepsBlocking() async {
        let m = model()
        m.load(bots)
        m.text = "开一段"
        let spy = Spy()
        spy.results = [uncertain(lostLaunch), uncertain(nil), uncertain(lostLaunch, expired: true)]
        _ = await m.send(forceNew: true, using: spy.send)
        _ = await m.send(forceNew: true, using: spy.send)       // 重放超时（失败里没带 id）
        #expect(spy.calls.count == 2 && spy.calls.last?.replay == lostLaunch)
        _ = await m.send(forceNew: true, using: spy.send)       // 仍重放原来那次 → 已过期
        #expect(spy.calls.count == 3 && spy.calls.last?.replay == lostLaunch)
        #expect(m.unconfirmed?.expired == true && m.unconfirmed?.identity.bot == "甲")
        #expect(!(await m.send(forceNew: true, using: spy.send)))
        #expect(spy.calls.count == 3)
        guard case .failed(_, let why, false, _) = m.phase else { Issue.record("应拦住"); return }
        #expect(why.contains("先去 Orca 看一眼"))
    }

    @Test("规则 5：发送前的查询出错（还没调用写命令）：不锁住这句话，原样回车可直接重试")
    func preWriteFailureRetryable() async {
        let m = model()
        m.load(bots)
        m.text = "整理桌面"
        let spy = Spy()
        spy.results = [.failure(DispatchFailure(why: "等了很久没收到 Orca 的确认"))]
        #expect(!(await m.send(using: spy.send)))
        #expect(m.unconfirmed == nil)
        #expect(await m.send(using: spy.send))
        #expect(spy.calls.count == 2 && spy.calls[1].replay == nil)
    }

    @Test("规则 6：重新打开面板后记录还在，只按身份比对：原样发给原对象才重放，发给别人照常发")
    func reopenKeepsRecord() async throws {
        let m = model()
        m.load(bots)
        m.text = "开一段"
        let spy = Spy()
        spy.results = [uncertain(lostLaunch)]
        _ = await m.send(forceNew: true, using: spy.send)
        m.load(bots)                                              // 关掉再呼出（有草稿：原目的地和重放记录都保留）
        #expect(m.text == "开一段" && m.destination == .newChat && m.unconfirmed != nil)
        m.pickDestination(0)                                      // 切到主对话：身份不同，正常发
        #expect(await m.send(using: spy.send))
        try #require(spy.calls.count > 1)
        #expect(spy.calls[1].replay == nil && spy.calls[1].destination == .home)
        m.text = "开一段"
        #expect(await m.send(forceNew: true, using: spy.send))  // 甲 › 新对话：原样，重放
        try #require(spy.calls.count > 2)
        #expect(spy.calls[2].replay == lostLaunch)
    }

    @Test("第 7 条：VPS 上选了某条已有对话时按 ⌘↵，提示如实写回车会发到那条对话")
    func vpsHintNamesDestination() async {
        let vps = BotStatus(name: "工头", host: .remote("demo-vps"))
        let m = model(chats: ["工头": ChatList(home: nil, recent: [ChatSummary(id: "c", title: "备份巡检", lastActivity: nil)])])
        m.load([vps])
        await wait(0.05)
        _ = m.handle(.down)
        #expect(m.destination == .chat(id: "c", title: "备份巡检"))
        m.text = "看看"
        #expect(!(await m.send(forceNew: true, using: Spy().send)))
        guard case .failed(_, let why, _, _) = m.phase else { Issue.record("应提示"); return }
        #expect(why.contains("「备份巡检」") && !why.contains("主对话"))
    }

    @Test("第 8 条：发完 5 秒内主人有任何操作就不自动关面板，只让那条提示自己消失")
    func activityCancelsAutoClose() async {
        let m = model()
        m.load(bots)
        let clk = ManualClock()
        m.clock = clk.clock
        m.autoCloseDelay = 5
        var closes = 0
        m.onAutoClose = { closes += 1 }
        m.text = "一"
        _ = await m.send(using: Spy().send)
        m.toggleMenu(.bot); m.toggleMenu(.bot)                   // 点开列表又收起（不清提示）
        #expect(await eventually { clk.sleepers == 1 })
        clk.advance(by: 5)
        #expect(await eventually { m.phase == .editing })
        await settle()
        #expect(closes == 0 && m.phase == .editing)
        m.text = "二"
        _ = await m.send(using: Spy().send)
        m.noteActivity()                                          // 点了面板 / 按了别的键
        #expect(await eventually { clk.sleepers == 1 })
        clk.advance(by: 5)
        #expect(await eventually { m.phase == .editing })
        await settle()
        #expect(closes == 0)
        m.text = "三"
        _ = await m.send(using: Spy().send)
        #expect(await eventually { clk.sleepers == 1 })
        clk.advance(by: 5)
        #expect(await eventually { closes == 1 })                 // 没动过才自动关
        await settle()
        #expect(closes == 1)
    }

    @Test("第 9 条：本应用里点在面板以外（菜单栏图标、设置窗口）也收起")
    func ownAppClickCloses() {
        let panel = NSPanel(), other = NSWindow()
        #expect(QuickDispatchController.clickClosesPanel(clickWindow: other, panel: panel))
        #expect(QuickDispatchController.clickClosesPanel(clickWindow: nil, panel: panel))
        #expect(!QuickDispatchController.clickClosesPanel(clickWindow: panel, panel: panel))
    }

    @Test("第 10 条：列表最多高度按屏幕可用高度算，小屏也至少能放几行；整块仍在屏内")
    func listMaxHeight() {
        let big = NSRect(x: 0, y: 0, width: 1728, height: 1084), tiny = NSRect(x: 0, y: 0, width: 800, height: 400)
        #expect(QuickPanelPlacement.listMaxHeight(in: big) == 1084 * 0.85 - 240)
        #expect(QuickPanelPlacement.listMaxHeight(in: tiny) == 120)
        let h = 240 + QuickPanelPlacement.listMaxHeight(in: big)
        let f = QuickPanelPlacement.frame(size: NSSize(width: 600, height: h), visible: big, top: QuickPanelPlacement.anchorTop(in: big))
        #expect(big.contains(f) && f.maxY == QuickPanelPlacement.anchorTop(in: big))
    }

    @Test("第 11 条：新对话退成终端 / 开场白没送到：提示如实说，不说「已发给…新对话」，也不自动关")
    func launchWarningShown() async {
        let m = model()
        m.load(bots)
        m.autoCloseDelay = 0.1
        var closes = 0
        m.onAutoClose = { closes += 1 }
        m.text = "开"
        let spy = Spy()
        spy.results = [.success(DispatchReceipt(chatId: nil, warning: .terminal)),
                       .success(DispatchReceipt(chatId: "s", warning: .promptNotDelivered))]
        _ = await m.send(forceNew: true, using: spy.send)
        guard case .sent(let s) = m.phase else { Issue.record("应显示"); return }
        #expect(s.summary.contains("终端") && !s.summary.contains("已发给"))
        m.text = "开"
        _ = await m.send(forceNew: true, using: spy.send)
        guard case .sent(let s2) = m.phase else { Issue.record("应显示"); return }
        #expect(s2.summary.contains("开场白") && !s2.summary.contains("已发给"))
        await wait(0.2)
        #expect(closes == 0)
    }

    @Test("旧对话预览：只有选中的那一行有，＋新对话没有；列表收起后提示行「它上次回」，优先级在主对话忙之后")
    func previewRowsAndHint() async {
        let home = ChatSummary(id: "home", title: "主对话", lastActivity: nil, lastAsked: "整理文件", lastSaid: "**好**的")
        let old = ChatSummary(id: "c", title: "旧话题", lastActivity: Date().addingTimeInterval(-9 * 3600),
                              lastAsked: "──── From: worker", lastSaid: "做完了\n共 4 个")
        let busy = QuickDispatchTests.localBot("甲", working: ["home"])
        let m = model(chats: ["甲": ChatList(home: home, recent: [old])])
        m.load([busy])
        await wait(0.05)
        #expect(m.preview(at: 0) == ChatPreview(you: "整理文件", it: "好的", at: nil))
        #expect(m.preview(at: 2) == nil)                          // 没选中的行只有一行
        #expect(m.hint?.contains("正在忙") == true)                // 主对话在忙 > 预览
        _ = m.handle(.down)
        #expect(m.preview(at: 1) == nil && m.destination == .newChat)
        _ = m.handle(.down)
        #expect(m.preview(at: 2) == ChatPreview(you: nil, it: "做完了 共 4 个", at: old.lastActivity))
        #expect(m.hint == nil || m.hint?.hasPrefix("它上次回") == false)   // 列表开着不出提示行预览
        _ = m.handle(.enter)                                      // 收起列表
        #expect(m.hint == "它上次回：做完了 共 4 个")
        m.text = "x"
        _ = await m.send(using: Spy().send)
        _ = m.handle(.down); _ = m.handle(.down); _ = m.handle(.enter)
        if case .sent = m.phase { Issue.record("动过就该清掉旧提示") }
    }

    /// 查主对话时超时、之后的 agent send 从没被调用的假执行器。
    final class SlowQuery: CommandRunning, @unchecked Sendable {
        private let lock = NSLock()
        private var _writes = 0
        var writes: Int { lock.lock(); defer { lock.unlock() }; return _writes }
        func run(_ args: [String], timeout: TimeInterval) async throws -> Data {
            if args.starts(with: ["bot", "chats"]) { throw CLIError.timedOut(timeout) }
            lock.lock(); _writes += 1; lock.unlock()
            return Data(#"{"ok":true,"result":{"status":"accepted"}}"#.utf8)
        }
    }

    @Test("规则 5（整条链路）：查主对话超时时还没发，不算可能已发出、不锁这句话")
    func queryTimeoutThroughReplyCenter() async {
        let fake = SlowQuery()
        let c = ReplyCenter(sender: MessageSender(runner: fake))
        let m = model()
        m.load(bots)
        m.text = "整理桌面"
        #expect(!(await m.send { await c.dispatch($0) }))
        #expect(fake.writes == 0 && m.unconfirmed == nil)
        guard case .failed(_, let why, let canRetry, let unsure) = m.phase else { Issue.record("应失败"); return }
        #expect(canRetry && !unsure && why.hasPrefix("没发") && !why.contains("可能已"))   // 第 5 条：查询超时不说可能已发出
    }

    @Test("第 1 条：对话改名不绕过防重发——目的地只认对话编号，标题不参与比对")
    func renamedChatStillSameRequest() async {
        let old = ChatList(home: nil, recent: [ChatSummary(id: "c", title: "旧名", lastActivity: nil)])
        let renamed = ChatList(home: nil, recent: [ChatSummary(id: "c", title: "新名", lastActivity: nil)])
        var lists = ["甲": old]
        let m = QuickDispatchModel(defaults: UserDefaults(suiteName: "test.qdr.\(UUID())")!)
        m.chatLoader = { lists[$0.name] }
        m.load(bots)
        await wait(0.05)
        _ = m.handle(.down); _ = m.handle(.down); _ = m.handle(.enter)   // 主对话 → 新对话 → 「旧名」
        #expect(m.destination == .chat(id: "c", title: "旧名"))
        m.text = "整理桌面"
        let spy = Spy()
        spy.results = [uncertain()]
        _ = await m.send(using: spy.send)
        lists["甲"] = renamed
        m.load(bots)                                              // 重开，有草稿自动保持该对话，对话一览里它改名了
        await wait(0.05)
        #expect(m.destination == .chat(id: "c", title: "新名"))
        m.text = "整理桌面"
        #expect(!(await m.send(using: spy.send)))                 // 仍是同一请求：拦住
        #expect(spy.calls.count == 1)
    }

    @Test("第 2 条：发到主对话绑定面板刚读到的主对话编号；还没读到就先查再发；发完跳转用同一份")
    func homeBoundToLoadedId() async throws {
        let m = model(chats: ["甲": ChatList(home: ChatSummary(id: "home-B", title: "主对话", lastActivity: nil), recent: [])])
        m.load(bots)
        m.text = "整理桌面"                                       // 对话一览还没到就回车
        let spy = Spy()
        spy.results = [.success(DispatchReceipt(chatId: "home-B"))]
        #expect(await m.send(using: spy.send))
        try #require(spy.calls.count > 0)
        #expect(spy.calls[0].homeChatId == "home-B")
        guard case .sent(let s) = m.phase else { Issue.record("应已发出"); return }
        #expect(s.open == m.current!.dispatchedChatTarget(chatId: "home-B"))
    }

    @Test("第 2 条：主对话换了以后，同一句发到新主对话是新请求，不重放旧主对话那次")
    func homeChangedIsNewRequest() async throws {
        var home = "home-A"
        let m = QuickDispatchModel(defaults: UserDefaults(suiteName: "test.qdr.\(UUID())")!)
        m.chatLoader = { _ in ChatList(home: ChatSummary(id: home, title: "主对话", lastActivity: nil), recent: []) }
        m.load(bots)
        await wait(0.05)
        m.text = "整理桌面"
        let spy = Spy()
        let oldReplay = DispatchReplay.send(sessionId: "home-A", host: .local, text: "整理桌面", requestId: "r1")
        spy.results = [uncertain(oldReplay)]
        _ = await m.send(using: spy.send)
        home = "home-B"
        m.load(bots)
        await wait(0.05)
        m.text = "整理桌面"
        #expect(await m.send(using: spy.send))
        try #require(spy.calls.count > 1)
        #expect(spy.calls[1].homeChatId == "home-B" && spy.calls[1].replay == nil)
    }

    @Test("第 3 条：面板收起后开新对话回执不对劲，用系统通知说清楚并带原话；正常发出不打扰；失败用同一套标题")
    func lateNoticeForWarnings() {
        let sent = QuickDispatchModel.Sent(id: 1, bot: "甲", destination: "新对话", note: nil, text: "开一段新的", open: .appOnly,
                                           warning: .terminal)
        let n = QuickDispatchModel.lateNotice(.sent(sent))
        #expect(n != nil && n!.body.contains("终端") && n!.body.contains("开一段新的") && n!.body.contains("不会再启动"))
        var ok = sent; ok.warning = nil
        #expect(QuickDispatchModel.lateNotice(.sent(ok)) == nil)
        #expect(QuickDispatchModel.lateNotice(.failed(bot: "甲", why: "x", canRetry: false, uncertain: true))?.title == "发给「甲」的结果不明")
        #expect(QuickDispatchModel.lateNotice(.failed(bot: "甲", why: "x", canRetry: true))?.title == "没发给「甲」")
    }
}
