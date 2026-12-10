import Foundation
import AppKit
import Testing
@testable import OrcaBotMonitor
import OrcaMonitorCore

/// 快速派活面板（收起式）：键位、选项重置、对话一览晚到、失败后不跑偏、不重发、自动收起、焦点、忙碌提示、位置。发送一律用假的。
@MainActor
@Suite("快速派活键位与目的地", .serialized)
struct QuickDispatchTests {
    static func localBot(_ name: String, ago: TimeInterval = 0, working: Set<String> = []) -> BotStatus {
        var b = BotStatus(name: name, host: .local, isWorking: !working.isEmpty, workingTitles: working.isEmpty ? [] : ["别的事"],
                          lastActivity: Date().addingTimeInterval(-ago))
        b.homeWorktreeId = "folder:\(name)"
        b.workingChatIds = working
        return b
    }
    let bots = [localBot("甲"), localBot("乙", ago: 10), localBot("丙", ago: 20)]

    /// 记下哪些 bot 的对话一览已经读完、交回给了模型。
    @MainActor final class LoadLog { var returned: [String] = [] }

    /// `gates` 里的 bot 读对话一览会挂在闸门前，测试 `open()` 才返回（控制先后，不靠延时）。
    /// 假读取在主线程跑：记进 `log` 后直接返回，模型同一轮主线程里就接着处理（采用或丢弃），
    /// 所以测试看到 `log` 里有它时，模型那边一定已经处理完这次结果。
    private func model(chats: [String: ChatList] = [:], gates: [String: TestGate] = [:],
                       log: LoadLog? = nil) -> QuickDispatchModel {
        let m = QuickDispatchModel(defaults: UserDefaults(suiteName: "test.qd.\(UUID())")!)
        m.chatLoader = { @MainActor bot in
            if let g = gates[bot.name] { await g.wait() }
            log?.returned.append(bot.name)
            return chats[bot.name]
        }
        return m
    }

    private func list(_ titles: String...) -> ChatList {
        ChatList(homeId: "home", homeAsked: "整理文件", recent: titles.map { ChatSummary(id: "id-\($0)", title: $0, lastActivity: nil) })
    }

    /// 记录每次派活请求的假发送；results 依次给出结果（用完后都算成功）。
    @MainActor final class Spy {
        nonisolated init() {}
        var calls: [DispatchRequest] = []
        var results: [Result<DispatchReceipt, DispatchFailure>] = []
        func send(_ r: DispatchRequest) async -> Result<DispatchReceipt, DispatchFailure> {
            calls.append(r)
            return results.isEmpty ? .success(DispatchReceipt(chatId: "new-1")) : results.removeFirst()
        }
    }


    @Test("←→：输入框空着换机器人，有字留给光标；Tab / ⇧Tab 任何时候都换")
    func arrowsAndTab() {
        let m = model()
        m.load(bots)
        #expect(m.handle(.right) == .handled); #expect(m.current?.name == "乙")
        #expect(m.handle(.left) == .handled); #expect(m.current?.name == "甲")
        #expect(m.handle(.left) == .handled); #expect(m.current?.name == "丙")
        m.text = "有字了"
        #expect(m.handle(.right) == .passThrough); #expect(m.current?.name == "丙")
        #expect(m.handle(.tab(back: false)) == .handled); #expect(m.current?.name == "甲")
        #expect(m.handle(.tab(back: true)) == .handled); #expect(m.current?.name == "丙")
        #expect(m.text == "有字了")   // 换机器人不清已写的字
    }

    @Test("↑↓ 换对话：列表关着 ↓ 展开并移到下一项、↑ 只展开；开着时选到哪就是哪；一打字列表收起")
    func upDownDestinations() async {
        let m = model(chats: ["甲": list("老话题")])
        m.load(bots)
        #expect(await eventually { m.chats != nil })
        #expect(m.menu == nil && m.destination == .home)
        _ = m.handle(.up); #expect(m.menu == .destination && m.destination == .home)
        _ = m.handle(.escape); #expect(m.menu == nil)
        _ = m.handle(.down); #expect(m.menu == .destination && m.destination == .newChat)
        _ = m.handle(.down); #expect(m.destination == .chat(id: "id-老话题", title: "老话题"))
        _ = m.handle(.down); #expect(m.destination == .home)   // 首尾相接
        _ = m.handle(.up); #expect(m.destination == .chat(id: "id-老话题", title: "老话题"))
        m.text = "写"; m.edited()
        #expect(m.menu == nil && m.destination == .chat(id: "id-老话题", title: "老话题"))
    }

    @Test("选中「＋新对话」且列表开着：←→ 挑模型（有字也一样）；离开新对话模型回到它自己")
    func modelOnlyOnNewChat() {
        let m = model()
        m.load(bots)
        _ = m.handle(.down)                                    // 展开并选到「＋新对话」
        m.text = "有字"
        #expect(m.handle(.right) == .handled); #expect(m.helper == .opus && m.current?.name == "甲")
        _ = m.handle(.left); _ = m.handle(.left); #expect(m.helper == .astra)
        #expect(m.hint == "这段新对话直接由 GPT-6.2 Astra 来当「甲」，照旧读它的身份和规矩。")
        _ = m.handle(.up); #expect(m.destination == .home && m.helper == .itself)
        #expect(m.handle(.right) == .passThrough)              // 主对话上 ←→ 不出模型选项，有字留给光标
        m.cycleModel(1); #expect(m.helper == .itself)          // 不是新对话时换不了模型
    }

    @Test("机器人列表开着时 ↑↓ 在里面移动；⌥数字直达；超出范围不动")
    func botMenuAndOption() {
        let m = model()
        m.load(bots)
        m.toggleMenu(.bot)
        _ = m.handle(.down); #expect(m.current?.name == "乙" && m.menu == .bot)
        _ = m.handle(.up); _ = m.handle(.up); #expect(m.current?.name == "丙" && m.menu == .bot)
        #expect(m.handle(.option(2)) == .handled); #expect(m.current?.name == "乙" && m.menu == nil)
        _ = m.handle(.option(9)); #expect(m.current?.name == "乙")
    }

    @Test("↵：列表开着只收起列表不发送；关着才发。⌘↵ 任何时候直接开新对话。Esc 先收列表再关面板")
    func enterAndEscape() {
        let m = model()
        m.load(bots)
        m.text = "x"
        _ = m.handle(.down)
        #expect(m.handle(.enter) == .handled); #expect(m.menu == nil)
        #expect(m.handle(.enter) == .submit(forceNew: false))
        _ = m.handle(.up)
        #expect(m.handle(.commandEnter) == .submit(forceNew: true)); #expect(m.menu == nil)
        _ = m.handle(.up)
        #expect(m.handle(.escape) == .handled); #expect(m.menu == nil)
        #expect(m.handle(.escape) == .close)
    }

    @Test("换机器人：目的地回到主对话、模型回到它自己、列表收起，已写的字保留")
    func resetOnBotChange() {
        let m = model()
        m.load(bots)
        _ = m.handle(.down); _ = m.handle(.right)
        #expect(m.destination == .newChat && m.helper == .opus)
        m.text = "留着"
        _ = m.handle(.tab(back: false))
        #expect(m.current?.name == "乙" && m.destination == .home && m.helper == .itself && m.menu == nil && m.text == "留着")
    }

    @Test("对话一览到了才有「接着聊」；切走后旧 bot 的晚到结果被丢弃；读失败只是没有「接着聊」")
    func staleChatsDropped() async {
        let gateA = TestGate(), gateB = TestGate(), log = LoadLog()
        let m = model(chats: ["甲": list("甲的旧话题"), "乙": list("乙的旧话题")], gates: ["甲": gateA, "乙": gateB], log: log)
        m.load(bots)
        #expect(m.destinations == [.home, .newChat])
        #expect(await eventually { gateA.waiting == 1 })   // 甲 的对话一览已在读、还没回来
        _ = m.handle(.right)   // 甲 的还没回来就切到乙
        #expect(await eventually { gateB.waiting == 1 })
        gateB.open()           // 乙 先回来
        #expect(await eventually { m.destinations.count == 3 })
        #expect(m.current?.name == "乙")
        #expect(m.destinations == [.home, .newChat, .chat(id: "id-乙的旧话题", title: "乙的旧话题")])
        gateA.open()           // 甲 严格晚于乙回来：晚到结果必须丢弃
        #expect(await eventually { log.returned.contains("甲") }, "甲 的读取必须真正回到模型")
        #expect(log.returned == ["乙", "甲"], "乙 先回、甲 后回")
        await settle()
        #expect(m.current?.name == "乙")
        #expect(m.destinations == [.home, .newChat, .chat(id: "id-乙的旧话题", title: "乙的旧话题")])
        _ = m.handle(.right)   // 丙：读不到
        await settle()
        #expect(m.destinations == [.home, .newChat])
    }

    @Test("验收路径：→→ 选丙，↓ 到「＋新对话」，→→ 挑 Haiku，回车：发给丙的新对话；发完回到默认；其它目的地原话原样")
    func sendDestinations() async throws {
        let m = model(chats: ["丙": list("老话题")])
        m.load(bots)
        _ = m.handle(.right); _ = m.handle(.right)
        #expect(await eventually { m.chats != nil })
        _ = m.handle(.down); _ = m.handle(.right); _ = m.handle(.right)
        m.text = "1+1 等于几"; m.edited()
        #expect(m.handle(.enter) == .submit(forceNew: false))
        let spy = Spy()
        #expect(await m.send(using: spy.send))
        try #require(spy.calls.count > 0)
        #expect(spy.calls[0].bot.name == "丙" && spy.calls[0].destination == .newChat && spy.calls[0].helper == .haiku)
        #expect(spy.calls[0].message == "1+1 等于几")
        guard case .sent(let s) = m.phase else { Issue.record("应显示已发出"); return }
        #expect(s.summary == "已发给 丙 › 新对话（由 Claude Haiku 5.5 来当）")
        #expect(s.open == m.current!.dispatchedChatTarget(chatId: "new-1"))
        #expect(m.text.isEmpty && m.destination == .home && m.helper == .itself && m.menu == nil && m.current?.name == "丙")

        #expect(await eventually { m.destinations.contains(.chat(id: "id-老话题", title: "老话题")) })
        _ = m.handle(.up); _ = m.handle(.up)                   // 展开，↑ 到「老话题」
        m.text = "接着上次"; m.edited()
        #expect(await m.send(using: spy.send))
        try #require(spy.calls.count > 1)
        #expect(spy.calls[1].destination == .chat(id: "id-老话题", title: "老话题"))
        #expect(spy.calls[1].message == "接着上次" && spy.calls[1].helper == .itself)
        guard case .sent(let s2) = m.phase else { Issue.record("应显示已发出"); return }
        #expect(s2.summary == "已发给 丙 › 老话题")

        m.text = "默认主对话"
        #expect(await m.send(using: spy.send))
        try #require(spy.calls.count > 2)
        #expect(spy.calls[2].destination == .home && spy.calls[2].message == "默认主对话")

        m.text = "强制新对话"
        #expect(await m.send(forceNew: true, using: spy.send))
        try #require(spy.calls.count > 3)
        #expect(spy.calls[3].destination == .newChat && spy.calls[3].helper == .itself)
    }

    @Test("B1：⌘↵ 开新对话失败后按回车重试，仍然是新对话（不改发到原先选的对话）")
    func forceNewRetryStaysNew() async {
        let m = model()
        m.load(bots)
        m.text = "要新开"
        let spy = Spy()
        spy.results = [.failure(DispatchFailure(why: "Orca 没有回应"))]
        #expect(!(await m.send(forceNew: true, using: spy.send)))
        #expect(m.destination == .newChat)
        #expect(m.phase == .failed(bot: "甲", why: "Orca 没有回应", canRetry: true))
        #expect(await m.send(using: spy.send))
        #expect(spy.calls.map(\.destination) == [.newChat, .newChat])
    }

    @Test("B1：超时类失败（可能已发出）不提示按回车重试；原样再按回车不发，改了字才发")
    func uncertainNoBlindRetry() async {
        let m = model()
        m.load(bots)
        m.text = "整理桌面"
        let spy = Spy()
        spy.results = [.failure(DispatchFailure(why: "可能已经发出去了", uncertain: true))]
        #expect(!(await m.send(using: spy.send)))
        guard case .failed(_, _, let canRetry, _) = m.phase else { Issue.record("应显示失败"); return }
        #expect(!canRetry)
        #expect(!(await m.send(using: spy.send)))
        #expect(spy.calls.count == 1)
        m.text = "整理桌面，再说一次"
        #expect(await m.send(using: spy.send))
        #expect(spy.calls.count == 2)
    }

    @Test("A 不重发：开新对话回执丢了带 operationId，同一请求再按回车只重放那一次，不当新的再开")
    func launchReplayOnly() async throws {
        let m = model()
        m.load(bots)
        _ = m.handle(.down)                      // 选到「＋新对话」
        m.text = "开一段"
        let replay = DispatchReplay.launch(spec: LaunchSpec(agent: "claude", model: nil, worktree: "folder:甲", prompt: "开一段"), operationId: "op-9")
        let spy = Spy()
        spy.results = [.failure(DispatchFailure(why: "可能已经开出来了", uncertain: true, replay: replay))]
        #expect(!(await m.send(using: spy.send)))
        guard case .failed(_, let why, let canRetry, _) = m.phase else { Issue.record("应显示失败"); return }
        #expect(!canRetry && why == "可能已经开出来了")   // 原因里自己说明怎么办，不另外引导「按回车重试」
        #expect(await m.send(using: spy.send))
        #expect(spy.calls.count == 2)
        try #require(spy.calls.count > 1)
        #expect(spy.calls[0].replay == nil && spy.calls[1].replay == replay && spy.calls[1].destination == .newChat)
        #expect(m.unconfirmed == nil)
    }

    @Test("A 不重发：开新对话超时且没有 operationId，原样再按回车一条都不发")
    func launchUncertainNoOp() async {
        let m = model()
        m.load(bots)
        m.text = "开一段"
        let spy = Spy()
        spy.results = [.failure(DispatchFailure(why: "可能已经开出来了，先去 Orca 看一眼", uncertain: true))]
        #expect(!(await m.send(forceNew: true, using: spy.send)))
        #expect(!(await m.send(using: spy.send)))
        #expect(!(await m.send(forceNew: true, using: spy.send)))
        #expect(spy.calls.count == 1)
    }

    @Test("应用里默认选中「＋新对话」：打开、换机器人、发完都回到新对话；VPS 上的 bot 没有新对话就默认主对话")
    func defaultsToNewChat() async {
        let m = QuickDispatchModel(defaults: UserDefaults(suiteName: "test.qd.\(UUID())")!, preferNewChat: true)
        m.load(bots + [BotStatus(name: "工头", host: .remote("demo-vps"))])
        #expect(m.destination == .newChat)
        m.text = "开个新话题"
        let spy = Spy()
        #expect(await m.send(forceNew: false, using: spy.send))
        #expect(spy.calls.first?.destination == .newChat)
        #expect(m.destination == .newChat)
        m.text = ""
        _ = m.handle(.right)
        #expect(m.destination == .newChat)
        while m.current?.name != "工头" { _ = m.handle(.right) }
        #expect(m.destination == .home)
    }

    @Test("VPS 上的 bot：没有「＋新对话」；⌘↵ 明说不发，不改发到别处")
    func vpsNoNewChat() async {
        let m = model()
        m.load([BotStatus(name: "工头", host: .remote("demo-vps"))])
        #expect(m.destinations == [.home])
        m.text = "看看备份"
        let spy = Spy()
        #expect(!(await m.send(forceNew: true, using: spy.send)))
        #expect(spy.calls.isEmpty)
        #expect(m.phase == .failed(bot: "工头", why: QuickDispatchModel.vpsNoNewChat(.home), canRetry: false))
        #expect(m.hint?.contains("VPS") == true)
    }

    @Test("B3：发送结束（成功或失败）焦点都回到输入框")
    func focusAfterSend() async {
        let m = model()
        m.load(bots)
        let spy = Spy()
        spy.results = [.failure(DispatchFailure(why: "x")), .success(DispatchReceipt(chatId: nil))]
        m.text = "一"
        var before = m.focusRequest
        _ = await m.send(using: spy.send)
        #expect(m.focusRequest > before)
        before = m.focusRequest
        _ = await m.send(using: spy.send)
        #expect(m.focusRequest > before)
    }

    @Test("B4：同一次面板里连发两条，第一条的计时不会提前收起第二条的提示")
    func autoCloseOnlyOwn() async {
        let m = model()
        m.load(bots)
        let clk = ManualClock()
        m.clock = clk.clock
        m.autoCloseDelay = 5
        var closes = 0
        m.onAutoClose = { closes += 1 }
        let spy = Spy()
        m.text = "第一条"
        _ = await m.send(using: spy.send)
        #expect(await eventually { clk.sleepers == 1 })
        clk.advance(by: 2.5)
        m.text = "第二条"
        _ = await m.send(using: spy.send)
        #expect(await eventually { clk.sleepers == 2 })
        clk.advance(by: 3)                 // 第一条的 5 秒到了
        #expect(await eventually { clk.sleepers == 1 })
        await settle()
        #expect(closes == 0)
        clk.advance(by: 2.5)               // 第二条的到了
        #expect(await eventually { closes == 1 })
        await settle()
        #expect(closes == 1)
    }

    @Test("B5：对话一览没到 / 读失败时，不拿「整个 bot 在忙」来提示主对话会排队；确认主对话在忙才提示")
    func busyHintOnlyWhenHomeBusy() async {
        let busy = Self.localBot("甲", working: ["home"])
        let gate = TestGate()
        let m = model(chats: ["甲": list()], gates: ["甲": gate])
        m.load([busy, Self.localBot("乙", ago: 10, working: ["side"])])
        #expect(await eventually { gate.waiting == 1 })
        #expect(m.busyHint == nil)            // 还没到
        gate.open()
        #expect(await eventually { m.chats != nil })
        #expect(m.busyHint?.contains("整理文件") == true && m.busyHint?.contains("⌘↵") == true)
        _ = m.handle(.down)
        #expect(m.busyHint == nil)            // 改成新对话
        _ = m.handle(.tab(back: false))
        await settle()
        #expect(m.current?.name == "乙" && m.busyHint == nil)   // 读不到 + 只是别的对话在忙
    }

    @Test("B7：再按快捷键只在面板在屏上且拿着焦点时才收起，否则重新呼出")
    func hotKeyDecision() {
        #expect(QuickDispatchController.hotKeyCloses(visible: true, isKey: true))
        #expect(!QuickDispatchController.hotKeyCloses(visible: true, isKey: false))
        #expect(!QuickDispatchController.hotKeyCloses(visible: false, isKey: false))
    }

    @Test("B2：面板按顶边定位，变高、小屏、副屏都整块在可见区域内")
    func placement() {
        let mac = NSRect(x: 0, y: 0, width: 1512, height: 944)       // MacBook 去掉菜单栏后的可见区
        let top = QuickPanelPlacement.anchorTop(in: mac)
        for h in [300.0, 600, 900, 1400] {
            let f = QuickPanelPlacement.frame(size: NSSize(width: 600, height: h), visible: mac, top: top)
            #expect(mac.contains(f))
            if h <= 600 { #expect(f.maxY == top) }               // 不太高时顶边不动，往下长
        }
        let side = NSRect(x: -1920, y: 200, width: 1920, height: 1050) // 左边的副屏
        let f = QuickPanelPlacement.frame(size: NSSize(width: 600, height: 700), visible: side,
                                          top: QuickPanelPlacement.anchorTop(in: side))
        #expect(side.contains(f))
        let tiny = NSRect(x: 0, y: 0, width: 500, height: 400)
        #expect(tiny.contains(QuickPanelPlacement.frame(size: NSSize(width: 600, height: 700), visible: tiny, top: 380)))
    }

    @Test("发失败：话还在，看得到原因，不重发")
    func sendFails() async {
        let m = model()
        m.load(bots)
        m.text = "整理桌面"
        let spy = Spy()
        spy.results = [.failure(DispatchFailure(why: "Orca 没有回应"))]
        #expect(!(await m.send(using: spy.send)))
        #expect(spy.calls.count == 1 && m.text == "整理桌面")
        #expect(m.phase == .failed(bot: "甲", why: "Orca 没有回应", canRetry: true))
    }

    @Test("长文本自动折行、最多约 5 行并框内滚动；文字区与发送按钮永不重叠；面板随之长高且不出屏")
    func multilineWrapNoButtonOverlapAndPanelGrows() {
        _ = NSApplication.shared
        let replies = ReplyCenter(sender: MessageSender(runner: DebugSendRunner()))
        let quick = QuickDispatchController(replies: replies, defaults: UserDefaults(suiteName: "test.qd.ctrl.\(UUID())")!)
        quick.show(bots: bots, offscreen: true)
        defer { quick.close(reason: "单测结束") }
        quick.settleOffscreenLayout()

        let singleText = quick.inputTextFrame
        let singleButton = quick.sendButtonFrame
        let singlePanel = quick.panelFrame
        #expect(singleText.width > 200 && singleButton.width > 40)
        #expect(!singleText.intersects(singleButton))
        #expect(singleText.maxX <= singleButton.minX)

        // 1. 较长一段无换行文字：自动折成多行，面板向下长高、顶边不动，文字区与发送按钮不重叠
        quick.model.text = "请帮我把本周三个项目的进展汇总成一页简报，标出已完成的里程碑、目前卡住的阻塞项以及下周需要拍板的优先级顺序，尽量用大白话写清楚，方便我直接同步到群里。"
        quick.settleOffscreenLayout()

        let wrappedText = quick.inputTextFrame
        let wrappedButton = quick.sendButtonFrame
        let wrappedPanel = quick.panelFrame
        #expect(!wrappedText.intersects(wrappedButton))
        #expect(wrappedText.maxX <= wrappedButton.minX)
        #expect(wrappedText.height > singleText.height + 25)
        #expect(wrappedPanel.height > singlePanel.height + 25)
        #expect(abs(wrappedPanel.maxY - singlePanel.maxY) < 2)
        if let screen = quick.visibleScreenFrame {
            #expect(screen.contains(wrappedPanel))
        }
        #expect(quick.model.isInputMultiline)

        // 2. 超过 5 行（12 行）：输入框停在约 5 行上限高度，在框内滚动，仍不与发送按钮重叠
        quick.model.text = (1...12).map { "第 \($0) 行：核对今天的发布清单和各项提醒" }.joined(separator: "\n")
        quick.settleOffscreenLayout()

        let cappedText = quick.inputTextFrame
        let cappedButton = quick.sendButtonFrame
        let cappedPanel = quick.panelFrame
        let expectedCap = QuickInputMetrics.measure(text: "1\n2\n3\n4\n5\n6", width: cappedText.width).height
        #expect(!cappedText.intersects(cappedButton))
        #expect(cappedText.maxX <= cappedButton.minX)
        #expect(abs(cappedText.height - expectedCap) <= 2)
        #expect(cappedPanel.height > wrappedPanel.height)
        if let scroll = quick.inputScrollView {
            #expect(scroll.hasVerticalScroller)
            #expect(scroll.textView.frame.height > scroll.contentSize.height + 10)
        } else {
            Issue.record("应能找到多行输入框容器")
        }

        // 3. 清空后：高度回落到单行，关闭滚动条
        quick.model.text = ""
        quick.settleOffscreenLayout()
        #expect(abs(quick.panelFrame.height - singlePanel.height) <= 2)
        #expect(quick.inputScrollView?.hasVerticalScroller == false)
    }

    @Test("误关不丢字：点别处/Esc 关面板再开草稿还在，切机器人/对话和发送失败都保留，只有发送成功后清空")
    func draftPreservedAcrossReopenAndClearedOnSuccess() async {
        _ = NSApplication.shared
        let replies = ReplyCenter(sender: MessageSender(runner: DebugSendRunner()))
        let quick = QuickDispatchController(replies: replies, defaults: UserDefaults(suiteName: "test.qd.ctrl.\(UUID())")!)
        quick.show(bots: bots, offscreen: true)
        let m = quick.model

        // 输入草稿并模拟点别处误关 → 重新呼出仍在
        m.text = "还没写完的草稿\n第二行"
        quick.close(reason: "点了别处")
        quick.show(bots: bots, offscreen: true)
        #expect(m.text == "还没写完的草稿\n第二行")

        // 按 Esc 关面板 → 重新呼出仍在
        #expect(m.handle(.escape) == .close)
        quick.close(reason: "按了 Esc")
        quick.show(bots: bots, offscreen: true)
        #expect(m.text == "还没写完的草稿\n第二行")

        // 切换机器人、切换对话不清空草稿
        _ = m.handle(.tab(back: false))
        #expect(m.current?.name == "乙" && m.text == "还没写完的草稿\n第二行")
        m.pickDestination(0)
        #expect(m.text == "还没写完的草稿\n第二行")

        // 发送失败保留草稿，关面板再开也仍在
        let spy = Spy()
        spy.results = [.failure(DispatchFailure(why: "超时"))]
        #expect(!(await m.send(using: spy.send)))
        #expect(m.text == "还没写完的草稿\n第二行")
        quick.close(reason: "点了别处")
        quick.show(bots: bots, offscreen: true)
        #expect(m.text == "还没写完的草稿\n第二行")

        // 发送成功后清空，再开也保持空白
        #expect(await m.send(using: spy.send))
        #expect(m.text.isEmpty)
        quick.close(reason: "单测结束")
        quick.show(bots: bots, offscreen: true)
        #expect(m.text.isEmpty)
        quick.close(reason: "单测结束")
    }

    @Test("键位与输入法：↵ 发送、⌘↵ 新对话、⇧↵ 手动换行；多行时 ↑↓ 让给光标，列表开着时仍选列表；组字时检测 markedText")
    func multilineKeysShiftEnterAndIME() {
        _ = NSApplication.shared
        let makeKey = { (code: UInt16, mods: NSEvent.ModifierFlags, chars: String) -> NSEvent in
            NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: mods,
                             timestamp: 0, windowNumber: 0, context: nil,
                             characters: chars, charactersIgnoringModifiers: chars,
                             isARepeat: false, keyCode: code)!
        }
        #expect(QuickDispatchController.quickKey(makeKey(36, [], "\r")) == .enter)
        #expect(QuickDispatchController.quickKey(makeKey(36, [.command], "\r")) == .commandEnter)
        // ⇧↵ 不被面板拦截，交由输入框插入换行
        #expect(QuickDispatchController.quickKey(makeKey(36, [.shift], "\r")) == nil)

        // 真实 QuickInputTextView 收到 ⇧↵ 换行指令时插入 \n，且输入法组字期间 hasMarkedText 为 true
        let scroll = QuickInputScrollView(frame: NSRect(x: 0, y: 0, width: 420, height: 40))
        scroll.textView.string = "第一行"
        scroll.textView.setSelectedRange(NSRange(location: 3, length: 0))
        scroll.textView.keyDown(with: makeKey(36, [.shift], "\r"))
        #expect(scroll.textView.string == "第一行\n")

        scroll.textView.setMarkedText("nihao", selectedRange: NSRange(location: 5, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
        #expect(scroll.textView.hasMarkedText())
        scroll.textView.unmarkText()
        #expect(!scroll.textView.hasMarkedText())

        // 多行时 ↑↓（列表收起）让给光标移动；列表展开时仍控制列表
        let m = model()
        m.load(bots)
        m.text = "第一行\n第二行"
        #expect(m.handle(.up) == .passThrough && m.menu == nil)
        #expect(m.handle(.down) == .passThrough && m.menu == nil)
        m.toggleMenu(.destination)
        #expect(m.handle(.down) == .handled && m.destination == .newChat)

        // 自动折行（无 \n）时 ↑↓ 同样让给光标移动
        m.toggleMenu(.destination)
        m.text = "很长的一段没有换行符的文字"
        m.inputWrapped = true
        #expect(m.handle(.up) == .passThrough && m.menu == nil)
        #expect(m.handle(.down) == .passThrough && m.menu == nil)
    }

    @Test("有草稿时误关再开：按机器人编号保持原机器人、旧对话或新对话模型；列表重排和对话一览晚到也不重置；机器人真没了才退回默认")
    func draftPreservesBotDestinationAndModelAcrossReopen() async {
        let suite = UserDefaults(suiteName: "test.qd.preserve.\(UUID())")!
        let m = QuickDispatchModel(defaults: suite, preferNewChat: true)
        var chatLists: [String: ChatList] = [
            "甲": list("甲的话题"),
            "乙": list("旧话题一", "旧话题二"),
            "丙": list("丙的话题"),
        ]
        var gate: TestGate?   // 有闸门时对话一览「晚到」：测试 open() 才返回
        m.chatLoader = { bot in
            if let g = gate { await g.wait() }
            return chatLists[bot.name]
        }

        // 1. 切到非默认机器人「乙」，选旧对话「旧话题二」，写草稿；关掉期间机器人顺序变化 + 对话一览异步晚到且顺序变化
        m.load(bots)
        #expect(await eventually { m.chats != nil })
        _ = m.handle(.right)
        #expect(await eventually { m.chats != nil })
        #expect(m.current?.name == "乙" && m.destination == .newChat)
        _ = m.handle(.down) // 展开并移到「旧话题一」
        _ = m.handle(.down) // 移到「旧话题二」
        _ = m.handle(.enter)
        #expect(m.destination == .chat(id: "id-旧话题二", title: "旧话题二"))
        m.text = "还没写完的派活"

        // 重排机器人顺序（丙最前、甲第二、乙最后），且对话一览异步晚到并把旧话题二调到前面且改名
        let reordered = [Self.localBot("丙", ago: 0), Self.localBot("甲", ago: 5), Self.localBot("乙", ago: 30)]
        let late1 = TestGate(); gate = late1
        chatLists["乙"] = ChatList(
            homeId: "home",
            homeAsked: "整理文件",
            recent: [
                ChatSummary(id: "id-新来对话", title: "新来对话", lastActivity: nil),
                ChatSummary(id: "id-旧话题二", title: "旧话题二（已改名）", lastActivity: nil),
                ChatSummary(id: "id-旧话题一", title: "旧话题一", lastActivity: nil),
            ]
        )
        m.load(reordered)
        #expect(m.current?.name == "乙")
        #expect(m.destination == .chat(id: "id-旧话题二", title: "旧话题二"))
        #expect(m.text == "还没写完的派活")
        // 等晚到的对话一览回来后，依然对位到「旧话题二」，不被重置成默认新对话或主对话
        #expect(await eventually { late1.waiting >= 1 })
        late1.open()
        #expect(await eventually { m.destination == .chat(id: "id-旧话题二", title: "旧话题二（已改名）") })
        await settle()
        #expect(m.current?.name == "乙")
        #expect(m.destination == .chat(id: "id-旧话题二", title: "旧话题二（已改名）"))

        // 2. 新对话 + 自定义模型（Haiku）+ 草稿：重开且对话一览晚到，仍保持原机器人、新对话和模型
        _ = m.handle(.up)   // 展开列表
        while m.destination != .newChat { _ = m.handle(.up) }
        _ = m.handle(.right); _ = m.handle(.right) // 它自己 -> opus -> haiku
        _ = m.handle(.enter)
        #expect(m.destination == .newChat && m.helper == .haiku)
        let late2 = TestGate(); gate = late2
        m.load(bots)
        #expect(m.current?.name == "乙" && m.destination == .newChat && m.helper == .haiku)
        #expect(await eventually { late2.waiting >= 1 })
        late2.open()
        #expect(await eventually { late2.waiting == 0 })
        await settle()
        #expect(m.current?.name == "乙" && m.destination == .newChat && m.helper == .haiku)

        // 3. 主对话 + 草稿（preferNewChat 开启时）：重开也保持主对话，不跳回新对话
        m.pickDestination(0)
        #expect(m.destination == .home)
        let late3 = TestGate(); gate = late3
        m.load(reordered)
        #expect(m.current?.name == "乙" && m.destination == .home)
        #expect(await eventually { late3.waiting >= 1 })
        late3.open()
        #expect(await eventually { late3.waiting == 0 })
        await settle()
        #expect(m.current?.name == "乙" && m.destination == .home)

        // 4. 关闭期间原机器人「乙」真没了：退回默认机器人和默认目的地，但草稿不丢
        m.load([Self.localBot("丙", ago: 0), Self.localBot("甲", ago: 5)])
        #expect(m.current?.name == "丙" && m.destination == .newChat && m.helper == .itself)
        #expect(m.text == "还没写完的派活")
    }

    @Test("无草稿时重开走默认（上次发给谁 + 默认目的地 + 它自己）；发送成功后重开也走默认")
    func emptyDraftReopenUsesDefaultLogic() async {
        let suite = UserDefaults(suiteName: "test.qd.empty.\(UUID())")!
        let m = QuickDispatchModel(defaults: suite, preferNewChat: true)
        m.load(bots)

        // 给「乙」发一次（记住上次发给谁 = 乙）
        _ = m.handle(.right)
        #expect(m.current?.name == "乙")
        m.text = "发给乙"
        #expect(await m.send(using: Spy().send))
        #expect(m.text.isEmpty && m.current?.name == "乙" && m.destination == .newChat && m.helper == .itself)

        // 无草稿时临时切到「丙」、主对话，关掉再开 → 回到默认的「乙」+ 新对话
        _ = m.handle(.right)
        m.pickDestination(0)
        #expect(m.current?.name == "丙" && m.destination == .home)
        m.load(bots)
        #expect(m.current?.name == "乙" && m.destination == .newChat && m.helper == .itself)

        // 只有空白也算无草稿 → 同样走默认
        _ = m.handle(.right)
        _ = m.handle(.up)
        _ = m.handle(.right) // 选模型 opus
        m.text = "   \n  "
        m.load(bots)
        #expect(m.current?.name == "乙" && m.destination == .newChat && m.helper == .itself)
    }

    @Test("有草稿但带明确预选（如卡片回复）重新打开时，以预选的机器人与对话为准")
    func preselectOverridesDraftBotAndDestination() {
        let suite = UserDefaults(suiteName: "test.qd.preselect.\(UUID())")!
        let m = QuickDispatchModel(defaults: suite, preferNewChat: true)
        m.load(bots)
        _ = m.handle(.right); _ = m.handle(.right) // 切到「丙」
        _ = m.handle(.up); _ = m.handle(.right)    // 新对话 + opus
        _ = m.handle(.enter)
        m.text = "之前没发完的草稿"
        #expect(m.current?.name == "丙" && m.destination == .newChat && m.helper == .opus)

        // 从卡片点「回复」打开，指定「乙」的特定对话 → 以预选为准
        let pre = QuickDispatchPreselect(host: .local, botName: "乙", sessionId: "chat-reply-7", fallbackTitle: "未读回复")
        m.load(bots, preselect: pre)
        #expect(m.current?.name == "乙")
        #expect(m.destination == .chat(id: "chat-reply-7", title: "未读回复"))
        #expect(m.helper == .itself)
    }
}
